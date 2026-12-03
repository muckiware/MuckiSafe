#!/usr/bin/env bash
set -euo pipefail

IMAGE="${IMAGE:-muckisafe:local}"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

probe='RESTIC_PASSWORD=probe RESTIC_REPOSITORY=/tmp/probe restic init -q >/dev/null && RESTIC_PASSWORD=probe RESTIC_REPOSITORY=/tmp/probe restic backup -q /host/etc >/dev/null 2>&1'

run_exit() {
    local code=0
    "$@" >/dev/null 2>&1 || code=$?
    echo "$code"
}

# 1. without cap_add: restic starts
code="$(run_exit docker run --rm -u www-data --entrypoint restic "$IMAGE" version)"
[[ "$code" -eq 0 ]] || fail "case 1: restic version without cap_add exited $code, expected 0"
echo "PASS: case 1 (no cap_add, restic version)"

# 2. without cap_add: root-only files unreadable -> exit 3
code="$(run_exit docker run --rm -u www-data -v /etc:/host/etc:ro --entrypoint sh "$IMAGE" -c "$probe")"
[[ "$code" -eq 3 ]] || fail "case 2: probe backup without cap_add exited $code, expected 3"
echo "PASS: case 2 (no cap_add, backup exit 3)"

# 3. with DAC_READ_SEARCH: backup succeeds
code="$(run_exit docker run --rm -u www-data --cap-add DAC_READ_SEARCH -v /etc:/host/etc:ro --entrypoint sh "$IMAGE" -c "$probe")"
[[ "$code" -eq 0 ]] || fail "case 3: probe backup with DAC_READ_SEARCH exited $code, expected 0"
echo "PASS: case 3 (cap_add, backup exit 0)"

# 4. with capability but no-new-privileges: restic still starts
code="$(run_exit docker run --rm -u www-data --cap-add DAC_READ_SEARCH --security-opt no-new-privileges --entrypoint restic "$IMAGE" version)"
[[ "$code" -eq 0 ]] || fail "case 4: restic version with no-new-privileges exited $code, expected 0"
echo "PASS: case 4 (no-new-privileges, restic version)"
