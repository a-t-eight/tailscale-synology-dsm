#!/usr/bin/env bash
set -u

export PATH="/usr/syno/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

PACKAGE_NAME="Tailscale"
PACKAGE_ROOT="/var/packages/Tailscale"
RUNTIME_DIR="/run/tailscale-synology"
SUSTAINED_RUNTIME_VERSION="1.106.7-700106166"

EXPECTED_COMMIT=""
EXPECTED_PACKAGE_VERSION=""
EXPECTED_NODE_ID=""
EXPECTED_IPV4=""
EXPECTED_IPV4_UDP_PORT=""
EXPECTED_IPV6_UDP_PORT=""
EXPECTED_IPV6_TABLES=""
EXPECTED_CGNAT_MODE=""
EXPECTED_STATE_SHA256=""
CANDIDATE_SPK=""
EXPECTED_SPK_SHA256=""

WAIT_ATTEMPTS=60
WAIT_SECONDS=1

FAILURES=0
TEMP_ROOT=""
EXPECTED_PREFS=()

usage() {
  /usr/bin/printf '%s\n' \
    "Usage:" \
    "  sudo $0 [options]" \
    "" \
    "Options:" \
    "  --package-root PATH" \
    "  --expected-commit SHA" \
    "  --expected-package-version VERSION" \
    "  --expected-node-id ID (required for r4)" \
    "  --expected-ipv4 ADDRESS" \
    "  --expected-ipv4-udp-port PORT" \
    "  --expected-ipv6-udp-port PORT" \
    "      Both desired Magicsock UDP ports are required for the r4 sideload; 0 means absent." \
    "  --expected-ipv6-tables LIST" \
    "      r4 only, for enabled IPv6 without filter. Specify all active tables, comma-separated, or none." \
    "      Requires --expected-ipv6-udp-port 0." \
    "  --expected-cgnat-mode drop|return" \
    "      Required for r4; use return when the effective disable-linux-cgnat-drop-rule capability is set." \
    "  --expected-state-sha256 SHA256" \
    "  --candidate-spk PATH" \
    "  --expected-spk-sha256 SHA256" \
    "  --expect-pref TEXT" \
    "      Require TEXT to occur in tailscale debug prefs; repeatable." \
    "  --wait-attempts NUMBER" \
    "  --wait-seconds NUMBER" \
    "  --help"
}

pass_check() {
  /usr/bin/printf 'PASS: %s\n' \
    "$1"
}

fail_check() {
  /usr/bin/printf 'FAIL: %s\n' \
    "$1"

  FAILURES=$((FAILURES + 1))
}

# shellcheck disable=SC2329
cleanup() {
  if [ -n "$TEMP_ROOT" ] && [ -d "$TEMP_ROOT" ]; then
    /bin/rm \
      -rf \
      "$TEMP_ROOT"
  fi
}

numeric_value() {
  case "$1" in
    '' | *[!0-9]*)
      return 1
      ;;
    *)
      return 0
      ;;
  esac
}

read_pid_file() {
  local pid_file="$1"

  [ -f "$pid_file" ] && [ -r "$pid_file" ] ||
    return 1

  /usr/bin/awk '
    NR == 1 && /^[1-9][0-9]*$/ { pid = $0 }
    END {
      if (NR != 1 || pid == "") {
        exit 1
      }
      print pid
    }
  ' "$pid_file"
}

pid_file_is_running() {
  local pid_file="$1"
  local pid=""

  pid="$(
    read_pid_file \
      "$pid_file"
  )" ||
    return 1

  [ -d "/proc/${pid}" ] ||
    return 1

  /bin/kill \
    -0 \
    "$pid" \
    2> /dev/null
}

bash_process_runs_script() {
  local pid="$1"
  local expected_script="$2"
  local interpreter=""
  local script=""

  {
    IFS= read -r -d '' interpreter &&
      IFS= read -r -d '' script &&
      [ "$interpreter" = /bin/bash ] &&
      [ "$script" = "$expected_script" ]
  } < "/proc/${pid}/cmdline"
}

check_pid_file() {
  local description="$1"
  local pid_file="$2"
  local expected_executable="$3"
  local expected_script="${4:-}"

  local pid=""
  local actual_executable=""
  local resolved_executable=""
  local process_uids=""

  if [ ! -r "$pid_file" ]; then
    fail_check "${description} PID file is missing: ${pid_file}"
    return
  fi

  if ! pid="$(read_pid_file "$pid_file")"; then
    fail_check "${description} PID file is not numeric"
    return
  fi

  if [ ! -d "/proc/${pid}" ]; then
    fail_check "${description} process directory is missing: /proc/${pid}"
    return
  fi

  if ! /bin/kill -0 "$pid" 2> /dev/null; then
    fail_check "${description} PID ${pid} is not running"
    return
  fi

  if resolved_executable="$(readlink -f -- "$expected_executable")" &&
    actual_executable="$(readlink -f -- "/proc/${pid}/exe")" &&
    [ "$actual_executable" = "$resolved_executable" ] &&
    { [ -z "$expected_script" ] || bash_process_runs_script "$pid" "$expected_script"; }; then
    pass_check "${description} process identity matches"
  else
    fail_check "${description} process identity is unexpected"
  fi

  process_uids="$(/usr/bin/awk '$1 == "Uid:" {print $2, $3; exit}' "/proc/${pid}/status")"

  if [ "$process_uids" = "0 0" ]; then
    pass_check "${description} runs as UID 0"
  else
    fail_check "${description} does not run as UID 0"
  fi
}

check_reconciler_process() {
  local pid_file=""

  case "$PACKAGE_VERSION_OUTPUT" in
    # These published packages predate the protected /run PID layout.
    1.98.96-700098096 | 1.98.96-700098097)
      pid_file="${PACKAGE_VAR}/tailscale-netfilter-reconciler.pid"
      ;;
    '')
      return
      ;;
    *)
      pid_file="${RUNTIME_DIR}/reconciler.pid"

      if [ ! -e "$pid_file" ] && [ ! -L "$pid_file" ]; then
        fail_check "netfilter reconciler PID file is missing: ${pid_file}"
        return
      fi

      if [ ! -d "$RUNTIME_DIR" ] || [ -L "$RUNTIME_DIR" ] ||
        [ "$(stat -c '%u:%g:%a' -- "$RUNTIME_DIR")" != "0:0:700" ]; then
        fail_check "netfilter reconciler runtime directory is insecure: ${RUNTIME_DIR}"
        return
      fi

      if [ ! -f "$pid_file" ] || [ -L "$pid_file" ] ||
        [ "$(stat -c '%u:%g:%a:%h' -- "$pid_file")" != "0:0:600:1" ]; then
        fail_check "netfilter reconciler PID file is insecure: ${pid_file}"
        return
      fi
      ;;
  esac

  check_pid_file \
    "netfilter reconciler" \
    "$pid_file" \
    "/bin/bash" \
    "${PACKAGE_ROOT}/scripts/tailscale-netfilter-reconciler"
}

