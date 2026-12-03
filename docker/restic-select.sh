#!/bin/sh
# Starts restic with CAP_DAC_READ_SEARCH (file capability on restic-host) only
# when the container's bounding set contains it; otherwise the capability-free
# binary is used, since an exec of a file capability outside the bounding set
# fails with EPERM.
bnd="$(awk '/^CapBnd:/ { print $2 }' /proc/self/status 2>/dev/null)"
if [ -n "$bnd" ] && [ $(( 0x$bnd & 4 )) -ne 0 ]; then
    exec /usr/lib/muckisafe/restic-host "$@"
fi
exec /usr/lib/muckisafe/restic "$@"
