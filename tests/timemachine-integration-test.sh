#!/usr/bin/env bash
# Builds and starts the optional Time Machine service and proves it end to end:
# accounts, encrypted access, size cap, modes, capabilities and the error exits.
# Needs Docker; skipped without it.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

if ! command -v docker >/dev/null || ! docker info >/dev/null 2>&1; then
    echo "Time Machine integration test skipped (Docker not available)"
    exit 0
fi

# Capabilities of PID 1 = cap_add of docker-compose.timemachine.yml as a bit mask:
# CHOWN 0, DAC_OVERRIDE 1, FOWNER 3, SETGID 6, SETUID 7.
EXPECTED_CAP_EFF=00000000000000cb

# Never use the project name "muckisafe" here: "down -v" below would delete the
# volumes of a real stack on this host.
PROJECT="muckisafe-tmtest-$$"
# Inside the repository: Docker Desktop does not share the system temp folder.
TMP_DIR="$(mktemp -d "$REPO_ROOT/tests/.timemachine-test.XXXXXX")"
USERS_FILE="$TMP_DIR/users.txt"

port_in_use() {
    (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

# Random start, so that two test runs do not pick the same port.
port=$((14450 + RANDOM % 1000))
while port_in_use "$port"; do
    port=$((port + 1))
done

export TIME_MACHINE_PORT="$port" TIME_MACHINE_USERS_FILE="$USERS_FILE" \
    TIME_MACHINE_MAX_SIZE=2G TIME_MACHINE_UID_BASE=2000 TIME_MACHINE_IMAGE_TAG="test-$$"
# Only needed to render the base file; its services are not started.
export APP_URL=http://localhost APP_SECRET=x INSTANCE_ID=test DB_PASSWORD=x \
    DB_ROOT_PASSWORD=x MUWA_FACILITY_SECRET=x ADMIN_PASSWORD=x

# Data in a named volume: bind mounts of Docker Desktop lack the user xattrs
# that streams_xattr needs, and on Linux the files would belong to other uids.
cat > "$TMP_DIR/volume.yml" <<'YAML'
services:
  timemachine:
    volumes:
      - tmdata:/shares/tm
volumes:
  tmdata:
YAML

compose() {
    docker compose -p "$PROJECT" --env-file /dev/null -f docker-compose.yml \
        -f docker-compose.timemachine.yml -f "$TMP_DIR/volume.yml" "$@"
}

cleanup() {
    compose down -v --remove-orphans >/dev/null 2>&1 || true
    docker image rm "muckisafe-timemachine:$TIME_MACHINE_IMAGE_TAG" >/dev/null 2>&1 || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    echo "--- last container log lines" >&2
    compose logs --no-log-prefix --tail 20 timemachine >&2 || true
    exit 1
}

assert_output() {
    local name="$1" output="$2" pattern="$3"
    grep -Fq -- "$pattern" <<<"$output" || fail "$name: missing '$pattern' in: $output"
}

inside() {
    compose exec -T timemachine "$@"
}

inspect() {
    docker inspect -f "$1" "$(compose ps -aq timemachine)"
}

smb() {
    inside smbclient //127.0.0.1/timemachine -U "$1" -c "$2" 2>&1 || true
}

# Faster than the health check, which runs for the first time after 30 s.
wait_ready() {
    local deadline=$((SECONDS + 60))
    until inside smbclient -N -L 127.0.0.1 >/dev/null 2>&1; do
        [ "$SECONDS" -lt "$deadline" ] || fail "Samba does not answer after 60 s"
        [ "$(inspect '{{.RestartCount}}')" -lt 2 ] || fail "container exits right after its start"
        sleep 0.5
    done
}

wait_healthy() {
    local deadline=$((SECONDS + 90))
    until [ "$(inspect '{{.State.Health.Status}}')" = healthy ]; do
        [ "$SECONDS" -lt "$deadline" ] || fail "container is not healthy after 90 s"
        [ "$(inspect '{{.RestartCount}}')" -lt 2 ] || fail "container exits right after its start"
        sleep 1
    done
}

assert_share_works() {
    local user="$1" output
    output="$(smb "$user" 'put /etc/hostname .write-test; ls; del .write-test')"
    assert_output "write test ${user%%%*}" "$output" 'putting file'
    # 2 GiB in KiB
    assert_output "write test ${user%%%*}" "$output" '2097152 blocks available'
    if grep -q 'NT_STATUS' <<<"$output"; then
        fail "write test ${user%%%*}: $output"
    fi
}

# Recreates the container with the given users file; it must exit with an error.
# The restart policy starts it again and again, so poll instead of waiting.
assert_start_fails() {
    local content="$1" message="$2" deadline=$((SECONDS + 30))
    printf '%s' "$content" > "$USERS_FILE"
    compose up -d --force-recreate timemachine >/dev/null 2>&1 || true
    until grep -Fq -- "$message" <<<"$(compose logs timemachine 2>&1)"; do
        [ "$SECONDS" -lt "$deadline" ] || fail "no '$message' in the log after 30 s"
        sleep 0.5
    done
    # One call for the state: the container may restart between two calls.
    until [[ "$(inspect '{{.State.Status}} {{.State.ExitCode}}')" =~ ^(restarting|exited)\ [1-9] ]]; do
        [ "$SECONDS" -lt "$deadline" ] || fail "container does not exit with an error despite '$message'"
        sleep 0.1
    done
}

# --- Start -------------------------------------------------------------------
# Windows line endings, blank line, comment, "=" inside and at the end of a
# password, a space, and no newline after the last line.
printf 'tmtest=S3cret=with=equals\r\n\r\n# comment\r\ntmuser2=second pass\r\ntmuser3=c2VjcmV0=' \
    > "$USERS_FILE"
chmod 600 "$USERS_FILE"

compose build timemachine >"$TMP_DIR/build.log" 2>&1 \
    || { tail -20 "$TMP_DIR/build.log" >&2; fail "image build failed"; }
# A data folder the operator created with mode 0700 as a normal user. The file
# keeps the volume non-empty; Docker resets owner and mode of empty volumes.
compose run --rm -T --no-deps --cap-add ALL --entrypoint sh timemachine \
    -c 'chown 1000:1000 /shares/tm && chmod 0700 /shares/tm && touch /shares/tm/.keep' >/dev/null 2>&1 \
    || fail "cannot prepare the data folder"
compose up -d timemachine >/dev/null 2>&1 || fail "service does not start"
wait_ready
port_in_use "$port" || fail "host port $port is not published"

# --- Configuration and accounts ----------------------------------------------
config="$(inside testparm -s 2>/dev/null)"
assert_output testparm "$config" 'fruit:time machine = yes'
assert_output testparm "$config" 'smb encrypt = required'
assert_output testparm "$config" 'fruit:time machine max size = 2G'
assert_output testparm "$config" 'path = /shares/tm/%U'

accounts="$(inside pdbedit -L 2>/dev/null)"
assert_output pdbedit "$accounts" 'tmtest:2000:'
assert_output pdbedit "$accounts" 'tmuser2:2001:'
assert_output "id tmtest" "$(inside id tmtest)" 'uid=2000(tmtest)'
assert_output "id tmtest" "$(inside id tmtest)" '(tmusers)'
assert_output "id tmuser2" "$(inside id tmuser2)" 'uid=2001(tmuser2)'

# --- Access ------------------------------------------------------------------
assert_share_works 'tmtest%S3cret=with=equals'
assert_share_works 'tmuser2%second pass'
assert_share_works 'tmuser3%c2VjcmV0='

assert_output "wrong password" "$(smb 'tmtest%wrong' ls)" 'NT_STATUS_LOGON_FAILURE'
auth_log="$(compose logs timemachine 2>&1 | grep 'Auth:' || true)"
assert_output "auth log" "$auth_log" 'tmtest'

# "smb encrypt" is a share setting, so the cipher is in the share table (-S), not
# in the session table (-b). smbclient keeps the session open until its standard input ends.
inside sh -c 'sleep 5 | smbclient //127.0.0.1/timemachine -U "tmtest%S3cret=with=equals"' \
    >/dev/null 2>&1 &
session=$!
cipher=''
for _ in 1 2 3 4 5 6 7 8; do
    cipher="$(inside smbstatus -S 2>/dev/null | grep '^timemachine ' | grep -Eo 'AES-(128|256)-GCM' | head -1 || true)"
    [ -z "$cipher" ] || break
    sleep 0.5
done
wait "$session"
[ -n "$cipher" ] || fail "smbstatus shows no AES-GCM connection to the share"

# --- Hardening ---------------------------------------------------------------
[ "$(inside stat -c %a /shares/tm)" = 755 ] || fail "/shares/tm is not 755"
[ "$(inside stat -c %a /shares/tm/tmtest)" = 700 ] || fail "/shares/tm/tmtest is not 700"
cap_eff="$(inside sh -c 'grep CapEff /proc/1/status' | awk '{print $2}')"
[ "$cap_eff" = "$EXPECTED_CAP_EFF" ] || fail "CapEff is $cap_eff, expected $EXPECTED_CAP_EFF"

wait_healthy

# --- Restart keeps accounts and data -----------------------------------------
compose restart -t 5 timemachine >/dev/null 2>&1
wait_ready
assert_share_works 'tmtest%S3cret=with=equals'

# --- Changed users file keeps access to existing backups ---------------------
output="$(smb 'tmuser2%second pass' 'mkdir image; put /etc/hostname image/band')"
if grep -q 'NT_STATUS' <<<"$output"; then
    fail "prepare existing backup: $output"
fi
# The first Mac is removed, a new one is inserted in the middle.
printf 'tmuser2=second pass\nnewmac=x\ntmuser3=c2VjcmV0=\n' > "$USERS_FILE"
compose up -d --force-recreate timemachine >/dev/null 2>&1 || fail "service does not start again"
wait_ready
output="$(smb 'tmuser2%second pass' 'put /etc/hostname image/band')"
if grep -q 'NT_STATUS' <<<"$output"; then
    fail "tmuser2 lost access to the existing backup: $output"
fi
# 2000 still owns the folder of the removed Mac.
assert_output "id newmac" "$(inside id newmac)" 'uid=2003(newmac)'
assert_share_works 'newmac%x'

# --- Error exits -------------------------------------------------------------
assert_start_fails $'Bad-User=x\n' 'invalid line 1'
assert_start_fails '' 'users file missing or empty'
assert_start_fails $'root=x\n' 'system account'
# Samba ignores a size it cannot parse and then reports the whole disk.
for TIME_MACHINE_MAX_SIZE in 200GB 1.5T 0G; do
    assert_start_fails $'tmtest=x\n' "invalid TIME_MACHINE_MAX_SIZE '$TIME_MACHINE_MAX_SIZE'"
done

echo "Time Machine integration test passed"
