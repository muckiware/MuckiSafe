#!/usr/bin/env bash
# Verifies the wiring of the optional Samba Time Machine service (static
# checks and rendered Compose files, no container needed).
set -euo pipefail

cd "$(dirname "$0")/.."

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_contains() {
    local file="$1"
    local pattern="$2"
    grep -Fq -- "$pattern" "$file" || fail "$file does not contain: $pattern"
}

# --- Image -------------------------------------------------------------------
dockerfile=docker/timemachine/Dockerfile
assert_contains "$dockerfile" 'FROM debian:bookworm-slim'
assert_contains "$dockerfile" 'samba-vfs-modules'
assert_contains "$dockerfile" 'smbclient'
# Paths are relative to the build context docker/timemachine.
assert_contains "$dockerfile" 'COPY smb.conf /etc/samba/smb.conf.tmpl'
assert_contains "$dockerfile" 'COPY entrypoint.sh /entrypoint.sh'
assert_contains "$dockerfile" 'EXPOSE 445'
assert_contains "$dockerfile" 'HEALTHCHECK'

# --- Samba configuration -----------------------------------------------------
smb_conf=docker/timemachine/smb.conf
assert_contains "$smb_conf" 'server min protocol = SMB2_10'
assert_contains "$smb_conf" 'security = user'
assert_contains "$smb_conf" 'map to guest = never'
assert_contains "$smb_conf" 'vfs objects = fruit streams_xattr'
assert_contains "$smb_conf" 'fruit:metadata = stream'
assert_contains "$smb_conf" 'fruit:time machine = yes'
assert_contains "$smb_conf" 'path = /shares/tm/%U'
assert_contains "$smb_conf" 'valid users = @tmusers'
assert_contains "$smb_conf" 'smb encrypt = required'
assert_contains "$smb_conf" 'log file = /dev/stdout'
assert_contains "$smb_conf" 'workgroup = @@WORKGROUP@@'
assert_contains "$smb_conf" 'netbios name = @@NETBIOS@@'
assert_contains "$smb_conf" 'fruit:time machine max size = @@MAX_SIZE@@'
assert_contains "$smb_conf" 'log level = @@LOG_LEVEL@@'

# --- Entrypoint --------------------------------------------------------------
entrypoint=docker/timemachine/entrypoint.sh
assert_contains "$entrypoint" 'groupadd -f tmusers'
assert_contains "$entrypoint" 'chmod 0755 /shares/tm'
assert_contains "$entrypoint" 'usermod -aG tmusers'
assert_contains "$entrypoint" 'smbpasswd -a -s'
assert_contains "$entrypoint" 'exec smbd --foreground --no-process-group --debug-stdout'
# Split at the first "=" only. Not "IFS='=' read -r user pass": that drops a
# single trailing "=" of the password (common in base64 strings).
assert_contains "$entrypoint" 'user=${line%%=*}'
assert_contains "$entrypoint" 'pass=${line#*=}'
for placeholder in WORKGROUP NETBIOS MAX_SIZE LOG_LEVEL; do
    assert_contains "$entrypoint" "s|@@${placeholder}@@|"
done
[ -x "$entrypoint" ] || fail "$entrypoint is not executable"
sh -n "$entrypoint" || fail "$entrypoint has a syntax error"

# --- Git ignore --------------------------------------------------------------
grep -Fxq 'timemachine-users.txt' .gitignore || fail ".gitignore lacks timemachine-users.txt"
grep -Fxq 'timemachine-data/' .gitignore || fail ".gitignore lacks timemachine-data/"

# --- Compose override --------------------------------------------------------
override=docker-compose.timemachine.yml
assert_contains "$override" '- "${TIME_MACHINE_PORT:-1445}:445"'
assert_contains "$override" ':/shares/tm'
assert_contains "$override" ':/run/secrets/tm_users:ro'
assert_contains "$override" 'no-new-privileges:true'

command -v jq >/dev/null || fail "jq is required"

export APP_URL=http://localhost APP_SECRET=x INSTANCE_ID=test DB_PASSWORD=x \
    DB_ROOT_PASSWORD=x MUWA_FACILITY_SECRET=x ADMIN_PASSWORD=x
# Shell variables win over --env-file and would hide the defaults.
unset "${!TIME_MACHINE_@}" SCHEDULER_TIMEZONE

base="$(docker compose --env-file /dev/null -f docker-compose.yml config --format json)"
config="$(docker compose --env-file /dev/null -f docker-compose.yml -f "$override" config --format json)"
q() { jq -e "$1" <<<"$config" >/dev/null; }

jq -e '.services | has("timemachine") | not' <<<"$base" >/dev/null \
    || fail "base Compose file contains the timemachine service"
q '.services | has("timemachine")' || fail "override lacks the timemachine service"
q '.services.timemachine.build.context | endswith("/docker/timemachine")' \
    || fail "timemachine: wrong build context"
