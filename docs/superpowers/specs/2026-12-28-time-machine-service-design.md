# Time Machine targets in the MuckiSafe stack — Stage 1: the `timemachine` service

Status: approved by Torsten Freyda on 2026-12-28; restore procedure added on 2026-12-29 at his request · Date: 2026-12-28 · Author: Henry (Hermes Agent) with Torsten Freyda

## Intent

Mac owners should back up their Macs with the built-in macOS Time Machine UI onto the
server that already runs MuckiSafe, and MuckiSafe should keep protecting those backups like
everything else it protects (a restic repository with the usual mirror and retention
policies). Until now Macs could only be backed up by the host agent walking their files;
Time Machine gives them the native "enter Time Machine, restore a file or the whole Mac"
experience, which is what Torsten wants for his own Mac first, for family Macs next, and as
a product feature at the end.

Stage 1 delivers the smallest complete slice: a Samba service that ships with the stack,
a documented way to point a MuckiSafe backup at its folder, and the Mac-side steps. Stage 2
(management in the Facility admin, agent quiescing, a macOS agent) follows in separate
plans.

## What is already proven (PoC, December 2026)

- macOS 27 mounts the share over SMB 3.1.1 without any AFP client; `vfs_fruit` advertises
  Time Machine support over SMB3 (no `com.apple.timemachine.supported` xattr needed).
- `fruit:time machine max size` caps the size the Mac reports; `smb encrypt = required`
  forces AES-128-GCM even when the client asks for no encryption.
- A non-default host port works end to end (the reference host runs its own Samba on
  445/139, so the PoC used 1445). Registration on the Mac works only through the Finder
  mount plus the Time Machine GUI (`tmutil setdestination` drops the port from a URL and
  fails with error 80 against whatever listens on 445).
- backupd needs the SMB password in the **System** keychain with `-T` grants for the
  Time Machine processes (`mac-fix-tm-keychain.sh`).
- restic 0.18 skips holes in sparse files: a sparsebundle costs only its used bands.
- On the real server the first backup copied 12.7 GB in 2.5 minutes (~65 MB/s, encrypted).

## Goals

1. `docker compose -f docker-compose.yml -f docker-compose.timemachine.yml up -d` starts a
   working Time Machine target next to `app`, `scheduler`, `db`.
2. One Samba account and one private folder per Mac, each with a size cap; credentials
   come from a file the operator maintains.
3. The target folder can be backed up by the existing **host system backup** (agent plugin
   "Systemsicherung") without any new mount, capability or Facility code: the folder is a
   host path reached through the read-only `/host` mount, readable by the capability-wrapped
   `restic-host` binary regardless of the Samba users' ownership and modes.
4. A Mac owner can register the target from a README without Henry: host prerequisites
   (disk, firewall), Finder mount with port, Time Machine GUI, keychain script.
5. The service is covered by shell tests in `tests/` in the style of the existing ones.
6. An operator can bring a sparsebundle back from a restic snapshot with a step-by-step
   procedure that has been carried out once for real.

## Non-goals (Stage 2 and later, separate plans)

- Facility entity, admin UI, Setup template, per-target passwords managed in MuckiSafe.
- Stopping the Samba container during a restic run through the host agent
  (`docker.container.control`); Stage 1 documents the consistency caveat instead.
- A macOS build of the host agent (`tmutil` status in the admin), Bonjour/mDNS advertising.
- Publishing the service image from CI; multi-arch builds.

## Anti-goals (would make Stage 1 a failure even if it works)

- Giving any container the Docker socket or `docker exec` rights for the service.
- Running Samba on the host or touching a host's existing Samba configuration.
- AFP/Netatalk, SMB1, guest access, or weakening encryption to "make it connect".
- Any write path from `app` or `scheduler` into the Time Machine data.
- Committing credentials (the users file) to the repository.

## Source artifacts (copy, then parameterize — do not re-create from scratch)

- PoC kit on Torsten's Mac: `~/shopdev/timemachine-poc/` — `Dockerfile`, `smb.conf`,
  `entrypoint.sh`, `mac-fix-tm-keychain.sh` (the System keychain script with the `-T` grants
  for `NetAuthAgent`, `NetAuthSysAgent`, `writeconfig.xpc`, `backupd`, `backupd-helper`;
  it deletes earlier entries for the same host and account first, then adds one entry
  without and one with the port), `README.md` with the Mac steps, `sparse-test.sh`.
