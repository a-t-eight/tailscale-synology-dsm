#!/usr/bin/env python3
"""Offline fixtures for the read-only DSM companion check."""

from hashlib import md5, sha256
from io import BytesIO
import os
from pathlib import Path
import re
import shlex
import subprocess
import tarfile
import tempfile
import unittest


CHECK = Path(__file__).resolve().parents[2] / "scripts/nas/check-synology-companion.sh"
PACKAGE = "iptables-netfilter-extensions"
VERSION = "1.1.0-4"
FIXTURE_INFO_CHECKSUM = "12a3915b18968a2bff22ba8c1f809ead"
SPK_SHA256 = "73e53edc36ebd30af803c34d985df8c3501c8b227b8bb4033ee2cd245b0641f9"
SPK_FIXTURE = os.environ.get("COMPANION_TEST_SPK")
BOOT_ID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
BOOT_ID_FILE = "/proc/sys/kernel/random/boot_id"
GUARD_BEGIN = "# BEGIN TAILSCALE_PROCFS_GUARD\n"
GUARD_END = "# END TAILSCALE_PROCFS_GUARD\n"
RECONCILER = "/var/packages/Tailscale/scripts/tailscale-netfilter-reconciler"
TEST_SECRET = "fixture-auth-secret"
TAILSCALE_UNIT = "pkgctl-Tailscale.service"
COMPANION_UNIT = f"{PACKAGE}.service"
ROOT_BASE = f"/usr/local/libexec/{PACKAGE}"
CURRENT = f"{ROOT_BASE}/current"
PAYLOAD = f"{ROOT_BASE}/versions/{VERSION}"
STATE_DIR = f"/usr/local/var/{PACKAGE}"
CONTROLLER = "/usr/local/sbin/iptables-netfilter-rootctl"
PACKAGE_ROOT = f"/var/packages/{PACKAGE}"
UNIT_FILE = f"/etc/systemd/system/{COMPANION_UNIT}"
DROPIN = f"/etc/systemd/system/{TAILSCALE_UNIT}.d/20-{PACKAGE}.conf"
STOCK_XTABLES = "/usr/lib/libxtables.so.12"
MARK = "libxt_mark.so"
EXTENSIONS = (MARK, "libxt_connmark.so", "libxt_CONNMARK.so")
MODULE_PATH = "lib/modules/geminilake/4.4.302+/net/netfilter/xt_connmark.ko"
UNIT_TEMPLATE = f"systemd/{COMPANION_UNIT}.in"
DROPIN_TEMPLATE = "systemd/tailscale-package-dropin.conf.in"

# This is the order in which the signed controller emits its promoted manifest.
PAYLOAD_FILES = (
    (MODULE_PATH, "xt_connmark.ko", 0o644, 0o644),
    (f"libexec/{PACKAGE}/root-runtime", "root-runtime", 0o755, 0o755),
    (f"share/{PACKAGE}/build-info", "build-info", 0o644, 0o644),
    *((f"lib/iptables/{extension}", f"lib/iptables/{extension}", 0o755, 0o644)
      for extension in EXTENSIONS),
    (f"share/{PACKAGE}/{UNIT_TEMPLATE}", UNIT_TEMPLATE, 0o644, 0o644),
    (f"share/{PACKAGE}/{DROPIN_TEMPLATE}", DROPIN_TEMPLATE, 0o644, 0o644),
)

BLOCKED_COMMAND = """#!/bin/bash
printf '%s\\n' "$0" >> "$FIXTURE_ROOT/unexpected-command"
exit 99
"""


def procfs_guard(source):
    begin = source.index(GUARD_BEGIN)
    end = source.index(GUARD_END, begin) + len(GUARD_END)
    return source[begin:end]


def promoted_manifest(payload):
    return "".join(
        f"{sha256(payload[promoted]).hexdigest()}  {promoted}\n"
        for _, promoted, _, _ in PAYLOAD_FILES
    ).encode()


