# Time Machine targets - back up Macs to the MuckiSafe host

The optional service `timemachine` turns the MuckiSafe host into a network
target for the Time Machine built into macOS. Mac owners use the normal Time
Machine interface, including restoring single files or a whole Mac. MuckiSafe
then protects the target folder like any other host folder: with a restic
repository, retention and mirrors.

- **One account and one private folder per Mac.** No guest access.
- **Always encrypted.** The share refuses unencrypted connections; there is no
  AFP and no SMB1.
- **A size cap per Mac**, so that Time Machine does not fill the disk.
- **Its own container.** `app` and `scheduler` stay unchanged, and no container
  gets the Docker socket.

## What has to happen on the host

The container cannot prepare its own surroundings. Three things are up to you:

**1. Disk.** Mount the disk for the backups permanently (`/etc/fstab`) and create
a folder on it. This folder becomes `TIME_MACHINE_PATH`:

```bash
findmnt -T /mnt/backup          # must show the backup disk, not the system disk
sudo mkdir -p /mnt/backup/timemachine
df -h /mnt/backup
```

The file system must support extended attributes (ext4, XFS and Btrfs do). If the
disk is not mounted when the container starts, the backups land on the system
disk.

**2. Port.** The default is `1445` and not the SMB port 445, because 445 is
already taken on every host that runs its own Samba. Check that the port is free
(replace `1445` if you use another one):

```bash
sudo ss -ltnp | grep -E ':1445\s'     # no output = free
```

Once the service runs, the same command shows Docker listening on that port.

**3. Firewall.** Allow TCP from the Mac's network to the host port (`1445`), and
only from there. The service listens on all addresses of the host. Note that
Docker publishes ports past `ufw`: a `ufw` rule does not restrict this port. Use
the firewall between the networks, or the `DOCKER-USER` chain on the host. In
that chain the port is already translated to 445, so `--dport 1445` never matches;
match the original port with `-m conntrack --ctorigdstport 1445`. If the host has
IPv6, add the same rule with `ip6tables`.

## Flow

```
+------------ Mac -------------+
| Time Machine (backupd)       |
|   password: System keychain  |
+--------------+---------------+
               | SMB 3, encrypted, host port 1445
+--------------v--------------- Docker host ------------------+
| container timemachine (Samba, port 445 inside)              |
|   /shares/tm/<user>                                         |
|        | bind mount                                         |
|   TIME_MACHINE_PATH/<user>/<Mac name>.sparsebundle          |
|        | read-only through /host                            |
| container scheduler (restic)                                |
|   -> restic repository -> mirrors                           |
+-------------------------------------------------------------+
```

## Files

| File | Purpose |
|---|---|
| `docker-compose.timemachine.yml` | Compose override with the service |
| `docker/timemachine/` | Image: `Dockerfile`, `smb.conf`, `entrypoint.sh` |
| `timemachine-users.txt` | Accounts; you create it on the host, never commit it |
| `docs/time-machine/mac-fix-tm-keychain.sh` | Runs **on the Mac**: stores the password where Time Machine finds it |

## Installation (on the Docker host)

**Installed with `mucki-safe`?** Run this in the stack directory; for a new
installation use `install` instead of `update`:

```bash
./mucki-safe update --with-time-machine
```