- The same keychain script in its current form (port 1445 default) was copied to
  `~/Desktop/mac-fix-tm-keychain.sh` on 2026-12-28.
- Deltas applied on the server on 2026-12-28 that the PoC kit lacks and the builder must
  carry over: the entrypoint runs `chmod 0755 /shares/tm` after `groupadd` (a 0700
  bind-mount root made every file operation fail with `NT_STATUS_ACCESS_DENIED`); the
  uid base for Samba users; placeholder substitution for workgroup, netbios name, max
  size and log level.
- Proven in-container test recipe (from the server start script): `smbclient
  //127.0.0.1/timemachine -U "<user>%<password>" -c "put /etc/hostname .write-test; ls;
  del .write-test"` must print `putting file`, the listing and `<n> blocks of size 1024.
  <n> blocks available` with no `NT_STATUS` line; `<n>` equals the configured cap in KiB.
  A wrong password yields `NT_STATUS_LOGON_FAILURE` and a line in the container log at
  log level 3. `smbstatus` (inside the container while a session is open) lists the cipher.
- Port check on the host before start: `ss -ltnpH | awk '{print $4}' | grep -E
  "[:.]<port>$"` finds a listener; the service's own published port appears in `docker ps
  --format '{{.Ports}}'` as `0.0.0.0:<port>->445/tcp, [::]:<port>->445/tcp`.

## Constraints

- The distribution repository carries the whole Docker layer; the app image is built from
  `docker/Dockerfile` and published as `ghcr.io/muckiware/muckisafe`. Optional features are
  shipped as Compose overrides (`docker-compose.ssh.yml` is the precedent).
- `scheduler` and `app` already mount the host root read-only at `/host` plus
  `cap_add: DAC_READ_SEARCH`; the scheduler runs as `www-data` (uid 33). Nothing else may be
  mounted into them for Stage 1.
- Samba is GPLv3: it lives in its own image built from the distribution repo, never in the
  app image.
- The host port must be configurable; 445 is taken wherever the host runs Samba.
- The operator decides the data location (a separate disk on the reference host); the
  service only takes a host path.

## Approaches considered

1. **Separate Compose override with a dedicated Samba container (chosen).** Follows the SSH
   override pattern; the app image stays unchanged; the port, data path and users are
   environment-driven; the container can be hardened independently. Trade-off: another image
   to build on the host (Stage 1 builds it locally from the checkout).
2. **Samba inside the app image / same container.** Rejected: bloats the app image with a
   GPLv3 server, couples Time Machine to app releases, and port conflicts would hit the
   app container.
3. **Reuse the host's native Samba.** Rejected: ties the product to the host, the host
   configuration belongs to the operator, and many hosts have no Samba at all.

## Design

### Files (all under the repository root)

- `docker/timemachine/Dockerfile` — `debian:bookworm-slim` + `samba samba-vfs-modules
  smbclient attr`; copies `smb.conf` and `entrypoint.sh`; `EXPOSE 445`; healthcheck
  `smbclient -N -L 127.0.0.1`.
- `docker/timemachine/smb.conf` — the PoC configuration, values that vary via
  `@@PLACEHOLDERS@@` substituted by the entrypoint: `workgroup`, `netbios name`,
  `fruit:time machine max size`, `log level`. Fixed and not configurable: `server min
  protocol = SMB2_10`, `security = user`, `map to guest = never`, `vfs objects = fruit
  streams_xattr`, `fruit:metadata = stream`, `fruit:time machine = yes`, share
  `[timemachine]` with `path = /shares/tm/%U`, `valid users = @tmusers`, `read only = no`,
  `smb encrypt = required`, `log file = /dev/stdout`.
- `docker/timemachine/entrypoint.sh` — creates group `tmusers`; `chmod 0755 /shares/tm`
  (the bind-mount root must be traversable, or every file operation fails with
  `NT_STATUS_ACCESS_DENIED` even though the user folder is correct); per `user=password`
  line: `useradd` with uid from a configurable base (default 2000, so host UIDs such as
  1000 are not mimicked), `usermod -aG tmusers`, `mkdir`/`chown`/`chmod 0700` of
  `/shares/tm/<user>`, `smbpasswd -a -s`; then `exec smbd --foreground --no-process-group
  --debug-stdout`. Empty lines and `#` comments are skipped; the script fails when the
  users file is missing or has no valid line.
