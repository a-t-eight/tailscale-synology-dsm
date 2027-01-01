#!/bin/bash

set -euo pipefail
SCRIPT_DIR="$(
  cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &&
    pwd
)"

REPO_ROOT="$(
  cd -- "${SCRIPT_DIR}/../../../.." &&
    pwd
)"

BOOTSTRAP_SOURCE="${REPO_ROOT}/release/dist/synology/files/scripts/tailscale-synology-bootstrap"
START_STOP_SOURCE="${REPO_ROOT}/release/dist/synology/files/scripts/start-stop-status"
SAFE_SOURCE="${REPO_ROOT}/release/dist/synology/files/privilege-dsm7"
ROOT_SOURCE="${REPO_ROOT}/release/dist/synology/files/privilege-dsm7.root"
RECONCILER_SOURCE="${REPO_ROOT}/release/dist/synology/files/scripts/tailscale-netfilter-reconciler"
PREUPGRADE_SOURCE="${REPO_ROOT}/release/dist/synology/files/scripts/preupgrade"
POSTUPGRADE_SOURCE="${REPO_ROOT}/release/dist/synology/files/scripts/postupgrade"
RESOURCE_SOURCE="${REPO_ROOT}/release/dist/synology/files/resource"
PKG_DEPS_SOURCE="${REPO_ROOT}/release/dist/synology/files/PKG_DEPS"
TAILSCALE_SC_SOURCE="${REPO_ROOT}/release/dist/synology/files/Tailscale.sc"
LOGROTATE_SOURCE="${REPO_ROOT}/release/dist/synology/files/logrotate-dsm7"
ICON_SOURCE="${REPO_ROOT}/release/dist/synology/files/PACKAGE_ICON_256.PNG"
CONFIG_SOURCE="${REPO_ROOT}/release/dist/synology/files/config"
INDEX_SOURCE="${REPO_ROOT}/release/dist/synology/files/index.cgi"
TEST_ROOT="$(mktemp -d)"
PASS_COUNT=0
FAIL_COUNT=0

cleanup() {
  rm -rf -- "${TEST_ROOT}"
}

trap cleanup EXIT

for required_file in \
  "${BOOTSTRAP_SOURCE}" \
  "${START_STOP_SOURCE}" \
  "${SAFE_SOURCE}" \
  "${ROOT_SOURCE}" \
  "${RECONCILER_SOURCE}" \
  "${PREUPGRADE_SOURCE}" \
  "${POSTUPGRADE_SOURCE}" \
  "${RESOURCE_SOURCE}" \
  "${PKG_DEPS_SOURCE}" \
  "${TAILSCALE_SC_SOURCE}" \
  "${LOGROTATE_SOURCE}" \
  "${ICON_SOURCE}" \
  "${CONFIG_SOURCE}" \
  "${INDEX_SOURCE}"; do

  if [ ! -f "${required_file}" ]; then
    printf 'ERROR: required test input is missing: %s\n' \
      "${required_file}" >&2
    exit 1
  fi
done

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

assert_status() {
  local expected="$1"
  local actual="$2"

  if [ "${actual}" -ne "${expected}" ]; then
    fail "expected status ${expected}, received ${actual}"
  fi
}

assert_nonzero_status() {
  local actual="$1"

  if [ "${actual}" -eq 0 ]; then
    fail "expected command failure, but it succeeded"
  fi
}

assert_contains() {
  local value="$1"
  local expected="$2"
  case "${value}" in
  *"${expected}"*)
    ;;
  *)

    printf 'ERROR: expected output to contain:\n  %s\n' \
      "${expected}" >&2
    printf 'Actual output:\n%s\n' "${value}" >&2
    exit 1
    ;;
  esac
}

assert_file_absent() {
  local path="$1"

  if [ -e "${path}" ]; then
    fail "expected file to be absent: ${path}"
  fi
}

assert_files_equal() {
  local first="$1"
  local second="$2"

  cmp -s -- "${first}" "${second}" ||
    fail "files differ: ${first} and ${second}"
}

manifest_record() {
  local mode="$1"
  local relative="$2"
  local absolute="$3"

  printf 'file %s %s %s\n' \
    "${mode}" \
    "$(sha256sum "${absolute}" | awk '{print $1}')" \
    "${relative}"
}

write_fixture_manifest() {
  local records="${CASE_ROOT}/manifest-records"

  {
    manifest_record 0644 conf/PKG_DEPS "${PACKAGE_ROOT}/conf/PKG_DEPS"
    manifest_record 0644 conf/privilege.bootstrap-package "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
    manifest_record 0644 conf/privilege.bootstrap-root "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"
    manifest_record 0755 scripts/postupgrade "${PACKAGE_ROOT}/scripts/postupgrade"
    manifest_record 0755 scripts/preupgrade "${PACKAGE_ROOT}/scripts/preupgrade"
    manifest_record 0755 scripts/start-stop-status "${PACKAGE_ROOT}/scripts/start-stop-status"
    manifest_record 0755 scripts/tailscale-netfilter-reconciler "${PACKAGE_ROOT}/scripts/tailscale-netfilter-reconciler"
    manifest_record 0755 scripts/tailscale-synology-bootstrap "${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"
    manifest_record 0755 target/bin/tailscale "${TARGET_REAL}/bin/tailscale"
    manifest_record 0755 target/bin/tailscale-synology-bootstrap "${TARGET_REAL}/bin/tailscale-synology-bootstrap"
    manifest_record 0755 target/bin/tailscaled "${TARGET_REAL}/bin/tailscaled"
    manifest_record 0644 target/conf/Tailscale.sc "${TARGET_REAL}/conf/Tailscale.sc"
    manifest_record 0644 target/conf/logrotate.conf "${TARGET_REAL}/conf/logrotate.conf"
    manifest_record 0644 target/ui/PACKAGE_ICON_256.PNG "${TARGET_REAL}/ui/PACKAGE_ICON_256.PNG"
    manifest_record 0644 target/ui/config "${TARGET_REAL}/ui/config"
    manifest_record 0755 target/ui/index.cgi "${TARGET_REAL}/ui/index.cgi"
  } >"${records}"

  {
    printf 'tailscale-synology-root-payload-v1\n'
    sort -k4,4 "${records}"
  } >"${PACKAGE_ROOT}/conf/root-payload.manifest"
}

