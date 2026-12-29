#!/usr/bin/env bash
# Verifies the wiring of the optional Samba Time Machine service (static
# checks, no container needed).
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

echo "Time Machine wiring tests passed"