class CompanionCheckTest(unittest.TestCase):
    def setUp(self):
        self.addCleanup(os.umask, os.umask(0o022))
        scratch = self.enterContext(tempfile.TemporaryDirectory(prefix="companion-check."))
        self.root = Path(scratch).resolve()
        self.mock_bin = self.root / "mock-bin"
        self.mock_bin.mkdir()
        self.path("/var/packages").mkdir(parents=True)
        self.path("/lib").symlink_to("usr/lib")
        self.path("/usr/lib").mkdir(parents=True)
        production_source = CHECK.read_text()
        self.guard = procfs_guard(production_source)
        proc_root = self.path("/proc")
        self.fixture_guard = (
            self.guard
            .replace("-v proc_root=/proc", "-v " + shlex.quote(f"proc_root={proc_root}"))
            .replace("/proc/[0-9]*", shlex.quote(str(proc_root)) + "/[0-9]*")
            .replace('-v shell_pid="$$"', "-v shell_pid=100")
        )
        self.assertNotEqual(self.guard, self.fixture_guard)
        self.write_proc(1, "systemd", ("/sbin/init",))
        self.write_proc(100, "sh", ("/bin/sh", "check"))
        self.write_proc(101, "kworker", ())

        roots = (
            "/etc.defaults/VERSION", "/proc/syno_platform", "/sys/module/xt_connmark",
            "/var/packages", "/usr/local", "/etc/systemd", "/usr/lib",
            "/lib/iptables", "/lib/libxtables.so.12", "/usr/bin/iptables", "/usr/sbin", BOOT_ID_FILE,
        )
        pattern = r"(?<![A-Za-z0-9_.}/])(?:" + "|".join(re.escape(root) for root in roots) + ")"
        prefix, suffix = production_source.split(self.guard)
        self.source = (
            re.sub(pattern, lambda match: str(self.root) + match.group(), prefix)
            + self.fixture_guard
            + re.sub(pattern, lambda match: str(self.root) + match.group(), suffix)
        )
        for command in ("id", "uname", "stat", "systemctl"):
            self.source = self.source.replace(f"$({command} ", f"$({self.mock_bin}/{command} ")
        self.source = self.source.replace("  cat << PAYLOAD", f"  {self.mock_bin}/payload << PAYLOAD")
        self.source = self.source.replace("$(sort ", f"$({self.mock_bin}/sort ")

        self.write(
            "/mock-bin/payload",
            """#!/bin/bash
case "$FIXTURE_PAYLOAD_MODE" in
  failure) exit 9 ;;
  short) head -n 7 ;;
  good) exec /bin/cat ;;
  *) exit 2 ;;
esac
""",
            0o755,
        )
        self.write(
            "/mock-bin/sort",
            """#!/bin/bash
set -eu
count_file="$FIXTURE_ROOT/sort-count"
count=0
[ ! -r "$count_file" ] || read -r count < "$count_file"
count=$((count + 1))
printf '%s\\n' "$count" > "$count_file"
[ "$count" != "$FIXTURE_SORT_FAILURE" ] || exit 9
exec /usr/bin/sort "$@"
""",
            0o755,
        )
        self.write("/mock-bin/id", '#!/bin/bash\nprintf "%s\\n" "$FIXTURE_UID"\n', 0o755)
        self.write(
            "/mock-bin/uname",
            """#!/bin/bash
case "$1" in
  -r) printf '%s\\n' "$FIXTURE_KERNEL" ;;
  -m) printf '%s\\n' x86_64 ;;
  -a) printf '%s\\n' 'Linux fixture synology_geminilake_920+' ;;
  *) exit 2 ;;
esac
""",
            0o755,
        )
        self.write(
            "/mock-bin/stat",
            """#!/bin/bash
set -eu
metadata="$(/usr/bin/stat "$@")"
case "$2" in
  %h|%a:%h) printf '%s\\n' "$metadata" ;;
  %u:%g) printf '0:0\\n' ;;
  %u:%g:*) printf '0:0:%s\\n' "$(cut -d : -f 3- <<< "$metadata")" ;;
  *) exit 2 ;;
esac
""",
            0o755,
        )
        self.write(
            "/mock-bin/systemctl",
            """#!/bin/bash
set -eu
[ "$1" = show ] && [ "$2" = --all ] || exit 99
unit="${!#}"
printf '%s\\n' "$unit" >> "$FIXTURE_ROOT/systemctl-queries"
[ "$FIXTURE_SYSTEMCTL_RESULT" = 0 ] || exit "$FIXTURE_SYSTEMCTL_RESULT"
cat "$FIXTURE_ROOT/$unit.properties"
""",
            0o755,
        )

    def path(self, path):
        return self.root / path.lstrip("/")

    def write(self, path, text, mode=0o644):
        entry = self.path(path)
        entry.parent.mkdir(parents=True, exist_ok=True)
        entry.write_bytes(text.encode() if isinstance(text, str) else text)
        entry.chmod(mode)

    def write_proc(self, pid, comm, argv):
        self.write(f"/proc/{pid}/comm", comm + "\n")
        self.write(f"/proc/{pid}/cmdline", b"".join(os.fsencode(arg) + b"\0" for arg in argv))

    def run_guard(self, status):
        # Exercise the shared POSIX code with real awk and no pgrep on PATH.
        tools = self.path("/native-process-tools")
        tools.mkdir(exist_ok=True)
        awk = tools / "awk"
        if not awk.exists():
            awk.symlink_to("/usr/bin/awk")
        probe = "if command -v pgrep >/dev/null 2>&1; then exit 99; fi\n"
        result = subprocess.run(
            ["/bin/sh", "-c", probe + self.fixture_guard + "\ntailscale_process_scan\n"],
            env={"PATH": str(tools), "LC_ALL": "C"},
            capture_output=True,
            text=True,
            check=False,
            timeout=10,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, status, output)
        self.assertNotIn(TEST_SECRET, output)

    def link(self, path, target):
        entry = self.path(path)
        entry.parent.mkdir(parents=True, exist_ok=True)
        entry.symlink_to(self.path(target))

    def pin_variable(self, name, fixture_value):
        pattern = rf'(?m)^{name}="[0-9a-f]*"$'
        self.source, count = re.subn(pattern, f'{name}="{fixture_value}"', self.source)
        self.assertEqual(count, 1, name)

    def pin_payload(self, promoted, contents):
        if promoted == "xt_connmark.ko":
            self.pin_variable("MODULE_SHA256", sha256(contents).hexdigest())
            return
        promoted_in_script = promoted.replace(PACKAGE, "$PACKAGE")
        pattern = rf"(?m)^[0-9a-f]{{64}}( \S+ {re.escape(promoted_in_script)} [0-7]{{3}} [0-7]{{3}})$"
        self.source, count = re.subn(
            pattern,
            lambda match: sha256(contents).hexdigest() + match.group(1),
            self.source,
        )
        self.assertEqual(count, 1, promoted)

    def member(self, archive, name):
        matches = [member for member in archive.getmembers() if member.name.removeprefix("./") == name]
        self.assertEqual(len(matches), 1, name)
        member, = matches
        self.assertTrue(member.isfile(), name)
        return member, archive.extractfile(member).read()

    def artifact_contents(self, artifact):
        self.assertEqual(sha256(artifact).hexdigest(), SPK_SHA256)
        with tarfile.open(fileobj=BytesIO(artifact)) as outer:
            _, info = self.member(outer, "INFO")
            helper_member, helper = self.member(outer, "conf/iptables-netfilter-rootctl")
            manifest_member, manifest = self.member(outer, "conf/PAYLOAD.SHA256")
            self.assertEqual((helper_member.mode, manifest_member.mode), (0o644, 0o644))
            self.assertEqual(procfs_guard(helper.decode()), self.guard)
            _, inner_bytes = self.member(outer, "package.tgz")
            self.assertIn(f'checksum="{md5(inner_bytes).hexdigest()}"'.encode(), info.splitlines())
        payload = {}
        with tarfile.open(fileobj=BytesIO(inner_bytes), mode="r:gz") as inner:
            for installed, promoted, installed_mode, _ in PAYLOAD_FILES:
                member, payload[promoted] = self.member(inner, installed)
                self.assertEqual(member.mode, installed_mode, installed)
        self.assertEqual(procfs_guard(payload["root-runtime"].decode()), self.guard)
        return info, helper, manifest, payload

    def install_package(self, artifact=None):
        if artifact is None:
            info = (
                f'package="{PACKAGE}"\nversion="{VERSION}"\narch="geminilake"\n'
                f'os_min_ver="7.3-86009"\nchecksum="{FIXTURE_INFO_CHECKSUM}"\n'
            ).encode()
            helper = BLOCKED_COMMAND.encode()
            payload = {
                "xt_connmark.ko": b"fixture module\n",
                "root-runtime": BLOCKED_COMMAND.encode(),
                "build-info": b"fixture build-info\n",
            }
            payload.update({
                f"lib/iptables/{extension}": f"fixture plugin {extension}\n".encode()
                for extension in EXTENSIONS
            })
            payload.update({
                UNIT_TEMPLATE: b"[Unit]\nBefore=@TAILSCALE_UNIT@\n[Service]\nType=oneshot\n",
                DROPIN_TEMPLATE: f"[Unit]\nRequires={COMPANION_UNIT}\nAfter={COMPANION_UNIT}\n".encode(),
            })
            manifest = "".join(sorted(
                f"{sha256(payload[promoted]).hexdigest()}  {installed}\n"
                for installed, promoted, _, _ in PAYLOAD_FILES
            )).encode()
            self.pin_variable("INFO_CHECKSUM", FIXTURE_INFO_CHECKSUM)
            self.pin_variable("CONTROLLER_SHA256", sha256(helper).hexdigest())
            self.pin_variable("SOURCE_MANIFEST_SHA256", sha256(manifest).hexdigest())
            self.pin_variable("ROOT_MANIFEST_SHA256", sha256(promoted_manifest(payload)).hexdigest())
            for _, promoted, _, _ in PAYLOAD_FILES:
                self.pin_payload(promoted, payload[promoted])
        else:
            info, helper, manifest, payload = self.artifact_contents(artifact)

        self.write(f"{PACKAGE_ROOT}/INFO", info)
        self.write(f"{PACKAGE_ROOT}/conf/iptables-netfilter-rootctl", helper)
        self.write(f"{PACKAGE_ROOT}/conf/PAYLOAD.SHA256", manifest)
        for installed, promoted, installed_mode, _ in PAYLOAD_FILES:
            self.write(f"{PACKAGE_ROOT}/target/{installed}", payload[promoted], installed_mode)
        return helper, payload

    def install_integration(self, artifact=None):
        helper, payload = self.install_package(artifact)
        self.write("/etc.defaults/VERSION", 'productversion="7.4.1"\nbuildnumber="90080"\n')
        self.write("/proc/syno_platform", "geminilake\n")
        self.write(BOOT_ID_FILE, BOOT_ID + "\n")
        self.write("/sys/module/xt_connmark/initstate", "live\n")
        self.write(f"{STATE_DIR}/active", f"{VERSION}\n")
        self.write(CONTROLLER, helper, 0o755)

        root_manifest = promoted_manifest(payload)
        root_manifest_digest = sha256(root_manifest).hexdigest()
        self.write(f"{PAYLOAD}/ROOT_PAYLOAD.SHA256", root_manifest)
        for _, promoted, _, promoted_mode in PAYLOAD_FILES:
            self.write(f"{PAYLOAD}/{promoted}", payload[promoted], promoted_mode)

        self.link(CURRENT, PAYLOAD)
        self.write("/usr/bin/iptables", BLOCKED_COMMAND, 0o755)
        self.link("/usr/sbin/iptables", "/usr/bin/iptables")
        self.write(STOCK_XTABLES + ".2.0", "fixture stock soname\n")
        self.link(STOCK_XTABLES, STOCK_XTABLES + ".2.0")

        self.write(UNIT_FILE, payload[UNIT_TEMPLATE].replace(b"@TAILSCALE_UNIT@", TAILSCALE_UNIT.encode()))
        self.write(DROPIN, payload[DROPIN_TEMPLATE])

        module_digest = sha256(payload["xt_connmark.ko"]).hexdigest()
        self.write(
            f"{STATE_DIR}/integration.state",
            f"PACKAGE_VERSION={VERSION}\nTAILSCALE_UNIT={TAILSCALE_UNIT}\n"
            f"MODULE_SHA256={module_digest}\nPLATFORM=geminilake\n"
            "KERNEL_RELEASE=4.4.302+\nSOURCE_TCVERSION=7.3\n"
            f"ROOT_MANIFEST_SHA256={root_manifest_digest}\n",
            0o600,
        )
        self.write(f"{STATE_DIR}/module.loaded", f"{BOOT_ID} {module_digest}\n", 0o600)
        for extension in EXTENSIONS:
            self.link(f"/lib/iptables/{extension}", f"{CURRENT}/lib/iptables/{extension}")

        self.write(
            f"/{COMPANION_UNIT}.properties",
            "LoadState=loaded\nActiveState=active\nSubState=exited\nResult=success\n"
            f"FragmentPath={self.path(UNIT_FILE)}\nDropInPaths=\nNeedDaemonReload=no\n",
        )
        self.write("/pkgctl-tailscale.service.properties", "LoadState=not-found\n")
        self.write(
            f"/{TAILSCALE_UNIT}.properties",
            "LoadState=loaded\nActiveState=failed\nNeedDaemonReload=no\n"
            f"FragmentPath={self.path('/usr/local/lib/systemd/system/' + TAILSCALE_UNIT)}\n"
            f"DropInPaths={self.path(DROPIN)}\n"
            f"Requires=sysinit.target {COMPANION_UNIT}\n"
            f"After={COMPANION_UNIT} basic.target\n",
        )

    def run_check(self, label, diagnostic="", expected_exit=1, **fixture):
        checker = self.path("/check")
        checker.write_text(self.source)
        self.path("/sort-count").unlink(missing_ok=True)
        result = subprocess.run(
            ["/bin/bash", str(checker)],
            env={
                "FIXTURE_ROOT": str(self.root),
                "FIXTURE_UID": "0",
                "FIXTURE_KERNEL": "4.4.302+",
                "FIXTURE_SYSTEMCTL_RESULT": "0",
                "FIXTURE_PAYLOAD_MODE": "good",
                "FIXTURE_SORT_FAILURE": "0",
                **fixture,
            },
            capture_output=True,
            text=True,
            check=False,
            timeout=10,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, expected_exit, output)
        self.assertIn(f"{label}: {diagnostic}", output)
        self.assertNotIn(TEST_SECRET, output)
        self.assertFalse(self.path("/unexpected-command").exists())

    def test_absent_is_visible_without_root(self):
        self.run_check("ABSENT", FIXTURE_UID="1000")
        self.assertFalse(self.path("/systemctl-queries").exists())

    def test_installed_only_is_visible_without_root(self):
        self.install_package()
        self.run_check("INSTALLED ONLY", FIXTURE_UID="1000")
        self.assertFalse(self.path("/systemctl-queries").exists())

    def test_unknown_ancestor_is_never_reported_absent(self):
        self.install_package()
        self.link("/usr/local/var", "/unavailable-state")
        self.run_check("UNKNOWN", "cannot establish whether", FIXTURE_UID="1000")

    def test_ready_and_unprivileged_unknown(self):
        self.install_integration()
        self.run_check("READY", "static companion checks passed", expected_exit=0)
        self.run_check("UNKNOWN", "administrator privileges", FIXTURE_UID="1000")

    def test_wrong_package_identity_and_kernel(self):
        self.install_integration()
        self.run_check("PARTIAL", "expected DSM 7.4.1", FIXTURE_KERNEL="6.1.0")
        info = self.path(f"{PACKAGE_ROOT}/INFO")
        original = info.read_text()
        for value, replacement in (
            (VERSION, "1.1.0-2"),
            (VERSION, "1.1.0-3"),
            (FIXTURE_INFO_CHECKSUM, "4cd0b700039dd12aee79b202f9460d0f"),
            ("7.3-86009", "7.0-41890"),
        ):
            with self.subTest(replacement=replacement):
                info.write_text(original.replace(value, replacement))
                self.run_check("PARTIAL", "installed metadata")

    def test_leftover_root_or_state_directory_prevents_installed_only(self):
        self.install_package()
        self.path(f"{ROOT_BASE}/versions/{VERSION}").mkdir(parents=True)
        self.run_check("PARTIAL")
        self.run_check("UNKNOWN", "administrator privileges", FIXTURE_UID="1000")

    def test_package_and_installed_conf_need_trusted_metadata(self):
        self.install_integration()
        pkg = self.path(PACKAGE_ROOT)
        pkg.chmod(0o775)
        self.run_check("PARTIAL", "missing or untrusted directory")
        pkg.chmod(0o755)
        for name in ("iptables-netfilter-rootctl", "PAYLOAD.SHA256"):
            with self.subTest(name=name):
                entry = self.path(f"{PACKAGE_ROOT}/conf/{name}")
                entry.chmod(0o664)
                self.run_check("PARTIAL", "missing or untrusted file")
                entry.chmod(0o644)
                foreign_link = self.path("/extra-link")
                foreign_link.hardlink_to(entry)
                self.run_check("PARTIAL", "missing or untrusted file")
                foreign_link.unlink()

    def test_installed_only_verifies_bytes_and_never_queries_services(self):
        self.install_package()
        controller = self.path(f"{PACKAGE_ROOT}/conf/iptables-netfilter-rootctl")
        controller.write_bytes(b"wrong installed controller\n")
        self.run_check("PARTIAL", "missing or mismatched pinned content", FIXTURE_UID="1000")
        self.assertFalse(self.path("/systemctl-queries").exists())

    def test_missing_approved_pins_cannot_pass(self):
        self.install_package()
        self.pin_variable("ROOT_MANIFEST_SHA256", "")
        self.run_check("UNKNOWN", "approved artifact pins are unavailable", FIXTURE_UID="1000")

    def test_unavailable_or_short_payload_records_cannot_pass(self):
        self.install_package()
        self.run_check("UNKNOWN", "cannot read the approved payload records", FIXTURE_PAYLOAD_MODE="failure")
        self.run_check("UNKNOWN", "expected exactly eight installed payload records", FIXTURE_PAYLOAD_MODE="short")

    def test_sort_failure_cannot_pass_inventory(self):
        self.install_integration()
        for order, label in (("1", "observed"), ("2", "expected")):
            with self.subTest(inventory=label):
                self.run_check(
                    "UNKNOWN", f"cannot sort the {label} promoted root inventory",
                    FIXTURE_SORT_FAILURE=order,
                )

    def test_marker_alone_is_partial(self):
        self.install_package()
        self.write(f"{STATE_DIR}/active", f"{VERSION}\n")
        self.run_check("PARTIAL")

    def test_installed_and_root_hashes_are_pinned(self):
        self.install_integration()
        for root in (f"{PACKAGE_ROOT}/target", PAYLOAD):
            with self.subTest(root=root):
                entry = self.path(f"{root}/lib/iptables/{MARK}")
                original = entry.read_bytes()
                entry.write_bytes(b"modified\n")
                self.run_check("PARTIAL", "missing or mismatched pinned content")
                entry.write_bytes(original)

    def test_foreign_promoted_path_is_rejected(self):
        self.install_integration()
        self.write(f"{PAYLOAD}/unexpected", "foreign data\n")
        self.run_check("PARTIAL", "promoted root inventory contains missing or unexpected paths")

    def test_missing_dangling_and_foreign_mark_links(self):
        self.install_integration()
        path = f"/lib/iptables/{MARK}"
        self.path(path).unlink()
        self.run_check("PARTIAL", "missing, dangling or unexpected link")
        for target in ("/unavailable-mark", f"{PAYLOAD}/lib/iptables/{MARK}"):
            with self.subTest(target=target):
                self.link(path, target)
                self.run_check("PARTIAL", "missing, dangling or unexpected link")
                self.path(path).unlink()

    def test_wrong_dsm_build_is_rejected(self):
        self.install_integration()
        self.write("/etc.defaults/VERSION", 'productversion="7.4.1"\nbuildnumber="90081"\n')
        self.run_check("PARTIAL", "expected DSM 7.4.1-90080")

    def test_transaction_or_runtime_lock_cannot_pass(self):
        self.install_integration()
        for name in ("apply.transaction", "runtime.lock"):
            with self.subTest(name=name):
                blocker = self.path(f"{STATE_DIR}/{name}")
                blocker.mkdir()
                self.run_check("PARTIAL", "companion operation or incomplete recovery entry")
                self.run_check("PARTIAL", "companion operation or incomplete recovery entry", FIXTURE_UID="1000")
                blocker.rmdir()

    def test_state_manifest_and_boot_ownership_must_match(self):
        self.install_integration()
        state = self.path(f"{STATE_DIR}/integration.state")
        original = state.read_text()
        for corrupted in (re.sub(r"ROOT_MANIFEST_SHA256=[0-9a-f]+\n", "", original), original + "\n"):
            with self.subTest(corruption=corrupted != original):
                state.write_text(corrupted)
                self.run_check("PARTIAL", "integration state does not match")
        state.write_text(original)

        marker = self.path(f"{STATE_DIR}/module.loaded")
        original_marker = marker.read_text()
        for wrong_marker in (
            original_marker.replace(BOOT_ID, "11111111-2222-3333-4444-555555555555"),
            BOOT_ID + " " + "0" * 64 + "\n",
        ):
            with self.subTest(marker=wrong_marker):
                marker.write_text(wrong_marker)
                self.run_check("PARTIAL", "xt_connmark ownership marker does not match")
        marker.write_text(original_marker)
        marker.chmod(0o644)
        self.run_check("PARTIAL", "missing or untrusted file")
        marker.chmod(0o600)

        self.write(BOOT_ID_FILE, "unreadable-boot-id\n")
        self.run_check("UNKNOWN", "cannot determine the current kernel boot ID")

    def test_native_procfs_scanner_without_pgrep(self):
        self.write_proc(110, "tailscaled-other", ("/bin/bash", "-c", f"echo {RECONCILER} {TEST_SECRET}"))
        self.write_proc(111, "bash", ("/bin/bash", f"{RECONCILER}-backup", TEST_SECRET))
        self.write_proc(112, "bash", ("/bin/bash", "/unrelated", RECONCILER, TEST_SECRET))
        self.write_proc(113, "bash", (f"/bin/bash\n{RECONCILER}", TEST_SECRET))
        self.write_proc(115, "tailscaled\nother", ("/unrelated", TEST_SECRET))
        self.run_guard(0)

        for comm, argv in (
            ("tailscaled", ("unrelated-name", TEST_SECRET)),
            ("other", ("/var/packages/Tailscale/target/bin/tailscaled", TEST_SECRET)),
            ("tailscale-netfi", ("/bin/bash", RECONCILER, TEST_SECRET)),
        ):
            with self.subTest(comm=comm):
                self.write_proc(114, comm, argv)
                self.run_guard(1)

    def test_native_procfs_scanner_refuses_incomplete_observations(self):
        for pid, field in ((1, "comm"), (100, "cmdline"), (101, "cmdline")):
            with self.subTest(pid=pid, field=field):
                entry = self.path(f"/proc/{pid}/{field}")
                original = entry.read_bytes()
                entry.unlink()
                self.run_guard(2)
                entry.mkdir()
                self.run_guard(2)
                entry.rmdir()
                entry.write_bytes(original)

    def test_tailscale_must_be_stopped_and_unambiguous(self):
        self.install_integration()
        self.write_proc(109, "tailscale-netfi", ("/bin/bash", RECONCILER, TEST_SECRET))
        self.run_check("PARTIAL", "a Tailscale daemon or reconciler is still running")
        self.write_proc(109, "other", ("/bin/bash", "-c", RECONCILER))
        self.path("/proc/109/cmdline").unlink()
        self.run_check("UNKNOWN", "cannot establish whether Tailscale processes are running")
        self.write_proc(109, "other", ("/bin/bash", "-c", RECONCILER))

        tailscale = self.path(f"/{TAILSCALE_UNIT}.properties")
        original = tailscale.read_text()
        tailscale.write_text(original.replace("ActiveState=failed", "ActiveState=active"))
        self.run_check("PARTIAL", "Tailscale is not confirmed stopped")
        tailscale.write_text(original)
        self.write("/pkgctl-tailscale.service.properties", "LoadState=loaded\n")
        self.run_check("PARTIAL", "the alternate Tailscale unit is present or ambiguous")

    def test_module_and_provider_must_match(self):
        self.install_integration()
        self.write("/sys/module/xt_connmark/initstate", "coming\n")
        self.run_check("PARTIAL", "xt_connmark is not confirmed loaded and live")
        self.write("/sys/module/xt_connmark/initstate", "live\n")
        self.write("/var/packages/Tailscale/target/bin/iptables", BLOCKED_COMMAND, 0o755)
        self.run_check("PARTIAL", "the r3 service path")

    def test_foreign_provider_alias_and_library_are_rejected(self):
        self.install_integration()
        self.link("/usr/local/sbin/iptables", "/usr/bin/iptables")
        self.run_check("PARTIAL", "the r3 service path")
        self.path("/usr/local/sbin/iptables").unlink()

        self.path(STOCK_XTABLES).unlink()
        self.write(STOCK_XTABLES + ".foreign", "other libxtables\n")
        self.link(STOCK_XTABLES, STOCK_XTABLES + ".foreign")
        self.run_check("PARTIAL", "the DSM libxtables.so.12 dependency")

    def test_unit_state_and_effective_dependencies_must_match(self):
        self.install_integration()
        self.run_check("UNKNOWN", "cannot inspect the effective companion unit", FIXTURE_SYSTEMCTL_RESULT="1")

        companion = self.path(f"/{COMPANION_UNIT}.properties")
        original = companion.read_text()
        for stale in ("ActiveState=inactive", "NeedDaemonReload=yes", "DropInPaths=/foreign"):
            with self.subTest(stale=stale):
                key = stale.split("=")[0]
                companion.write_text(re.sub(f"^{key}=.*", stale, original, flags=re.M))
                self.run_check("PARTIAL", "the reviewed companion unit is not confirmed active")
        companion.write_text(original.replace("DropInPaths=\n", ""))
        self.run_check("PARTIAL", "the reviewed companion unit is not confirmed active")
        companion.write_text(original)

        tailscale = self.path(f"/{TAILSCALE_UNIT}.properties")
        original = tailscale.read_text()
        tailscale.write_text(re.sub(r"^DropInPaths=(.*)$", r"DropInPaths=\1 /foreign.conf", original, flags=re.M))
        self.run_check("PARTIAL", "Tailscale is missing the effective reviewed")
        for key in ("DropInPaths", "Requires", "After"):
            with self.subTest(key=key):
                tailscale.write_text(re.sub(f"^{key}=.*", key + "=", original, flags=re.M))
                self.run_check("PARTIAL", "Tailscale is missing the effective reviewed")


    @unittest.skipUnless(SPK_FIXTURE, "set COMPANION_TEST_SPK to run the retained artifact fixture")
    def test_reviewed_spk_with_unmodified_production_pins(self):
        self.install_integration(Path(SPK_FIXTURE).read_bytes())
        self.run_check("READY", "static companion checks passed", expected_exit=0)

        manifest = self.path(f"{PAYLOAD}/ROOT_PAYLOAD.SHA256")
        original = manifest.read_bytes()
        manifest.write_bytes(original + b"\n")
        self.run_check("PARTIAL", "missing or mismatched pinned content")
        manifest.write_bytes(original)
        self.write(BOOT_ID_FILE, "11111111-2222-3333-4444-555555555555\n")
        self.run_check("PARTIAL", "xt_connmark ownership marker does not match")


if __name__ == "__main__":
    unittest.main()