setup_fixture() {
  CASE_ROOT="${TEST_ROOT}/case"

  rm -rf -- "${CASE_ROOT}"

  PACKAGE_ROOT="${CASE_ROOT}/package"
  TARGET_REAL="${CASE_ROOT}/target-real"
  FAKE_PROC_ROOT="${CASE_ROOT}/proc"
  MOCK_BIN="${CASE_ROOT}/mock-bin"
  MOCK_SYNOPKG="${MOCK_BIN}/synopkg"
  CHOWN_LOG="${CASE_ROOT}/chown.log"

  mkdir -p \
    "${PACKAGE_ROOT}/conf" \
    "${PACKAGE_ROOT}/conf/root-control" \
    "${PACKAGE_ROOT}/scripts" \
    "${PACKAGE_ROOT}/var" \
    "${TARGET_REAL}/bin" \
    "${TARGET_REAL}/conf" \
    "${TARGET_REAL}/ui" \
    "${FAKE_PROC_ROOT}/self" \
    "${MOCK_BIN}"

  : >"${FAKE_PROC_ROOT}/self/stat"

  chmod 0700 "${CASE_ROOT}"
  chmod 0755 \
    "${PACKAGE_ROOT}" \
    "${PACKAGE_ROOT}/conf" \
    "${PACKAGE_ROOT}/scripts" \
    "${PACKAGE_ROOT}/var" \
    "${TARGET_REAL}" \
    "${TARGET_REAL}/bin" \
    "${TARGET_REAL}/conf" \
    "${TARGET_REAL}/ui"

  ln -s "${TARGET_REAL}" "${PACKAGE_ROOT}/target"

  cp -- \
    "${SAFE_SOURCE}" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  cp -- \
    "${ROOT_SOURCE}" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"

  cp -- \
    "${SAFE_SOURCE}" \
    "${PACKAGE_ROOT}/conf/privilege"

  cp -- \
    "${BOOTSTRAP_SOURCE}" \
    "${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"

  cp -- "${START_STOP_SOURCE}" "${PACKAGE_ROOT}/scripts/start-stop-status"
  cp -- "${RECONCILER_SOURCE}" "${PACKAGE_ROOT}/scripts/tailscale-netfilter-reconciler"
  cp -- "${PREUPGRADE_SOURCE}" "${PACKAGE_ROOT}/scripts/preupgrade"
  cp -- "${POSTUPGRADE_SOURCE}" "${PACKAGE_ROOT}/scripts/postupgrade"
  cp -- "${RESOURCE_SOURCE}" "${PACKAGE_ROOT}/conf/resource"
  cp -- "${PKG_DEPS_SOURCE}" "${PACKAGE_ROOT}/conf/PKG_DEPS"

  cp -- \
    "${BOOTSTRAP_SOURCE}" \
    "${TARGET_REAL}/bin/tailscale-synology-bootstrap"

  cat >"${TARGET_REAL}/bin/tailscaled" <<'TAILSCALED'
#!/bin/sh
set -eu
[ "$#" = 1 ] || exit 99
case "$1" in
--verify-synology-netfilter-stopped) verdict=clean ;;
--verify-synology-netfilter-settled) verdict=settled ;;
*) exit 99 ;;
esac
printf '%s\n' "${verdict}" >>"${MOCK_VERIFY_TRACE}"
case "${MOCK_VERIFY_RESULT}" in
clean) printf 'synology-netfilter-stopped: %s\n' "${verdict}" ;;
fast-verdict) printf 'synology-netfilter-stopped: clean\n' ;;
nonzero) printf 'synology-netfilter-stopped: %s\n' "${verdict}"; exit 1 ;;
extra-line) printf 'synology-netfilter-stopped: %s\n\n' "${verdict}" ;;
partial) printf 'synology-netfilter-stopped: %s' "${verdict}" ;;
nul) printf 'synology-netfilter-stopped: %s\000\n' "${verdict}" ;;
stderr) printf 'synology-netfilter-stopped: %s\n' "${verdict}" >&2 ;;
extra-stderr)
    printf 'synology-netfilter-stopped: %s\n' "${verdict}"
    printf 'synthetic sensitive detail\n' >&2
    ;;
revoke-approval)
    mv -- "${MOCK_PACKAGE_ROOT}/conf/root-control/root-bootstrap.state" "${MOCK_VERIFY_TRACE}.approval"
    printf 'synology-netfilter-stopped: %s\n' "${verdict}"
    ;;
new-process|new-process-unterminated)
    worker="${MOCK_PROC_ROOT}/9876"
    mkdir -- "${worker}"
    printf '9876 (tailscale-netfi) S 1 1 1 0 -1 0\n' >"${worker}/stat"
    printf 'bash\000%s' "${MOCK_PACKAGE_ROOT}/scripts/tailscale-netfilter-reconciler" >"${worker}/cmdline"
    if [ "${MOCK_VERIFY_RESULT}" = new-process ]; then
        printf '\000' >>"${worker}/cmdline"
    fi
    printf 'synology-netfilter-stopped: %s\n' "${verdict}"
    ;;
timeout) exec sleep 60 ;;
*) printf 'synthetic sensitive detail\n'; exit 1 ;;
esac
TAILSCALED

  cat >"${TARGET_REAL}/bin/tailscale" <<'TAILSCALE'
#!/bin/sh
exit 0
TAILSCALE

  cp -- "${TAILSCALE_SC_SOURCE}" "${TARGET_REAL}/conf/Tailscale.sc"
  cp -- "${LOGROTATE_SOURCE}" "${TARGET_REAL}/conf/logrotate.conf"
  cp -- "${ICON_SOURCE}" "${TARGET_REAL}/ui/PACKAGE_ICON_256.PNG"
  cp -- "${CONFIG_SOURCE}" "${TARGET_REAL}/ui/config"
  cp -- "${INDEX_SOURCE}" "${TARGET_REAL}/ui/index.cgi"

  chmod 0644 \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/PKG_DEPS" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-root" \
    "${TARGET_REAL}/conf/Tailscale.sc" \
    "${TARGET_REAL}/conf/logrotate.conf" \
    "${TARGET_REAL}/ui/PACKAGE_ICON_256.PNG" \
    "${TARGET_REAL}/ui/config"

  chmod 0600 "${PACKAGE_ROOT}/conf/resource"

  chmod 0755 \
    "${PACKAGE_ROOT}/scripts/start-stop-status" \
    "${PACKAGE_ROOT}/scripts/tailscale-netfilter-reconciler" \
    "${PACKAGE_ROOT}/scripts/preupgrade" \
    "${PACKAGE_ROOT}/scripts/postupgrade" \
    "${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"

  chmod 0755 \
    "${TARGET_REAL}/bin/tailscale" \
    "${TARGET_REAL}/bin/tailscaled" \
    "${TARGET_REAL}/bin/tailscale-synology-bootstrap" \
    "${TARGET_REAL}/ui/index.cgi"

  chmod 0755 "${PACKAGE_ROOT}/conf/root-control"

  write_fixture_manifest
  chmod 0644 "${PACKAGE_ROOT}/conf/root-payload.manifest"

  : >"${CHOWN_LOG}"

  cat >"${MOCK_SYNOPKG}" <<'SYNOPKG'
#!/bin/sh

set -eu

action="${1:-}"

case "${action}" in
stop)
    if [ "${MOCK_STOP_FAIL:-0}" = "1" ]; then
        exit 1
    fi

    if [ "${MOCK_STOP_HANG:-0}" = "1" ]; then
        exec sleep 10
    fi

    rm -f -- \
        "${MOCK_PACKAGE_ROOT}/var/tailscaled.pid"

    if [ "${MOCK_STOP_LINGER:-0}" != "1" ]; then
        rm -rf -- "${MOCK_PROC_ROOT}/${MOCK_PID}"
    fi

    exit 0
    ;;