# The package's iptables runner uses the service search order. Do not run a
# replacement from the package or an optional tool directory as root.
select_netfilter_provider() {
  local name="$1"
  local provider=""
  local resolved=""
  local metadata=""
  local mode=""

  provider="$(PATH="${PACKAGE_TARGET}/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" command -v "$name")" ||
    return 1
  case "$provider" in
    "/usr/sbin/${name}" | "/usr/bin/${name}" | "/sbin/${name}" | "/bin/${name}") ;;
    *) return 1 ;;
  esac
  resolved="$(readlink -f -- "$provider")" || return 1
  case "$resolved" in
    "/usr/sbin/${name}" | "/usr/bin/${name}" | "/sbin/${name}" | "/bin/${name}") ;;
    *) return 1 ;;
  esac
  [ -f "$resolved" ] && [ -x "$resolved" ] &&
    [ "$(stat -c '%u:%g' -- "$provider")" = "0:0" ] || return 1
  metadata="$(stat -c '%u:%g:%a' -- "$resolved")" || return 1
  mode="${metadata##*:}"
  [[ "$metadata" == 0:0:* && "$mode" =~ ^[0-7]{3,4}$ ]] &&
    (((8#$mode & 022) == 0)) || return 1
  printf '%s\n' "$provider"
  if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ]; then
    printf '%s\n' "$resolved"
  fi
}

read_netfilter_provider_version() {
  local provider="$1" name="$2" version="" part="" index=0 LC_ALL=C
  local version_pattern="^${name} v([0-9]+)\\.([0-9]+)\\.([0-9]+)([[:blank:]].*)?$"
  local max_component=9223372036854775807
  local -a components=()

  # Use the package preflight banner format and require a bounded lock wait.
  if ! version="$(LC_ALL=C /usr/bin/timeout -k 2 10 "$provider" --version 2> "${TEMP_ROOT}/iptables.version.error")" ||
    [ -s "${TEMP_ROOT}/iptables.version.error" ] ||
    [[ "$version" == *$'\n'* || ! "$version" =~ $version_pattern ]]; then
    return 1
  fi
  components=("${BASH_REMATCH[@]:1:3}")
  for index in "${!components[@]}"; do
    part="${components[index]}"
    part="${part#"${part%%[!0]*}"}"
    part="${part:-0}"
    # Compare equal-length decimal strings before arithmetic can overflow.
    # shellcheck disable=SC2071
    if (("${#part}" > "${#max_component}")) ||
      { (("${#part}" == "${#max_component}")) && [[ "$part" > "$max_component" ]]; }; then
      return 1
    fi
    components[index]="$part"
  done
  ((components[0] > 1 || (components[0] == 1 && components[1] >= 6))) || return 1
  printf '%s\n' "$version"
}

netfilter_provider_identity() {
  local provider="$1" metadata="" checksum=""

  metadata="$(stat -c '%d:%i:%s:%y:%z' -- "$provider")" &&
    checksum="$(/usr/bin/sha256sum -- "$provider")" || return 1
  printf '%s\n%s\n' "$metadata" "${checksum%% *}"
}

# Use the full table. DSM can return ENOENT for -S INPUT while returning the
# same built-in, DSM delegates and all appended rules in a full-table read.
# Store raw snapshots only in the private scratch directory.
inspect_netfilter_table() {
  local provider="$1" family="$2" table="$3" addresses="$4" snat="$5" stateful="$6"
  local udp_port="${7:-}" result=""
  if ! LC_ALL=C /usr/bin/timeout -k 2 10 "$provider" -t "$table" -S --wait 5 \
    > "${TEMP_ROOT}/iptables.rules" 2> "${TEMP_ROOT}/iptables.error" ||
    [ -s "${TEMP_ROOT}/iptables.error" ]; then
    fail_check "${family}/${table} full-table read failed"
    return
  fi

  # Only canonical, unconditional jumps managed by Tailscale establish an
  # attachment. Other references count as conflicts, including a conditional
  # jump or a goto to the same child. Ignore quoted comment contents.
  if result="$(LC_ALL=C /usr/bin/awk \
    -v family="$family" -v table="$table" -v addresses="$addresses" \
    -v snat="$snat" -v stateful="$stateful" -v udp_port="$udp_port" \
    -v cgnat_mode="$EXPECTED_CGNAT_MODE" '
    function problem(message) {
      print message
      invalid = 1
    }

    function require_builtin(name) {
      if (!(name in builtin)) {
        problem("missing built-in " name)
      }
    }

    function before(chain, first, next_rule) {
      if (rules[chain, first] != 1 || rules[chain, next_rule] != 1 ||
          position[chain, first] >= position[chain, next_rule]) {
        problem(chain " is missing required ordered rules")
      }
    }

    function require_rule(chain, rule, label, count) {
      if (rules[chain, rule] != count) {
        problem(chain " has unexpected " label " rule count")
      }
    }

    function reachable_rule(chain, rule) {
      return rules[chain, rule] == 1 &&
             !(chain in verdict && verdict[chain] < position[chain, rule])
    }

    function attached_rule(parent, rule,    delegate) {
      delegate = "DEFAULT_" parent
      return reachable_rule(parent, rule) ||
             (delegate in user_chain && refs[delegate] == 1 &&
              reachable_rule(parent, "-j " delegate) && reachable_rule(delegate, rule))
    }

    function require_hook(parent, child,    delegate, delegations) {
      if (strict) {
        delegate = "DEFAULT_" parent
        delegations = rules[parent, "-j " delegate]
        # An invalid builtin delegation is ambiguous even beside a direct hook.
        if (delegations > 1 ||
            (delegations == 1 && (!(delegate in user_chain) ||
                                  !reachable_rule(parent, "-j " delegate)))) {
          problem(child " has ambiguous DSM parent delegation")
          return
        }
      }
      if (!(child in user_chain)) {
        problem(child " is missing")
      }
      if (refs[child] != 1) {
        problem(child " must have exactly one parent reference")
      } else if (!attached_rule(parent, "-j " child)) {
        problem(child " has no effective unconditional parent jump")
      }
    }

    function require_connmark(parent, rule, kind,    delegate, physical) {
      delegate = "DEFAULT_" parent
      if ((delegate in user_chain || delegate in builtin || refs[delegate]) &&
          (!(delegate in user_chain) || refs[delegate] != 1 ||
           !reachable_rule(parent, "-j " delegate))) {
        problem(parent " has ambiguous DSM delegation for CONNMARK " kind)
        return
      }
      physical = reachable_rule(parent, rule) ? parent : delegate
      if (copies[rule] != 1 || !attached_rule(parent, rule) ||
          position[physical, rule] != first_row[physical]) {
        problem(parent " has unexpected Tailscale CONNMARK " kind " placement or count")
      }
    }

    function uint32(value,    base, n, i, digit) {
      if (value ~ /^0[xX][0-9a-fA-F]+$/) {
        base = 16
        value = substr(value, 3)
      } else if (value ~ /^(0|[1-9][0-9]*)$/) {
        base = 10
      } else {
        return -1
      }
      for (i = 1; i <= length(value); i++) {
        digit = index("0123456789abcdef", tolower(substr(value, i, 1))) - 1
        n = n * base + digit
        if (n > 4294967295) return -1
      }
      return n + 0
    }

    function parse_mark(value,    count, parts) {
      count = split(value, parts, "/")
      mark_value = uint32(parts[1])
      mark_mask = count == 1 ? 4294967295 : uint32(parts[2])
      return count <= 2 && mark_value >= 0 && mark_mask >= 0
    }

    # 0x00ff0000 picks out bits 16 through 23. Use portable awk arithmetic
    # so the validator can run on DSM without a GNU awk dependency.
    function reserved_bits(value) {
      return int(value / 65536) % 256 != 0
    }

    function mark_conflicts(target, words, jump, fields,    op, i, option, value, nf, ct, tproxy_mark, seen) {
      op = words[jump + 1]
      if (target == "HMARK") return 1
      if (target == "TPROXY") {
        for (i = jump + 1; i <= fields; i += 2) {
          option = words[i]
          if (i == fields || seen[option]++) return 1
          if (option == "--tproxy-mark") {
            if (!parse_mark(words[i + 1]) || reserved_bits(mark_value) || reserved_bits(mark_mask)) return 1
            tproxy_mark = 1
          } else if (option !~ /^(--on-ip|--on-port)$/) {
            return 1
          }
        }
        return !tproxy_mark
      }
      if (target == "CONNMARK" && op ~ /^--(save|restore)-mark$/) {
        nf = ct = 4294967295
        for (i = jump + 2; i <= fields; i += 2) {
          option = words[i]
          value = uint32(words[i + 1])
          if (value < 0 || seen[option]++) return 1
          if (option == "--nfmask") nf = value
          else if (option == "--ctmask") ct = value
          else return 1
        }
        return reserved_bits(nf) || reserved_bits(ct)
      }
      if (fields != jump + 2) return 1
      if (op ~ /^--set-(x)?mark$/) {
        return !parse_mark(words[fields]) || reserved_bits(mark_value) || reserved_bits(mark_mask)
      }
      value = uint32(words[fields])
      if (value < 0) return 1
      if (op == "--and-mark") return reserved_bits(4294967295 - value)
      if (op ~ /^--(or|xor)-mark$/) return reserved_bits(value)
      return 1
    }

    function normalize_connmark(rule,    parts, mark, nf, ct) {
      # Only normalize the expected match grammar with explicit, separate
      # nfmask and ctmask. Unexpected options or match clauses stay foreign.
      if (rule !~ /^-m conntrack --ctstate [A-Z,]+ -m (connmark|mark) ! --mark [^ ]+ -j CONNMARK --(restore|save)-mark --(nfmask|ctmask) [^ ]+ --(nfmask|ctmask) [^ ]+$/) {
        return rule
      }
      split(rule, parts, " ")
      if (!parse_mark(parts[9]) || mark_value != 0 || mark_mask != 16711680 ||
          parts[9] !~ /\// || parts[13] == parts[15]) return rule
      mark = parts[8] " " parts[9]
      nf = uint32(parts[parts[13] == "--nfmask" ? 14 : 16])
      ct = uint32(parts[parts[13] == "--ctmask" ? 14 : 16])
      if (nf != 16711680 || ct != 16711680) return rule
      return substr(rule, 1, index(rule, mark) - 1) "--mark 0x0/0xff0000 -j CONNMARK " parts[12] " " mask
    }

    BEGIN {
      # A nonempty port input (including 0) identifies the strict r4 check.
      strict = udp_port != ""
      n = split(addresses, overlay, "\n")
      for (i = 1; i <= n; i++) {
        addr = overlay[i]
        if ((family == "IPv4" && addr ~ /:/) || (family == "IPv6" && addr !~ /:/)) continue
        host = addr (family == "IPv4" ? "/32" : "/128")
        expected_loopback = "-s " host " -i lo -j ACCEPT"
        loopback[expected_loopback] = 1
        if (strict) {
          loopback_format["-s " addr " -i lo -j ACCEPT"] = expected_loopback
          loopback_format["-i lo -s " addr " -j ACCEPT"] = expected_loopback
          loopback_format["-i lo -s " host " -j ACCEPT"] = expected_loopback
        }
      }
      tun_allow = "-i tailscale0 -j ACCEPT"
      tunnel_mark = "-i tailscale0 -j MARK --set-xmark 0x40000/0xff0000"
      mark_allow = "-m mark --mark 0x40000/0xff0000 -j ACCEPT"
      cgnat_drop = "-s 100.64.0.0/10 -o tailscale0 -j DROP"
      tunnel_out = "-o tailscale0 -j ACCEPT"
      stateful_drop = "-o tailscale0 -m conntrack ! --ctstate RELATED,ESTABLISHED -j DROP"
      chromeos = "-s 100.115.92.0/23 ! -i tailscale0 -j RETURN"
      cgnat_input_drop = "-s 100.64.0.0/10 ! -i tailscale0 -j DROP"
      cgnat_return = "-s 100.64.0.0/10 ! -i tailscale0 -j RETURN"
      masquerade = "-m mark --mark 0x40000/0xff0000 -j MASQUERADE"
      udp_rule = "-p udp --dport " udp_port " -j ACCEPT"
      mask = "--nfmask 0xff0000 --ctmask 0xff0000"
      marked = "! --mark 0x0/0xff0000 -j CONNMARK "
      restore = "-m conntrack --ctstate RELATED,ESTABLISHED -m connmark " marked "--restore-mark " mask
      save = "-m conntrack --ctstate NEW -m mark " marked "--save-mark " mask
    }

    NF == 0 { next }

    $1 == "-P" && NF == 3 && $2 ~ /^[a-zA-Z0-9_.-]+$/ && $3 ~ /^(ACCEPT|DROP)$/ {
      if ($2 in user_chain || $2 in builtin) {
        malformed = 1
      }
      builtin[$2] = 1
      next
    }

    $1 == "-N" && NF == 2 && $2 ~ /^[a-zA-Z0-9_.-]+$/ {
      if ($2 in user_chain || $2 in builtin) {
        malformed = 1
      }
      user_chain[$2] = 1
      next
    }

    $1 == "-A" && $2 ~ /^[a-zA-Z0-9_.-]+$/ &&
      (NF >= 4 || (strict && (NF == 2 || (NF == 3 && $3 ~ /^--(jump|goto)=[a-zA-Z0-9_.-]+$/)))) {
      chain = $2
      # Remove complete quoted fields before matching syntax. Keep a token
      # for each one so a rule with a comment is never an exact jump.
      clean = $0
      while (match(clean, /"([^"\\]|\\.)*"/)) {
        left = substr(clean, 1, RSTART - 1)
        right = substr(clean, RSTART + RLENGTH)
        if (strict && (left ~ /[^[:space:]]$/ || right ~ /^[^[:space:]]/)) {
          malformed = 1
        }
        clean = left "QUOTED" right
      }
      if (clean ~ /"/) {
        malformed = 1
      }
      sub(/^[[:space:]]+/, "", clean)
      sub(/[[:space:]]+$/, "", clean)
      gsub(/[[:space:]]+/, " ", clean)
      fields = split(clean, words, " ")
      target = ""
      jump = 0
      for (i = 3; i <= fields; i++) {
        if (strict && words[i] ~ /^(--comment|--string|--hex-string)$/) {
          if (++i > fields) malformed = 1
          continue
        }
        if (words[i] ~ /^(-j|--jump|-g|--goto)$/) {
          if (i == fields || (strict && jump)) {
            malformed = 1
          } else {
            target = words[++i]
            jump = i
            refs[target]++
          }
        } else if (words[i] ~ /^(--jump|--goto)=/) {
          if (strict && jump) malformed = 1
          target = words[i]
          sub(/^[^=]+=/, "", target)
          jump = i
          refs[target]++
        }
      }
      if (!(chain in verdict) &&
          (clean ~ /^-A [^ ]+ -j (ACCEPT|DROP|RETURN|REJECT|QUEUE|NFQUEUE|DNAT|SNAT|MASQUERADE|REDIRECT|NETMAP)( |$)/ ||
           clean ~ /^-A [^ ]+ (-g|--goto) [^ ]+$/ ||
           (strict && clean ~ /^-A [^ ]+ --jump[ =](ACCEPT|DROP|RETURN|REJECT|QUEUE|NFQUEUE|DNAT|SNAT|MASQUERADE|REDIRECT|NETMAP)( |$)/) ||
           (strict && clean ~ /^-A [^ ]+ ((-g|--goto) [^ ]+ |--goto=[^ ]+$)/))) {
        verdict[chain] = NR
      }
      sub(/^-A[[:space:]]+[^[:space:]]+([[:space:]]+|$)/, "", clean)
      sub(/--set-mark 0x40000\/0xff0000$/, "--set-xmark 0x40000/0xff0000", clean)
      gsub(/ESTABLISHED,RELATED/, "RELATED,ESTABLISHED", clean)
      if (strict) {
        if (chain == "ts-input" && clean in loopback_format) clean = loopback_format[clean]
        if (table == "mangle" && target ~ /^(MARK|CONNMARK|HMARK|TPROXY)$/) {
          clean = normalize_connmark(clean)
          if (clean != restore && clean != save && mark_conflicts(target, words, jump, fields)) {
            extra_mark = 1
          }
        }
        if (clean ~ /^-p udp -m udp --dport [1-9][0-9]* -j ACCEPT$/) {
          sub(/^-p udp -m udp /, "-p udp ", clean)
        }
      }
      if (!(chain in first_row)) first_row[chain] = NR
      rules[chain, clean]++
      copies[clean]++
      position[chain, clean] = NR
      rows[chain]++
      if (chain == "ts-input" && clean ~ /^-p udp (-m udp )?--dport [0-9]+ -j ACCEPT$/ &&
          clean ~ /--dport [1-9][0-9]* -j ACCEPT$/) {
        for (i = 3; i < fields; i++) {
          if (words[i] == "--dport" && words[i + 1] + 0 <= 65535) {
            udp++
          }
        }
      }
      next
    }

    { malformed = 1 }

    END {
      for (chain in rows) {
        if (!(chain in builtin) && !(chain in user_chain)) {
          malformed = 1
        }
      }
      if (malformed) {
        problem("malformed full-table output")
        exit 1
      }
      if (table == "filter") {
        require_builtin("INPUT")
        require_builtin("FORWARD")
        require_builtin("OUTPUT")
        require_hook("INPUT", "ts-input")
        require_hook("FORWARD", "ts-forward")
        require_rule("ts-input", tun_allow, "TUN ingress", 1)
        required_input = 1
        for (rule in loopback) {
          require_rule("ts-input", rule, "overlay loopback", 1)
          required_input++
        }
        if (family == "IPv4") {
          if (strict ? cgnat_mode == "return" : rules["ts-input", cgnat_return] == 1) {
            require_rule("ts-input", cgnat_return, "external CGNAT RETURN", 1)
            cgnat_first = cgnat_return
            required_input++
          } else {
            cgnat_first = chromeos
            if (strict) {
              require_rule("ts-input", chromeos, "ChromeOS CGNAT RETURN", 1)
              require_rule("ts-input", cgnat_input_drop, "external CGNAT DROP", 1)
            }
            before("ts-input", chromeos, cgnat_input_drop)
            required_input += 2
          }
          for (rule in loopback) {
            before("ts-input", rule, cgnat_first)
          }
          before("ts-forward", mark_allow, cgnat_drop)
          before("ts-forward", cgnat_drop, tunnel_out)
        }
        if (strict) {
          expect_udp = udp_port != "0" ? 1 : 0
          require_rule("ts-input", udp_rule, "desired UDP port", expect_udp)
          if (udp != expect_udp) problem("ts-input has an unexpected UDP rule count")
          for (rule in loopback) {
            before("ts-input", rule, tun_allow)
          }
          if (family == "IPv4") {
            before("ts-input", tun_allow, cgnat_first)
            cgnat_last = cgnat_mode == "return" ? cgnat_return : cgnat_input_drop
            if (expect_udp) before("ts-input", cgnat_last, udp_rule)
          } else if (expect_udp) {
            before("ts-input", tun_allow, udp_rule)
          }
        } else {
          expect_udp = udp
        }
        if (udp > 1 || rows["ts-input"] != required_input + expect_udp) {
          problem("ts-input has missing or conflicting active rules")
        }
        before("ts-forward", tunnel_mark, mark_allow)
        before("ts-forward", mark_allow, tunnel_out)
        require_rule("ts-forward", stateful_drop, "stateful filtering", stateful)
        if (stateful) {
          before("ts-forward", mark_allow, stateful_drop)
          if (strict && family == "IPv4") before("ts-forward", cgnat_drop, stateful_drop)
          before("ts-forward", stateful_drop, tunnel_out)
        }
        if (rows["ts-forward"] != (family == "IPv4" ? 4 : 3) + stateful) {
          problem("ts-forward has missing or conflicting active rules")
        }
      } else if (table == "nat") {
        require_builtin("INPUT")
        require_builtin("PREROUTING")
        require_builtin("POSTROUTING")
        require_builtin("OUTPUT")
        require_hook("POSTROUTING", "ts-postrouting")
        require_rule("ts-postrouting", masquerade, "Tailscale SNAT", snat)
        if (rows["ts-postrouting"] != snat) {
          problem("ts-postrouting has conflicting active rules")
        }
      } else if (table == "mangle") {
        require_builtin("PREROUTING")
        require_builtin("INPUT")
        require_builtin("FORWARD")
        require_builtin("OUTPUT")
        require_builtin("POSTROUTING")
        require_connmark("PREROUTING", restore, "restore")
        require_connmark("OUTPUT", save, "save")
        if (extra_mark) problem("competing mangle mark write overlaps Tailscale marks or has unknown effects")
      }
      exit invalid
    }
  ' "${TEMP_ROOT}/iptables.rules" 2> /dev/null)"; then
    if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ]; then
      pass_check "${family}/${table} netfilter rule structure matches"
    else
      pass_check "${family}/${table} effective netfilter rules match"
    fi
  elif [ -n "$result" ]; then
    while IFS= read -r reason; do
      fail_check "${family}/${table}: ${reason}"
    done <<< "$result"
  else
    fail_check "${family}/${table} full-table output could not be validated"
  fi
}