- `docker-compose.timemachine.yml` — override adding service `timemachine`:
  `build: ./docker/timemachine` with `image: muckisafe-timemachine:${TIME_MACHINE_IMAGE_TAG:-local}`,
  `container_name` left to compose (no fixed name), `restart: unless-stopped`,
  `ports: ["${TIME_MACHINE_PORT:-1445}:445"]` (binds all host addresses; the operator
  restricts access with the firewall), volumes `${TIME_MACHINE_PATH:-./timemachine-data}:/shares/tm`
  and `${TIME_MACHINE_USERS_FILE:-./timemachine-users.txt}:/run/secrets/tm_users:ro`,
  environment `TZ`, `TIME_MACHINE_WORKGROUP` (default `MUCKISAFE`), `TIME_MACHINE_NETBIOS`
  (default `muckisafe-timemachine`), `TIME_MACHINE_MAX_SIZE` (default `200G`),
  `TIME_MACHINE_LOG_LEVEL` (default `3`), `TIME_MACHINE_UID_BASE` (default `2000`);
  hardening: `cap_drop: ALL` plus the minimal `cap_add` set that still passes the
  integration test (expected: `CHOWN, DAC_OVERRIDE, FOWNER, SETUID, SETGID, SETFCAP`;
  the builder verifies each), `security_opt: ["no-new-privileges:true"]`, no
  `docker.sock`, `read_only` root filesystem with tmpfs for `/run` and `/var/lib/samba`
  if the write test passes (otherwise documented why not).
- `.env.example` — the new variables with one-line comments each; `COMPOSE_FILE` note.
- `.gitignore` — `timemachine-users.txt`, `timemachine-data/`.
- `docs/time-machine/README.md` — purpose → host detour → flow → files → installation →
  test → wiring → behavior (kit README pattern), including the Mac steps and the keychain
  script `docs/time-machine/mac-fix-tm-keychain.sh` (defaults: host `192.168.10.11`, user
  `torsten`, port `1445` → documented as "edit the three variables at the top").
- `README.md` — a section "Time Machine targets (optional)" after "SSH access": what it
  is, the override command, the three variables, link to `docs/time-machine/README.md`,
  and the host-system-backup wiring.
- `tests/timemachine-compose-test.sh` — renders `docker compose -f docker-compose.yml -f
  docker-compose.timemachine.yml config --format json` with a temp env and asserts: the
  service exists; port mapping `TIME_MACHINE_PORT:445`; the two binds and their
  `read_only` flags; no `/var/run/docker.sock` in any volume; `cap_drop` contains `ALL`;
  the environment keys and defaults; `restart` policy. Also asserts the base file without
  the override has **no** `timemachine` service.
- `tests/timemachine-integration-test.sh` — with Docker available: builds the image,
  starts the service with a generated test users file and a temp data dir, waits for
  `healthy`, then asserts: `testparm -s` shows `fruit:time machine = yes`,
  `smb encrypt = required`, the configured max size and path; `pdbedit -L` lists the test
  user; `smbclient` from inside the container writes, lists and deletes a file as the test
  user; the reported `blocks available` equals the configured cap
  (`cap_bytes / 1024`, within rounding); `smbstatus` shows the session cipher
  `AES-128-GCM` (or `GCM-256`); the user folder is `0700` and the mount root `0755`; a
  wrong password is rejected (`NT_STATUS_LOGON_FAILURE`) and appears in the container log
  (log level 3); an empty users file makes the container exit non-zero.

### How a Mac is attached (documented, not automated)

1. Host: data folder on the chosen disk, `timemachine-users.txt` with `macuser=password`
   lines (mode 0600), firewall rule from the Mac's network to the host port, override
   started.
2. Mac: Finder `Cmd+K` → `smb://macuser@<host>:<port>/timemachine` → System Settings →
   Time Machine → Add Volume → `timemachine` → password; then the keychain script; then
   `tmutil startbackup`. Exclusions: the Mac's total must fit the cap.
3. Restore: see "Restore" below.

### Restore (documented, not automated)

**Case A - the sparsebundle on the server is intact.** The Mac restores directly with Time
Machine (single files) or Migration Assistant (whole Mac). MuckiSafe is not involved.

**Case B - the sparsebundle is lost, damaged or too new.** The operator brings it back from
a restic snapshot **on the host, as root**. The MuckiSafe admin restore is unsuitable: it
runs as `www-data` (uid 33), loses the Samba user's ownership and cannot write to the Time
Machine folder (anti-goal: no write path from `app`/`scheduler`).

