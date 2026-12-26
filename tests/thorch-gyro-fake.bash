#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
payload="${root}/packages/thorch-gyro/payload"
script="${payload}/usr/bin/thorch-gyro"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

cat > "${tmp}/systemctl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state="${FAKE_SYSTEMD_STATE:?}"
[[ "$1" == "--quiet" ]] && shift
cmd="$1"
shift
for unit in "$@"; do
  case "${cmd}" in
    enable) touch "${state}/enabled-${unit}" ;;
    disable) rm -f "${state}/enabled-${unit}" ;;
    is-enabled) [[ -e "${state}/enabled-${unit}" ]] ;;
    is-active) [[ -e "${state}/active-${unit}" ]] ;;
    start) touch "${state}/active-${unit}" ;;
    stop) rm -f "${state}/active-${unit}" ;;
    *) echo "unexpected fake systemctl command: ${cmd}" >&2; exit 2 ;;
  esac
done
EOF
cat > "${tmp}/extract" <<'EOF'
#!/usr/bin/env bash
printf 'extract %s\n' "$1" >> "${FAKE_SYSTEMD_STATE:?}/extracts"
mkdir -p "$2"
touch "$2/SOURCE"
EOF
chmod 755 "${tmp}/systemctl" "${tmp}/extract"

units="${tmp}/systemd"
serdev="${tmp}/serial/serial0-0"
mkdir -p "${units}" "${serdev}"
export FAKE_SYSTEMD_STATE="${units}"
export THORCH_DIRECT_INPUT_STATE="${tmp}/direct-input"
export THORCH_GYRO_DATA="${tmp}/ssc"
export THORCH_GYRO_SERDEV="${tmp}/serial"
export THORCH_GYRO_COMPATIBLE="${tmp}/compatible"
export THORCH_GYRO_EXTRACT="${tmp}/extract"
export THORCH_GYRO_SYSTEMCTL="${tmp}/systemctl"
listener="${units}/active-thorch-gyro-listener.service"
motion="${units}/active-thorch-gyro.service"

[[ "$("${script}" status)" == "off" ]] || fail "gyro must start off"
! grep -rqE 'enable +thorch-gyro' "${root}"/packages/*/payload/usr/lib/systemd/system-preset ||
  fail "no preset may enable gyro"
grep -qx 'Restart=no' "${payload}/usr/lib/systemd/system/thorch-gyro-listener.service" ||
  fail "the listener must never restart"

printf 'ayn,odin2\0qcom,sm8550\0' > "${tmp}/compatible"
touch "${serdev}/motion_sensors"
! "${script}" on 2>/dev/null || fail "on must refuse another board"
printf 'ayn,thor\0qcom,sm8550\0' > "${tmp}/compatible"
rm "${serdev}/motion_sensors"
! "${script}" on 2>"${tmp}/err" || fail "on must fail without rsinput patch 1318"
grep -q 'lacks rsinput patch 1318' "${tmp}/err" || fail "the error must name the missing kernel patch"
[[ ! -e "${units}/extracts" && "$("${script}" status)" == "off" ]] || fail "a refused switch must change nothing"
touch "${serdev}/motion_sensors"

touch "${THORCH_DIRECT_INPUT_STATE}"
[[ "$("${script}" on 2>"${tmp}/err")" == "on" ]] || fail "on must report on"
grep -q 'after a reboot' "${tmp}/err" || fail "on must ask for a reboot while the listener is not running"
[[ ! -e "${motion}" && ! -e "${listener}" ]] || fail "on must not start the listener late"

# Booted with gyro on.
touch "${listener}"
"${script}" apply
[[ -e "${motion}" ]] || fail "apply must start the stream in direct mode"

rm "${THORCH_DIRECT_INPUT_STATE}"
"${script}" apply
[[ ! -e "${motion}" ]] || fail "apply must stop the stream without direct mode"
[[ -e "${listener}" ]] || fail "the listener must survive a mode switch"

touch "${THORCH_DIRECT_INPUT_STATE}"
"${script}" on >/dev/null
[[ "$(wc -l < "${units}/extracts")" -eq 1 ]] || fail "sensor data must be extracted once"
[[ "$("${script}" off)" == "off" && ! -e "${motion}" && -e "${listener}" ]] ||
  fail "off must stop the stream and leave the listener"

printf 'thorch-gyro fake test passed\n'