start)
    if [ "${MOCK_START_FAIL:-0}" = "1" ]; then
        exit 1
    fi

    if [ "${MOCK_START_HANG:-0}" = "1" ]; then
        exec sleep 10
    fi

    mkdir -p \
        "${MOCK_PROC_ROOT}/${MOCK_PID}"

    ln -sfn \
        "${MOCK_TAILSCALED}" \
        "${MOCK_PROC_ROOT}/${MOCK_PID}/exe"

    printf '%s (tailscaled) S 1 1 1 0 -1 0\n' "${MOCK_PID}" \
        >"${MOCK_PROC_ROOT}/${MOCK_PID}/stat"
    printf '%s\000' "${MOCK_TAILSCALED}" \
        >"${MOCK_PROC_ROOT}/${MOCK_PID}/cmdline"

    printf '%s\n' \
        "${MOCK_PID}" \
        >"${MOCK_PACKAGE_ROOT}/var/tailscaled.pid"

    {
        printf 'Name:\ttailscaled\n'
        printf 'Uid:\t%s\t%s\t%s\t%s\n' \
            "${MOCK_DAEMON_UID}" \
            "${MOCK_DAEMON_UID}" \
            "${MOCK_DAEMON_UID}" \
            "${MOCK_DAEMON_UID}"
    } >"${MOCK_PROC_ROOT}/${MOCK_PID}/status"

    exit 0
    ;;
status)
    if [ -d "${MOCK_PROC_ROOT}/${MOCK_PID}" ]; then
        exit 0
    fi

    exit 3
    ;;
*)
    exit 0
    ;;

esac
SYNOPKG

  chmod 0755 "${MOCK_SYNOPKG}"

  MOCK_ID_UID=0
  MOCK_STAT_UID=0
  MOCK_TARGET_BOOTSTRAP_UID=0
  MOCK_DAEMON_UID=0
  MOCK_START_FAIL=0
  MOCK_START_HANG=0
  MOCK_STOP_FAIL=0
  MOCK_STOP_HANG=0
  MOCK_PID=4242

  export MOCK_PACKAGE_ROOT="${PACKAGE_ROOT}"
  export MOCK_PROC_ROOT="${FAKE_PROC_ROOT}"
  export MOCK_TAILSCALED="${TARGET_REAL}/bin/tailscaled"
  export MOCK_DAEMON_UID
  export MOCK_START_FAIL
  export MOCK_START_HANG
  export MOCK_STOP_FAIL
  export MOCK_STOP_HANG
  export MOCK_PID
  export MOCK_VERIFY_TRACE="${CASE_ROOT}/verify-trace"
  export MOCK_VERIFY_RESULT=clean
  export MOCK_STOP_LINGER=0
  export TAILSCALE_SYNOLOGY_PACKAGE_ROOT="${PACKAGE_ROOT}"
  export TAILSCALE_SYNOLOGY_SYNOPKG="${MOCK_SYNOPKG}"
  export TAILSCALE_SYNOLOGY_TEST_MODE=1
  export TAILSCALE_SYNOLOGY_PROC_ROOT="${FAKE_PROC_ROOT}"
  export TAILSCALE_SYNOLOGY_TARGET_ANCESTOR_STOP="${CASE_ROOT}"
}

install_command_mocks() {
  # Invoked by the sourced bootstrap implementation.
  # shellcheck disable=SC2329
  id() {
    if [ "${1:-}" = "-u" ]; then
      printf '%s\n' "${MOCK_ID_UID}"
      return 0
    fi

    command id "$@"
  }

  stat() {
    if [ "${1:-}" = "-c" ] &&
      { [ "${2:-}" = "%u" ] || [ "${2:-}" = "%g" ]; }; then
      if [ "${2:-}" = "%g" ]; then
        printf '0\n'
        return 0
      fi

      if [ "${3:-}" = "--" ] &&
        { [ "${4:-}" = "${TARGET_REAL}/bin/tailscale-synology-bootstrap" ] ||
          [ "${4:-}" = "${PACKAGE_ROOT}/target/bin/tailscale-synology-bootstrap" ]; }; then
        printf '%s\n' "${MOCK_TARGET_BOOTSTRAP_UID}"
        return 0
      fi

      printf '%s\n' "${MOCK_STAT_UID}"
      return 0
    fi

    command stat "$@"
  }

  # Invoked by the sourced bootstrap implementation.
  # shellcheck disable=SC2329
  chown() {
    printf '%s\n' "$*" >>"${CHOWN_LOG}"
    return 0
  }
}

load_bootstrap() {
  # shellcheck disable=SC1090,SC1091
  source \
    "${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"

  install_command_mocks
}

load_target_bootstrap() {
  # shellcheck disable=SC1090,SC1091
  source \
    "${TARGET_REAL}/bin/tailscale-synology-bootstrap"

  install_command_mocks
}

load_start_stop_definitions() {
  local definitions="${CASE_ROOT}/start-stop-definitions.sh"

  awk '
        /^case \$1 in/ {
            exit
        }
        {
            print
        }
    ' "${START_STOP_SOURCE}" >"${definitions}"

  export SYNOPKG_DSM_VERSION_MAJOR=7
  export SYNOPKG_PKGVAR="${PACKAGE_ROOT}/var"
  export SYNOPKG_PKGDEST="${PACKAGE_ROOT}/target"
  export SYNOPKG_PKGNAME="Tailscale"
  export TAILSCALE_SYNOLOGY_PACKAGE_ROOT="${PACKAGE_ROOT}"

  # shellcheck disable=SC1090
  source "${definitions}"
}

capture_main() {
  set +e

  CAPTURED_OUTPUT="$(
    (
      main "$@"
    ) 2>&1
  )"
  CAPTURED_STATUS=$?

  set -e
}

perform_successful_install() {
  setup_fixture
  load_bootstrap

  MOCK_ID_UID=0
  MOCK_DAEMON_UID=0
  MOCK_START_FAIL=0

  export MOCK_DAEMON_UID
  export MOCK_START_FAIL

  capture_main install

  assert_status 0 "${CAPTURED_STATUS}"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"

  if [ ! -f "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state" ]; then
    fail "bootstrap state was not created"
  fi
}

test_process_override_guard() {
  setup_fixture

  export TAILSCALE_SYNOLOGY_TEST_MODE=0
  export TAILSCALE_SYNOLOGY_PROC_ROOT="${FAKE_PROC_ROOT}"

  # shellcheck disable=SC1090,SC1091
  source \
    "${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"

  if [ "${PROC_ROOT}" != "/proc" ]; then
    fail "process-root override was accepted outside test mode"
  fi
}