read_netfilter_preferences() {
  # The pinned CLI indents top-level debug prefs fields with one tab.
  /usr/bin/awk -v version="$PACKAGE_VERSION_OUTPUT" -v candidate="$SUSTAINED_RUNTIME_VERSION" '
    BEGIN { strict = version == candidate }
    strict && NR == 1 && $0 != "{" { invalid = 1 }
    strict && $0 !~ /^\t"/ { last = $0; next }
    { last = $0 }
    /^[[:space:]]*"(WantRunning|NetfilterMode|NetfilterKind|NoSNAT|NoStatefulFiltering)"[[:space:]]*:/ {
      name = $0
      sub(/^[[:space:]]*"/, "", name)
      sub(/".*$/, "", name)
      value = $0
      sub(/^[^:]*:[[:space:]]*/, "", value)
      sub(/,?[[:space:]]*$/, "", value)
      if (++seen[name] > 1) invalid = 1
      values[name] = value
    }
    END {
      if (invalid || (strict && last != "}") || values["WantRunning"] != "true" || values["NetfilterMode"] != "2" ||
          (values["NetfilterKind"] != "\"\"" && values["NetfilterKind"] != "\"iptables\"") ||
          values["NoSNAT"] !~ /^(true|false)$/ ||
          (seen["NoStatefulFiltering"] && values["NoStatefulFiltering"] !~ /^(true|false|null)$/)) {
        exit 1
      }
      print (values["NoSNAT"] == "false" ? 1 : 0), (values["NoStatefulFiltering"] == "false" ? 1 : 0), values["NetfilterKind"]
    }
  ' "$PREFS_JSON"
}

normalize_ipv6_table_inventory() {
  LC_ALL=C /usr/bin/awk '
    $0 == "" && NR == 1 { empty = 1; next }
    $0 !~ /^(filter|mangle|nat|raw|security)$/ || seen[$0]++ { invalid = 1 }
    END {
      if (invalid || (empty && NR != 1)) exit 1
      if (empty || NR == 0) {
        print "none"
        exit
      }
      count = split("filter mangle nat raw security", ordered, " ")
      for (i = 1; i <= count; i++) {
        if (seen[ordered[i]]) print ordered[i]
      }
    }
  '
}

table_is_active() {
  /bin/grep -Fxq -- "$1" <<< "$2"
}

inspect_netfilter_family() {
  local provider="$1" family="$2" tables="$3" addresses="$4" snat="$5" stateful="$6"
  local udp_port="" limited_ipv6=0

  if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ]; then
    case "$family" in
      IPv4) udp_port="$EXPECTED_IPV4_UDP_PORT" ;;
      IPv6)
        udp_port="$EXPECTED_IPV6_UDP_PORT"
        if [ -n "$EXPECTED_IPV6_TABLES" ]; then
          limited_ipv6=1
        fi
        ;;
    esac
  fi
  if table_is_active filter "$tables"; then
    inspect_netfilter_table "$provider" "$family" filter "$addresses" "$snat" "$stateful" "$udp_port"
  elif [ "$limited_ipv6" -eq 0 ]; then
    fail_check "${family}/filter table is inactive"
  fi
  if table_is_active nat "$tables"; then
    inspect_netfilter_table "$provider" "$family" nat "$addresses" "$snat" "$stateful" "$udp_port"
  elif [ "$family" = IPv4 ]; then
    fail_check "IPv4/nat table is inactive"
  else
    pass_check "IPv6/nat table is inactive; no NAT lookup attempted"
  fi
  if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ] && [ "$limited_ipv6" -eq 0 ]; then
    if table_is_active mangle "$tables"; then
      inspect_netfilter_table "$provider" "$family" mangle "$addresses" "$snat" "$stateful" "$udp_port"
    else
      fail_check "${family}/mangle table is inactive"
    fi
  fi
}

