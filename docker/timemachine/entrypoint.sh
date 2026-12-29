#!/bin/sh
# Creates one Samba user with a private target folder per "user=password" line
# of the users file, renders smb.conf and starts smbd.
set -eu

users_file="${TM_USERS_FILE:-/run/secrets/tm_users}"
uid_base="${TIME_MACHINE_UID_BASE:-2000}"
max_size="${TIME_MACHINE_MAX_SIZE:-200G}"
cr="$(printf '\r')"

# Samba ignores a size it cannot parse (200GB, 1.5T) and then reports the whole
# disk to the Mac, without any warning.
if ! printf '%s\n' "$max_size" | grep -Eq '^[1-9][0-9]*[KMGT]$'; then
    echo "timemachine: invalid TIME_MACHINE_MAX_SIZE '$max_size', use a whole number and K, M, G or T, e.g. 200G" >&2
    exit 1
fi

# Prints the uid for a new account. An existing folder keeps its owner, so that
# a Mac can still write to its backups after lines were removed or reordered.
# Otherwise the first uid from the base that no account and no folder uses.
pick_uid() {
    owners="$(stat -c %u /shares/tm/*/ 2>/dev/null || true)"
    if [ -d "/shares/tm/$1" ]; then
        owner="$(stat -c %u "/shares/tm/$1")"
        if [ "$owner" -ge "$uid_base" ] && ! getent passwd "$owner" >/dev/null; then
            echo "$owner"
            return
        fi
    fi
    free="$uid_base"
    while getent passwd "$free" >/dev/null || printf '%s\n' "$owners" | grep -qx "$free"; do
        free=$((free + 1))
    done
    echo "$free"
}

groupadd -f tmusers
# The mount root must be traversable, otherwise every file operation fails with
# NT_STATUS_ACCESS_DENIED although the user folder itself is correct.
chmod 0755 /shares/tm

if [ ! -r "$users_file" ]; then
    echo "timemachine: users file missing or empty" >&2
    exit 1
fi

line_no=0
user_count=0
# "|| [ -n ... ]" keeps a last line without a trailing newline.
while IFS= read -r line || [ -n "$line" ]; do
    line_no=$((line_no + 1))
    line=${line%"$cr"}
    case "$line" in
        '' | \#*) continue ;;
    esac

    # Split at the first "=" only; the password may contain or end with "=".
    # Without any "=" the user is the whole line and the password is empty.
    user=${line%%=*}
    pass=''
    case "$line" in
        *=*) pass=${line#*=} ;;
    esac
    if [ -z "$pass" ] || ! printf '%s\n' "$user" | grep -Eq '^[a-z][a-z0-9_-]{0,31}$'; then
        echo "timemachine: invalid line $line_no in users file" >&2
        exit 1
    fi

    # Users already exist when the container is restarted, not recreated. Any
    # other existing account (root, backup, ...) belongs to the image.
    if ! id "$user" >/dev/null 2>&1; then
        useradd --no-create-home --shell /usr/sbin/nologin -u "$(pick_uid "$user")" "$user"
    elif ! id -nG "$user" | grep -qw tmusers; then
        echo "timemachine: line $line_no in users file: '$user' is a system account, use another name" >&2
        exit 1
    fi
    usermod -aG tmusers "$user"
    mkdir -p "/shares/tm/$user"
    chown "$user:tmusers" "/shares/tm/$user"
    chmod 0700 "/shares/tm/$user"
    # Samba no longer needs the xattr com.apple.timemachine.supported: the Time
    # Machine capability is reported through the SMB3 volume capabilities.
    printf '%s\n%s\n' "$pass" "$pass" | smbpasswd -a -s "$user" >/dev/null
    user_count=$((user_count + 1))
    echo "timemachine: target ready: /shares/tm/$user"
done < "$users_file"

if [ "$user_count" -eq 0 ]; then
    echo "timemachine: users file missing or empty" >&2
    exit 1
fi

sed -e "s|@@WORKGROUP@@|${TIME_MACHINE_WORKGROUP:-MUCKISAFE}|" \
    -e "s|@@NETBIOS@@|${TIME_MACHINE_NETBIOS:-muckisafe-timemachine}|" \
    -e "s|@@MAX_SIZE@@|$max_size|" \
    -e "s|@@LOG_LEVEL@@|${TIME_MACHINE_LOG_LEVEL:-3}|" \
    /etc/samba/smb.conf.tmpl > /etc/samba/smb.conf

exec smbd --foreground --no-process-group --debug-stdout