1. Turn off automatic backups on every Mac that uses the target and wait for a running
   backup to end; then stop the `timemachine` container (this disconnects all Macs) and
   pause the schedule of the backup set.
2. Pick the snapshot. Paths in it start with `/host` followed by the host path of
   `TIME_MACHINE_PATH`. Prefer a snapshot taken while no Mac was backing up.
3. Restore only the affected user's folder into a staging folder on the **same filesystem**
   as `TIME_MACHINE_PATH` but outside it, with `--sparse` so holes stay holes.
4. Move the current sparsebundle aside (outside `TIME_MACHINE_PATH`), never overwrite or
   merge it: a mix of old and new bands is a corrupt image.
5. Move the restored sparsebundle into the user's folder and set its ownership recursively
   from that folder. Uids follow the line order of the users file, so the numeric owner in
   an old snapshot can be wrong, and the entrypoint corrects only the folder itself.
6. Start the container; on the Mac check the backup list, restore one file, then turn
   automatic backups on again. Delete the old copy and the staging folder only after that.

The disk needs room for the current and the restored sparsebundle at the same time. The
host needs restic 0.15 or newer (`restore --sparse`).

Not proven by the PoC, therefore covered by the restore drill (plan, Task 5): that macOS
accepts a sparsebundle restored from restic, and whether macOS Recovery can reach the share
on a non-default port. Until the drill has shown the latter, the README names Migration
Assistant as the way to restore a whole Mac.

### Wiring into MuckiSafe backups

The target folder is backed up by the existing host system backup: add the host path of
`TIME_MACHINE_PATH` as a further host path of a backup set. Recommended: a **dedicated
backup set** with its own repository, because the sparsebundle changes hourly and is
large; schedule it when the Macs are idle (nightly). Reading works through the
capability-wrapped `restic-host` regardless of ownership; the sparse holes are skipped by
restic. Stage 1 does not stop the Samba container during the run; the README states that a
restic snapshot taken while a Mac is mid-backup is equivalent to a power loss at that
moment for the restored image, and that Stage 2 adds the agent-based stop.

### Consistency with the running container

Changing the users file or `.env` requires `docker compose ... up -d --force-recreate
timemachine` (the users are created at start); this is documented. The Samba password of
a user equals the plain text in the file; the file is read-only inside the container.

## Decisions made in this document (the builder does not revisit them)

- Override file over profiles or env toggles: matches the SSH precedent and keeps the base
  compose file untouched.
- Local image build in Stage 1; CI publishing is Stage 2.
- Default port 1445 (not 445) with a comment explaining why.
- Plain-text users file on the host, 0600, git-ignored; one account per Mac.
- uid base 2000 for Samba users.
- Backup through the existing host system backup instead of new mounts in `app`/`scheduler`.
- One size cap for the whole stack in Stage 1 (`fruit:time machine max size` is a
  per-share setting and Stage 1 has one share); the README states that every Mac sees the
  full cap, so the disk must hold the worst case of N × cap for N Macs. Per-Mac caps are
  Stage 2 (per-target shares generated from the Facility entity).
- Default cap `200G` in `.env.example` with a comment; the operator must raise or lower it
  to the disk.
- `docs/time-machine/` ships the Mac keychain script only; the host-side checks (port
  listener, Samba packages on the host) are two documented one-liners, not scripts.
- Installations made with the `mucki-safe` installer (which downloads only
  `docker-compose.yml`, `docker-compose.override.yml` and `.env.example`) are **not**
  served by Stage 1; the README documents the git-checkout/manual-download path. Extending
  the installer stays unchanged (Torsten's decision of 2026-12-28); the installer learns the
  feature when Stage 2 publishes the image from CI.

- Restore from restic is a documented host procedure as root, not a MuckiSafe function;
  new Macs are appended at the end of the users file so existing uids stay stable.

## Left to the builder

- Exact capability set and whether `read_only` works with Samba's runtime files.
- Test naming and helper duplication versus the existing `tests/*.sh`.
- README wording; German or English for the Mac-side script comments (repo docs are English).

## Decided by Torsten on 2026-12-28

- The `mucki-safe` installer stays unchanged in Stage 1: the feature is for git-checkout
  installations; the README documents how to get the override file and the build context
  onto a host. Extending the installer is part of Stage 2 (together with the CI-published
  image, when only the override file needs downloading).