check_unavailable_ipv6_expectations() {
  if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ]; then
    if [ -n "$EXPECTED_IPV6_TABLES" ]; then
      fail_check "limited IPv6 table profiles require enabled IPv6"
    elif [ "$EXPECTED_IPV6_UDP_PORT" != 0 ]; then
      fail_check "IPv6 is unavailable with a nonzero desired IPv6 UDP port"
    fi
  fi
}

inspect_active_netfilter_family() {
  local family="$1" name="$2" tables_path="$3" addresses="$4" snat="$5" stateful="$6"
  local selected="" provider="" resolved="" version="" identity="" tables=""

  if ! tables="$(cat "$tables_path" 2> /dev/null)"; then
    fail_check "could not read active ${family} iptables tables"
    return
  fi
  if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ] && [ "$family" = IPv6 ]; then
    if ! tables="$(normalize_ipv6_table_inventory <<< "$tables")"; then
      fail_check "could not validate the active IPv6 iptables inventory"
      return
    fi
    if [ -n "$EXPECTED_IPV6_TABLES" ]; then
      if [ "$tables" != "$EXPECTED_IPV6_TABLES" ]; then
        fail_check "IPv6 active iptables inventory does not match the expected tables"
        return
      fi
      pass_check "IPv6 matches the expected filter-less inventory"
      # The daemon initializes ip6tables only for active filter or NAT.
      # IPv6 CONNMARK is managed only when the filter table is enabled.
      if ! table_is_active nat "$tables"; then
        NETFILTER_SNAPSHOT_CONTEXT+=$'\n'"IPv6 without managed tables"$'\n'"$tables"
        return
      fi
    elif ! table_is_active filter "$tables"; then
      fail_check "IPv6/filter table is inactive"
      return
    fi
  fi
  if ! selected="$(select_netfilter_provider "$name" 2> /dev/null)"; then
    fail_check "could not confirm the trusted ${family} iptables provider"
    return
  fi

  provider="${selected%%$'\n'*}"
  NETFILTER_SNAPSHOT_CONTEXT+=$'\n'"$provider"$'\n'"$tables"
  if [ "$PACKAGE_VERSION_OUTPUT" != "$SUSTAINED_RUNTIME_VERSION" ]; then
    inspect_netfilter_family "$provider" "$family" "$tables" "$addresses" "$snat" "$stateful"
    return
  fi

  resolved="${selected#*$'\n'}"
  if ! identity="$(netfilter_provider_identity "$resolved" 2> /dev/null)"; then
    fail_check "could not confirm the trusted ${family} iptables provider identity"
    return
  fi
  if ! version="$(read_netfilter_provider_version "$resolved" "$name" 2> /dev/null)"; then
    fail_check "could not confirm the trusted ${family} iptables provider version (requires 1.6 or newer)"
    return
  fi

  inspect_netfilter_family "$resolved" "$family" "$tables" "$addresses" "$snat" "$stateful"
  if [ "$selected" != "$(select_netfilter_provider "$name" 2> /dev/null)" ] ||
    [ "$identity" != "$(netfilter_provider_identity "$resolved" 2> /dev/null)" ]; then
    fail_check "${family} iptables provider changed during the rule reads"
    return
  fi
  NETFILTER_PROVIDER_PINS+=$'\n'"$family"$'\n'"$selected"$'\n'"$identity"$'\n'"$version"
}