test_status_before_bootstrap() {
  setup_fixture
  load_bootstrap

  capture_main status

  assert_status 0 "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "Privilege mode: package"
  assert_contains "${CAPTURED_OUTPUT}" "Bootstrap state: absent"
  assert_contains "${CAPTURED_OUTPUT}" "Runtime: stopped"
}

test_non_root_install_rejected() {
  setup_fixture
  load_bootstrap

  MOCK_ID_UID=1024

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains \
    "${CAPTURED_OUTPUT}" \
    "this operation must be run as root"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
}

test_invalid_root_template_rejected() {
  setup_fixture
  load_bootstrap

  cat >"${PACKAGE_ROOT}/conf/privilege.bootstrap-root" <<'INVALID'
{
  "defaults": {
    "run-as": "package"
  }
}

INVALID

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
}

test_insecure_bootstrap_script_rejected() {
  setup_fixture

  chmod 0777 \
    "${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"

  load_bootstrap
  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
}

test_successful_root_install() {
  perform_successful_install

  capture_main status

  assert_status 0 "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "Privilege mode: root"
  assert_contains "${CAPTURED_OUTPUT}" "Bootstrap state: current"
  assert_contains "${CAPTURED_OUTPUT}" "Runtime: running, UID=0"
}

test_dsm_managed_resource_rewrite_is_accepted() {
  setup_fixture

  printf '%s\n' \
    '{"port-config":{"protocol-file":"conf/Tailscale.sc"},"syslog-config":{"logrotate-relpath":"conf/logrotate.conf"},"systemd-unit":{},"usr-local-linker":{"bin":["bin/tailscale","bin/tailscale-synology-bootstrap"]}}' \
    >"${PACKAGE_ROOT}/conf/resource"
  chmod 0600 "${PACKAGE_ROOT}/conf/resource"

  load_bootstrap
  capture_main install

  assert_status 0 "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "root runtime bootstrap completed"
}

test_target_entrypoint_is_status_only() {
  setup_fixture

  MOCK_TARGET_BOOTSTRAP_UID=1024
  load_target_bootstrap

  if [ "$(readlink -f -- "${BOOTSTRAP_SOURCE_PATH}")" != \
    "$(readlink -f -- "${TARGET_REAL}/bin/tailscale-synology-bootstrap")" ]; then
    fail "target fixture recorded an unexpected bootstrap source: ${BOOTSTRAP_SOURCE_PATH}"
  fi

  capture_main status

  assert_status 0 "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "Privilege mode: package"

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains \
    "${CAPTURED_OUTPUT}" \
    "mutating bootstrap commands require the root-owned package script"

  capture_main remove

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains \
    "${CAPTURED_OUTPUT}" \
    "mutating bootstrap commands require the root-owned package script"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
}

test_state_records_manifest_hash() {
  local state_manifest_hash
  local expected_manifest_hash

  perform_successful_install

  state_manifest_hash="$(
    awk -F= '
            $1 == "manifest_sha256" {
                print $2
                exit
            }
        ' "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
  )"

  expected_manifest_hash="$(
    sha256sum "${PACKAGE_ROOT}/conf/root-payload.manifest" |
      awk '{print $1}'
  )"

  if [ "${state_manifest_hash}" != "${expected_manifest_hash}" ]; then
    fail "stored root payload manifest hash is incorrect"
  fi
}

test_manifest_mismatch_fails_before_privilege_change() {
  setup_fixture
  load_bootstrap

  printf 'tampered\n' >>"${TARGET_REAL}/bin/tailscaled"

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
}

test_unmanifested_target_file_is_rejected() {
  setup_fixture
  load_bootstrap

  printf 'unexpected\n' >"${TARGET_REAL}/bin/unmanifested"
  chmod 0755 "${TARGET_REAL}/bin/unmanifested"

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
}

test_trusted_symlink_and_hardlink_are_rejected() {
  setup_fixture
  load_bootstrap

  rm -f "${TARGET_REAL}/bin/tailscale"
  ln -s tailscaled "${TARGET_REAL}/bin/tailscale"

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  setup_fixture
  load_bootstrap

  rm -f "${TARGET_REAL}/bin/tailscale"
  ln "${TARGET_REAL}/bin/tailscaled" "${TARGET_REAL}/bin/tailscale"

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
}

test_trusted_control_path_substitutions_are_rejected() {
  local original

  setup_fixture
  load_bootstrap
  original="${PACKAGE_ROOT}/conf/root-payload.manifest.original"
  mv "${PACKAGE_ROOT}/conf/root-payload.manifest" "${original}"
  ln -s "${original}" "${PACKAGE_ROOT}/conf/root-payload.manifest"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  setup_fixture
  load_bootstrap
  ln "${PACKAGE_ROOT}/conf/root-payload.manifest" \
    "${PACKAGE_ROOT}/conf/root-payload.manifest.hardlink"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  setup_fixture
  load_bootstrap
  rm "${PACKAGE_ROOT}/conf/root-payload.manifest"
  mkfifo "${PACKAGE_ROOT}/conf/root-payload.manifest"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  setup_fixture
  load_bootstrap
  rm "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"
  mkdir "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  setup_fixture
  load_bootstrap
  chmod 0666 "${PACKAGE_ROOT}/conf/privilege"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  setup_fixture
  load_bootstrap
  chmod 0666 "${PACKAGE_ROOT}/conf/resource"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  setup_fixture
  load_bootstrap
  ln -s "${PACKAGE_ROOT}/var" \
    "${PACKAGE_ROOT}/conf/root-control/transactions"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"
}

test_trusted_bootstrap_state_substitutions_are_rejected() {
  local state

  perform_successful_install
  state="${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
  mv "${state}" "${state}.original"
  ln -s "${state}.original" "${state}"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  perform_successful_install
  state="${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
  ln "${state}" "${state}.hardlink"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  perform_successful_install
  state="${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
  rm "${state}"
  mkfifo "${state}"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"
}

test_open_writer_cannot_change_promoted_target() {
  local expected_hash
  local writer_fd

  setup_fixture
  load_bootstrap

  expected_hash="$(sha256sum "${TARGET_REAL}/bin/tailscaled" | awk '{print $1}')"
  exec {writer_fd}>>"${TARGET_REAL}/bin/tailscaled"

  capture_main install
  assert_status 0 "${CAPTURED_STATUS}"

  printf 'write-through-old-inode\n' >&"${writer_fd}"
  exec {writer_fd}>&-

  if [ "$(sha256sum "${TARGET_REAL}/bin/tailscaled" | awk '{print $1}')" != "${expected_hash}" ]; then
    fail "open writer changed the promoted target inode"
  fi
}

