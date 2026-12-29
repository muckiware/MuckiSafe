#!/usr/bin/env bash
# Verifies "mucki-safe install|update --with-time-machine" with stubs for curl,
# docker, id and uname: no network, no root, no container.
set -euo pipefail

cd "$(dirname "$0")/.."
readonly REPO="$PWD"
readonly OVERRIDE=docker-compose.timemachine.yml
unset COMPOSE_FILE COMPOSE_PATH_SEPARATOR SUDO_UID SUDO_GID MUCKISAFE_REF GITHUB_TOKEN "${!TIME_MACHINE_@}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
    echo "FAIL: $*" >&2
    [ ! -f "$tmp/output" ] || sed 's/^/    /' "$tmp/output" >&2
    exit 1
}

# --- Stubs -------------------------------------------------------------------
mkdir "$tmp/bin"
export REPO STUB_LOG="$tmp/docker.log"

cat > "$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Serves the stack files from the working tree instead of GitHub.
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift ;;
        https://*) url="$1" ;;
    esac
    shift
done
name="${url#https://raw.githubusercontent.com/muckiware/MuckiSafe/*/}"
[ "$name" != "${STUB_MISSING:-}" ] || exit 22
if [ "$name" = .env.example ]; then
    printf 'APP_SECRET=\nHTTP_PORT=8080\n' > "$out"
else
    cat "$REPO/$name" > "$out"
fi
STUB

cat > "$tmp/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "COMPOSE_FILE=${COMPOSE_FILE:-} docker $*" >> "$STUB_LOG"
STUB
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
# Not Linux: skips the host agent and the root-owned wakeup directory.
printf '#!/bin/sh\necho Darwin\n' > "$tmp/bin/uname"
chmod +x "$tmp/bin/"*

# --- Helpers -----------------------------------------------------------------
new_stack() {
    stack="$tmp/$1"
    mkdir "$stack"
    : > "$STUB_LOG"
}

# A stack that was installed without Time Machine.
existing_stack() {
    new_stack "$1"
    cp docker-compose.yml docker-compose.override.yml "$stack/"
    printf '%s=x\n' APP_URL APP_SECRET INSTANCE_ID DB_PASSWORD DB_ROOT_PASSWORD \
        MUWA_FACILITY_SECRET ADMIN_PASSWORD MUWA_AGENT_ENCRYPTION_KEYRING > "$stack/.env"
}

run() {
    PATH="$tmp/bin:$PATH" MUCKISAFE_DIR="$stack" MUCKISAFE_DOWNLOAD_DIR="$tmp" \
        ./mucki-safe "$@" --yes > "$tmp/output" 2>&1
}