check_netfilter_snapshot() {
  local addresses="" prefs="" snat="" stateful=""
  local disable_ipv6="" disable_policy="0"

  NETFILTER_SNAPSHOT_CONTEXT=""
  NETFILTER_PROVIDER_PINS=""
  if ! /usr/bin/awk '
    /^  "BackendState":[[:space:]]*/ {
      count++
      running = ($0 ~ /^  "BackendState":[[:space:]]*"Running",?$/)
    }
    END { exit (count != 1 || !running) }
  ' "$STATUS_JSON" 2> /dev/null; then
    fail_check "could not confirm the Tailscale backend is running"
  fi
  if ! prefs="$(read_netfilter_preferences 2> /dev/null)"; then
    fail_check "could not confirm active iptables and netfilter preferences"
    return
  fi
  read -r snat stateful _ <<< "$prefs"
  if ! addresses="$(/usr/bin/timeout -k 2 10 "$TAILSCALE" --socket="$SOCKET_FILE" ip 2> /dev/null)" ||
    ! /usr/bin/awk '
      /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { v4++; next }
      /^[0-9a-f:]+$/ && /:/ { next }
      { invalid = 1 }
      END { exit (invalid || !v4) }
    ' <<< "$addresses"; then
    fail_check "could not read current overlay addresses"
    return
  fi

  NETFILTER_SNAPSHOT_CONTEXT="$prefs"$'\n'"$addresses"
  inspect_active_netfilter_family IPv4 iptables /proc/net/ip_tables_names "$addresses" "$snat" "$stateful"

  if [ ! -d /proc/sys/net/ipv6 ]; then
    NETFILTER_SNAPSHOT_CONTEXT+=$'\n'"IPv6 unavailable"
    pass_check "IPv6 system configuration is absent"
    check_unavailable_ipv6_expectations
    return
  fi
  if ! disable_ipv6="$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2> /dev/null)" ||
    [[ ! "$disable_ipv6" =~ ^[01]$ ]]; then
    fail_check "could not determine whether IPv6 is enabled"
    return
  fi
  if [ -e /proc/sys/net/ipv6/conf/all/disable_policy ] &&
    { ! disable_policy="$(cat /proc/sys/net/ipv6/conf/all/disable_policy 2> /dev/null)" ||
      [[ ! "$disable_policy" =~ ^[01]$ ]]; }; then
    fail_check "could not determine whether IPv6 policy routing is enabled"
    return
  fi
  if [ "$disable_ipv6" = 1 ] || [ "$disable_policy" = 1 ]; then
    NETFILTER_SNAPSHOT_CONTEXT+=$'\n'"IPv6 disabled: $disable_ipv6 $disable_policy"
    pass_check "IPv6 netfilter checks skipped because IPv6 or IPv6 policy routing is disabled"
    check_unavailable_ipv6_expectations
    return
  fi
  inspect_active_netfilter_family IPv6 ip6tables /proc/net/ip6_tables_names "$addresses" "$snat" "$stateful"
}