test_concurrent_target_mutation_is_detected() {
  local checkpoint

  for checkpoint in before-target-copy after-staged-verification; do
    setup_fixture
    load_bootstrap

    # The sourced bootstrap invokes this checkpoint.
    # shellcheck disable=SC2329
    tailscale_synology_bootstrap_test_checkpoint() {
      local stage="$1"
      local relative="$2"
      local source="$3"
      local staged="$4"

      [ "${stage}" = "${checkpoint}" ] || return 0
      [ "${relative}" = target/bin/tailscale ] || return 0

      if [ "${stage}" = before-target-copy ]; then
        printf 'concurrent-source-mutation\n' >>"${source}"
      else
        printf 'concurrent-staged-mutation\n' >>"${staged}"
      fi
    }

    capture_main install
    assert_nonzero_status "${CAPTURED_STATUS}"
    assert_files_equal \
      "${PACKAGE_ROOT}/conf/privilege" \
      "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
    assert_file_absent \
      "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
  done
}

test_promotion_failures_roll_back_each_stage() {
  local checkpoint

  for checkpoint in \
    after-target-promotion \
    before-state-write \
    before-privilege-install \
    before-legacy-cleanup \
    before-transaction-cleanup; do
    setup_fixture
    load_bootstrap

    # The sourced bootstrap invokes this checkpoint.
    # shellcheck disable=SC2329
    tailscale_synology_bootstrap_test_checkpoint() {
      [ "$1" != "${checkpoint}" ]
    }

    capture_main install
    assert_nonzero_status "${CAPTURED_STATUS}"
    assert_files_equal \
      "${PACKAGE_ROOT}/conf/privilege" \
      "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
    assert_file_absent \
      "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
    assert_file_absent "${TRANSACTION_ROOT}"
    case "${checkpoint}" in
    before-legacy-cleanup|before-transaction-cleanup)
      [ "$(cat "${MOCK_VERIFY_TRACE}")" = settled ] ||
        fail "rollback after startup skipped the settled verifier"
      ;;
    *)
      assert_file_absent "${MOCK_VERIFY_TRACE}"
      ;;
    esac
  done
}

test_failed_rollback_retains_one_blocking_transaction() {
  setup_fixture
  load_bootstrap

  # The sourced bootstrap invokes this checkpoint.
  # shellcheck disable=SC2329
  tailscale_synology_bootstrap_test_checkpoint() {
    case "$1" in
    after-transaction-create)
      return 1
      ;;
    before-rollback-restore)
      return 1
      ;;
    esac
  }

  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  if [ "$(find "${PACKAGE_ROOT}/conf/root-control/transactions" \
    -mindepth 1 -maxdepth 1 -type d | wc -l)" -ne 1 ]; then
    fail "failed rollback did not retain exactly one transaction"
  fi

  unset -f tailscale_synology_bootstrap_test_checkpoint
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" \
    "an incomplete bootstrap transaction requires attended recovery"
}

test_transaction_backup_substitution_is_retained_for_recovery() {
  setup_fixture
  load_bootstrap

  # The sourced bootstrap invokes this checkpoint.
  # shellcheck disable=SC2329
  tailscale_synology_bootstrap_test_checkpoint() {
    local transaction

    [ "$1" = after-transaction-create ] || return 0
    transaction="$2"
    rm "${transaction}/privilege"
    ln -s "${PACKAGE_ROOT}/conf/privilege.bootstrap-package" \
      "${transaction}/privilege"
    return 1
  }

  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"

  if [ "$(find "${PACKAGE_ROOT}/conf/root-control/transactions" \
    -mindepth 1 -maxdepth 1 -type d | wc -l)" -ne 1 ]; then
    fail "unsafe transaction backup was not retained for attended recovery"
  fi
}

test_privilege_is_installed_after_final_target_verification() {
  setup_fixture
  load_bootstrap

  # Invoked by the sourced bootstrap during promotion.
  # shellcheck disable=SC2329
  verify_promoted_target_payload() {
    assert_files_equal \
      "${PACKAGE_ROOT}/conf/privilege" \
      "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
    return 1
  }

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
}

test_success_removes_private_transaction() {
  perform_successful_install

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/transactions"
}

test_transaction_parent_cleanup_retains_foreign_content() {
  setup_fixture
  load_bootstrap

  # Simulate a foreign entry appearing after this transaction began.
  # shellcheck disable=SC2329
  tailscale_synology_bootstrap_test_checkpoint() {
    if [ "$1" = before-transaction-cleanup ]; then
      : >"${TRANSACTION_ROOT}/foreign"
    fi
  }

  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "cannot remove the completed bootstrap transaction"
  assert_files_equal "${ACTIVE_PRIVILEGE}" "${ROOT_TEMPLATE}"
  [ -f "${STATE_FILE}" ] || fail "finalized approval was rolled back"
  [ -f "${TRANSACTION_ROOT}/foreign" ] || fail "foreign transaction entry was removed"
}

test_legacy_state_is_not_trusted() {
  setup_fixture
  load_bootstrap

  cat >"${PACKAGE_ROOT}/var/root-bootstrap.state" <<'LEGACY'
schema=1
mode=root
tailscaled_sha256=legacy
privilege_sha256=legacy
LEGACY

  capture_main status
  assert_status 0 "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "Bootstrap state: absent"

  capture_main install
  assert_status 0 "${CAPTURED_STATUS}"
  assert_file_absent "${PACKAGE_ROOT}/var/root-bootstrap.state"
}

test_hostile_legacy_state_is_unlinked_or_rejected_safely() {
  local sentinel

  setup_fixture
  load_bootstrap
  sentinel="${CASE_ROOT}/legacy-sentinel"
  printf 'preserve\n' >"${sentinel}"
  ln -s "${sentinel}" "${PACKAGE_ROOT}/var/root-bootstrap.state"
  capture_main install
  assert_status 0 "${CAPTURED_STATUS}"
  assert_file_absent "${PACKAGE_ROOT}/var/root-bootstrap.state"
  [ "$(cat "${sentinel}")" = preserve ] ||
    fail "legacy symlink cleanup changed its target"

  setup_fixture
  load_bootstrap
  sentinel="${CASE_ROOT}/legacy-hardlink"
  printf 'preserve\n' >"${sentinel}"
  ln "${sentinel}" "${PACKAGE_ROOT}/var/root-bootstrap.state"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  setup_fixture
  load_bootstrap
  mkfifo "${PACKAGE_ROOT}/var/root-bootstrap.state"
  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"
}

test_idempotent_install_and_remove_rebootstrap() {
  perform_successful_install

  capture_main install
  assert_status 0 "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"

  capture_main remove
  assert_status 0 "${CAPTURED_STATUS}"

  capture_main install
  assert_status 0 "${CAPTURED_STATUS}"
  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"
}

test_stale_binary_rejected_by_startup_gate() {
  perform_successful_install
  load_start_stop_definitions

  printf '\nstale-binary-change\n' \
    >>"${TARGET_REAL}/bin/tailscaled"

  if bootstrap_is_current; then
    fail "startup gate accepted a stale tailscaled binary"
  fi

}

test_stale_privilege_rejected_by_startup_gate() {
  perform_successful_install
  load_start_stop_definitions

  printf '\n' \
    >>"${PACKAGE_ROOT}/conf/privilege.bootstrap-root"

  if bootstrap_is_current; then
    fail "startup gate accepted a stale root privilege template"
  fi
}

