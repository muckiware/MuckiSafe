#!/usr/bin/env bash
# Verifies the host-system-backup defaults of docker-compose.yml for app and
# scheduler (renders the base file only, no override).
set -euo pipefail

cd "$(dirname "$0")/.."

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

command -v jq >/dev/null || fail "jq is required"

export APP_URL=http://localhost APP_SECRET=x INSTANCE_ID=test DB_PASSWORD=x \
    DB_ROOT_PASSWORD=x MUWA_FACILITY_SECRET=x ADMIN_PASSWORD=x

config="$(docker compose --env-file /dev/null -f docker-compose.yml config --format json)"

for svc in app scheduler; do
    q() { jq -e --arg s "$svc" "$1" <<<"$config" >/dev/null; }

    q '.services[$s].volumes[] | select(.source == "/" and .target == "/host" and .read_only == true)' \
        || fail "$svc: missing read-only bind / -> /host"
    q '.services[$s].volumes[] | select(.target == "/host" and (.bind.recursive // "") != "")' \
        && fail "$svc: /host bind must not set bind.recursive (breaks older Compose/Engine)"
    q '.services[$s].volumes[] | select(.type == "tmpfs" and .target == "/host/run")' \
        || fail "$svc: missing tmpfs over /host/run (masks the Docker/containerd sockets)"
    q '.services[$s].volumes | (map(.target) | index("/host")) < (map(.target) | index("/host/run"))' \
        || fail "$svc: tmpfs /host/run must come after the /host bind"
    q '.services[$s].volumes[] | select(.target == "/var/backups/muckisafe")' \
        || fail "$svc: missing /var/backups/muckisafe mount"
    q '.services[$s].volumes[] | select(.target == "/var/restores/muckisafe")' \
        || fail "$svc: missing /var/restores/muckisafe mount"
    q '.services[$s].cap_add // [] | index("DAC_READ_SEARCH") != null' \
        || fail "$svc: cap_add lacks DAC_READ_SEARCH"
    q '(.services[$s].security_opt // []) | map(select(test("no-new-privileges"))) | length == 0' \
        || fail "$svc: security_opt contains no-new-privileges"
    echo "PASS: $svc"
done