process_lifetime_in_network_namespace() {
  local pid="$1" netns="$2" proc_stat="" start_time=""

  [ "$(readlink -- "/proc/${pid}/ns/net")" = "$netns" ] &&
    IFS= read -r proc_stat < "/proc/${pid}/stat" &&
    start_time="$(/usr/bin/awk '{print $20}' <<< "${proc_stat##*) }")" &&
    [[ "$start_time" =~ ^[0-9]+$ ]] || return 1
  printf '%s:%s\n' "$pid" "$start_time"
}

read_reconciliation_sample() {
  local daemon_pid="" worker_pid="" daemon_lifetime="" worker_lifetime="" netns=""
  local health_file="${RUNTIME_DIR}/reconciler.health" counts=""

  daemon_pid="$(read_pid_file "$TAILSCALED_PID_FILE")" &&
    worker_pid="$(read_pid_file "${RUNTIME_DIR}/reconciler.pid")" &&
    netns="$(readlink -- /proc/self/ns/net)" &&
    [[ "$netns" =~ ^net:\[[0-9]+\]$ ]] &&
    daemon_lifetime="$(process_lifetime_in_network_namespace "$daemon_pid" "$netns")" &&
    worker_lifetime="$(process_lifetime_in_network_namespace "$worker_pid" "$netns")" ||
    return 1

  [ -f "$health_file" ] && [ ! -L "$health_file" ] &&
    [ "$(stat -c '%u:%g:%a:%h' -- "$health_file")" = "0:0:600:1" ] || return 1
  counts="$(/usr/bin/awk -v worker_pid="$worker_pid" '
    NR == 1 && NF == 4 && $1 ~ /^[1-9][0-9]*$/ && $1 == worker_pid &&
      $0 == ($1 " " $2 " " $3 " " $4) &&
      $2 ~ /^(0|[1-9][0-9]*)$/ && length($2) <= 15 &&
      $3 ~ /^(0|[1-9][0-9]*)$/ && length($3) <= 15 && $3 <= $2 && $4 ~ /^0$/ {
      completed = $2
      failed = $3
    }
    END {
      if (NR != 1 || completed == "" || completed == 0) exit 1
      print completed, failed
    }
  ' "$health_file")" || return 1

  printf '%s %s %s\n' "$daemon_lifetime" "$worker_lifetime" "$counts"
}

check_sustained_reconciliation() {
  local baseline="$1"
  local baseline_context="$NETFILTER_SNAPSHOT_CONTEXT"
  local baseline_providers="$NETFILTER_PROVIDER_PINS"
  local before_daemon="" before_worker="" before_completed="" before_failed=""
  local after="" after_daemon="" after_worker="" after_completed="" after_failed=""

  printf '\n=== Sustained reconciliation (35 seconds) ===\n'
  if ! /bin/sleep 35; then
    fail_check "reconciliation observation was interrupted"
    return
  fi

  check_pid_file "tailscaled" "$TAILSCALED_PID_FILE" "$TAILSCALED"
  check_reconciler_process
  if [ "$FAILURES" -ne 0 ]; then
    return
  fi

  read -r before_daemon before_worker before_completed before_failed <<< "$baseline"
  if ! after="$(read_reconciliation_sample 2> /dev/null)"; then
    fail_check "could not confirm successful reconciliation after the observation interval"
    return
  fi
  read -r after_daemon after_worker after_completed after_failed <<< "$after"
  if [ "$before_daemon" != "$after_daemon" ] || [ "$before_worker" != "$after_worker" ]; then
    fail_check "daemon or reconciler process changed during observation"
    return
  fi

  if ! /usr/bin/timeout -k 2 10 "$TAILSCALE" --socket="$SOCKET_FILE" status --json \
    > "$STATUS_JSON" 2> /dev/null; then
    fail_check "status JSON request failed after the reconciliation interval"
  elif [ "$(extract_self_id "$STATUS_JSON")" != "$EXPECTED_NODE_ID" ]; then
    fail_check "node identity mismatch after the reconciliation interval"
  fi
  if ! /usr/bin/timeout -k 2 10 "$TAILSCALE" --socket="$SOCKET_FILE" debug prefs \
    > "$PREFS_JSON" 2> /dev/null; then
    fail_check "preferences request failed after the reconciliation interval"
  else
    check_expected_preferences
  fi
  check_netfilter_snapshot
  if [ "$baseline_context" != "$NETFILTER_SNAPSHOT_CONTEXT" ]; then
    fail_check "netfilter capabilities, preferences or overlay addresses changed during observation"
  fi
  if [ "$baseline_providers" != "$NETFILTER_PROVIDER_PINS" ]; then
    fail_check "netfilter provider identity or version changed during observation"
  fi

  if ! after="$(read_reconciliation_sample 2> /dev/null)"; then
    fail_check "could not confirm successful reconciliation after the final rule reads"
    return
  fi
  read -r after_daemon after_worker after_completed after_failed <<< "$after"
  if [ "$before_daemon" != "$after_daemon" ] || [ "$before_worker" != "$after_worker" ]; then
    fail_check "daemon or reconciler process changed during observation"
  elif [ "$after_completed" -le "$before_completed" ] || [ "$after_failed" -ne "$before_failed" ]; then
    fail_check "reconciliation did not advance without failures during observation"
  elif [ "$FAILURES" -eq 0 ]; then
    pass_check "reconciliation advanced without failures and both processes persisted"
  fi
}

check_expected_preferences() {
  local preference="" index=0
  for preference in "${EXPECTED_PREFS[@]}"; do
    index=$((index + 1))
    if /bin/grep -Fq -- "$preference" "$PREFS_JSON"; then
      pass_check "preference assertion ${index} matched"
    else
      fail_check "preference assertion ${index} did not match"
    fi
  done
}

extract_self_id() {
  if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ]; then
    /usr/bin/awk '
      /^  "Self": \{$/ { self++; in_self = 1; next }
      /^  [^[:space:]]/ { in_self = 0 }
      in_self && /^    "ID": "[^"\\]+",?$/ {
        ids++
        id = $0
        sub(/^    "ID": "/, "", id)
        sub(/",?$/, "", id)
      }
      END {
        if (self != 1 || ids != 1) exit 1
        print id
      }
    ' "$1"
    return
  fi

  /usr/bin/awk '
    /"Self":[[:space:]]*\{/ {
      in_self = 1
      next
    }

    in_self && /"ID":[[:space:]]*"/ {
      value = $0
      sub(/^.*"ID":[[:space:]]*"/, "", value)
      sub(/".*$/, "", value)
      print value
      exit
    }
  ' \
    "$1"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --package-root)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      PACKAGE_ROOT="$2"
      shift 2
      ;;

    --expected-commit)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      EXPECTED_COMMIT="$2"
      shift 2
      ;;

    --expected-package-version)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      EXPECTED_PACKAGE_VERSION="$2"
      shift 2
      ;;

    --expected-node-id)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      EXPECTED_NODE_ID="$2"
      shift 2
      ;;

    --expected-ipv4)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      EXPECTED_IPV4="$2"
      shift 2
      ;;

    --expected-ipv4-udp-port | --expected-ipv6-udp-port | --expected-cgnat-mode)
      case "$1" in
        --expected-ipv4-udp-port) expected_input=EXPECTED_IPV4_UDP_PORT ;;
        --expected-ipv6-udp-port) expected_input=EXPECTED_IPV6_UDP_PORT ;;
        --expected-cgnat-mode) expected_input=EXPECTED_CGNAT_MODE ;;
      esac

      if [ "$#" -lt 2 ] || [ -n "${!expected_input}" ]; then
        printf 'STOP: %s requires one value and may be supplied once.\n' "$1" >&2
        exit 2
      fi
      case "$1" in
        --expected-cgnat-mode)
          if [[ "$2" != drop && "$2" != return ]]; then
            printf 'STOP: %s requires drop or return.\n' "$1" >&2
            exit 2
          fi
          ;;
        *)
          if [[ ! "$2" =~ ^(0|[1-9][0-9]{0,4})$ ]] || [ "$2" -gt 65535 ]; then
            printf 'STOP: %s requires a decimal port from 0 to 65535.\n' "$1" >&2
            exit 2
          fi
          ;;
      esac

      printf -v "$expected_input" '%s' "$2"
      shift 2
      ;;

    --expected-ipv6-tables)
      if [ "$#" -lt 2 ] || [ -n "$EXPECTED_IPV6_TABLES" ]; then
        printf 'STOP: --expected-ipv6-tables requires one value and may be supplied once.\n' >&2
        exit 2
      fi
      if [ "$2" = none ]; then
        EXPECTED_IPV6_TABLES=none
      elif [[ ! "$2" =~ ^(nat|mangle|raw|security)(,(nat|mangle|raw|security))*$ ]] ||
        ! EXPECTED_IPV6_TABLES="$(normalize_ipv6_table_inventory <<< "${2//,/$'\n'}")"; then
        printf 'STOP: --expected-ipv6-tables requires a unique list of nat, mangle, raw or security, or none.\n' >&2
        exit 2
      fi
      shift 2
      ;;

    --expected-state-sha256)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      EXPECTED_STATE_SHA256="$2"
      shift 2
      ;;

    --candidate-spk)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      CANDIDATE_SPK="$2"
      shift 2
      ;;

    --expected-spk-sha256)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      EXPECTED_SPK_SHA256="$2"
      shift 2
      ;;

    --expect-pref)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      EXPECTED_PREFS+=("$2")
      shift 2
      ;;

    --wait-attempts)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      WAIT_ATTEMPTS="$2"
      shift 2
      ;;

    --wait-seconds)
      [ "$#" -ge 2 ] || {
        usage >&2
        exit 2
      }

      WAIT_SECONDS="$2"
      shift 2
      ;;

    --help)
      usage
      exit 0
      ;;

    *)
      /usr/bin/printf 'Unknown option: %s\n' \
        "$1" \
        >&2

      usage >&2
      exit 2
      ;;
  esac