test_safe_manifest_with_old_state_rejected() {
  perform_successful_install
  load_start_stop_definitions

  cp -- \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package" \
    "${PACKAGE_ROOT}/conf/privilege"

  chmod 0644 \
    "${PACKAGE_ROOT}/conf/privilege"

  if bootstrap_is_current; then
    fail "startup gate accepted the safe manifest with old root state"
  fi
}

test_insecure_ownership_rejected_by_startup_gate() {
  perform_successful_install
  load_start_stop_definitions

  MOCK_STAT_UID=1024

  if bootstrap_is_current; then
    fail "startup gate accepted non-root ownership"
  fi

  MOCK_STAT_UID=0

  chmod 0664 \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-root"

  if bootstrap_is_current; then
    fail "startup gate accepted a group-writable root template"
  fi
}

test_non_root_daemon_rolls_back() {
  setup_fixture
  load_bootstrap

  MOCK_DAEMON_UID=1024
  export MOCK_DAEMON_UID

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"

  assert_file_absent \
    "${PACKAGE_ROOT}/var/tailscaled.pid"
}

test_malformed_daemon_pid_is_rejected() {
  setup_fixture
  load_bootstrap

  mkdir -p "${FAKE_PROC_ROOT}/4242"
  printf 'pid=4242\n' >"${PACKAGE_ROOT}/var/tailscaled.pid"

  if daemon_running; then
    fail "bootstrap accepted a malformed daemon PID"
  fi
}

test_unrelated_daemon_pid_is_rejected() {
  setup_fixture
  load_bootstrap

  mkdir -p "${FAKE_PROC_ROOT}/4242"
  cat >"${CASE_ROOT}/unrelated" <<'UNRELATED'
#!/bin/sh
exit 0
UNRELATED
  chmod 0755 "${CASE_ROOT}/unrelated"
  ln -s "${CASE_ROOT}/unrelated" "${FAKE_PROC_ROOT}/4242/exe"
  printf '4242\n' >"${PACKAGE_ROOT}/var/tailscaled.pid"

  if daemon_running; then
    fail "bootstrap accepted an unrelated process as tailscaled"
  fi
}

test_failed_start_rolls_back() {
  setup_fixture
  load_bootstrap

  MOCK_START_FAIL=1
  export MOCK_START_FAIL

  capture_main install

  assert_nonzero_status "${CAPTURED_STATUS}"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
}

test_start_attempt_with_incomplete_netfilter_retains_transaction() {
  setup_fixture
  load_bootstrap
  export MOCK_DAEMON_UID=1024
  export MOCK_VERIFY_RESULT=dirty

  capture_main install
  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "synology-netfilter-stopped: incomplete"
  assert_contains "${CAPTURED_OUTPUT}" "automatic rollback failed; retained"
  assert_files_equal "${ACTIVE_PRIVILEGE}" "${ROOT_TEMPLATE}"
  [ -f "${STATE_FILE}" ] || fail "rollback removed the approval after incomplete netfilter"
  [ "$(find "${TRANSACTION_ROOT}" -mindepth 1 -maxdepth 1 -type d | wc -l)" -eq 1 ] ||
    fail "rollback did not retain the pending transaction"
  if grep -q '^tailscale:tailscale ' "${CHOWN_LOG}"; then
    fail "rollback released ownership after incomplete netfilter"
  fi
}

test_approved_reinstallation_requires_clean_stop() {
  perform_successful_install
  : >"${CHOWN_LOG}"
  export MOCK_VERIFY_RESULT=dirty
  capture_main install
  assert_removal_blocked
  [ -f "${STATE_FILE}" ] || fail "reinstallation lost the original approval"

  export MOCK_VERIFY_RESULT=clean
  : >"${MOCK_VERIFY_TRACE}"
  capture_main install
  assert_status 0 "${CAPTURED_STATUS}"
  assert_file_absent "${TRANSACTION_ROOT}"
  [ "$(cat "${MOCK_VERIFY_TRACE}")" = settled ] ||
    fail "reinstallation skipped the settled verifier"
}

test_hung_package_start_times_out_and_rolls_back() {
  local started_at
  local elapsed

  setup_fixture
  export TAILSCALE_SYNOLOGY_SYNOPKG_TIMEOUT_SECONDS=1
  load_bootstrap

  MOCK_START_HANG=1
  export MOCK_START_HANG

  started_at="$(date +%s)"
  capture_main install
  elapsed=$(( $(date +%s) - started_at ))

  assert_nonzero_status "${CAPTURED_STATUS}"

  if [ "${elapsed}" -gt 5 ]; then
    fail "hung package start exceeded the lifecycle deadline (${elapsed}s)"
  fi

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
}

test_hung_package_stop_aborts_before_mutation() {
  local started_at
  local elapsed

  setup_fixture
  export TAILSCALE_SYNOLOGY_SYNOPKG_TIMEOUT_SECONDS=1
  load_bootstrap

  MOCK_STOP_HANG=1
  export MOCK_STOP_HANG

  started_at="$(date +%s)"
  capture_main install
  elapsed=$(( $(date +%s) - started_at ))

  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains \
    "${CAPTURED_OUTPUT}" \
    "DSM rejected or timed out the package stop"

  if [ "${elapsed}" -gt 5 ]; then
    fail "hung package stop exceeded the lifecycle deadline (${elapsed}s)"
  fi

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"
}

assert_removal_blocked() {
  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "synology-netfilter-stopped: incomplete"
  [[ "${CAPTURED_OUTPUT}" != *"synthetic sensitive detail"* ]] ||
    fail "raw verifier output escaped the sanitized verdict"
  assert_files_equal "${ACTIVE_PRIVILEGE}" "${ROOT_TEMPLATE}"
  assert_file_absent "${TRANSACTION_ROOT}"
  [ ! -s "${CHOWN_LOG}" ] || fail "a failed gate requested ownership changes"
}

test_remove_requires_clean_verifier_output() {
  local outcome
  local started_at

  perform_successful_install
  : >"${CHOWN_LOG}"

  for outcome in fast-verdict nonzero dirty extra-line partial nul stderr extra-stderr timeout; do
    export MOCK_VERIFY_RESULT="${outcome}"
    : >"${MOCK_VERIFY_TRACE}"
    started_at="${SECONDS}"
    capture_main remove
    assert_removal_blocked
    if [ "${outcome}" = timeout ] && [ "$((SECONDS - started_at))" -gt 45 ]; then
      fail "hung verifier exceeded the bootstrap watchdog"
    fi
    [ "$(cat "${MOCK_VERIFY_TRACE}")" = settled ] ||
      fail "remove skipped settled verification for ${outcome}"
    [ -f "${STATE_FILE}" ] || fail "approval was removed after ${outcome}"
  done
}