If the script answers `Unknown argument`, it is older than this option: download
it again as shown in the [Quick start](../../README.md#quick-start).

The option

- downloads `docker-compose.timemachine.yml` (an existing one is kept) and
  `docker/timemachine/`,
- creates an empty users file with mode `0600`, if there is none,
- adds the override to `COMPOSE_FILE` in `.env` and keeps your other entries.

`update` also updates the host agent and the stack as usual. The Time Machine
service itself is not started as long as the users file has no account. Continue
with the accounts in step 1 and the variables in step 2, then start the service:

```bash
docker compose up -d --build --force-recreate timemachine
```

**Later updates:** `mucki-safe update` keeps the service running. Use
`--with-time-machine` again to refresh `docker/timemachine/` as well. Your own
changes in that folder are overwritten, except in a git checkout.

**Without the script** you need a git checkout of this repository, because the
image is built on the host. Follow all steps:

**1. Create the users file before the first start**, in the folder of
`docker-compose.yml`. If it is missing, Docker creates a *directory* with that
name and the container keeps restarting; then delete the directory, create the
file and recreate the container.

```bash
install -m 600 /dev/null timemachine-users.txt
nano timemachine-users.txt
```

One line per Mac:

```
# macuser=password
anna=a-long-random-password
macbook-office=another-long-random-password
```

- User names: lower-case letters, digits, `_` and `-`, starting with a letter,
  at most 32 characters. Names of system accounts such as `root` or `backup` are
  rejected.
- Everything after the first `=` is the password, further `=` included.
- To remove a Mac, delete its line. Its folder stays until you delete it.

**2. Set the variables** in `.env`:

```bash
TIME_MACHINE_PATH=/mnt/backup/timemachine
TIME_MACHINE_MAX_SIZE=200G
```

All variables are listed in the
[main README](../../README.md#time-machine-targets-optional). `TIME_MACHINE_MAX_SIZE`
applies to **every** Mac: with N Macs the disk must hold N x cap. Use a whole
number and `K`, `M`, `G` or `T`; the container rejects anything else, such as
`200GB`.

**3. Start the service:**

```bash
docker compose -f docker-compose.yml -f docker-compose.timemachine.yml up -d --build timemachine
```

**4. Make the service permanent** (`--with-time-machine` has done this). Add the override to `COMPOSE_FILE` in `.env`
and keep the files you already use there, for example the SSH override:

```bash
COMPOSE_FILE=docker-compose.yml:docker-compose.override.yml:docker-compose.timemachine.yml
```

Do not skip this step: `mucki-safe update` runs
`docker compose up -d --remove-orphans` and removes every service that is not in
`COMPOSE_FILE`. The backups stay on the disk, but the Macs can no longer reach
their target. The commands below also rely on this entry.

**After every change to the users file or a variable**, recreate the container.
A restart is not enough:

```bash
docker compose up -d --force-recreate timemachine
```

## Test (before you touch the Mac)

Replace `anna` with one of your users; the command asks for the password:

```bash
docker compose exec timemachine smbclient //127.0.0.1/timemachine -U anna \
  -c 'put /etc/hostname .write-test; ls; del .write-test'
```

Expected: `putting file ...`, a listing, and a last line such as
`209715200 blocks of size 1024. 209715200 blocks available`. That number is the
cap in KiB (here 200G). No line may contain `NT_STATUS`.

| Output | Meaning |
|---|---|
| `NT_STATUS_LOGON_FAILURE` | Wrong user or password, or the container was not recreated after a change |
| `NT_STATUS_ACCESS_DENIED` | The user cannot write to the folder. Recreate the container; it resets owner and mode of the user folders |

If the container does not stay up, the log names the cause, for example
`invalid line 2 in users file`:

```bash
docker compose ps timemachine
docker compose logs --tail 20 timemachine
```

## Setting up the Mac

You need an administrator account on the Mac.

**1. Check the size.** The Mac sees the full cap as the size of the volume. What
Time Machine backs up must fit into it, otherwise the first backup never
completes. Exclude large folders (virtual machines, caches, Docker images) in
System Settings > General > Time Machine > Options.

**2. Connect in the Finder.** Press Cmd+K and enter the address **with the port**:

```
smb://<user>@<host>:<port>/timemachine
```

For example `smb://anna@192.168.1.10:1445/timemachine`. Enter the password from
the users file.

**3. Add the target.** Open System Settings > General > Time Machine, choose
**Add Volume**, select `timemachine` and enter the same user and password.

Do not use `tmutil setdestination` with an `smb://` URL. It drops the port, talks
to whatever listens on 445 and fails with error 80.

**4. Store the password for Time Machine.** The backup process runs without your
login and reads the password from the **System** keychain. Without this entry the
backup does not find the password. Copy
[`mac-fix-tm-keychain.sh`](mac-fix-tm-keychain.sh) to the Mac, set `TM_HOST`,
`TM_USER` and `TM_PORT` at the top to your values, and run it in the Terminal:

```bash
sudo sh mac-fix-tm-keychain.sh
```

It first asks for the Mac's administrator password (`sudo`), then for the SMB
password. It replaces earlier entries for the same host and user. Run it again
whenever the password in the users file changes. `TM_HOST` must be written
exactly as in step 2 (IP address or name). The messages of the script are in
German.

**5. Start the first backup** and watch it:

```bash
tmutil startbackup
tmutil status           # while it runs
tmutil latestbackup     # after it has finished
```

## Wiring into MuckiSafe

restic reads the folder through `/host`, regardless of who owns the files; no
additional mount is needed. There are two ways to set up the backup. **Use only
one of them**, otherwise the folder is backed up twice.

For both ways:

- Use a **dedicated backup repository**. The data is large and changes hourly; it
  should not share retention and runtime with `/etc`.
- Put the repository on **another disk**, or mirror it. A repository next to the
  original does not survive the loss of that disk.
- Schedule it nightly, when the Macs are idle. Schedules are in UTC.

### Recommended: setup "Time Machine" (stops the container)

The [host agent](../host-agent/README.md) stops the Samba container before the
backup and starts it again afterwards, so no Mac writes while restic reads.
Requirements: MuckiSafeAgentPlugin 0.11.0 or later and an installed host agent
0.9.0 or later, on the same host as MuckiSafe.

1. Create a Facility repository for the Time Machine backups.
2. In the administration open **Mucki Agent > Setups** (German: "Einrichtungen"),
   create a setup and choose the template **Time Machine**.
3. In the step "Host values", enter
   - the container name, usually `muckisafe-timemachine-1`
     (`docker compose ps timemachine` shows it). Never enter `app`, `scheduler` or
     `db`: stopping one of them aborts the backup.
   - as folder the absolute host path of `TIME_MACHINE_PATH`, for example
     `/mnt/backup/timemachine`, without `/host`. If you kept the default
     `./timemachine-data`, enter `<stack directory>/timemachine-data`.
4. In the same step, tick "Agent and MuckiSafe run on the same host". The step
   "Options" must then show the read mode `capability`. With `acl` the backup
   stays incomplete, because Samba resets the user folders to `0700` on every
   start.
5. In the step "Options", leave "Fail backup on error" switched on. If the
   container cannot be stopped, the backup then does not start.
6. Install the generated policy on the host with the commands the wizard shows.
7. In the step "Hooks", select the repository and the agent. This needs the
   privilege `muwa_agent.system_backup`, because the setup writes the folder into
   the repository.

If you rename the Compose project, the container name changes. Update it in the
setup and install the policy again.

### Alternative without the agent: host system backup (no stop)

The [host system backup](../../README.md#host-system-backup) works without the
host agent, but the container keeps running. If a Mac writes during the backup,
the snapshot is in the state of a power loss, see
[Behavior and caveats](#behavior-and-caveats).

Open **Mucki Agent > System backup** (German: "Systemsicherung") and add a further
host path: the absolute host path of `TIME_MACHINE_PATH` as in step 3 above, for
example `/mnt/backup/timemachine`, without `/host`.

### Check

If you mounted the disk after `app` and `scheduler` were started, recreate both,
otherwise they may see an empty folder:

```bash
docker compose up -d --force-recreate app scheduler
docker compose exec -u www-data scheduler ls /host/mnt/backup/timemachine
```

The second command must list one folder per Mac. After the first run, the backup
log must not contain `permission denied`, and restic must finish with exit code 0.

## Behavior and caveats

- **With the setup "Time Machine"** the Macs cannot back up while the container is
  stopped, and a Mac backup that is running at that moment is aborted. The image
  in the snapshot is consistent in time, but in the state of an interrupted
  connection. Schedule the backup for idle hours. The first run reads everything
  and can take hours.
- **After an aborted run the container can stay stopped.** A failed backup still
  starts it again, but not a run that was killed, for example by a reboot of the
  host or by recreating `scheduler`. The Macs then have no target. Check with
  `docker compose ps -a timemachine` and start it with
  `docker compose up -d timemachine`.
- **With the host system backup**, a snapshot during a Mac backup equals a power
  loss: the container keeps running while restic reads. Schedule the backup for
  idle hours and keep several snapshots, so that you can go back to an older one.
- **Disk space.** Nothing reserves or checks the N x cap. If the disk is smaller,
  the backups of all Macs fail once it is full.
- **File owner.** A new Mac gets the first free uid from `TIME_MACHINE_UID_BASE`
  (2000). After that the owner of its folder decides, so lines may be moved or
  deleted. Do not change the owner of the folders on the host, and do not raise
  `TIME_MACHINE_UID_BASE` later: the Macs could no longer write to their existing
  backups.
- **Passwords are plain text** in the users file. Keep mode `0600` and do not
  commit the file; `.gitignore` covers the default name only.
- **Failed logins** appear in `docker compose logs timemachine` at the default log
  level 3.
- **Docker Desktop on macOS** is not a suitable host: its bind mounts lack the
  extended attributes Samba needs. Use a Linux host.

## Restore

**The target still exists** (normal case): use the Mac. Enter Time Machine for
single files, or use Migration Assistant for a whole Mac. MuckiSafe is not
involved.

**The target is lost or damaged:** bring the folder back from the restic
repository first. Do this **on the host as root**, because a restore from the
administration changes the owner of all files. The example uses the repository
`host-timemachine` and the user `anna`:

```bash
docker compose stop timemachine
sudo restic -r ./backup-repos/host-timemachine snapshots
sudo restic -r ./backup-repos/host-timemachine restore latest \
  --target /mnt/backup/restore --include /host/mnt/backup/timemachine/anna

# Keep the damaged folder until the restored one works.
sudo mv /mnt/backup/timemachine/anna /mnt/backup/anna.damaged
sudo mv /mnt/backup/restore/host/mnt/backup/timemachine/anna /mnt/backup/timemachine/
docker compose up -d --force-recreate timemachine
```

restic restores the owner of the files, which the service then keeps using. Connect
the Mac as described above. If macOS rejects the image, restore an older snapshot.
