#!/usr/bin/env python3
"""Exercise the DSM runtime validator with offline package and proc fixtures."""

from contextlib import chdir
from pathlib import Path
import socket
import subprocess
import tempfile
import unittest


VALIDATOR = (
    Path(__file__).resolve().parents[2] / "scripts/nas/validate-synology-runtime.sh"
)
CANDIDATE = "1.106.7-700106166"
CANDIDATE_R3 = "1.106.7-700106165"
CANDIDATE_R2 = "1.106.7-700106164"
HISTORICAL_SIDELOAD = "1.98.96-700098098"
HISTORICAL_R2 = "1.98.96-700098097"
HISTORICAL_R1 = "1.98.96-700098096"
DEFAULT_R4_EXPECTATIONS = (
    "--expected-ipv4-udp-port", "41641",
    "--expected-ipv6-udp-port", "41641",
    "--expected-cgnat-mode", "drop",
)


def shell_fixture(path, commands):
    path.write_text("#!/bin/bash\nset -eu\n" + commands)
    path.chmod(0o755)


class RuntimeValidatorTest(unittest.TestCase):
    def setUp(self):
        scratch = self.enterContext(tempfile.TemporaryDirectory(prefix="runtime-validator."))
        self.root = Path(scratch).resolve()
        self.package = self.root / "package"
        for directory in ("package/var", "package/conf", "package/scripts", "payload/bin"):
            (self.root / directory).mkdir(parents=True)
        target = self.package / "target"
        target.symlink_to(self.root / "payload")
        (self.package / "var/tailscaled.state").touch()
        (self.package / "var/tailscaled.pid").write_text("101\n")
        daemon = self.root / "payload/bin/tailscaled"
        daemon.touch()

        self.legacy_pid = self.package / "var/tailscale-netfilter-reconciler.pid"
        self.runtime = self.root / "run"
        self.runtime.mkdir(mode=0o700)
        self.current_pid = self.runtime / "reconciler.pid"
        self.health = self.runtime / "reconciler.health"
        self.write_pid(self.health, "102 1 0 0\n")

        self.reconciler = self.package / "scripts/tailscale-netfilter-reconciler"
        self.proc = self.root / "proc"
        self.synthesize_process(101, daemon, f"{daemon}\0")
        self.synthesize_process(102, Path("/bin/bash"), f"/bin/bash\0{self.reconciler}\0")
        (self.proc / "self/ns").mkdir(parents=True)
        (self.proc / "self/ns/net").symlink_to("net:[401]")
        ipv6 = self.proc / "sys/net/ipv6/conf/all"
        ipv6.mkdir(parents=True)
        (ipv6 / "disable_ipv6").write_text("0\n")
        (self.proc / "net").mkdir()
        self.ipv4_tables = self.proc / "net/ip_tables_names"
        self.ipv6_tables = self.proc / "net/ip6_tables_names"
        self.ipv4_tables.write_text("filter\nnat\nmangle\n")
        self.ipv6_tables.write_text("filter\nmangle\n")
        self.install_rules(4)
        self.install_rules(6)

        shell_fixture(
            self.package / "scripts/tailscale-synology-bootstrap",
            """[ "$*" = status ]
printf '%s\\n' 'Privilege mode: root' 'Bootstrap state: current' 'Runtime: running, UID=0'
exit "$FIXTURE_BOOTSTRAP_RESULT"
""",
        )
        shell_fixture(
            target / "bin/tailscale",
            """if [ "$1" = version ]; then
  printf '%s\\n' 'fixture commit'
  exit
fi
[ "$1" = "--socket=$FIXTURE_ROOT/package/var/tailscaled.sock" ]
shift
case "$*" in
  status) ;;
  'status --json')
    printf '%s\\n' '{' '  "BackendState": "Running",' '  "Self": {'
    if [ "$FIXTURE_LATE" = node_changed ] && [ -f sleep.calls ]; then
      printf '%s\\n' '    "ID": "private-replacement-node"'
    elif [ "$FIXTURE_SELF_ID" = yes ]; then
      printf '%s\\n' '    "ID": "synthetic-node"'
    fi
    printf '%s\\n' '  },' '  "Peer": {' '    "peer": {' '      "ID": "synthetic-node"' '    }' '  }' '}'
    ;;
  'debug prefs')
    printf '%s\\n' '{'
    printf '\\t%s\\n' '"RouteAll":true,' "\\"WantRunning\\": $FIXTURE_WANT_RUNNING," \
      "\\"NetfilterMode\\": $FIXTURE_NETFILTER_MODE," "\\"NetfilterKind\\": \\"$FIXTURE_NETFILTER_KIND\\","
    if [ "$FIXTURE_NO_STATEFUL" = omit ]; then
      printf '\\t"NoSNAT": %s\\n' "$FIXTURE_NO_SNAT"
    else
      printf '\\t"NoSNAT": %s,\\n\\t"NoStatefulFiltering": %s\\n' "$FIXTURE_NO_SNAT" "$FIXTURE_NO_STATEFUL"
    fi
    printf '%s\\n' '}'
    ;;
  'ip -4') printf '%s\\n' '100.64.0.1' ;;
  ip) printf '%s\\n' '100.64.0.1' 'fd7a:115c:a1e0::1' ;;
  *) exit 2 ;;
esac
""",
        )
        shell_fixture(
            self.root / "synopkg",
            """[ "$2" = Tailscale ]
case "$1" in
  version) printf '%s\\n' "$FIXTURE_VERSION"; exit "$FIXTURE_VERSION_RESULT" ;;
  status) printf '%s\\n' '{"package":"Tailscale","status":"running"}' ;;
  *) exit 2 ;;
esac
""",
        )
        shell_fixture(self.root / "id", '[ "$1" = -u ] && printf "0\\n"\n')
        shell_fixture(
            self.root / "kill",
            '[ "$1" = -0 ] && [ "$2" != "$FIXTURE_DEAD_PID" ] && [ -d "proc/$2" ]\n',
        )
        providers = self.root / "providers"
        providers.mkdir()
        for name, family in (("iptables", 4), ("ip6tables", 6)):
            (providers / f"{name}.version").write_text(f"{name} v1.8.3 (legacy)\n")
            shell_fixture(
                providers / name,
                f"""if [ "$*" = --version ]; then
  printf '%s\\n' '{family}' >> provider-version.calls
  cat providers/{name}.version
  if [ "$FIXTURE_VERSION_ERROR" = '{family}' ]; then
    printf '%s\\n' 'private-version-diagnostic' >&2
  fi
  exit 0
fi
[ "$#" = 5 ] && [ "$1" = -t ] && [ "$3 $4 $5" = '-S --wait 5' ]
printf '%s\\n' '{family}'/"$2" >> provider.calls
cat 'rules/{family}/'"$2"
if [ "$FIXTURE_READ_ERROR" = '{family}'/"$2" ]; then
  printf '%s\\n' 'private-provider-diagnostic' >&2
  exit "$FIXTURE_READ_STATUS"
fi
if [ "$FIXTURE_PROVIDER_CHANGE_DURING_READ" = '{family}'/"$2" ]; then
  printf '\\n# changed during the sample\\n' >> "$0"
fi
""",
            )
        shell_fixture(
            self.root / "sleep",
            """[ "$*" = 35 ]
printf '%s\\n' "$*" >> sleep.calls
case "$FIXTURE_LATE" in
  good | node_changed) printf '102 2 0 0\\n' > run/reconciler.health ;;
  stalled) ;;
  failure_count) printf '102 3 1 0\\n' > run/reconciler.health ;;
  last_status) printf '102 2 1 1\\n' > run/reconciler.health ;;
  daemon_restarted)
    printf '102 2 0 0\\n' > run/reconciler.health
    sed -i 's/ 91$/ 92/' proc/101/stat
    ;;
  worker_restarted)
    printf '102 2 0 0\\n' > run/reconciler.health
    sed -i 's/ 91$/ 92/' proc/102/stat
    ;;
  missing_health) rm run/reconciler.health ;;
  capability_changed)
    printf '102 2 0 0\\n' > run/reconciler.health
    printf 'filter\\nmangle\\nnat\\n' > proc/net/ip6_tables_names
    ;;
  limited_ipv6_changed)
    printf '102 2 0 0\\n' > run/reconciler.health
    printf 'raw\\n' > proc/net/ip6_tables_names
    ;;
  limited_ipv6_inventory_missing)
    printf '102 2 0 0\\n' > run/reconciler.health
    rm proc/net/ip6_tables_names
    ;;
  provider_version_changed)
    printf '102 2 0 0\\n' > run/reconciler.health
    printf 'ip6tables v1.8.3 (nf_tables)\\n' > providers/ip6tables.version
    ;;
  provider_replaced)
    printf '102 2 0 0\\n' > run/reconciler.health
    cp -p providers/iptables providers/.replacement
    mv providers/.replacement providers/iptables
    ;;
  dropped_hook)
    printf '102 2 0 0\\n' > run/reconciler.health
    sed -i '/^-A DEFAULT_FORWARD -j ts-forward$/d' rules/6/filter
    ;;
  failed_read)
    printf '102 2 0 0\\n' > run/reconciler.health
    rm rules/6/filter
    ;;
  changed_udp_port)
    printf '102 2 0 0\\n' > run/reconciler.health
    sed -i 's/--dport 41641/--dport 41642/' rules/6/filter
    ;;
  *) exit 2 ;;
esac
""",
        )
        shell_fixture(
            self.root / "stat",
            """metadata="$(/usr/bin/stat "$@")"
case "$4" in
  "$FIXTURE_ROOT"/providers/*)
    if [ "$2" = '%u:%g' ]; then
      printf '%s\\n' "$FIXTURE_PROVIDER_OWNER"
    else
      printf '%s:%s\\n' "$FIXTURE_PROVIDER_OWNER" "$(cut -d : -f 3- <<< "$metadata")"
    fi
    ;;
  *) printf '%s:%s\\n' "$FIXTURE_OWNER" "$(cut -d : -f 3- <<< "$metadata")" ;;
esac
""",
        )

        shell_fixture(
            self.root / "mktemp",
            """[ "$(umask)" = 0077 ]
case "$FIXTURE_SCRATCH" in
  failed) exit 1 ;;
  empty) exit 0 ;;
  missing) printf '%s\\n' "$FIXTURE_ROOT/missing" ;;
  insecure)
    mkdir -m 0755 "$FIXTURE_ROOT/insecure"
    printf '%s\\n' "$FIXTURE_ROOT/insecure"
    ;;
  good) exec /bin/mktemp "$@" ;;
  *) exit 2 ;;
esac
""",
        )
        self.scratch_fallback = self.root / "scratch-fallback"
        self.scratch_fallback.mkdir()

        # Rebind the host-only commands and paths in a copy. Never invoke the
        # production entry point against this machine's processes or package state.
        source = VALIDATOR.read_text()
        for old, new in (
            ("/usr/syno/bin/synopkg", "./synopkg"),
            ("/usr/bin/id", "./id"),
            ("/bin/kill", "./kill"),
            ('PATH="${PACKAGE_TARGET}/bin:/usr/local/sbin:', 'PATH="${PACKAGE_TARGET}/bin:$FIXTURE_ROOT/providers:/usr/local/sbin:'),
            ('"/usr/sbin/${name}" | ', '"$FIXTURE_ROOT/providers/${name}" | "/usr/sbin/${name}" | '),
            ("/bin/sleep", "./sleep"),
            ("/proc/", "./proc/"),
            ('"${TEMP_ROOT}/iptables.', '"${TEMP_ROOT:-$FIXTURE_ROOT/scratch-fallback}/iptables.'),
            ("/run/tailscale-synology", str(self.runtime)),
            ("/tmp/tailscale-synology-runtime-validator.", str(self.root / "validator.")),
            ("$(stat -c '%u:", "$(./stat -c '%u:"),
            ("/bin/mktemp", "./mktemp"),
            # Even if the validator proceeds with an empty TEMP_ROOT, the test
            # redirects any attempted file creation into its private fixture.
            ('${TEMP_ROOT}/status.json', '${TEMP_ROOT:-$FIXTURE_ROOT/scratch-fallback}/status.json'),
            ('${TEMP_ROOT}/prefs.json', '${TEMP_ROOT:-$FIXTURE_ROOT/scratch-fallback}/prefs.json'),
        ):
            source = source.replace(old, new)
        self.validator = self.root / "validate"
        self.validator.write_text(source)

        sock = self.enterContext(socket.socket(socket.AF_UNIX))
        # A relative socket address also works with long checkout paths.
        with chdir(self.root):
            sock.bind("package/var/tailscaled.sock")

    def rules(self, family, table):
        return self.root / "rules" / str(family) / table

    def install_rules(self, family, *, style="default", snat=True, stateful=False,
                      udp_port=41641, cgnat_mode="drop"):
        def write(table, rows):
            self.rules(family, table).parent.mkdir(parents=True, exist_ok=True)
            self.rules(family, table).write_text("\n".join(rows) + "\n")

        def hooks(*pairs):
            rows = []
            for parent, child in pairs:
                if style == "default":
                    delegate = f"DEFAULT_{parent}"
                    rows.extend((f"-N {delegate}", f"-A {parent} -j {delegate}"))
                    parent = delegate
                rows.append(f"-A {parent} -j {child}")
            return rows

        addr = "100.64.0.1/32" if family == 4 else "fd7a:115c:a1e0::1/128"
        filter_rules = [
            "-P INPUT DROP",
            "-P FORWARD DROP",
            "-P OUTPUT ACCEPT",
            "-N ts-input",
            "-N ts-forward",
            "-N INPUT_FIREWALL",
            "-A INPUT -j INPUT_FIREWALL",
            '-A INPUT_FIREWALL -p tcp -m comment --comment "private -j ts-input" -j RETURN',
            *hooks(("INPUT", "ts-input"), ("FORWARD", "ts-forward")),
            f"-A ts-input -s {addr} -i lo -j ACCEPT",
            "-A ts-input -i tailscale0 -j ACCEPT",
        ]
        if family == 4:
            if cgnat_mode == "drop":
                filter_rules.extend((
                    "-A ts-input -s 100.115.92.0/23 ! -i tailscale0 -j RETURN",
                    "-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP",
                ))
            else:
                filter_rules.append("-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j RETURN")
        if udp_port:
            filter_rules.append(f"-A ts-input -p udp -m udp --dport {udp_port} -j ACCEPT")
        filter_rules.extend((
            "-A ts-forward -i tailscale0 -j MARK --set-xmark 0x40000/0xff0000",
            "-A ts-forward -m mark --mark 0x40000/0xff0000 -j ACCEPT",
        ))
        if family == 4:
            filter_rules.append("-A ts-forward -s 100.64.0.0/10 -o tailscale0 -j DROP")
        if stateful:
            filter_rules.append(
                "-A ts-forward -o tailscale0 -m conntrack ! --ctstate RELATED,ESTABLISHED -j DROP"
            )
        filter_rules.append("-A ts-forward -o tailscale0 -j ACCEPT")
        write("filter", filter_rules)

        nat_rules = [
            "-P PREROUTING ACCEPT",
            "-P INPUT ACCEPT",
            "-P OUTPUT ACCEPT",
            "-P POSTROUTING ACCEPT",
            "-N ts-postrouting",
            *hooks(("POSTROUTING", "ts-postrouting")),
        ]
        if snat:
            nat_rules.append("-A ts-postrouting -m mark --mark 0x40000/0xff0000 -j MASQUERADE")
        write("nat", nat_rules)

        write("mangle", [
            *(f"-P {chain} ACCEPT" for chain in ("PREROUTING", "INPUT", "FORWARD", "OUTPUT", "POSTROUTING")),
            "-A PREROUTING -m conntrack --ctstate RELATED,ESTABLISHED -m connmark ! --mark 0x0/0xff0000 "
            "-j CONNMARK --restore-mark --nfmask 0xff0000 --ctmask 0xff0000",
            "-A OUTPUT -m conntrack --ctstate NEW -m mark ! --mark 0x0/0xff0000 "
            "-j CONNMARK --save-mark --nfmask 0xff0000 --ctmask 0xff0000",
        ])

    def synthesize_process(self, pid, executable, cmdline, effective_uid=0):
        process = self.proc / str(pid)
        process.mkdir(exist_ok=True, parents=True)
        exe = process / "exe"
        exe.unlink(missing_ok=True)
        exe.symlink_to(executable)
        (process / "cmdline").write_bytes(cmdline.encode())
        (process / "status").write_text(f"Uid:\t0\t{effective_uid}\t0\t0\n")
        (process / "ns").mkdir(exist_ok=True)
        (process / "ns/net").unlink(missing_ok=True)
        (process / "ns/net").symlink_to("net:[401]")
        fields = " ".join(["S", *(["0"] * 18), "91"])
        (process / "stat").write_text(f"{pid} (test (worker)) {fields}\n")

    @staticmethod
    def write_pid(path, contents="102\n", mode=0o600):
        path.write_text(contents)
        path.chmod(mode)

    def run_validator(self, version, failure=None, *, assert_version=True, assert_node=True,
                      expectations=None, expected_status=None, **fixtures):
        if expectations is None:
            expectations = DEFAULT_R4_EXPECTATIONS if version == CANDIDATE else ()
        result = subprocess.run(
            [
                "/bin/bash", str(self.validator),
                "--package-root", str(self.package),
                *(("--expected-package-version", version) if assert_version else ()),
                *(("--expected-node-id", "synthetic-node") if assert_node else ()),
                "--expected-ipv4", "100.64.0.1",
                "--expect-pref", '"RouteAll":true',
                *expectations,
                "--wait-attempts", "1",
                "--wait-seconds", "0",
            ],
            cwd=self.root,
            env={
                "FIXTURE_ROOT": str(self.root),
                "FIXTURE_VERSION": version,
                "FIXTURE_OWNER": "0:0",
                "FIXTURE_SELF_ID": "yes",
                "FIXTURE_DEAD_PID": "0",
                "FIXTURE_VERSION_RESULT": "0",
                "FIXTURE_VERSION_ERROR": "",
                "FIXTURE_BOOTSTRAP_RESULT": "0",
                "FIXTURE_SCRATCH": "good",
                "FIXTURE_PROVIDER_OWNER": "0:0",
                "FIXTURE_PROVIDER_CHANGE_DURING_READ": "",
                "FIXTURE_LATE": "good",
                "FIXTURE_READ_ERROR": "",
                "FIXTURE_READ_STATUS": "1",
                "FIXTURE_WANT_RUNNING": "true",
                "FIXTURE_NETFILTER_MODE": "2",
                "FIXTURE_NETFILTER_KIND": "",
                "FIXTURE_NO_SNAT": "false",
                "FIXTURE_NO_STATEFUL": "true",
                **fixtures,
            },
            capture_output=True,
            text=True,
            timeout=10,
            umask=0o022,
            check=False,
        )
        if expected_status is None:
            expected_status = 1 if failure is not None else 0
        self.assertEqual(result.returncode, expected_status, result.stdout + result.stderr)
        if failure is not None:
            self.assertIn(f"FAIL: {failure}", result.stdout)
        return result

    def test_scratch_failure_stops_before_runtime_io(self):
        self.write_pid(self.current_pid)
        for defect in ("failed", "empty", "missing", "insecure"):
            with self.subTest(defect=defect):
                result = self.run_validator(
                    CANDIDATE,
                    "could not create a private validator scratch directory",
                    FIXTURE_SCRATCH=defect,
                )
                self.assertNotIn("=== Required paths ===", result.stdout)
                self.assertEqual(list(self.scratch_fallback.iterdir()), [])

    def test_failed_bootstrap_status_cannot_pass_with_expected_output(self):
        self.write_pid(self.current_pid)
        result = self.run_validator(
            CANDIDATE, "bootstrap status command failed (exit 3)", FIXTURE_BOOTSTRAP_RESULT="3"
        )
        self.assertIn("Runtime: running, UID=0", result.stdout)
        self.assertNotIn("PASS: Runtime: running, UID=0", result.stdout)

    def test_candidate_and_historical_sideload_use_current_pid(self):
        self.write_pid(self.current_pid)
        for version in (CANDIDATE, CANDIDATE_R3, HISTORICAL_SIDELOAD, CANDIDATE_R2):
            with self.subTest(version=version):
                self.run_validator(version)

    def test_legacy_releases_use_package_var_pid(self):
        self.write_pid(self.legacy_pid)
        self.write_pid(self.current_pid, "stale\n")
        for version in (HISTORICAL_R1, HISTORICAL_R2):
            with self.subTest(version=version):
                self.run_validator(version)

    def test_current_releases_reject_legacy_pid_even_if_running(self):
        self.write_pid(self.legacy_pid)
        for version in (CANDIDATE, HISTORICAL_SIDELOAD):
            with self.subTest(version=version):
                self.run_validator(
                    version, f"netfilter reconciler PID file is missing: {self.current_pid}"
                )

    def test_malformed_pid_is_not_reduced_to_digits(self):
        self.write_pid(self.legacy_pid)
        for contents in ("10oops2\n", "1\n02\n", "102\0\n"):
            with self.subTest(contents=contents):
                self.write_pid(self.current_pid, contents)
                self.run_validator(CANDIDATE, "netfilter reconciler PID file is not numeric")

    def test_insecure_current_pid_is_rejected(self):
        with self.subTest(defect="mode"):
            self.write_pid(self.current_pid, mode=0o640)
            self.run_validator(CANDIDATE, "netfilter reconciler PID file is insecure")
        with self.subTest(defect="hard link"):
            self.current_pid.chmod(0o600)
            self.legacy_pid.hardlink_to(self.current_pid)
            self.run_validator(CANDIDATE, "netfilter reconciler PID file is insecure")
        with self.subTest(defect="symlink"):
            self.current_pid.unlink()
            self.current_pid.symlink_to(self.legacy_pid)
            self.run_validator(CANDIDATE, "netfilter reconciler PID file is insecure")

    def test_insecure_runtime_metadata_is_rejected(self):
        self.write_pid(self.current_pid)
        self.run_validator(
            CANDIDATE, "netfilter reconciler runtime directory is insecure", FIXTURE_OWNER="1000:0"
        )
        self.runtime.chmod(0o755)
        self.run_validator(CANDIDATE, "netfilter reconciler runtime directory is insecure")

    def test_unrelated_worker_cmdline_is_rejected(self):
        self.write_pid(self.current_pid)
        for command in (
            f"/bin/bash\0{self.reconciler}.backup\0",
            f"/bin/bash\0-c\0noop\0{self.reconciler}\0",
        ):
            with self.subTest(command=command):
                self.synthesize_process(102, Path("/bin/bash"), command)
                self.run_validator(CANDIDATE, "netfilter reconciler process identity is unexpected")

    def test_dead_and_unprivileged_workers_are_rejected(self):
        self.write_pid(self.current_pid, "999\n")
        self.run_validator(CANDIDATE, "netfilter reconciler process directory is missing")
        self.write_pid(self.current_pid)
        self.run_validator(
            CANDIDATE, "netfilter reconciler PID 102 is not running", FIXTURE_DEAD_PID="102"
        )
        self.synthesize_process(
            102, Path("/bin/bash"), f"/bin/bash\0{self.reconciler}\0", effective_uid=1000
        )
        self.run_validator(CANDIDATE, "netfilter reconciler does not run as UID 0")

    def test_daemon_cmdline_cannot_substitute_for_executable(self):
        self.write_pid(self.current_pid)
        self.synthesize_process(101, Path("/bin/bash"), f"{self.package}/target/bin/tailscaled\0")
        self.run_validator(CANDIDATE, "tailscaled process identity is unexpected")

    def test_version_query_must_succeed(self):
        self.write_pid(self.current_pid)
        self.write_pid(self.legacy_pid)
        self.run_validator(
            CANDIDATE, "could not determine the installed DSM package version", FIXTURE_VERSION_RESULT="1"
        )


    def test_working_dsm_attachments_across_both_families(self):
        self.write_pid(self.current_pid)
        self.run_validator(CANDIDATE, assert_version=False)
        self.assertEqual((self.root / "sleep.calls").read_text(), "35\n")
        reads = (self.root / "provider.calls").read_text().splitlines()
        self.assertEqual(reads, ["4/filter", "4/nat", "4/mangle", "6/filter", "6/mangle"] * 2)

    def test_mixed_dsm_builtin_and_default_attachments(self):
        self.write_pid(self.current_pid)
        self.install_rules(6, style="direct")
        path = self.rules(4, "filter")
        path.write_text(path.read_text().replace(
            "-N DEFAULT_INPUT\n-A INPUT -j DEFAULT_INPUT\n-A DEFAULT_INPUT -j ts-input",
            "-A INPUT -j ts-input",
        ))
        self.run_validator(CANDIDATE)

    def test_legacy_direct_attachments_need_no_health_file(self):
        self.write_pid(self.legacy_pid)
        self.health.unlink()
        self.install_rules(4, style="direct")
        self.install_rules(6, style="direct")
        self.run_validator(HISTORICAL_R2)
        self.assertFalse((self.root / "sleep.calls").exists())

    def test_r3_child_only_does_not_pass(self):
        self.write_pid(self.current_pid)
        for family, table in ((4, "filter"), (4, "nat"), (6, "filter")):
            path = self.rules(family, table)
            path.write_text("\n".join(
                row for row in path.read_text().splitlines()
                if row.startswith(("-P ", "-N "))
            ) + "\n")
        result = self.run_validator(
            CANDIDATE_R3, "IPv4/filter: ts-input must have exactly one parent reference"
        )
        self.assertIn("FAIL: IPv4/nat: ts-postrouting", result.stdout)
        self.assertIn("FAIL: IPv6/filter: ts-forward", result.stdout)

    def test_wrong_or_conflicting_hook_paths(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "filter")
        good = path.read_text()
        hook = "-A DEFAULT_INPUT -j ts-input\n"
        for reason, rows, failure in (
            ("conditional", good.replace(hook, "-A DEFAULT_INPUT -i eth0 -j ts-input\n"), "has no effective"),
            ("goto", good.replace(hook, "-A DEFAULT_INPUT -g ts-input\n"), "has no effective"),
            ("foreign", good.replace(hook, "-A INPUT_FIREWALL -j ts-input\n"), "has no effective"),
            ("detached", good.replace("-A INPUT -j DEFAULT_INPUT\n", ""), "has no effective"),
            ("conditional delegate", good.replace("-A INPUT -j DEFAULT_INPUT", "-A INPUT -i eth0 -j DEFAULT_INPUT"), "has no effective"),
            ("shadowed", good.replace(hook, "-A DEFAULT_INPUT -j DROP\n" + hook), "has no effective"),
            (
                "shadowed by an unconditional target with options",
                good.replace(hook, "-A DEFAULT_INPUT -j REJECT --reject-with icmp-port-unreachable\n" + hook),
                "has no effective",
            ),
            ("shadowed by a long-form verdict", good.replace(hook, "-A DEFAULT_INPUT --jump=DROP\n" + hook), "has no effective"),
            ("duplicate direct", good + "-A INPUT -j ts-input\n", "must have exactly one"),
            ("duplicate delegated", good + hook, "must have exactly one"),
            ("duplicate conditional", good + "-A OUTPUT -p udp -j ts-input\n", "must have exactly one"),
            ("prefix", good.replace(hook, "-A DEFAULT_INPUT -j ts-input-extra\n"), "must have exactly one"),
        ):
            with self.subTest(reason=reason):
                path.write_text(rows)
                self.run_validator(CANDIDATE, f"IPv4/filter: ts-input {failure}")

    def test_partial_rules_or_wrong_marks_fail_even_with_hooks(self):
        self.write_pid(self.current_pid)
        path = self.rules(6, "filter")
        good = path.read_text()
        path.write_text(good.replace("-A ts-input -i tailscale0 -j ACCEPT\n", ""))
        self.run_validator(CANDIDATE, "IPv6/filter: ts-input has unexpected TUN ingress")
        path.write_text(good.replace("0x40000/0xff0000", "0x80000/0xff0000"))
        self.run_validator(CANDIDATE, "IPv6/filter: ts-forward is missing required ordered rules")
        path.write_text(good)
        path = self.rules(4, "nat")
        path.write_text(path.read_text().replace("-A ts-postrouting -m mark --mark 0x40000/0xff0000 -j MASQUERADE\n", ""))
        self.run_validator(CANDIDATE, "IPv4/nat: ts-postrouting has unexpected Tailscale SNAT")

    def test_optional_ipv6_nat_and_active_preferences(self):
        self.write_pid(self.current_pid)
        self.ipv6_tables.write_text("filter\nmangle\nnat\n")
        for family in (4, 6):
            self.install_rules(family, snat=False, stateful=True)
        self.run_validator(CANDIDATE, FIXTURE_NO_SNAT="true", FIXTURE_NO_STATEFUL="false")
        reads = (self.root / "provider.calls").read_text().splitlines()
        self.assertEqual(reads.count("6/nat"), 2)
        path = self.rules(6, "nat")
        path.write_text(path.read_text().replace("-A DEFAULT_POSTROUTING -j ts-postrouting\n", ""))
        self.run_validator(
            CANDIDATE, "IPv6/nat: ts-postrouting",
            FIXTURE_NO_SNAT="true", FIXTURE_NO_STATEFUL="false",
        )

    def test_later_table_read_error_is_not_masked_or_leaked(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "filter")
        path.write_text(path.read_text().replace("-A DEFAULT_INPUT -j ts-input\n", ""))
        for status in ("0", "1"):
            with self.subTest(status=status):
                result = self.run_validator(
                    CANDIDATE, "IPv4/filter: ts-input",
                    FIXTURE_READ_ERROR="6/filter", FIXTURE_READ_STATUS=status,
                )
                self.assertIn("FAIL: IPv6/filter full-table read failed", result.stdout)
                self.assertNotIn("private-provider-diagnostic", result.stdout + result.stderr)

    def test_malformed_table_and_missing_connmark_fail(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "filter")
        path.write_text(path.read_text() + "private-truncated-rule\n")
        result = self.run_validator(CANDIDATE, "IPv4/filter: malformed full-table output")
        self.assertNotIn("private-truncated-rule", result.stdout + result.stderr)
        self.install_rules(4)
        path = self.rules(6, "mangle")
        path.write_text(path.read_text().replace("--nfmask 0xff0000", "--nfmask 0xffffffff"))
        self.run_validator(CANDIDATE, "IPv6/mangle: PREROUTING has unexpected Tailscale CONNMARK restore")

    def test_inactive_ipv6_and_unknown_table_capabilities(self):
        self.write_pid(self.current_pid)
        (self.proc / "sys/net/ipv6/conf/all/disable_ipv6").write_text("1\n")
        self.ipv6_tables.unlink()
        self.run_validator(CANDIDATE, "IPv6 is unavailable with a nonzero desired IPv6 UDP port")
        self.write_pid(self.health, "102 1 0 0\n")
        self.run_validator(CANDIDATE, expectations=self.r4_expectations(ipv6_port=0))
        self.assertNotIn("6/", (self.root / "provider.calls").read_text())
        (self.proc / "sys/net/ipv6/conf/all/disable_ipv6").write_text("0\n")
        self.run_validator(CANDIDATE, "could not read active IPv6 iptables tables")

    def test_untrusted_provider_is_never_executed(self):
        self.write_pid(self.current_pid)
        shell_fixture(self.package / "target/bin/iptables", 'printf "untrusted provider ran\\n" >&2\n')
        result = self.run_validator(CANDIDATE, "could not confirm the trusted IPv4 iptables provider")
        self.assertNotIn("untrusted provider ran", result.stdout + result.stderr)
        self.assertNotIn("4/", (self.root / "provider.calls").read_text())

    def test_r4_direct_hooks_reject_duplicate_dsm_delegation_in_every_parent(self):
        self.write_pid(self.current_pid)
        self.ipv6_tables.write_text("filter\nmangle\nnat\n")
        for family in (4, 6):
            self.install_rules(family, style="direct")
            for table, parent, child in (
                ("filter", "INPUT", "ts-input"),
                ("filter", "FORWARD", "ts-forward"),
                ("nat", "POSTROUTING", "ts-postrouting"),
            ):
                with self.subTest(family=family, parent=parent):
                    path = self.rules(family, table)
                    good = path.read_text()
                    alias = f"DEFAULT_{parent}"
                    declaration = f"-N {alias}\n"
                    delegation = f"-A {parent} -j {alias}\n"
                    path.write_text(good + declaration + delegation * 2)
                    self.run_validator(CANDIDATE, f"IPv{family}/{table}: {child} has ambiguous DSM parent delegation")
                    path.write_text(good + declaration + delegation + f"-A {alias} -j {child}\n")
                    self.run_validator(CANDIDATE, f"IPv{family}/{table}: {child} must have exactly one parent reference")
                    path.write_text(good)

    def test_r4_direct_and_delegated_hook_layouts_match_product_boundaries(self):
        self.write_pid(self.current_pid)
        self.install_rules(4, style="direct")
        path = self.rules(4, "filter")
        direct = path.read_text()
        no_hook = direct.replace("-A INPUT -j ts-input\n", "")
        alias = "-N DEFAULT_INPUT\n"
        delegate = "-A INPUT -j DEFAULT_INPUT\n"
        shared = "-A OUTPUT -j DEFAULT_INPUT\n"
        child = "-A DEFAULT_INPUT -j ts-input\n"
        for layout, failure in (
            (direct + alias, None),
            (direct + alias + delegate, None),
            (direct + alias + delegate + shared, None),
            (direct + alias + "-A INPUT -p tcp -j DEFAULT_INPUT\n", None),
            (direct + delegate, "has ambiguous DSM parent delegation"),
            (direct + alias + "-A INPUT -j DROP\n" + delegate, "has ambiguous DSM parent delegation"),
            (direct + alias + delegate + child, "must have exactly one parent reference"),
            (no_hook + alias + child, "has no effective unconditional parent jump"),
            (no_hook + alias + delegate + shared + child, "has no effective unconditional parent jump"),
            (no_hook + alias + delegate + "-A DEFAULT_INPUT -j RETURN\n" + child,
             "has no effective unconditional parent jump"),
            (no_hook + "-A INPUT -j REJECT --reject-with icmp-port-unreachable\n-A INPUT -j ts-input\n",
             "has no effective unconditional parent jump"),
        ):
            with self.subTest(layout=layout[len(no_hook):]):
                path.write_text(layout)
                self.write_pid(self.health, "102 1 0 0\n")
                self.run_validator(CANDIDATE, f"IPv4/filter: ts-input {failure}" if failure else None)

    def test_r4_limited_ipv6_profiles_check_only_the_product_tables(self):
        self.write_pid(self.current_pid)
        for inventory, expected_tables, ipv6_reads in (
            ("nat\n", "nat", ["6/nat"]),
            ("nat\nraw\n", "raw,nat", ["6/nat"]),
            ("mangle\nnat\n", "nat,mangle", ["6/nat"]),
            ("", "none", []),
            ("raw\n", "raw", []),
            ("mangle\n", "mangle", []),
        ):
            with self.subTest(inventory=inventory):
                self.ipv6_tables.write_text(inventory)
                self.write_pid(self.health, "102 1 0 0\n")
                for name in ("provider.calls", "provider-version.calls"):
                    (self.root / name).unlink(missing_ok=True)
                self.run_validator(CANDIDATE, expectations=self.r4_expectations(
                    ipv6_port=0, ipv6_tables=expected_tables,
                ))
                reads = (self.root / "provider.calls").read_text().splitlines()
                self.assertEqual(reads, (["4/filter", "4/nat", "4/mangle"] + ipv6_reads) * 2)
                versions = (self.root / "provider-version.calls").read_text().splitlines()
                self.assertEqual(versions, (["4", "6"] if ipv6_reads else ["4"]) * 2)

    def test_r4_limited_ipv6_profiles_require_expected_healthy_inventory(self):
        self.write_pid(self.current_pid)
        for inventory in ("", "nat\n"):
            with self.subTest(inventory=inventory):
                self.ipv6_tables.write_text(inventory)
                self.run_validator(CANDIDATE, "IPv6/filter table is inactive",
                                   expectations=self.r4_expectations(ipv6_port=0))
        nat_only = self.r4_expectations(ipv6_port=0, ipv6_tables="nat")
        for inventory, failure in (
            (None, "could not read active IPv6 iptables tables"),
            ("", "IPv6 active iptables inventory does not match the expected tables"),
            ("filter\nmangle\nnat\n", "IPv6 active iptables inventory does not match the expected tables"),
            ("nat\nraw\n", "IPv6 active iptables inventory does not match the expected tables"),
            ("nat\nnat\n", "could not validate the active IPv6 iptables inventory"),
            ("nat\nprivate-invalid-inventory\n", "could not validate the active IPv6 iptables inventory"),
        ):
            with self.subTest(inventory=inventory):
                if inventory is None:
                    self.ipv6_tables.unlink()
                else:
                    self.ipv6_tables.write_text(inventory)
                result = self.run_validator(CANDIDATE, failure, expectations=nat_only)
                self.assertNotIn("private-invalid-inventory", result.stdout + result.stderr)
        self.ipv6_tables.unlink()
        self.ipv6_tables.mkdir()
        self.run_validator(CANDIDATE, "could not read active IPv6 iptables tables", expectations=nat_only)
        self.ipv6_tables.rmdir()
        self.ipv6_tables.write_text("nat\n")
        self.run_validator(
            CANDIDATE, "IPv6/nat full-table read failed", expectations=nat_only,
            FIXTURE_READ_ERROR="6/nat",
        )
        self.run_validator(
            CANDIDATE, "could not confirm the trusted IPv6 iptables provider version",
            expectations=nat_only, FIXTURE_VERSION_ERROR="6",
        )

    def test_r4_limited_ipv6_profiles_reject_drift_in_the_sustained_sample(self):
        self.write_pid(self.current_pid)
        for inventory, expected_tables, late, failure in (
            ("raw\nnat\n", "raw,nat", "limited_ipv6_changed",
             "IPv6 active iptables inventory does not match the expected tables"),
            ("", "none", "limited_ipv6_changed",
             "IPv6 active iptables inventory does not match the expected tables"),
            ("raw\nnat\n", "raw,nat", "limited_ipv6_inventory_missing",
             "could not read active IPv6 iptables tables"),
        ):
            with self.subTest(late=late, expected_tables=expected_tables):
                self.ipv6_tables.write_text(inventory)
                self.write_pid(self.health, "102 1 0 0\n")
                self.run_validator(CANDIDATE, failure, FIXTURE_LATE=late,
                                   expectations=self.r4_expectations(ipv6_port=0, ipv6_tables=expected_tables))

    def test_r4_limited_ipv6_profiles_require_valid_arguments_and_enabled_ipv6(self):
        self.write_pid(self.current_pid)
        for extra in (
            ("--expected-ipv6-tables", "filter"),
            ("--expected-ipv6-tables", "private-invalid-inventory"),
            ("--expected-ipv6-tables", "nat,nat"),
            ("--expected-ipv6-tables", "nat,"),
            ("--expected-ipv6-tables", "none,nat"),
            ("--expected-ipv6-tables", "nat", "--expected-ipv6-tables", "none"),
        ):
            with self.subTest(extra=extra):
                result = self.run_validator(CANDIDATE, expectations=DEFAULT_R4_EXPECTATIONS + extra,
                                            expected_status=2)
                self.assertIn("STOP: --expected-ipv6-tables", result.stderr)
                self.assertNotIn("private-invalid-inventory", result.stdout + result.stderr)
        self.ipv6_tables.write_text("nat\n")
        self.run_validator(
            CANDIDATE, "limited IPv6 table profiles require --expected-ipv6-udp-port 0",
            expectations=self.r4_expectations(ipv6_tables="nat"),
        )
        self.run_validator(
            CANDIDATE_R3, "--expected-ipv6-tables is only supported by the r4 sideload",
            expectations=("--expected-ipv6-tables", "nat"),
        )
        (self.proc / "sys/net/ipv6/conf/all/disable_ipv6").write_text("1\n")
        self.run_validator(
            CANDIDATE, "limited IPv6 table profiles require enabled IPv6",
            expectations=self.r4_expectations(ipv6_port=0, ipv6_tables="nat"),
        )

    def test_connmark_through_unambiguous_dsm_delegates(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "mangle")
        declarations, restore, save = path.read_text().rstrip().rsplit("\n", 2)
        forwarded = "\n".join((
            declarations,
            "-N DEFAULT_PREROUTING",
            "-N DEFAULT_OUTPUT",
            "-A PREROUTING -j DEFAULT_PREROUTING",
            "-A OUTPUT -j DEFAULT_OUTPUT",
            restore.replace(" PREROUTING ", " DEFAULT_PREROUTING "),
            save.replace(" OUTPUT ", " DEFAULT_OUTPUT "),
        )) + "\n"
        path.write_text(forwarded)
        self.run_validator(CANDIDATE)
        path.write_text(forwarded + restore + "\n")
        self.run_validator(CANDIDATE, "IPv4/mangle: PREROUTING has unexpected Tailscale CONNMARK restore")
        path.write_text(forwarded.replace("-A OUTPUT -j DEFAULT_OUTPUT", "-A OUTPUT -p tcp -j DEFAULT_OUTPUT"))
        self.run_validator(CANDIDATE, "IPv4/mangle: OUTPUT has ambiguous DSM delegation for CONNMARK save")

    def test_r4_rejects_orphan_or_ambiguous_mangle_delegates_beside_direct_marks(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "mangle")
        good = path.read_text()
        for parent, kind in (("OUTPUT", "save"), ("PREROUTING", "restore")):
            alias = f"DEFAULT_{parent}"
            for rows in (
                f"-N {alias}\n",
                f"-N {alias}\n-A INPUT -j {alias}\n",
                f"-N {alias}\n-A {parent} -p udp -j {alias}\n",
                f"-N {alias}\n-A {parent} -j {alias}\n-A INPUT -j {alias}\n",
                f"-A {parent} -j {alias}\n",
            ):
                with self.subTest(parent=parent, rows=rows):
                    path.write_text(good + rows)
                    self.run_validator(
                        CANDIDATE, f"IPv4/mangle: {parent} has ambiguous DSM delegation for CONNMARK {kind}",
                    )
            path.write_text(good + f"-N {alias}\n-A {parent} -j {alias}\n")
            self.write_pid(self.health, "102 1 0 0\n")
            self.run_validator(CANDIDATE)

    def test_r4_accepts_only_exact_loopback_hosts_with_either_rendering(self):
        self.write_pid(self.current_pid)
        for family, addr, bits in ((4, "100.64.0.1", 32), (6, "fd7a:115c:a1e0::1", 128)):
            path = self.rules(family, "filter")
            good = path.read_text()
            row = f"-s {addr}/{bits} -i lo -j ACCEPT"
            for changed in (
                f"-s {addr} -i lo -j ACCEPT",
                f"-i lo -s {addr} -j ACCEPT",
                f"-i lo -s {addr}/{bits} -j ACCEPT",
            ):
                with self.subTest(family=family, row=changed):
                    path.write_text(good.replace(row, changed))
                    self.write_pid(self.health, "102 1 0 0\n")
                    self.run_validator(CANDIDATE)
            for changed in (
                f"-i lo -s {addr}/{bits - 1} -j ACCEPT",
                f"-i lo -s {addr}/{bits} -p udp -j ACCEPT",
                f"! -i lo -s {addr} -j ACCEPT",
            ):
                with self.subTest(family=family, row=changed):
                    path.write_text(good.replace(row, changed))
                    self.run_validator(CANDIDATE, f"IPv{family}/filter: ts-input has unexpected overlay loopback")
            path.write_text(good)

    def test_r4_allows_counter_only_outside_chains(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "filter")
        good = path.read_text()
        path.write_text(good + "-A INPUT_FIREWALL\n")
        self.run_validator(CANDIDATE)
        path.write_text(good + "-A ts-input\n")
        self.run_validator(CANDIDATE, "IPv4/filter: ts-input has missing or conflicting active rules")
        path.write_text(good + "-A PRIVATE_UNDECLARED\n")
        result = self.run_validator(CANDIDATE, "IPv4/filter: malformed full-table output")
        self.assertNotIn("PRIVATE_UNDECLARED", result.stdout + result.stderr)

    def test_r4_reads_supported_version_for_each_provider_on_each_sample(self):
        self.write_pid(self.current_pid)
        (self.root / "providers/iptables.version").write_text("iptables v1.6.0\n")
        (self.root / "providers/ip6tables.version").write_text("ip6tables v1.8.3 (nf_tables)\n")
        self.run_validator(CANDIDATE)
        self.assertEqual((self.root / "provider-version.calls").read_text(), "4\n6\n4\n6\n")

    def test_r4_rejects_bad_provider_versions_and_keeps_diagnostics_private(self):
        self.write_pid(self.current_pid)
        version = self.root / "providers/ip6tables.version"
        for text in (
            "ip6tables v1.5.99\n",
            "iptables v1.8.3 (legacy)\n",
            "ip6tables v1.8.3\nprivate-version-detail\n",
            "private-version-detail\n",
            "ip6tables v99999999999999999999.8.3\n",
        ):
            with self.subTest(version=text):
                version.write_text(text)
                result = self.run_validator(CANDIDATE, "could not confirm the trusted IPv6 iptables provider version")
                self.assertNotIn("private-version-detail", result.stdout + result.stderr)
        version.write_text("ip6tables v1.8.3 (legacy)\n")
        result = self.run_validator(
            CANDIDATE, "could not confirm the trusted IPv6 iptables provider version", FIXTURE_VERSION_ERROR="6",
        )
        self.assertNotIn("private-version-diagnostic", result.stdout + result.stderr)

    def test_r4_rejects_provider_version_drift_and_same_version_replacement(self):
        self.write_pid(self.current_pid)
        for late in ("provider_version_changed", "provider_replaced"):
            with self.subTest(late=late):
                (self.root / "providers/ip6tables.version").write_text("ip6tables v1.8.3 (legacy)\n")
                self.write_pid(self.health, "102 1 0 0\n")
                self.run_validator(
                    CANDIDATE, "netfilter provider identity or version changed during observation",
                    FIXTURE_LATE=late,
                )

    def test_r4_rejects_provider_changed_during_table_reads(self):
        self.write_pid(self.current_pid)
        self.run_validator(
            CANDIDATE, "IPv4 iptables provider changed during the rule reads",
            FIXTURE_PROVIDER_CHANGE_DURING_READ="4/filter",
        )

    def test_pre_r4_does_not_probe_provider_versions(self):
        self.write_pid(self.current_pid)
        self.run_validator(CANDIDATE_R3, FIXTURE_VERSION_ERROR="4")
        self.assertFalse((self.root / "provider-version.calls").exists())

    @staticmethod
    def r4_expectations(ipv4_port=41641, ipv6_port=41641, cgnat_mode="drop", ipv6_tables=None):
        return (
            "--expected-ipv4-udp-port", str(ipv4_port),
            "--expected-ipv6-udp-port", str(ipv6_port),
            "--expected-cgnat-mode", cgnat_mode,
            *(("--expected-ipv6-tables", ipv6_tables) if ipv6_tables is not None else ()),
        )

    def test_r4_requires_independent_expectations(self):
        self.write_pid(self.current_pid)
        for omitted in range(0, len(DEFAULT_R4_EXPECTATIONS), 2):
            with self.subTest(omitted=DEFAULT_R4_EXPECTATIONS[omitted]):
                self.run_validator(
                    CANDIDATE, "r4 requires explicit desired IPv4 and IPv6 UDP ports and effective CGNAT mode",
                    expectations=DEFAULT_R4_EXPECTATIONS[:omitted] + DEFAULT_R4_EXPECTATIONS[omitted + 2:],
                )
        self.assertFalse((self.root / "provider.calls").exists())

    def test_r4_requires_expected_identity_on_both_samples(self):
        self.write_pid(self.current_pid)
        self.run_validator(CANDIDATE, "r4 requires the expected node ID", assert_node=False)
        self.run_validator(CANDIDATE, "node identity mismatch", FIXTURE_SELF_ID="no")
        self.assertFalse((self.root / "provider.calls").exists())
        result = self.run_validator(
            CANDIDATE, "node identity mismatch after the reconciliation interval", FIXTURE_LATE="node_changed",
        )
        self.assertNotIn("private-replacement-node", result.stdout + result.stderr)

    def test_invalid_expectation_values_and_duplicates_fail_before_provider_reads(self):
        self.write_pid(self.current_pid)
        for expectations in (
            self.r4_expectations(ipv4_port=-1),
            self.r4_expectations(ipv6_port=65536),
            self.r4_expectations(ipv6_port="0001"),
            self.r4_expectations(cgnat_mode="private-invalid-mode"),
            (*DEFAULT_R4_EXPECTATIONS, "--expected-cgnat-mode", "return"),
        ):
            with self.subTest(option=expectations):
                result = self.run_validator(CANDIDATE, expectations=expectations, expected_status=2)
                self.assertIn("STOP: --expected-", result.stderr)
                self.assertNotIn("private-invalid-mode", result.stdout + result.stderr)
        self.assertFalse((self.root / "provider.calls").exists())

    def test_r4_requires_exact_and_independent_magicsock_ports(self):
        self.write_pid(self.current_pid)
        expectation = self.r4_expectations(ipv4_port=65535, ipv6_port=1)
        self.install_rules(4, udp_port=65535)
        self.install_rules(6, udp_port=1)
        self.run_validator(CANDIDATE, expectations=expectation)
        for family, port in ((4, 65535), (6, 1)):
            path = self.rules(family, "filter")
            good = path.read_text()
            row = f"-A ts-input -p udp -m udp --dport {port} -j ACCEPT\n"
            for changed in ("", row.replace(str(port), "41642"), row * 2):
                with self.subTest(family=family, changed=changed):
                    path.write_text(good.replace(row, changed))
                    self.run_validator(
                        CANDIDATE, f"IPv{family}/filter: ts-input has unexpected desired UDP port rule count",
                        expectations=expectation,
                    )
            path.write_text(good)

    def test_r4_zero_port_requires_absent_udp_rule_per_family(self):
        self.write_pid(self.current_pid)
        for zero_family in (4, 6):
            other_family = 6 if zero_family == 4 else 4
            with self.subTest(family=zero_family):
                self.install_rules(zero_family, udp_port=0)
                self.install_rules(other_family)
                self.write_pid(self.health, "102 1 0 0\n")
                expectation = self.r4_expectations(
                    ipv4_port=0 if zero_family == 4 else 41641,
                    ipv6_port=0 if zero_family == 6 else 41641,
                )
                self.run_validator(CANDIDATE, expectations=expectation)
                self.install_rules(zero_family)
                self.run_validator(
                    CANDIDATE, f"IPv{zero_family}/filter: ts-input has an unexpected UDP rule count",
                    expectations=expectation,
                )

    def test_r4_cgnat_rules_follow_effective_capability_expectation(self):
        self.write_pid(self.current_pid)
        self.run_validator(
            CANDIDATE, "IPv4/filter: ts-input has unexpected external CGNAT RETURN",
            expectations=self.r4_expectations(cgnat_mode="return"),
        )
        path = self.rules(4, "filter")
        last_cgnat = "-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP\n"
        udp = "-A ts-input -p udp -m udp --dport 41641 -j ACCEPT\n"
        path.write_text(path.read_text().replace(last_cgnat + udp, udp + last_cgnat))
        self.run_validator(CANDIDATE, "IPv4/filter: ts-input is missing required ordered rules")
        self.install_rules(4, cgnat_mode="return")
        self.run_validator(CANDIDATE, "IPv4/filter: ts-input has unexpected external CGNAT DROP")
        self.run_validator(CANDIDATE, expectations=self.r4_expectations(cgnat_mode="return"))
        path = self.rules(4, "filter")
        with path.open("a") as rules:
            rules.write("-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP\n")
        self.run_validator(
            CANDIDATE, "IPv4/filter: ts-input has missing or conflicting active rules",
            expectations=self.r4_expectations(cgnat_mode="return"),
        )

    def test_r4_prefs_require_managed_mode_and_active_optional_rules(self):
        self.write_pid(self.current_pid)
        for prefs in (
            {"FIXTURE_NETFILTER_MODE": "0"},
            {"FIXTURE_NETFILTER_MODE": "1"},
            {"FIXTURE_NETFILTER_KIND": "nftables"},
            {"FIXTURE_WANT_RUNNING": "false"},
            {"FIXTURE_NO_SNAT": "true", "FIXTURE_NO_STATEFUL": '"false"'},
        ):
            with self.subTest(prefs=prefs):
                self.run_validator(CANDIDATE, "could not confirm active iptables and netfilter preferences", **prefs)
        self.assertFalse((self.root / "provider.calls").exists())
        self.run_validator(
            CANDIDATE, "IPv4/filter: ts-forward has unexpected stateful filtering",
            FIXTURE_NO_STATEFUL="false",
        )
        self.run_validator(CANDIDATE, FIXTURE_NO_STATEFUL="omit")

    def test_r4_exact_mark_pairs_accept_safe_renderings_and_disjoint_writes(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "mangle")
        good = path.read_text().replace("RELATED,ESTABLISHED", "ESTABLISHED,RELATED").replace(
            "0x0/0xff0000", "0/16711680"
        ).replace("--nfmask 0xff0000 --ctmask 0xff0000", "--ctmask 0x00FF0000 --nfmask 16711680")
        path.write_text(good + "\n".join((
            "-A OUTPUT -j MARK --set-xmark 0x2/0xff",
            "-A OUTPUT -j MARK --and-mark 0xffffff00",
            "-A OUTPUT -j CONNMARK --save-mark --nfmask 0xff --ctmask 0xff",
            "-A OUTPUT -p tcp -j TPROXY --on-port 34567 --tproxy-mark 0x2/0x3",
            r'-A OUTPUT -m comment --comment "embedded \" -j MARK --set-xmark 0xff0000/0xff0000" -j RETURN',
        )) + "\n")
        self.run_validator(CANDIDATE)

    def test_r4_mark_writes_with_overlap_or_unknown_effects_fail(self):
        self.write_pid(self.current_pid)
        for family in (4, 6):
            path = self.rules(family, "mangle")
            good = path.read_text()
            for foreign in (
                "-j CONNMARK --save-mark --nfmask 0xff0000 --ctmask 0xffff00",
                "-j CONNMARK --restore-mark --nfmask 0xff000000 --ctmask 0xffff00",
                "-j CONNMARK --set-xmark 0/16711680",
                "-j CONNMARK --save-mark --nfmask 0xff",
                "-j CONNMARK --save-mark --nfmask 0xff --ctmask 0xff --shift-right 3",
                "-j MARK --set-xmark 0x10000/0xff",
                "-j MARK --and-mark 0xff00ffff",
                "-j MARK --set-mark 0x0/0x100000000",
                "-j MARK --set-mark 0x0/001002",
                "-j HMARK --hmark-mod 0xff",
                "-j TPROXY --on-port 23456 --tproxy-mark 0x0/0xff0000",
                "-j TPROXY --on-port 23456",
            ):
                with self.subTest(family=family, foreign=foreign):
                    path.write_text(good + f"-A INPUT {foreign}\n")
                    self.run_validator(CANDIDATE, f"IPv{family}/mangle: competing mangle mark write")
            path.write_text(good)

    def test_r4_mark_pairs_require_exact_guards_and_first_physical_position(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "mangle")
        good = path.read_text()
        for mutation in (
            good.replace("-m connmark ! --mark", "-m mark ! --mark"),
            good.replace("-m connmark ! --mark", "-m connmark --mark"),
            good.replace("--ctstate RELATED,ESTABLISHED", "--ctstate NEW,ESTABLISHED"),
            good.replace(
                "-A PREROUTING", "-A PREROUTING -j MARK --or-mark 0x4\n-A PREROUTING",
            ),
        ):
            with self.subTest(mutation=mutation):
                path.write_text(mutation)
                self.run_validator(CANDIDATE, "IPv4/mangle: PREROUTING has unexpected Tailscale CONNMARK restore")

    def test_r4_structure_never_claims_traversal_through_earlier_dsm_policy(self):
        self.write_pid(self.current_pid)
        path = self.rules(4, "filter")
        good = path.read_text()
        for verdict in ("DROP", "ACCEPT"):
            with self.subTest(verdict=verdict):
                path.write_text(good + f"-A INPUT_FIREWALL -j {verdict}\n")
                self.write_pid(self.health, "102 1 0 0\n")
                result = self.run_validator(CANDIDATE)
                self.assertIn("PASS: Synology Tailscale structural runtime checks completed.", result.stdout)
                self.assertIn("REQUIRED: Verify packet traversal and policy at the separate attended traffic gate.", result.stdout)
                self.assertNotIn("runtime acceptance completed", result.stdout)

    def test_pre_r4_retains_legacy_cgnat_and_port_inference(self):
        self.write_pid(self.current_pid)
        self.install_rules(4, udp_port=0, cgnat_mode="return")
        self.install_rules(6, udp_port=40995)
        result = self.run_validator(CANDIDATE_R3)
        self.assertIn("PASS: Synology Tailscale runtime acceptance completed.", result.stdout)
        self.assertNotIn("attended traffic gate", result.stdout)

    def test_runtime_summary_redacts_operator_supplied_identity_and_prefs(self):
        self.write_pid(self.current_pid)
        result = self.run_validator(CANDIDATE)
        for private in ("synthetic-node", "100.64.0.1", "fd7a:115c:a1e0::1", '"RouteAll":true', "private -j"):
            self.assertNotIn(private, result.stdout + result.stderr)

    def test_initial_health_record_is_required_and_secure(self):
        self.write_pid(self.current_pid)
        self.health.unlink()
        self.run_validator(CANDIDATE, "could not confirm successful initial reconciliation")
        for contents, mode in (
            ("102 0 0 0\n", 0o600),
            ("102 2 0 0\n102 3 0 0\n", 0o600),
            ("102 1 2 0\n", 0o600),
            ("102 2 0 1\n", 0o600),
            ("999 2 0 0\n", 0o600),
            ("102 2 0 0\n", 0o640),
        ):
            with self.subTest(contents=contents, mode=mode):
                self.write_pid(self.health, contents, mode)
                self.run_validator(CANDIDATE, "could not confirm successful initial reconciliation")
        self.assertFalse((self.root / "sleep.calls").exists())

    def test_sustained_reconciliation_fails_after_initial_success(self):
        self.write_pid(self.current_pid)
        for late, failure in (
            ("stalled", "reconciliation did not advance without failures"),
            ("failure_count", "reconciliation did not advance without failures"),
            ("last_status", "could not confirm successful reconciliation after"),
            ("daemon_restarted", "daemon or reconciler process changed"),
            ("worker_restarted", "daemon or reconciler process changed"),
            ("missing_health", "could not confirm successful reconciliation after"),
            ("dropped_hook", "IPv6/filter: ts-forward"),
            ("changed_udp_port", "IPv6/filter: ts-input has unexpected desired UDP port rule count"),
            ("failed_read", "IPv6/filter full-table read failed"),
            ("capability_changed", "netfilter capabilities, preferences or overlay addresses changed"),
        ):
            with self.subTest(late=late):
                self.install_rules(6)
                self.write_pid(self.health, "102 1 0 0\n")
                self.run_validator(CANDIDATE, failure, FIXTURE_LATE=late)

    def test_daemon_and_worker_must_share_validator_network_namespace(self):
        self.write_pid(self.current_pid)
        daemon_net = self.proc / "101/ns/net"
        daemon_net.unlink()
        daemon_net.symlink_to("net:[999]")
        self.run_validator(CANDIDATE, "could not confirm successful initial reconciliation")
        self.assertFalse((self.root / "provider.calls").exists())


if __name__ == "__main__":
    unittest.main()