test_remove_reverifies_already_stopped_package() {
  local worker

  perform_successful_install
  : >"${CHOWN_LOG}"
  export MOCK_VERIFY_RESULT=dirty
  capture_main remove
  assert_removal_blocked
  [ "$(cat "${MOCK_VERIFY_TRACE}")" = settled ] ||
    fail "remove skipped the settled verifier"

  # The package was already stopped. Repeating removal still needs fresh evidence.
  worker="${FAKE_PROC_ROOT}/9876"
  mkdir "${worker}"
  printf '9876 (sshd) S 1 1 1 0 -1 0\n' >"${worker}/stat"
  printf 'sshd: fixture [priv]' >"${worker}/cmdline"
  : >"${MOCK_VERIFY_TRACE}"
  export MOCK_VERIFY_RESULT=clean
  capture_main remove
  assert_status 0 "${CAPTURED_STATUS}"
  [ "$(cat "${MOCK_VERIFY_TRACE}")" = settled ] ||
    fail "repeat removal reused earlier evidence"
}

test_remove_rechecks_approval_and_processes_after_verification() {
  local outcome

  for outcome in revoke-approval new-process new-process-unterminated; do
    perform_successful_install
    : >"${CHOWN_LOG}"
    export MOCK_VERIFY_RESULT="${outcome}"
    capture_main remove
    assert_removal_blocked
    [ "$(cat "${MOCK_VERIFY_TRACE}")" = settled ] ||
      fail "remove skipped the settled verifier"
  done
}

test_remove_checks_for_processes_without_pid_files() {
  local worker

  perform_successful_install
  worker="${FAKE_PROC_ROOT}/9876"
  : >"${CHOWN_LOG}"
  export MOCK_STOP_LINGER=1
  capture_main remove
  assert_removal_blocked
  assert_file_absent "${MOCK_VERIFY_TRACE}"

  export MOCK_STOP_LINGER=0
  mkdir "${worker}"
  printf '9876 (tailscale-netfi) S 1 1 1 0 -1 0\n' >"${worker}/stat"
  printf 'bash\000%s\000' "${PACKAGE_ROOT}/scripts/tailscale-netfilter-reconciler" \
    >"${worker}/cmdline"
  capture_main remove
  assert_removal_blocked
  assert_file_absent "${MOCK_VERIFY_TRACE}"

  # An occupied process slot without a readable identity is inconclusive.
  rm -f -- "${worker}/cmdline"
  capture_main remove
  assert_removal_blocked
  assert_file_absent "${MOCK_VERIFY_TRACE}"
}

test_verify_stopped_accepts_unterminated_unrelated_argv() {
  local worker

  perform_successful_install
  stop_package
  worker="${FAKE_PROC_ROOT}/9876"
  mkdir "${worker}"
  printf '9876 (sshd) S 1 1 1 0 -1 0\n' >"${worker}/stat"

  # Linux can expose a rewritten process title without a trailing NUL.
  printf 'sshd: fixture [priv]' >"${worker}/cmdline"
  capture_main verify-stopped-netfilter
  assert_status 0 "${CAPTURED_STATUS}"
  [ "${CAPTURED_OUTPUT}" = "synology-netfilter-stopped: clean" ] ||
    fail "the rewritten title changed the verifier output"

  printf 'helper\000%s.old' "${PACKAGE_ROOT}/target/bin/tailscaled" >"${worker}/cmdline"
  capture_main verify-stopped-netfilter
  assert_status 0 "${CAPTURED_STATUS}"
  [ "$(cat "${MOCK_VERIFY_TRACE}")" = $'clean\nclean' ] ||
    fail "an unrelated launch argument prevented the verifier from running"
}

assert_stopped_verification_blocked() {
  capture_main verify-stopped-netfilter
  assert_status 1 "${CAPTURED_STATUS}"
  assert_contains "${CAPTURED_OUTPUT}" "synology-netfilter-stopped: incomplete"
  assert_file_absent "${MOCK_VERIFY_TRACE}"
}

test_verify_stopped_rejects_unterminated_package_argv() {
  local worker
  local path

  perform_successful_install
  stop_package
  worker="${FAKE_PROC_ROOT}/9876"
  mkdir "${worker}"
  printf '9876 (sh) S 1 1 1 0 -1 0\n' >"${worker}/stat"

  for path in "${PACKAGE_ROOT}/target/bin/tailscaled" \
    "${PACKAGE_ROOT}/scripts/tailscale-netfilter-reconciler"; do
    printf '%s' "${path}" >"${worker}/cmdline"
    assert_stopped_verification_blocked
    printf 'sh\000%s' "${path}" >"${worker}/cmdline"
    assert_stopped_verification_blocked
  done
}

test_verify_stopped_rejects_empty_or_unreadable_argv() {
  local worker
  local unrelated

  perform_successful_install
  stop_package
  unrelated="${FAKE_PROC_ROOT}/1234"
  worker="${FAKE_PROC_ROOT}/9876"
  mkdir "${unrelated}" "${worker}"
  printf '1234 (helper) S 1 1 1 0 -1 0\n' >"${unrelated}/stat"
  printf 'helper\000' >"${unrelated}/cmdline"
  printf '9876 (sh) S 1 1 1 0 -1 0\n' >"${worker}/stat"

  : >"${worker}/cmdline"
  assert_stopped_verification_blocked

  printf '\000\000' >"${worker}/cmdline"
  assert_stopped_verification_blocked

  # Opening a directory succeeds, then read fails without assigning an arg.
  rm -- "${worker}/cmdline"
  mkdir "${worker}/cmdline"
  assert_stopped_verification_blocked
}

test_verify_stopped_rejects_untrusted_payload() {
  perform_successful_install
  capture_main verify-stopped-netfilter
  assert_nonzero_status "${CAPTURED_STATUS}"
  assert_file_absent "${MOCK_VERIFY_TRACE}"

  stop_package
  capture_main verify-stopped-netfilter
  assert_status 0 "${CAPTURED_STATUS}"
  [ "${CAPTURED_OUTPUT}" = "synology-netfilter-stopped: clean" ] ||
    fail "the fast verifier returned an unexpected verdict"
  [ "$(cat "${MOCK_VERIFY_TRACE}")" = clean ] ||
    fail "ordinary stop did not use the fast verifier"

  capture_main remove
  assert_status 0 "${CAPTURED_STATUS}"
  : >"${MOCK_VERIFY_TRACE}"
  capture_main verify-stopped-netfilter
  assert_nonzero_status "${CAPTURED_STATUS}"
  [ ! -s "${MOCK_VERIFY_TRACE}" ] || fail "the verifier ran without root approval"
}