done

if [ "$(/usr/bin/id -u)" -ne 0 ]; then
  echo "STOP: run this validator as root."

  exit 1
fi

if ! numeric_value "$WAIT_ATTEMPTS" || [ "$WAIT_ATTEMPTS" -eq 0 ]; then
  echo "STOP: --wait-attempts must be a positive integer."

  exit 2
fi

if ! numeric_value "$WAIT_SECONDS"; then
  echo "STOP: --wait-seconds must be a non-negative integer."

  exit 2
fi

PACKAGE_VAR="${PACKAGE_ROOT}/var"
PACKAGE_TARGET="${PACKAGE_ROOT}/target"
PACKAGE_CONF="${PACKAGE_ROOT}/conf"

BOOTSTRAP="${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"
TAILSCALE="${PACKAGE_TARGET}/bin/tailscale"
TAILSCALED="${PACKAGE_TARGET}/bin/tailscaled"

TAILSCALED_PID_FILE="${PACKAGE_VAR}/tailscaled.pid"
SOCKET_FILE="${PACKAGE_VAR}/tailscaled.sock"
STATE_FILE="${PACKAGE_VAR}/tailscaled.state"

umask 077
if ! TEMP_ROOT="$(
  /bin/mktemp \
    -d \
    "/tmp/tailscale-synology-runtime-validator.XXXXXX"
)" ||
  [ ! -d "$TEMP_ROOT" ] || [ -L "$TEMP_ROOT" ] || [ ! -O "$TEMP_ROOT" ] ||
  [ ! -w "$TEMP_ROOT" ] || [ ! -x "$TEMP_ROOT" ] ||
  [ "$(stat -c '%a' -- "$TEMP_ROOT")" != "700" ]; then
  fail_check "could not create a private validator scratch directory"
  exit 1
fi

trap cleanup EXIT

STATUS_JSON="${TEMP_ROOT}/status.json"
PREFS_JSON="${TEMP_ROOT}/prefs.json"

printf '=== Required paths ===\n'

for REQUIRED_PATH in \
  "$PACKAGE_ROOT" \
  "$PACKAGE_VAR" \
  "$PACKAGE_TARGET" \
  "$PACKAGE_CONF" \
  "$BOOTSTRAP" \
  "$TAILSCALE" \
  "$TAILSCALED" \
  "$STATE_FILE"; do
  if [ -e "$REQUIRED_PATH" ]; then
    pass_check "present: ${REQUIRED_PATH}"
  else
    fail_check "missing required path: ${REQUIRED_PATH}"
  fi
done

if [ "$FAILURES" -ne 0 ]; then
  printf '\nValidation failures: %s\n' \
    "$FAILURES"

  exit 1
fi

printf '\n=== Wait for runtime ===\n'

ATTEMPT=1
RUNTIME_READY=0

while [ "$ATTEMPT" -le "$WAIT_ATTEMPTS" ]; do
  if
    pid_file_is_running "$TAILSCALED_PID_FILE" &&
      [ -S "$SOCKET_FILE" ] &&
      "$TAILSCALE" \
        --socket="$SOCKET_FILE" \
        status \
        > /dev/null \
        2>&1
  then
    RUNTIME_READY=1
    break
  fi

  if [ "$ATTEMPT" -lt "$WAIT_ATTEMPTS" ]; then
    /bin/sleep \
      "$WAIT_SECONDS"
  fi

  ATTEMPT=$((ATTEMPT + 1))
done

if [ "$RUNTIME_READY" -eq 1 ]; then
  pass_check "tailscaled PID, LocalAPI socket and status command are operational"
else
  fail_check "runtime did not become operational after ${WAIT_ATTEMPTS} attempts"
fi

printf '\n=== Bootstrap state ===\n'

BOOTSTRAP_STATUS_EXIT=0
BOOTSTRAP_STATUS="$(
  "$BOOTSTRAP" \
    status \
    2>&1
)" || BOOTSTRAP_STATUS_EXIT=$?

printf '%s\n' \
  "$BOOTSTRAP_STATUS"

if [ "$BOOTSTRAP_STATUS_EXIT" -ne 0 ]; then
  fail_check "bootstrap status command failed (exit ${BOOTSTRAP_STATUS_EXIT})"
else
  for EXPECTED_STATUS in \
    'Privilege mode: root' \
    'Bootstrap state: current' \
    'Runtime: running, UID=0'; do
    if /usr/bin/printf '%s\n' \
      "$BOOTSTRAP_STATUS" |
      /bin/grep \
        -Fq \
        "$EXPECTED_STATUS"; then
      pass_check "$EXPECTED_STATUS"
    else
      fail_check "bootstrap status missing: ${EXPECTED_STATUS}"
    fi
  done
fi

printf '\n=== Installed package identity ===\n'

VERSION_OUTPUT="$(
  "$TAILSCALE" \
    version \
    2>&1
)"