compose_file() { sed -n 's/^COMPOSE_FILE=//p' "$stack/.env"; }
assert_compose_file() { [ "$(compose_file)" = "$1" ] || fail "COMPOSE_FILE is '$(compose_file)', expected '$1'"; }
assert_output() { grep -Fq -- "$1" "$tmp/output" || fail "output lacks: $1"; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

assert_files() {
    local file
    for file in "$OVERRIDE" docker/timemachine/Dockerfile docker/timemachine/smb.conf docker/timemachine/entrypoint.sh; do
        cmp -s "$file" "$stack/$file" || fail "$file was not delivered"
    done
    [ "$(mode "$stack/docker/timemachine/entrypoint.sh")" = 755 ] || fail "entrypoint.sh is not 0755"
    [ -z "$(find "$stack" -name '.*.??????' -type f)" ] || fail "temporary files left behind"
}

# --- Tests -------------------------------------------------------------------
new_stack install-plain
run install || fail "install failed"
[ ! -e "$stack/$OVERRIDE" ] && [ ! -e "$stack/docker" ] || fail "install without the option delivers Time Machine"
assert_compose_file ""
echo "PASS: without the option nothing changes"

new_stack install
run install --with-time-machine || fail "install failed"
assert_files
assert_compose_file "docker-compose.yml:docker-compose.override.yml:$OVERRIDE"
[ "$(mode "$stack/timemachine-users.txt")" = 600 ] || fail "users file is not 0600"
! grep -Evq '^(#|$)' "$stack/timemachine-users.txt" || fail "users file contains an account"
assert_output TIME_MACHINE_PATH
assert_output timemachine-users.txt
echo "PASS: install delivers files, users file and COMPOSE_FILE"

existing_stack update
run update --with-time-machine || fail "update failed"
assert_files
assert_compose_file "docker-compose.yml:docker-compose.override.yml:$OVERRIDE"
grep -Eq 'docker compose up .*--scale timemachine=0' "$STUB_LOG" || fail "starts without accounts (restart loop)"
echo "PASS: update enables Time Machine but does not start it without accounts"

printf 'anna=secret' >> "$stack/timemachine-users.txt"
echo '# mine' >> "$stack/$OVERRIDE"
echo outdated > "$stack/docker/timemachine/smb.conf"
: > "$STUB_LOG"
run update --with-time-machine || fail "second update failed"
assert_compose_file "docker-compose.yml:docker-compose.override.yml:$OVERRIDE"
grep -Fxq 'anna=secret' "$stack/timemachine-users.txt" || fail "users file was changed"
grep -Fxq '# mine' "$stack/$OVERRIDE" || fail "override was overwritten"
cmp -s docker/timemachine/smb.conf "$stack/docker/timemachine/smb.conf" || fail "image files were not refreshed"
grep -q 'docker compose up' "$STUB_LOG" || fail "stack was not started"
! grep -q -- '--scale' "$STUB_LOG" || fail "service is held back although an account exists"
echo "PASS: repeated update keeps settings and refreshes the image files"

existing_stack ssh
echo 'COMPOSE_FILE="docker-compose.yml:docker-compose.ssh.yml" # with SSH' >> "$stack/.env"
run update --with-time-machine || fail "update failed"
assert_compose_file "docker-compose.yml:docker-compose.ssh.yml:$OVERRIDE"
echo "PASS: existing COMPOSE_FILE entries are kept"

existing_stack separator
printf 'COMPOSE_PATH_SEPARATOR=;\nCOMPOSE_FILE=docker-compose.yml;./%s\n' "$OVERRIDE" >> "$stack/.env"
run update --with-time-machine || fail "update failed"
assert_compose_file "docker-compose.yml;./$OVERRIDE"
echo "PASS: an existing entry is recognized"

existing_stack shell
COMPOSE_FILE=docker-compose.yml run update --with-time-machine || fail "update failed"
grep -Fq "COMPOSE_FILE=docker-compose.yml:$OVERRIDE docker compose up" "$STUB_LOG" \
    || fail "COMPOSE_FILE of the shell hides the service"
assert_output "COMPOSE_FILE is set in the shell"
echo "PASS: COMPOSE_FILE of the shell is extended"

existing_stack users-path
echo 'TIME_MACHINE_USERS_FILE=./accounts.txt' >> "$stack/.env"
run update --with-time-machine || fail "update failed"
[ -f "$stack/accounts.txt" ] && [ ! -e "$stack/timemachine-users.txt" ] || fail "TIME_MACHINE_USERS_FILE ignored"
echo "PASS: TIME_MACHINE_USERS_FILE is honored"

existing_stack users-directory
mkdir "$stack/timemachine-users.txt"
! run update --with-time-machine || fail "accepts a directory as users file"
assert_output "is a directory"
echo "PASS: a directory in place of the users file is reported"

existing_stack checkout
mkdir -p "$stack/.git" "$stack/docker/timemachine"
echo local > "$stack/docker/timemachine/smb.conf"
run update --with-time-machine || fail "update failed"
grep -Fxq local "$stack/docker/timemachine/smb.conf" || fail "overwrites files of a git checkout"
echo "PASS: files of a git checkout are kept"

existing_stack download-error
! STUB_MISSING=docker/timemachine/smb.conf run update --with-time-machine || fail "ignores a failed download"
assert_compose_file ""
! grep -q 'compose up' "$STUB_LOG" || fail "updates the stack after a failed download"
echo "PASS: a failed download changes neither .env nor the stack"

existing_stack skip-stack
! run update --with-time-machine --skip-stack || fail "accepts --skip-stack"
assert_output "--with-time-machine"
echo "PASS: --skip-stack is rejected"

./mucki-safe help | grep -q -- '--with-time-machine' || fail "help lacks the option"
echo "mucki-safe Time Machine tests passed"