test_remove_restores_safe_state() {
  perform_successful_install

  sleep 1

  : >"${CHOWN_LOG}"

  capture_main remove

  assert_status 0 "${CAPTURED_STATUS}"

  assert_files_equal \
    "${PACKAGE_ROOT}/conf/privilege" \
    "${PACKAGE_ROOT}/conf/privilege.bootstrap-package"

  assert_file_absent \
    "${PACKAGE_ROOT}/conf/root-control/root-bootstrap.state"

  assert_file_absent \
    "${PACKAGE_ROOT}/var/tailscaled.pid"
  assert_file_absent "${TRANSACTION_ROOT}"

  grep -F -- \
    "tailscale:tailscale ${TARGET_REAL}" \
    "${CHOWN_LOG}" >/dev/null ||
    fail "remove did not request restoration to tailscale ownership"

  grep -F -- \
    "tailscale:tailscale ${TARGET_REAL}/bin/tailscale-synology-bootstrap" \
    "${CHOWN_LOG}" >/dev/null ||
    fail "remove did not restore target-bootstrap ownership"

  if [ "$(stat -c %a "${TARGET_REAL}/bin/tailscale-synology-bootstrap")" != "755" ]; then
    fail "target bootstrap mode was not restored to 0755"
  fi

}

test_verify_current_command_checks_complete_payload() {
  perform_successful_install

  capture_main verify-current
  assert_status 0 "${CAPTURED_STATUS}"

  printf 'tampered\n' >>"${TARGET_REAL}/bin/tailscale"

  capture_main verify-current
  assert_nonzero_status "${CAPTURED_STATUS}"
}

run_case() {
  local name="$1"
  local function_name="$2"

  printf 'TEST: %s ... ' "${name}"

  if (
    set -euo pipefail
    "${function_name}"
  ); then
    printf 'PASS\n'
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    printf 'FAIL\n'
    FAIL_COUNT=$((FAIL_COUNT + 1))
  fi
}

run_case \
  "process override requires explicit test mode" \
  test_process_override_guard

run_case \
  "status before bootstrap" \
  test_status_before_bootstrap

run_case \
  "non-root install is rejected" \
  test_non_root_install_rejected

run_case \
  "invalid root template is rejected" \
  test_invalid_root_template_rejected

run_case \
  "insecure bootstrap script is rejected" \
  test_insecure_bootstrap_script_rejected

run_case \
  "successful root runtime bootstrap" \
  test_successful_root_install

run_case \
  "DSM-managed resource rewrite is accepted" \
  test_dsm_managed_resource_rewrite_is_accepted

run_case \
  "target entrypoint is status-only" \
  test_target_entrypoint_is_status_only

run_case \
  "state records the payload manifest hash" \
  test_state_records_manifest_hash

run_case \
  "manifest mismatch fails before privilege change" \
  test_manifest_mismatch_fails_before_privilege_change

run_case \
  "unmanifested target file is rejected" \
  test_unmanifested_target_file_is_rejected

run_case \
  "trusted symlink and hardlink substitutions are rejected" \
  test_trusted_symlink_and_hardlink_are_rejected

run_case \
  "trusted control-path substitutions are rejected" \
  test_trusted_control_path_substitutions_are_rejected

run_case \
  "trusted bootstrap-state substitutions are rejected" \
  test_trusted_bootstrap_state_substitutions_are_rejected

run_case \
  "open writer cannot change promoted target" \
  test_open_writer_cannot_change_promoted_target

run_case \
  "concurrent target mutation is detected" \
  test_concurrent_target_mutation_is_detected

run_case \
  "promotion failures roll back at every stage" \
  test_promotion_failures_roll_back_each_stage

run_case \
  "failed rollback retains one blocking transaction" \
  test_failed_rollback_retains_one_blocking_transaction

run_case \
  "unsafe transaction backup is retained for recovery" \
  test_transaction_backup_substitution_is_retained_for_recovery

run_case \
  "privilege activation follows final target verification" \
  test_privilege_is_installed_after_final_target_verification

run_case \
  "successful bootstrap removes its private transaction" \
  test_success_removes_private_transaction

run_case \
  "transaction parent cleanup holds without rolling back finalized approval" \
  test_transaction_parent_cleanup_retains_foreign_content

run_case \
  "legacy r2 state is not trusted" \
  test_legacy_state_is_not_trusted

run_case \
  "hostile legacy state is unlinked or rejected safely" \
  test_hostile_legacy_state_is_unlinked_or_rejected_safely

run_case \
  "idempotent install and remove/re-bootstrap succeed" \
  test_idempotent_install_and_remove_rebootstrap

run_case \
  "stale binary is rejected by startup gate" \
  test_stale_binary_rejected_by_startup_gate

run_case \
  "stale privilege template is rejected by startup gate" \
  test_stale_privilege_rejected_by_startup_gate

run_case \
  "safe manifest with old state is rejected" \
  test_safe_manifest_with_old_state_rejected

run_case \
  "unsafe ownership and modes are rejected" \
  test_insecure_ownership_rejected_by_startup_gate

run_case \
  "non-root daemon causes rollback" \
  test_non_root_daemon_rolls_back

run_case \
  "malformed daemon PID is rejected" \
  test_malformed_daemon_pid_is_rejected

run_case \
  "unrelated daemon PID is rejected" \
  test_unrelated_daemon_pid_is_rejected

run_case \
  "failed package start causes rollback" \
  test_failed_start_rolls_back

run_case \
  "failed startup with incomplete netfilter retains approval and transaction" \
  test_start_attempt_with_incomplete_netfilter_retains_transaction

run_case \
  "reinstallation requires a fresh clean stop of the approved instance" \
  test_approved_reinstallation_requires_clean_stop

run_case \
  "hung package start times out and rolls back" \
  test_hung_package_start_times_out_and_rolls_back

run_case \
  "hung package stop aborts before mutation" \
  test_hung_package_stop_aborts_before_mutation

run_case \
  "remove requires a clean verifier exit and exact output" \
  test_remove_requires_clean_verifier_output

run_case \
  "remove requires fresh settled verification for an already stopped package" \
  test_remove_reverifies_already_stopped_package

run_case \
  "remove rechecks approval and package processes after settled verification" \
  test_remove_rechecks_approval_and_processes_after_verification

run_case \
  "remove detects running processes without PID files" \
  test_remove_checks_for_processes_without_pid_files

run_case \
  "the stopped verifier accepts unrelated unterminated arguments" \
  test_verify_stopped_accepts_unterminated_unrelated_argv

run_case \
  "the stopped verifier detects unterminated package arguments" \
  test_verify_stopped_rejects_unterminated_package_argv

run_case \
  "the stopped verifier rejects empty and unreadable process arguments" \
  test_verify_stopped_rejects_empty_or_unreadable_argv

run_case \
  "the stopped verifier refuses a running daemon or absent approval" \
  test_verify_stopped_rejects_untrusted_payload

run_case \
  "remove restores safe package state" \
  test_remove_restores_safe_state

run_case \
  "read-only verifier checks complete promoted payload" \
  test_verify_current_command_checks_complete_payload

printf '\nResults: %s passed, %s failed\n' \
  "${PASS_COUNT}" \
  "${FAIL_COUNT}"

if [ "${FAIL_COUNT}" -ne 0 ]; then
  exit 1
fi
