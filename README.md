# MuckiSafe — Docker distribution

MuckiSafe serves a complete Backup & Restore solution, running in a ready-to-run Docker image with an administration UI for to manage all you backups from everywhere in your local network. 
- An agent-service on the Docker host executes pre/post/finally actions of a backup (stop a service, dump a database, …) and can be installed on any Linux host.
- The backups will be created by the restic (https://restic.readthedocs.io) backup tool and are stored in a repository on the host
- The backups are encrypted by a password. 
- The repository can be on any local disk, network share or cloud storage. 
- A mirror function can be copied on a S3 storage, so you have a second copy of your backups. 
- Its included a scheduler setup for each back configuration for perform automatically backups or database dumps.
- Restore selected backup snapshots from the administration UI or by command line.
- User management with roles and permissions for the administration UI.


**MuckiSafe** packages [muckidrive](https://github.com/muckiware/muckidrive) — the
Shopware-6.7-core based application platform **without shop context** — together with
the Muckiware facility, logging and agent plugins into a ready-to-run Docker image:

```
ghcr.io/muckiware/muckisafe:latest
```

What you get:

- **Administration UI** (Vue 3) of muckidrive, pre-built at image build time
- **MuckiFacilityPlugin** — database backups, restic file backups, table cleanup
  (`muckiware:db:dump`, `muckiware:table:cleanup`, snapshot management)
- **MuckiFacilityMenuPlugin** — administration menu for the facility features
- **MuckiLogPlugin** — rotating log files, log levels, optional email alerts
- **MuckiSafeAgentPlugin** (`muckiware/mucki-safe-agent-plugin`) — control plane of
  the MuckiSafe host agent: provisioning, declarative actions, Facility backup hooks
  and job queue. The Go agent itself is released separately and runs on the host;
  the image contains neither the agent nor a Go toolchain.
- **MuckiSafePlugin** (`muckiware/muckisafe-plugin`) — MuckiSafe extension of the
  administration
- **MuckiTeamsPlugin** (`muckiware/teams-plugin`) — Microsoft Teams channels
  (incoming webhooks via the Teams *Workflows* app) and the flow action
  *Send Teams message*, e.g. to report backup results to a Teams channel
- **Node.js 22** and **Composer 2.7.7** inside the container for console and build tasks
- **MySQL 8.4** and a **Supercronic scheduler** for Shopware background jobs
- Optional **SSH access** as `root`, secured exclusively with one or more public keys
- First-boot installation: system + plugins + admin user are created automatically from
  environment variables — no SQL dump, no manual `system:install`

Every release contains the newest mutually compatible releases of the six
plugins; the exact versions are listed in the
[release notes](https://github.com/muckiware/MuckiSafe/releases) and in
`/var/www/html/.muckisafe-versions` inside the container.

## Quick start

On a Linux host with Docker (and the Compose plugin), create an empty
directory for the stack and run:

```bash
mkdir muckisafe && cd muckisafe
curl -fLO https://raw.githubusercontent.com/muckiware/MuckiSafe/main/mucki-safe
chmod +x mucki-safe
./mucki-safe install
```

`mucki-safe install` puts everything the stack needs into this directory —
compose files and a `.env` with generated secrets — and installs the matching
host agent; see [Install and update script](#install-and-update-script-mucki-safe).
It does **not** start the stack. Adjust `.env` to the host (at least
`APP_URL` and `BACKUP_REPOS_PATH` / `RESTORE_REPOS_PATH`, see
[Backup repositories on the host](#backup-repositories-on-the-host)), then
start it yourself:

```bash
docker compose up -d
docker compose logs -f app
```

> The first boot takes 1–3 minutes (database creation, system installation,
> plugin activation). The generated admin login is printed at the end of
> `mucki-safe install` and stored in `.env`.

<details>
<summary>Manual setup without the script</summary>

```bash
curl -O https://raw.githubusercontent.com/muckiware/MuckiSafe/main/docker-compose.yml
curl -O https://raw.githubusercontent.com/muckiware/MuckiSafe/main/docker-compose.override.yml
curl -O https://raw.githubusercontent.com/muckiware/MuckiSafe/main/.env.example
cp .env.example .env         # fill in secrets (see below)
mkdir -p backup-repos && sudo chown 33:33 backup-repos
sudo install -d -o root -g 33 -m 0770 /var/lib/mucki-agent/wakeup
docker compose up -d
```

Then open **http://localhost:8080/admin** and log in with `ADMIN_USERNAME` /
`ADMIN_PASSWORD` from your `.env`.

</details>

## Environment variables

| Variable | Required | Description |
|---|---|---|
| `APP_URL` | ✅ | Public URL of the instance (e.g. `https://muckisafe.example.com`) |
| `APP_SECRET` | ✅ | `openssl rand -hex 32` |
| `INSTANCE_ID` | ✅ | Random ID, `openssl rand -base64 24 \| tr -d /+` |
| `DB_PASSWORD`, `DB_ROOT_PASSWORD` | ✅ | MySQL credentials |
| `MUWA_FACILITY_SECRET` | ✅ | Encryption key for backup repository passwords — **without it, encrypted repository passwords cannot be restored, ever** |
| `ADMIN_USERNAME`, `ADMIN_PASSWORD` | ✅ | Admin login, created on first boot |
| `ADMIN_EMAIL`, `PROJECT_NAME`, `PROJECT_EMAIL`, `PROJECT_LOCALE` | – | Basic data for the initial installation |
| `MESSENGER_CRON` | – | Cron expression for `messenger:consume` (default `*/5 * * * *`) |
| `SCHEDULED_TASK_CRON` | – | Cron expression for `scheduled-task:run` (default `*/5 * * * *`) |
| `SCHEDULER_TIMEZONE` | – | Timezone used by Supercronic (default `Europe/Berlin`) |
| `MAILER_DSN` | – | SMTP for MuckiLogPlugin email alerts (default `null://null`) |
| `HTTP_PORT` | – | Host port for the admin UI (default `8080`) |
| `SYMFONY_TRUSTED_PROXIES` | – | Behind a TLS proxy: proxy IPs/CIDRs whose X-Forwarded-* headers are trusted, e.g. `192.168.1.10,172.16.0.0/12` or `private_ranges` (default: empty = no trusted proxies, see [Reverse proxy / HTTPS](#reverse-proxy--https)) |
| `SYMFONY_TRUSTED_HEADERS` | – | X-Forwarded headers honored from trusted proxies (default: `x-forwarded-for,x-forwarded-host,x-forwarded-port,x-forwarded-proto`; must not be empty while `SYMFONY_TRUSTED_PROXIES` is set) |
| `MUCKISAFE_VERSION` | – | Image version to run, e.g. `v0.0.4` (default `latest` = most recent release) |
| `SSH_PUBLIC_KEYS` | – | SSH public key **content** — one bare key per line, no file paths; empty disables SSH (see [SSH access](#ssh-access)) |
| `SSH_PORT` | – | Host port for SSH (default `2222`) |
| `BACKUP_REPOS_PATH` | – | Host directory mounted at `/var/backups/muckisafe` for backup repositories, see [Backup repositories on the host](#backup-repositories-on-the-host) (default `./backup-repos`) |
| `RESTORE_REPOS_PATH` | – | Host directory mounted at `/var/restores/muckisafe` as restore target (default `./backup-repos`) |
| `MUWA_AGENT_ENCRYPTION_KEYRING` | – | Versioned keyring that encrypts the [host agent](#host-agent) secrets; required to provision agents — **keep it as safe as `MUWA_FACILITY_SECRET`** |
| `MUCKI_AGENT_WAKEUP_PATH` | – | Host directory for [host agent](#host-agent) wakeup files, mounted into `app` and `scheduler` (default `/var/lib/mucki-agent/wakeup`) |

## SSH access

SSH is opt-in and starts only when `SSH_PUBLIC_KEYS` is set. The base Compose
file does not publish port 22; `docker-compose.ssh.yml` adds the port only for
SSH-enabled deployments. Login is always `root`; password, keyboard-interactive
and empty-password authentication are disabled. Only public-key authentication
is accepted.

### What goes into `SSH_PUBLIC_KEYS`

The variable contains the **public key content itself — not a path to a key
file**. Each entry is one bare public-key line, exactly as printed by
`cat ~/.ssh/id_ed25519.pub` (key type, base64 key, optional comment):

```text
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... user@workstation
```

- **One key per line** — multiple keys are separated by real newlines or a
  literal `\n` in a double-quoted `.env` value.
- **Allowed key types:** `ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256`,
  `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521` and the FIDO/hardware key types
  `sk-ssh-ed25519@openssh.com` and `sk-ecdsa-sha2-nistp256@openssh.com`.
- **Bare keys only:** `authorized_keys` options (`command="..."`, `no-pty`, …)
  are rejected — they could silently alter the intended access policy.
- **Validated at container start:** every line must pass `ssh-keygen -l -f`
  before it is written to `/root/.ssh/authorized_keys`. Passing a file path
  does not work — the path string is parsed as a key, fails validation, and
  stops the app container. Invalid input never results in a silently broken
  or unintended SSH configuration.
- **Empty value** (the default): SSH stays disabled.

For one key, first download the optional Compose override and configure `.env`:

```bash
curl -O https://raw.githubusercontent.com/muckiware/MuckiSafe/main/docker-compose.ssh.yml
```

```dotenv
SSH_PORT=2222
SSH_PUBLIC_KEYS=ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... workstation
```

For multiple keys, put `\n` between complete public-key lines:

```dotenv
SSH_PUBLIC_KEYS="ssh-ed25519 AAAA... workstation\nssh-ed25519 AAAA... laptop"
```

Then recreate the app container and connect:

```bash
docker compose -f docker-compose.yml -f docker-compose.ssh.yml up -d --force-recreate app
ssh -p 2222 root@localhost
```

The server host keys live in the `ssh-host-keys` volume, so the SSH fingerprint
remains stable when the app container is recreated.

### Running `bin/console` over SSH

An SSH session does **not** inherit the container environment — `sshd` builds
the login environment from scratch, so `DATABASE_URL`, `APP_ENV` and
`MUCKIWARE_ROOT` are missing and every `bin/console` command fails with
`Doctrine\DBAL\Exception\ConnectionException (2002) Connection refused`
even though the admin UI works fine.

Console commands belong in one of two places:

1. From the host — `docker compose exec` injects the full container
   environment:

   ```bash
   docker compose exec app bin/console plugin:refresh
   ```

2. Inside the SSH session — load the runtime environment from PID 1 first:

   ```bash
   for VAR in DATABASE_URL APP_ENV APP_URL APP_SECRET INSTANCE_ID MUCKIWARE_ROOT COMPOSER_HOME MAILER_DSN; do
       VAL="$(tr "\0" "\n" < /proc/1/environ | grep "^${VAR}=" | cut -d= -f2-)"
       [ -n "$VAL" ] && export "$VAR=$VAL"
   done
   bin/console plugin:refresh
   ```

After any console command run as `root` (SSH session or `docker compose exec`),
restore file ownership so the web server keeps working:

```bash
docker compose exec app chown -R www-data:www-data var public
```

## Time Machine targets (optional)

Macs can back up to the MuckiSafe host with the Time Machine built into macOS.
The optional service `timemachine` is a small Samba server in its own image,
built locally from `docker/timemachine/`. Every Mac gets its own account and a
private folder; connections are always encrypted.

**With the script** — for a new or an existing installation:

```bash
./mucki-safe update --with-time-machine    # or: install --with-time-machine
```

It downloads the files, creates the users file and adds the service to
`COMPOSE_FILE` in `.env`. Then set `TIME_MACHINE_PATH`, add one
`macuser=password` line per Mac to `timemachine-users.txt` and start the service:

```bash
docker compose up -d --build --force-recreate timemachine
```

**By hand**, in a git checkout of this repository: create the users file with one
`macuser=password` line per Mac (lower-case user names), then start the service:

```bash
install -m 600 /dev/null timemachine-users.txt
nano timemachine-users.txt
docker compose -f docker-compose.yml -f docker-compose.timemachine.yml up -d --build timemachine
```

After changing the users file or a variable, run the last command again with
`--force-recreate`.

**Make the service permanent** (the script has done this): add the override to `COMPOSE_FILE` in `.env` and
keep the files you already use there, for example the SSH override:

```bash
COMPOSE_FILE=docker-compose.yml:docker-compose.override.yml:docker-compose.timemachine.yml
```

Without this entry `mucki-safe update` removes the service, because it runs
`docker compose up -d --remove-orphans`. The backups stay on the disk, but the
Macs can no longer reach their target.

| Variable | Default | Description |
|---|---|---|
| `TIME_MACHINE_PORT` | `1445` | Host port; not `445`, which is taken on hosts that run their own Samba |
| `TIME_MACHINE_PATH` | `./timemachine-data` | Host directory for the backups |
| `TIME_MACHINE_USERS_FILE` | `./timemachine-users.txt` | Host file with the accounts, mode `0600` |
| `TIME_MACHINE_MAX_SIZE` | `200G` | Size cap **per Mac**: a whole number and `K`, `M`, `G` or `T` |
| `TIME_MACHINE_WORKGROUP` | `MUCKISAFE` | SMB workgroup |
| `TIME_MACHINE_NETBIOS` | `muckisafe-timemachine` | NetBIOS name of the server |
| `TIME_MACHINE_LOG_LEVEL` | `3` | Samba log level; `3` also logs failed logins |
| `TIME_MACHINE_UID_BASE` | `2000` | First uid for the Samba users |
| `TIME_MACHINE_IMAGE_TAG` | `local` | Tag of the locally built image |

**Disk space:** the cap applies to each Mac, not to all of them together. With N
Macs the disk must hold N x cap.

**Protecting the backups with MuckiSafe:** use the setup "Time Machine"
(**Mucki Agent > Setups**, MuckiSafeAgentPlugin 0.11.0 or later, with an installed
[host agent](#host-agent) 0.9.0 or later). It stops the Samba container during the
backup and starts it again afterwards. Without the agent, add the host path of
`TIME_MACHINE_PATH` as a further host path of the
[host system backup](#host-system-backup); the container then keeps running. Use
only one of the two ways, with a dedicated repository, because the data is large
and changes hourly.

Setting up the Mac, firewall, tests and caveats:
[docs/time-machine/README.md](docs/time-machine/README.md).

## Services

| Service | Purpose |
|---|---|
| `app` | Apache + PHP, serves `/admin`; optional key-only SSH on container port 22 |
| `scheduler` | Supercronic: runs `messenger:consume` and `scheduled-task:run` on configurable schedules |
| `db` | MySQL 8.4 with Shopware-compatible settings |
| `timemachine` | Optional Samba Time Machine target, started via `docker-compose.timemachine.yml` |

### Scheduler

By default, both standard Shopware commands run every five minutes:

```text
bin/console messenger:consume low_priority failed async --time-limit=60 --memory-limit=512M
bin/console scheduled-task:run --time-limit=120 --memory-limit=512M
```

Change the five-field cron expressions in `.env`, then recreate the scheduler:

```dotenv
MESSENGER_CRON=*/5 * * * *
SCHEDULED_TASK_CRON=*/5 * * * *
SCHEDULER_TIMEZONE=Europe/Berlin
```

```bash
docker compose up -d --force-recreate scheduler
docker compose logs -f scheduler
```

`flock` prevents a second copy of the same command from starting while the
previous invocation is still running.

## Microsoft Teams notifications

MuckiTeamsPlugin sends flow messages to Microsoft Teams channels. Setup
(details in the [plugin README](https://github.com/muckiware/MuckiTeams)):

1. In Teams, create a webhook with the *Workflows* app (template
   *Send webhook alerts to a channel*) and copy its URL.
2. In the administration, open *Settings → Extensions → Teams channels*, add a
   channel with that URL and use *Send test message*.
3. Add the flow action *Send Teams message* to a flow and pick channel and
   mail template.

Things to know in MuckiSafe:

- Messages are sent by the `scheduler` service's `messenger:consume` run, so
  they arrive with a delay of up to `MESSENGER_CRON` (default five minutes).
- Webhook URLs are stored encrypted with a key derived from `APP_SECRET`. If
  `APP_SECRET` changes, every channel URL must be entered again.
- With MuckiLogPlugin (part of the image) the plugin logs to
  `var/log/teams.muwa.log`; webhook URLs and message texts are never logged.

## Backup repositories on the host

A backup repository of MuckiFacilityPlugin lives wherever its `repository_path`
points — a free local path inside the container. A path outside a mount is
just a directory inside the container: the repository is lost whenever the
container is recreated, i.e. on every image update.

`docker-compose.yml` therefore bind-mounts a host directory into both services
by default — repositories are written **outside** the container, directly
visible and writable on the Docker host:

| Container path | Host directory (default) | Used for |
|---|---|---|
| `/var/backups/muckisafe` | `${BACKUP_REPOS_PATH:-./backup-repos}` | repository paths, e.g. `/var/backups/muckisafe/shop-db` |
| `/var/restores/muckisafe` | `${RESTORE_REPOS_PATH:-./backup-repos}` | restore targets |

**Both services have the mounts.** Backups run in the `app` container (manual
runs from the administration) as well as in the `scheduler` container
(scheduled runs); a mount on only one of them leads to the error
`Repository path does not exist` on the other path.

**`docker-compose.override.yml`:** the repository and restore mounts are now
part of `docker-compose.yml`. The override stays the place for your own
additions, e.g. the `/scripts` mount and service paths from the
`docs/*-backup-prep` guides or extra networks. It still lists the two
repository mounts; Compose merges volumes by their container path, so the
duplicate entries are harmless.

Create the host directory before the first start (otherwise Docker creates it
owned by `root`), then start or recreate the stack:

```bash
mkdir -p backup-repos
docker compose up -d
```

In the administration, create the repository with a `repository_path` under
the mount, e.g. `/var/backups/muckisafe/shop-db` — restic creates the
repository directory itself, the mount point must exist. Everything restic
writes lands live in `./backup-repos` on the host, so you can sync it to
another disk, or inspect it with a locally installed restic:

```bash
restic -r backup-repos/shop-db snapshots
```

Notes:

- **Linux hosts:** backups run as `www-data` (UID 33). The host directory must
  be writable by that UID — `sudo chown -R 33:33 ./backup-repos`. Docker
  Desktop on macOS/Windows maps container writes to your host user
  automatically, so no `chown` is needed there.
- `BACKUP_REPOS_PATH` in `.env` redirects the mount (default `./backup-repos`).
  When you change it, move the existing repository directories along —
  otherwise the plugin reports `Repository path does not exist`.
- The mounts are part of `docker-compose.yml`, so they also apply when you run
  `docker compose -f docker-compose.yml -f docker-compose.ssh.yml up -d`.

## Host system backup

Every instance started from `docker-compose.yml` can also back up the **Docker
host** it runs on (e.g. `/etc` and `/var` of an Ubuntu server). For this the
compose file gives `app` and `scheduler`:

- the host root file system, **read-only**, at `/host` (`/host/etc` is the
  host's `/etc`),
- the capability `DAC_READ_SEARCH` (`cap_add`), so restic can read root-only
  files such as `/etc/shadow`.

The image makes the capability usable only for restic: `/usr/bin/restic` is a
small start script that runs `/usr/lib/muckisafe/restic-host` (file capability
`cap_dac_read_search=ep`) when the container has `DAC_READ_SEARCH`, and the
plain `/usr/lib/muckisafe/restic` otherwise. Instances whose compose file lacks
`cap_add` keep running their existing backups unchanged.

The backups themselves are set up in the administration under
**Mucki Agent → Systemsicherung** (MuckiSafeAgentPlugin): a switch, and per
backup set (`/etc`, `/var`, further host paths) either "create new", "adopt an
existing restic repository" or "link an existing repository", plus repository
path, password and restore path. Sources, excludes, schedule and retention are
preset. Details, restoring on the host and the security implications:
[docs/host-system-backup/README.md](docs/host-system-backup/README.md).

**Security:**

- With `cap_add`, any process running as `www-data` in the container can read
  every file it can reach — the host through `/host` as well as secrets inside
  the container — by running restic. Only system backups of the agent plugin
  may use `/host` sources (enforced by the plugin while it is active). The
  mount is always read-only, the host cannot be modified through it.
- Treat root in the container (entrypoint, SSH access, `docker compose exec`)
  as root on the host. `/host/run` is masked with a small `tmpfs` to keep the
  host's Docker and containerd sockets out of reach (read-only does not stop
  `connect()` on a socket), but root with `DAC_READ_SEARCH` still has broad read
  access to the host. Restrict SSH access accordingly.
- Restoring (`muwa_backup_repository:restore`) or downloading snapshots of a
  system backup repository reveals host files; restored files belong to UID 33
  and land under the restore path, so keep `RESTORE_REPOS_PATH` private.
  `muwa_backup_repository:execute_commands` (batch hooks run as `www-data`) can
  read the host through restic as well. Grant these privileges to trusted
  admins only.
- Docker Engine >= 25 makes read-only binds recursive automatically (kernel >=
  5.12); older engines leave sub-mounts of the host (further disks) writable as
  far as file permissions allow.
- To switch the feature off, delete the `/` → `/host` and `/host/run` volumes
  and `cap_add` from `app` and `scheduler`.

## Backing up external databases

MuckiFacilityPlugin can dump not only MuckiSafe's own MySQL database but any
external MySQL or MariaDB server reachable from the container — e.g. the
MariaDB of another Compose stack on the same Docker host. Dumps run through
`mysqldump` (Debian bookworm's `mariadb-client`, part of the image since the
runtime stage installs it), which covers both server flavours: a MariaDB
10.11 client dumps MariaDB (all current versions) and MySQL 8.x, including
users with `caching_sha2_password`.

For a database that lives in another Compose stack (typically without a
published host port), wire it up in three steps:

1. **Shared Docker network** — create it once on the host:

   ```bash
   docker network create backup-net
   ```

   Attach it on both sides. The database side gets a unique alias — never use
   the service name `db`: both stacks alias their database `db`, and once a
   container is on two networks that name resolves non-deterministically.

   ```yaml
   # in the OTHER stack's docker-compose.yml:
   services:
     db:
       networks:
         default: null
         backup-net:
           aliases:
             - paperless-db   # unique alias, used as host in MuckiSafe

   networks:
     backup-net:
       name: backup-net
       external: true
   ```

   In MuckiSafe, attach the same network with a `docker-compose.override.yml`
   next to `docker-compose.yml` (Compose merges it automatically; with explicit
   `-f` files add it yourself) — and keep `default` listed:

   ```yaml
   # in docker-compose.override.yml of MuckiSafe:
   services:
     app:
       networks:
         - default        # keep! otherwise the service loses its own network
         - backup-net

     scheduler:
       networks:
         - default
         - backup-net

   networks:
     backup-net:
       name: backup-net
       external: true
   ```

   **`default` must stay listed.** As soon as a service declares `networks:`,
   the implicit default network is dropped and `DATABASE_URL` (host `db`)
   stops resolving. Both services need the new network: the connection test
   runs in `app`, the dump itself runs in the `scheduler` messenger worker.

2. **Dedicated dump user** in the external database — minimal grants, so the
   application credentials never have to be stored in MuckiSafe:

   ```sql
   CREATE USER 'muckisafe_backup'@'%' IDENTIFIED BY '<password>';
   GRANT SELECT, LOCK TABLES, SHOW VIEW, TRIGGER, EVENT ON <database>.* TO 'muckisafe_backup'@'%';
   GRANT PROCESS ON *.* TO 'muckisafe_backup'@'%';
   ```

   `mysqldump --single-transaction` (set by the plugin) needs nothing beyond
   that. A `%` host is fine as long as the database has no published host
   port — the user is then only reachable from the Docker networks.

3. **Database connection in the administration**: type `mysql`, host = the
   alias from step 1 (e.g. `paperless-db`), port 3306, database name, and the
   dump user with its password (stored encrypted via `MUWA_FACILITY_SECRET`).
   Test the connection, then assign it to a backup repository with a database
   backup type.

## Host agent

MuckiSafeAgentPlugin (`muckiware/mucki-safe-agent-plugin`) is the control
plane of the MuckiSafe host agent: a separate Linux binary with systemd unit,
released on its own, that runs the declarative pre/post/finally actions of a
backup (stop a service, dump a database, …) on the Docker host. The image
contains neither the agent nor a Go toolchain. Two settings connect the stack
to it; without them everything else works unchanged.

**Installing the agent on the host** — download of the `agent-vX.Y.Z` GitHub
release with SHA-256 check, `install.sh`, systemd, root-owned
config/secret/state, HTTPS by default and explicit HTTP, updates and removal:
see [docs/host-agent/README.md](docs/host-agent/README.md). Neither Go nor a
build step is needed on the host.

**Encryption keyring.** Agent secrets are stored encrypted with
`MUWA_AGENT_ENCRYPTION_KEYRING`, which `app` and `scheduler` both receive
unchanged. Generate a keyring with one key and put the printed line into `.env`
(the single quotes are required):

```bash
printf "MUWA_AGENT_ENCRYPTION_KEYRING='{\"active\":1,\"keys\":{\"1\":\"%s\"}}'\n" "$(openssl rand -hex 32)"
docker compose up -d
```

Every key is 64 hex characters (32 bytes). Without the keyring, provisioning
an agent in the administration fails with *keyring missing or invalid*. A lost
keyring makes all stored agent secrets unreadable: revoke the agents and
provision them again with a new keyring.

To change the key, add a new version and make it active
(`{"active":2,"keys":{"1":"…","2":"…"}}`) and recreate the stack. Then
re-encrypt the secrets stored under the old version with
`POST /api/_action/muwa/agent/master-key/reencrypt` and the body
`{"fromVersion":1}` (optional `"batchSize"`, 1–1000, default 100; ACL
`muwa_agent.master_key_reencrypt`). The route works in batches: **repeat it
until the response contains `"removalAllowed": true`** — only then remove
version 1 from the keyring. Removing it earlier makes the remaining agent
secrets unreadable.

**Wakeup directory.** Right after it queues a job, the plugin drops a
`<job-id>.ready` file into `/var/run/mucki-agent/wakeup`, so the agent claims
the job immediately instead of at its next poll. Both `app` (backups started in
the administration) and `scheduler` (scheduled backups) bind-mount the same
host directory `MUCKI_AGENT_WAKEUP_PATH` (default
`/var/lib/mucki-agent/wakeup`) there and write as `www-data` (UID/GID 33).
Create it on the Linux host **before** starting the stack — Compose does not
set owner or mode, and a directory Docker creates on its own belongs to
`root:root`, so the containers could not write to it:

```bash
sudo install -d -o root -g 33 -m 0770 /var/lib/mucki-agent/wakeup
docker compose up -d
```

The command is idempotent and also repairs owner and mode of an existing
directory; the agent's `install.sh` runs the same step for the default path
(with a custom path, pass the containers via `install.sh --container NAME` so
it can check their `www-data` GID). Verify that both
services can write:

```bash
docker compose exec -u www-data app touch /var/run/mucki-agent/wakeup/probe && \
docker compose exec scheduler rm /var/run/mucki-agent/wakeup/probe && echo writable
```

Wakeups are only hints: polling stays authoritative, so a missing or
read-only directory delays jobs until the next poll but loses none, and the
plugin logs a warning. With a custom `MUCKI_AGENT_WAKEUP_PATH` use that path in
the `install -d` command and as `wakeupDirectory` in the agent configuration.
The agent runs on Linux only; on Docker Desktop (macOS/Windows) the default
path is created inside the Docker VM, which is harmless.

## Upgrades

The container checks nothing automatically. Update with the script
(recommended) or manually.

### Install and update script `mucki-safe`

One script for the whole host — the MuckiSafe stack and the
[host agent](#host-agent). You do not need to know any version numbers,
release tags or install scripts.

```bash
./mucki-safe install   # first installation
./mucki-safe update    # every later update
```

The script asks for the `sudo` password if it is not already running as root
(agent installation and host directories need root). Both commands can be run
again at any time — nothing that exists is overwritten:

- `docker-compose.yml`, `docker-compose.override.yml` and `.env` are **never
  overwritten** once they exist (`.env.example` is refreshed, it is only a
  template);
- the agent is **never downgraded** and only reinstalled with `--force`;
- `install` never starts the stack, and `update` refuses a `.env` that lacks
  a required value;
- every download is checked (stack files for content, the agent with
  `sha256sum --check --strict`) and replaced atomically: a failed download
  never leaves a half-written file or a half-installed agent.

| Command | Effect |
|---|---|
| `./mucki-safe install` | First installation (see below) |
| `./mucki-safe update` | Update the host agent (only if a newer release exists), then the stack |
| `… --skip-agent` | Leave the host agent alone — e.g. on hosts without it |
| `… --skip-stack` | Only the host agent (`install`: no stack files, no `.env`) |
| `… --force` | Reinstall the agent even if that version is already installed |
| `./mucki-safe install --url https://muckisafe.example.com` | `APP_URL` for the new `.env` without asking |
| `… --yes` | Never ask, use the defaults (unattended) |
| `… --with-time-machine` | Also set up the optional [Time Machine target](#time-machine-targets-optional) and refresh its files; the service starts once the users file has an account |
| `… --wsl-agent` | Install the host agent even inside WSL (skipped there by default) |
| `./mucki-safe help` | Show the usage |

**`install` — what it does:**

1. **Checks** Docker, the Compose plugin and the Docker daemon.
2. **Downloads** `docker-compose.yml`, `docker-compose.override.yml` and
   `.env.example` from this repository into the stack directory (existing
   compose files are kept).
3. **Creates `.env`** from `.env.example` (only if there is none) with freshly
   generated `APP_SECRET`, `INSTANCE_ID`, `DB_PASSWORD`, `DB_ROOT_PASSWORD`,
   `MUWA_FACILITY_SECRET`, `MUWA_AGENT_ENCRYPTION_KEYRING` and `ADMIN_PASSWORD`;
   `APP_URL` is asked for (default `http://<host IP>:<HTTP_PORT>`). The file is
   `0600` and belongs to you. **Back it up** — without `MUWA_FACILITY_SECRET`
   encrypted repository passwords are lost forever.
4. **Creates the agent wakeup directory** (`root:33`, `0770`, or
   `MUCKI_AGENT_WAKEUP_PATH`), so Docker does not create it as `root:root`.
   Backup and restore directories are **not** created — they depend on the
   host; set `BACKUP_REPOS_PATH` / `RESTORE_REPOS_PATH` yourself.
5. **Installs the host agent matching the image.** Agent releases carry the
   version of `muckiware/mucki-safe-agent-plugin`; the script reads that
   version from `/var/www/html/.muckisafe-versions` of the MuckiSafe image
   (honoring `MUCKISAFE_VERSION`; the image is downloaded for that if needed,
   the stack is not started) and installs exactly `agent-vX.Y.Z` — or, if that
   release does not exist, the closest older one. If the version cannot be
   read, it falls back to the newest release.
6. **Prints the next steps:** adjust `.env`, start the stack with
   `docker compose up -d`, the admin login, and the remaining agent steps
   (provision in the administration, store the secret, configure, `install.sh`
   again — [docs/host-agent](docs/host-agent/README.md#4-provision-the-agent-and-store-the-secret)).

**Platforms.** The script is made for Linux hosts. Elsewhere it prepares the
stack and skips the host agent with a warning:

| Platform | Behavior |
|---|---|
| Linux with systemd | Everything, including the host agent |
| Linux without systemd | Stack files and `.env`; agent skipped |
| macOS (Docker Desktop) | Stack files and `.env`; agent and wakeup directory skipped; `sha256sum` is not required |
| Windows, WSL2 | Stack files and `.env`; agent skipped, because it would act on the WSL distribution instead of Windows — `--wsl-agent` forces it (needs systemd in WSL). The suggested `APP_URL` is the WSL IP; Docker Desktop publishes the port on `localhost` of Windows |
| Windows, PowerShell / cmd / Git Bash | Not supported (no `bash` or no compatible `sudo`) — use WSL2 |

**`update` — what it does:**

1. **Checks** that `.env` exists and has all required values.
2. **Agent:** picks the highest stable tag `agent-vX.Y.Z` on
   [muckiware/MuckiSafeAgentPlugin](https://github.com/muckiware/MuckiSafeAgentPlugin/releases)
   (plugin tags `vX.Y.Z` and pre-releases are ignored) and compares it with
   `/usr/local/share/mucki-agent/installed-version`. Only if it is newer,
   tarball and checksum are downloaded into the current directory, verified,
   unpacked (`mucki-agent-X.Y.Z/` stays there for later `install.sh` runs) and
   its `install.sh` runs. Configuration, secret and policy in
   `/etc/mucki-agent` stay untouched.
3. **Stack:** `docker compose pull` (services with a `build:` section are
   skipped there), `docker compose build --pull`, `docker compose up -d
   --remove-orphans`, `docker compose ps`. The containers then run through the
   boot steps described below (migrations, plugin updates).

The script stops at the first failing step (`set -euo pipefail`).

**Existing installations** that still use the former `update-mucki-safe`:
download `mucki-safe` into the stack directory as shown in the
[Quick start](#quick-start), delete `update-mucki-safe` and use
`./mucki-safe update` from now on.

**Configuration (optional)** — environment variables:

| Variable | Default | Purpose |
|---|---|---|
| `MUCKISAFE_DIR` | directory of the script | Stack directory, if the script lives elsewhere (e.g. `/usr/local/bin`) |
| `MUCKISAFE_DOWNLOAD_DIR` | current directory | Where the agent release is unpacked |
| `MUCKISAFE_REF` | `main` | Branch or tag the stack files are downloaded from |
| `GITHUB_TOKEN` | – | GitHub token; only needed if the anonymous API limit (60 requests/hour per IP) is hit |
| `COMPOSE_FILE` | – | Extra Compose files, read by `docker compose` (best set in `.env`, see below) |

The script calls `docker compose` without `-f`. If you run the stack with
extra Compose files (SSH, override), list them in `.env` so every
`docker compose` call — including the script's — uses them:

```dotenv
COMPOSE_FILE=docker-compose.yml:docker-compose.ssh.yml:docker-compose.override.yml
```

**Requirements on the host:** `bash`, `curl`, `sort`, `od`, `install`,
`sudo`, `docker` with the Compose plugin (stack step) and, for the agent step
only, `sha256sum`, `tar` and `systemctl` — all present on a standard
Ubuntu/Debian host with Docker.

**Troubleshooting:**

- `Could not query GitHub releases` — no internet access or the API limit was
  hit; wait or set `GITHUB_TOKEN`.
- `Checksum mismatch` / `Download … failed` — damaged download; simply run the
  script again.
- `Required values empty in .env` — fill in the listed variables (see
  [Environment variables](#environment-variables)) and run the script again.
- `service is not active` after the agent step — check
  `systemctl status mucki-agent` and `journalctl -u mucki-agent`; on a first
  installation the agent only starts once config and secret are in place
  ([docs/host-agent](docs/host-agent/README.md#4-provision-the-agent-and-store-the-secret)).
- `No docker-compose.yml in …` — the script is not in the stack directory; move
  it there, run `./mucki-safe install` or set `MUCKISAFE_DIR`.

### Manual update

Without the script, update the stack with:

```bash
docker compose pull
docker compose up -d
```

and the host agent as described in
[docs/host-agent/README.md](docs/host-agent/README.md#operation).

### What happens on boot

After every update the container runs these steps (`docker/entrypoint.sh`):

1. **New image?** The image carries a fingerprint of its resolved `composer.lock`
   (`.image-fingerprint`); the fingerprint applied last is stored in the `var`
   volume. If they differ, the cache of the previous image is dropped.
2. **Fresh database?** Decided by looking at the database itself
   (`docker/db-probe.php`): only a database without tables is installed with
   `system:install`. A console command failing for any other reason never
   triggers a reinstall over existing data.
3. **Admin user** is created whenever no user exists yet.
4. **Migrations** — for every new image `system:update:finish` runs, so
   migrations of `muckiware/core` and `muckiware/master` are applied even when
   the Shopware core version did not change.
5. **Plugins** — `vendor/bin/shopware-deployment-helper run` installs plugins
   added in a newer image, updates outdated ones, activates inactive ones and
   runs `scheduled-task:register`.

The scheduler only runs its jobs while its own image fingerprint matches the
applied one, so a scheduler of the previous image idles during an update.

Plugin and platform updates arrive via new image versions. `latest` always
points to the most recent release; to stay on a specific release, set
`MUCKISAFE_VERSION` (e.g. `MUCKISAFE_VERSION=v0.0.4`) in `.env`.

Every image carries its own release version as environment variable
`MUCKISAFE_VERSION`; the admin menu header shows it below "MuckiSafe". After
`docker compose pull && docker compose up -d` the recreated containers show
the new version (a plain `restart` keeps the old image). The `.env` value only
selects the image tag and is not passed into the containers - do not add
`MUCKISAFE_VERSION` to a service `environment`, it would override the image
value.

### Persistent data

| Volume | Path | Content |
|---|---|---|
| `app-var` | `var/` | logs, cache, database dumps (`var/db/backup`) |
| `app-files` | `files/` | private filesystem, uploads of the facility plugin |
| `app-media` | `public/media/` | media files |
| `db-data` | MySQL | database |
| `ssh-host-keys` | `/var/lib/muckisafe-ssh` | SSH host keys |

Everything else inside the container comes from the image and is replaced on
every update. `app-files` and `app-media` were added later: when updating an
older deployment, download the current `docker-compose.yml` first.

Backup repositories are not part of these volumes by default — a repository
created in the administration lives inside the container and is lost on every
image update, unless it points under a bind mount such as
`/var/backups/muckisafe`, see
[Backup repositories on the host](#backup-repositories-on-the-host).

## Building the image yourself

```bash
git clone https://github.com/muckiware/MuckiSafe.git
cd MuckiSafe
git clone https://github.com/muckiware/muckidrive.git muckidrive
docker build -f docker/Dockerfile -t muckisafe:local .
```

The build context is the MuckiSafe repository with the muckidrive platform cloned
into `./muckidrive` (the CI workflow does exactly this). The Dockerfile copies
the platform skeleton from `muckidrive/`, then adds the Muckiware plugins at
build time via one `composer require` from Packagist (MuckiFacilityPlugin,
MuckiFacilityMenuPlugin, MuckiLogPlugin, MuckiSafeAgentPlugin, MuckiSafePlugin,
MuckiTeamsPlugin).
Their versions are composer constraints passed as build args
(`FACILITY_PLUGIN_VERSION`, `FACILITY_MENU_PLUGIN_VERSION`, `LOG_PLUGIN_VERSION`,
`AGENT_PLUGIN_VERSION`, `MUCKISAFE_PLUGIN_VERSION`, `TEAMS_PLUGIN_VERSION`);
the default `*` makes composer pick the newest stable release of each plugin
that is compatible with the others. Pass e.g.
`--build-arg FACILITY_PLUGIN_VERSION=0.9.0` to pin one. Local plugin checkouts
inside the muckidrive clone are removed before, so they never shadow Packagist.
The restic PHP client library comes from Packagist as a dependency of
MuckiFacilityPlugin. The resolved versions are written to
`/var/www/html/.muckisafe-versions`. The restic binary itself comes from the official restic
GitHub release, not from Debian (bookworm only ships 0.14.0, which is too old
for the plugin): the version is the build arg `RESTIC_VERSION` (default 0.18.1)
together with `RESTIC_SHA256_AMD64` / `RESTIC_SHA256_ARM64`, which must match
the release's `SHA256SUMS`. The plugins are
installed, activated and updated on every container start by
[shopware/deployment-helper](https://github.com/shopware/deployment-helper)
(`vendor/bin/shopware-deployment-helper run`, called from `docker/entrypoint.sh`).
The administration is built with `CI=1`, so `bin/ci` loads all composer-installed
plugins and their administration modules and assets become part of the image.
One muckidrive-specific patch is applied during the build for MuckiLogPlugin up
to v2.4.0: the storefront `ErrorControllerDecorator` service definition is
removed, because muckidrive does not load the Shopware storefront bundle (from
v2.5.0 on the plugin ships it disabled). See `docker/Dockerfile` for details.

## How the image is built & published

The GitHub workflow in this repository checks out MuckiSafe, clones the
[muckidrive](https://github.com/muckiware/muckidrive) platform into `./muckidrive`
and builds `ghcr.io/muckiware/muckisafe` (multi-arch `linux/amd64` +
`linux/arm64`).

### Releases and versions

One release is one version number and one image tag. Every release publishes
exactly two image tags — its version (`vX.Y.Z`) and `latest` — and creates the
matching Git tag and GitHub release. The release notes list the muckidrive and
plugin versions inside the image.

| Trigger | Result |
|---|---|
| Git tag `vX.Y.Z` pushed manually (changes to MuckiSafe itself) | release `vX.Y.Z` |
| Release of muckidrive, core, master, MuckiLogPlugin, MuckiFacilityPlugin, MuckiFacilityMenuPlugin, MuckiSafeAgentPlugin, MuckiSafePlugin or MuckiTeamsPlugin | next patch release, created automatically |
| *Run workflow* on `main` (optional `muckidrive_ref` input) | next patch release |
| Push to `main`, pull request | test build (`linux/amd64`), nothing is published |

Every build uses the latest release tag of muckidrive; only an explicit
`muckidrive_ref` (platform release event or manual input) overrides it.
`muckiware/core`, `muckiware/master` and the six plugins are resolved by
composer at build time (muckidrive does not commit a `composer.lock`): each
plugin gets its newest stable release that is compatible with the others. A
plugin release pins only that plugin to the released version, so the build
fails visibly if a sibling plugin does not accept it yet (release a compatible
version of the sibling, then re-run the failed build). A plugin release event
whose payload names another package than the event's plugin, or whose `ref` is
not a release version `vX.Y.Z`, fails the build before anything is built
(`.github/scripts/resolve-plugin-versions.sh`).

### Release events

The component repositories start a release with a `repository_dispatch` event:

| Repository | Event type | Payload |
|---|---|---|
| [muckiware/muckidrive](https://github.com/muckiware/muckidrive) | `muckidrive-release` | `muckidrive_ref` |
| [muckiware/core](https://github.com/muckiware/core) | `muckidrive-core-release` | `package`, `ref` |
| [muckiware/master](https://github.com/muckiware/master) | `muckidrive-master-release` | `package`, `ref` |
| [muckiware/MuckiLogPlugin](https://github.com/muckiware/MuckiLogPlugin) | `muckilog-plugin-release` | `package`, `ref` |
| [muckiware/MuckiFacilityPlugin](https://github.com/muckiware/MuckiFacilityPlugin) | `muckifacility-plugin-release` | `package`, `ref` |
| [muckiware/MuckiFacilityMenuPlugin](https://github.com/muckiware/MuckiFacilityMenuPlugin) | `muckifacility-menu-plugin-release` | `package`, `ref` |
| MuckiSafePlugin repository | `muckisafe-plugin-release` | `package` (`muckiware/muckisafe-plugin`), `ref` |
| [muckiware/MuckiTeams](https://github.com/muckiware/MuckiTeams) | `muckiteams-plugin-release` | `package` (`muckiware/teams-plugin`), `ref` |

A release of [muckiware/MuckiSafeAgentPlugin](https://github.com/muckiware/MuckiSafeAgentPlugin)
does not start a build. Run the workflow `docker-publish.yml` by hand on `main`
(*Run workflow*), or let the next release of another component pick it up. The
workflow still accepts the event type `muckisafe-agent-plugin-release`.

Releases are queued, so components released together do not build in parallel
or receive the same version number; when several are waiting, only the newest
one runs — it contains all of them. Every image carries the labels
`io.muckiware.muckidrive.ref`, `io.muckiware.trigger` and
`io.muckiware.trigger.ref`; the plugin versions composer resolved are listed in
`/var/www/html/.muckisafe-versions` inside the image and in the release notes.

All triggers require the `MUCKISAFE_DISPATCH_TOKEN` secret (a fine-grained PAT
with *contents: write* on this repository) on the triggering repository; until
it is configured, the release workflow there skips the trigger with a warning.

## Reverse proxy / HTTPS

The compose file publishes plain HTTP on `HTTP_PORT`. Put your own reverse proxy
(Caddy, Traefik, nginx) in front for TLS. Example Caddyfile:

```
muckisafe.example.com {
    redir / /admin 302
    reverse_proxy localhost:8080
}
```

The `redir` line is optional: the application has no storefront, so the root
path returns 404 — this sends visitors of `https://…/` conveniently to `/admin`.
The `/admin` path itself passes through the proxy unchanged and all admin API
calls use the same host, so no path rewriting is needed (or wanted).

Set `APP_URL` to the public `https://` URL — the application generates absolute
links (admin assets, emails) from it.

### Trusted proxies (required behind TLS)

The admin UI builds absolute asset URLs from the request the PHP application
sees. A TLS proxy terminates HTTPS and forwards plain HTTP, so without further
configuration the application answers with `http://…` asset links on an
`https://` page — the browser blocks them as mixed content and the admin UI
fails to load.

The proxy must announce the original request (`X-Forwarded-Proto: https` —
Caddy, Traefik and nginx send it by default), and the application must be told
to believe it, via `SYMFONY_TRUSTED_PROXIES` in `.env`:

```dotenv
# reverse proxy on 192.168.1.10, plus the Docker bridge networks of the host
SYMFONY_TRUSTED_PROXIES=192.168.1.10,172.16.0.0/12
# or, conveniently for home networks: trust all private subnets
#SYMFONY_TRUSTED_PROXIES=private_ranges
```

- `docker-compose.yml` forwards `SYMFONY_TRUSTED_HEADERS` with a safe default
  (`x-forwarded-for,x-forwarded-host,x-forwarded-port,x-forwarded-proto`);
  set it only to change that list.
- **Never set proxies without a header list**: an empty `SYMFONY_TRUSTED_HEADERS`
  together with a non-empty `SYMFONY_TRUSTED_PROXIES` aborts the kernel boot
  (`The trusted header "" is not supported.`). Leave both empty when nothing
  proxies the stack.
- Only the listed sources' X-Forwarded-* headers are trusted; direct requests
  from other clients are unaffected.
- Apply changes with `docker compose up -d` (the entrypoint clears the Symfony
  cache on every boot) and hard-reload the browser afterwards — the old HTML
  with `http://` asset links may still be cached.

## Repository layout

```
docker-compose.yml      End-user compose file (app + scheduler + db, incl. host mounts)
docker-compose.ssh.yml  Optional SSH host-port override
docker-compose.timemachine.yml Optional Samba Time Machine target
mucki-safe              One-command install/update: stack files, .env, stack + host agent
.env.example            All configurable variables with explanations
docker/Dockerfile       Image build: muckidrive platform + Muckiware plugins
docker/entrypoint.sh    First-boot installation, image updates, plugins + Apache start
docker/db-probe.php     Database inspection for the entrypoint (no kernel boot)
docker/timemachine/     Samba image for the optional Time Machine target
.dockerignore           Build context filter
.github/workflows/      Image build & publish to GHCR
docs/host-system-backup/ Host system backup (read-only /host, restore on the host)
docs/host-agent/        Installation of the separate MuckiSafe host agent on the Docker host
```

The application code itself lives in [muckiware/muckidrive](https://github.com/muckiware/muckidrive)
(the base platform, Docker-free) — this repository contains everything Docker:
build recipe, distribution and documentation.

## License

MIT — like muckidrive and the plugins.