q '.services.timemachine.image == "muckisafe-timemachine:local"' || fail "timemachine: wrong image"
q '.services.timemachine.ports | length == 1' || fail "timemachine: expected exactly one port"
q '.services.timemachine.ports[0] | .target == 445 and (.published | tostring) == "1445"' \
    || fail "timemachine: port is not 1445 -> 445"
q '.services.timemachine.volumes[] | select(.target == "/shares/tm" and (.read_only // false) == false)
    | .source | endswith("/timemachine-data")' || fail "timemachine: missing writable /shares/tm"
q '.services.timemachine.volumes[] | select(.target == "/run/secrets/tm_users" and .read_only == true)
    | .source | endswith("/timemachine-users.txt")' || fail "timemachine: missing read-only users file"
q '[.services[].volumes[]? | (.source // "") | select(endswith("docker.sock"))] | length == 0' \
    || fail "a service mounts the Docker socket"
q '.services.timemachine.cap_drop | index("ALL") != null' || fail "timemachine: cap_drop lacks ALL"
q '.services.timemachine.security_opt | index("no-new-privileges:true") != null' \
    || fail "timemachine: security_opt lacks no-new-privileges"
q '.services.timemachine.restart == "unless-stopped"' || fail "timemachine: wrong restart policy"
q '.services.timemachine | has("container_name") | not' || fail "timemachine: container_name is fixed"
q '.services.timemachine.environment == {
    TZ: "Europe/Berlin",
    TIME_MACHINE_WORKGROUP: "MUCKISAFE",
    TIME_MACHINE_NETBIOS: "muckisafe-timemachine",
    TIME_MACHINE_MAX_SIZE: "200G",
    TIME_MACHINE_LOG_LEVEL: "3",
    TIME_MACHINE_UID_BASE: "2000"
}' || fail "timemachine: wrong environment keys or defaults"
jq -e --argjson base "$base" '.services.app == $base.services.app
    and .services.scheduler == $base.services.scheduler' <<<"$config" >/dev/null \
    || fail "override changes app or scheduler"

# --- Environment template ----------------------------------------------------
for variable in PORT=1445 PATH=./timemachine-data USERS_FILE=./timemachine-users.txt \
    MAX_SIZE=200G WORKGROUP=MUCKISAFE NETBIOS=muckisafe-timemachine LOG_LEVEL=3 \
    UID_BASE=2000 IMAGE_TAG=local; do
    assert_contains .env.example "TIME_MACHINE_$variable"
done

# --- Documentation -----------------------------------------------------------
readme=docs/time-machine/README.md
[ -f "$readme" ] || fail "$readme is missing"
assert_contains "$readme" 'smb://<user>@<host>:<port>/timemachine'
assert_contains "$readme" 'Add Volume'
assert_contains "$readme" 'mac-fix-tm-keychain.sh'
assert_contains "$readme" 'tmutil startbackup'
assert_contains "$readme" 'N x'
assert_contains "$readme" 'power loss'
assert_contains "$readme" 'host system backup'
assert_contains "$readme" 'git checkout'
assert_contains "$readme" 'ss -ltnp'
# Recommended way: the setup template of the agent plugin stops the container.
assert_contains "$readme" 'Mucki Agent > Setups'
assert_contains "$readme" 'muckisafe-timemachine-1'
assert_contains "$readme" '0.11.0'
assert_contains "$readme" 'absolute host path'
# An aborted run leaves the container stopped; the reader needs the way back.
assert_contains "$readme" 'docker compose up -d timemachine'
if grep -Fq 'Stage 2 will stop' "$readme"; then
    fail "$readme still announces the container stop for stage 2"
fi

# "mucki-safe update" removes services that are not in COMPOSE_FILE.
for file in README.md "$readme"; do
    assert_contains "$file" '--remove-orphans'
    assert_contains "$file" 'COMPOSE_FILE=docker-compose.yml:docker-compose.override.yml:docker-compose.timemachine.yml'
done
# DOCKER-USER sees the container port 445, "--dport 1445" would never match.
assert_contains "$readme" '--ctorigdstport 1445'

keychain_script=docs/time-machine/mac-fix-tm-keychain.sh
[ -f "$keychain_script" ] || fail "$keychain_script is missing"
# backupd reads the password without a user session: System keychain plus an
# explicit grant for every program involved.
assert_contains "$keychain_script" '/Library/Keychains/System.keychain'
assert_contains "$keychain_script" '-T /System/Library/CoreServices/NetAuthAgent.app'
grep -Eq -- '-T /System/Library/CoreServices/TimeMachine/backupd$' "$keychain_script" \
    || fail "$keychain_script lacks the grant for backupd"
assert_contains "$keychain_script" '-T /System/Library/CoreServices/TimeMachine/backupd-helper'
assert_contains "$keychain_script" '-P "$TM_PORT"'
# Example values as in the README, never those of a real installation.
assert_contains "$keychain_script" 'TM_HOST="${TM_HOST:-192.168.1.10}"'
assert_contains "$keychain_script" 'TM_USER="${TM_USER:-macuser}"'
sh -n "$keychain_script" || fail "$keychain_script has a syntax error"

echo "Time Machine wiring tests passed"