printf '%s\n' \
  "$VERSION_OUTPUT"

if [ -n "$EXPECTED_COMMIT" ]; then
  if /usr/bin/printf '%s\n' \
    "$VERSION_OUTPUT" |
    /bin/grep \
      -Fq \
      "$EXPECTED_COMMIT"; then
    pass_check "installed binary identifies expected commit ${EXPECTED_COMMIT}"
  else
    fail_check "installed binary does not identify expected commit ${EXPECTED_COMMIT}"
  fi
fi

if PACKAGE_VERSION_OUTPUT="$(
  /usr/syno/bin/synopkg \
    version \
    "$PACKAGE_NAME" \
    2>&1
)" && [[ "$PACKAGE_VERSION_OUTPUT" =~ ^[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$ ]]; then
  printf 'DSM package version: %s\n' \
    "$PACKAGE_VERSION_OUTPUT"
else
  fail_check "could not determine the installed DSM package version"
  PACKAGE_VERSION_OUTPUT=""
fi

if [ -n "$PACKAGE_VERSION_OUTPUT" ] && [ -n "$EXPECTED_PACKAGE_VERSION" ]; then
  if [ "$PACKAGE_VERSION_OUTPUT" = "$EXPECTED_PACKAGE_VERSION" ]; then
    pass_check "DSM package version matches ${EXPECTED_PACKAGE_VERSION}"
  else
    fail_check "DSM package version is ${PACKAGE_VERSION_OUTPUT}, expected ${EXPECTED_PACKAGE_VERSION}"
  fi
fi

PACKAGE_STATUS="$(
  /usr/syno/bin/synopkg \
    status \
    "$PACKAGE_NAME" \
    2>&1
)"

if /usr/bin/printf '%s\n' \
  "$PACKAGE_STATUS" |
  /bin/grep \
    -Fq \
    '"status":"running"'; then
  pass_check "DSM reports the package running"
else
  fail_check "DSM does not report the package running"
fi

printf '\n=== Candidate SPK integrity ===\n'

if [ -n "$CANDIDATE_SPK" ] || [ -n "$EXPECTED_SPK_SHA256" ]; then
  if [ -z "$CANDIDATE_SPK" ] || [ -z "$EXPECTED_SPK_SHA256" ]; then
    fail_check "--candidate-spk and --expected-spk-sha256 must be supplied together"
  elif [ ! -f "$CANDIDATE_SPK" ]; then
    fail_check "candidate SPK is missing: ${CANDIDATE_SPK}"
  else
    ACTUAL_SPK_SHA256="$(
      /usr/bin/sha256sum \
        "$CANDIDATE_SPK" |
        /usr/bin/awk \
          '{print $1}'
    )"

    if [ "$ACTUAL_SPK_SHA256" = "$EXPECTED_SPK_SHA256" ]; then
      pass_check "candidate SPK checksum matches"
    else
      fail_check "candidate SPK checksum mismatch"
    fi
  fi
else
  echo "NOTICE: candidate SPK checksum validation was not requested."
fi

printf '\n=== Runtime identity and preferences ===\n'

if "$TAILSCALE" \
  --socket="$SOCKET_FILE" \
  status \
  --json \
  > "$STATUS_JSON" \
  2>&1; then
  pass_check "status JSON captured"
else
  fail_check "status JSON request failed"
fi

if "$TAILSCALE" \
  --socket="$SOCKET_FILE" \
  debug \
  prefs \
  > "$PREFS_JSON" \
  2>&1; then
  pass_check "preferences captured"
else
  fail_check "preferences request failed"
fi

TAILSCALE_IPV4="$(
  "$TAILSCALE" \
    --socket="$SOCKET_FILE" \
    ip \
    -4 \
    2> /dev/null |
    /bin/sed \
      -n \
      '1p'
)"

SELF_ID="$(
  extract_self_id \
    "$STATUS_JSON"
)"

if [ -n "$EXPECTED_NODE_ID" ]; then
  if [ "$SELF_ID" = "$EXPECTED_NODE_ID" ]; then
    pass_check "node identity matches"
  else
    fail_check "node identity mismatch"
  fi
fi

if [ -n "$EXPECTED_IPV4" ]; then
  if [ "$TAILSCALE_IPV4" = "$EXPECTED_IPV4" ]; then
    pass_check "Tailscale IPv4 matches"
  else
    fail_check "Tailscale IPv4 mismatch"
  fi
fi

if [ "${#EXPECTED_PREFS[@]}" -eq 0 ]; then
  echo "NOTICE: no additional preference assertions requested."
else
  check_expected_preferences
fi

printf '\n=== Persistent state ===\n'

if [ -f "$STATE_FILE" ]; then
  pass_check "persistent state file exists"
else
  fail_check "persistent state file is missing"
fi

if [ -n "$EXPECTED_STATE_SHA256" ] && [ -f "$STATE_FILE" ]; then
  ACTUAL_STATE_SHA256="$(
    /usr/bin/sha256sum \
      "$STATE_FILE" |
      /usr/bin/awk \
        '{print $1}'
  )"

  if [ "$ACTUAL_STATE_SHA256" = "$EXPECTED_STATE_SHA256" ]; then
    pass_check "persistent state checksum matches"
  else
    fail_check "persistent state checksum mismatch"
  fi
fi

printf '\n=== Process validation ===\n'

check_pid_file \
  "tailscaled" \
  "$TAILSCALED_PID_FILE" \
  "$TAILSCALED"

check_reconciler_process

printf '\n=== Netfilter validation ===\n'

if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ]; then
  if [ -z "$EXPECTED_NODE_ID" ]; then
    fail_check "r4 requires the expected node ID"
  fi
  if [ -z "$EXPECTED_IPV4_UDP_PORT" ] || [ -z "$EXPECTED_IPV6_UDP_PORT" ] ||
    [ -z "$EXPECTED_CGNAT_MODE" ]; then
    fail_check "r4 requires explicit desired IPv4 and IPv6 UDP ports and effective CGNAT mode"
  fi
  if [ -n "$EXPECTED_IPV6_TABLES" ] && [ "$EXPECTED_IPV6_UDP_PORT" != 0 ]; then
    fail_check "limited IPv6 table profiles require --expected-ipv6-udp-port 0"
  fi
  if [ "$FAILURES" -eq 0 ]; then
    if BASELINE_RECONCILIATION="$(read_reconciliation_sample 2> /dev/null)"; then
      check_netfilter_snapshot
      if [ "$FAILURES" -eq 0 ]; then
        check_sustained_reconciliation "$BASELINE_RECONCILIATION"
      fi
    else
      fail_check "could not confirm successful initial reconciliation"
    fi
  fi
elif [ -n "$EXPECTED_IPV6_TABLES" ]; then
  fail_check "--expected-ipv6-tables is only supported by the r4 sideload"
else
  check_netfilter_snapshot
fi

printf '\n=== Result ===\n'

printf 'Validation failures: %s\n' \
  "$FAILURES"

if [ "$PACKAGE_VERSION_OUTPUT" = "$SUSTAINED_RUNTIME_VERSION" ]; then
  if [ "$FAILURES" -eq 0 ]; then
    echo "PASS: Synology Tailscale structural runtime checks completed."
    echo "REQUIRED: Verify packet traversal and policy at the separate attended traffic gate."
    exit 0
  fi
  echo "STOP: Synology Tailscale structural runtime checks failed."
  exit 1
fi

if [ "$FAILURES" -eq 0 ]; then
  echo "PASS: Synology Tailscale runtime acceptance completed."
  exit 0
fi

echo "STOP: Synology Tailscale runtime acceptance failed."
exit 1
