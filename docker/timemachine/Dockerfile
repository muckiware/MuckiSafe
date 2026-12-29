# Time Machine target for macOS: Samba with vfs_fruit. Separate image (Samba is
# GPLv3), never part of the app image.
FROM debian:bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends samba samba-vfs-modules smbclient attr procps \
 && rm -rf /var/lib/apt/lists/*

COPY smb.conf /etc/samba/smb.conf.tmpl
COPY entrypoint.sh /entrypoint.sh
RUN chmod 0755 /entrypoint.sh && mkdir -p /shares/tm

EXPOSE 445
HEALTHCHECK --interval=30s --timeout=5s --retries=3 CMD smbclient -N -L 127.0.0.1 >/dev/null 2>&1 || exit 1
ENTRYPOINT ["/entrypoint.sh"]
