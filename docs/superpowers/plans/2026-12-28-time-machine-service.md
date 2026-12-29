# Time Machine Service (Stage 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship an optional `timemachine` service (Samba + `vfs_fruit`) in the MuckiSafe Compose stack so that a Mac can back up with the built-in Time Machine onto a host folder that the existing host system backup then protects.

**Architecture:** A Compose override (`docker-compose.timemachine.yml`, same pattern as `docker-compose.ssh.yml`) adds one container built locally from `docker/timemachine/`. One Samba account and one private folder per Mac come from a host file; port, data path, size cap and names come from `.env`. MuckiSafe itself is not changed: the data folder is backed up as a further host path of the host system backup (read-only `/host` mount, capability-wrapped restic).

**Tech Stack:** Debian bookworm-slim, Samba 4.x (`samba`, `samba-vfs-modules`, `smbclient`, `attr`), POSIX `sh` entrypoint, Docker Compose v2, bash test scripts in `tests/`.

**Spec:** `docs/superpowers/specs/2026-12-28-time-machine-service-design.md`

## Execution Mode

Decided by Torsten on 2026-12-29; takes precedence over the continuous execution described in the sub-skills above.

- Implement exactly one task at a time, in the order of this plan. No parallel tasks and no preparatory work for a later task.
- A task ends with its tests run and its commit made. Then stop and report: what changed (files, commit), the test output, deviations from the plan and open points.
- Start the next task only after Torsten's explicit approval in the conversation. An approval covers one task only; passing tests, silence or an answer to a question are not an approval.
- Requested changes belong to the current task: implement them, rerun its tests, commit, report again and wait again.
- The start of Task 1 needs approval as well. Pushing and opening the pull request happen only in Task 6, after its approval.

## Global Constraints

- Source artifacts are copied from Torsten's Mac (`~/shopdev/timemachine-poc/`: `Dockerfile`, `smb.conf`, `entrypoint.sh`, `mac-fix-tm-keychain.sh`) and then changed only as this plan states; nothing is re-created from memory.
- Samba stays in its own image built from this repository (GPLv3); `docker/Dockerfile` (the app image) is not touched.
- No container gets `/var/run/docker.sock`; `app` and `scheduler` get no new volumes, capabilities or environment.
- Fixed Samba settings (not configurable): `server min protocol = SMB2_10`, `security = user`, `map to guest = never`, `vfs objects = fruit streams_xattr` (fruit first), `fruit:metadata = stream`, `fruit:time machine = yes`, share `path = /shares/tm/%U`, `valid users = @tmusers`, `smb encrypt = required`, `log file = /dev/stdout`.
- Defaults: host port `1445`, data path `./timemachine-data`, users file `./timemachine-users.txt`, size cap `200G`, workgroup `MUCKISAFE`, netbios name `muckisafe-timemachine`, log level `3`, uid base `2000`.
- Documentation is English (repository style); scripts are ASCII-only, `set -eu` (`-euo pipefail` for bash tests), mode 755 for executables.
- Test scripts follow `tests/compose-config-test.sh` (compose rendering with `jq`) and `tests/ssh-integration-test.sh` (`fail`, `assert_contains`).

## Review Focus

- A users line whose password contains `=` or spaces must keep the whole password: the entrypoint splits each line at the **first** `=` only. Pinned in Task 1's test and Task 3's integration test.
- A users file with Windows line endings (`\r`), blank lines or `#` comments must not create users named `\r` or fail; invalid user names (not `[a-z0-9_-]`, or starting with a digit) abort the container with a clear message. Pinned in Task 3.
- A data folder the operator pre-created with mode `0700` must still work (mount root set to `0755` at start). Pinned in Task 3.
- A host port already in use must fail with Compose's port error, not with a half-started stack; the README names the check. Pinned in Task 4 (documentation assertion); the behaviour is Compose's own.
- A restored sparsebundle must belong to the Samba user, and must never be merged into an existing one: the README restores on the host as root, sets the old image aside and takes the owner from the user folder. Pinned in Task 4 (documentation assertions) and proven in Task 5 (drill).
- A Mac larger than the cap fails its backup; the README states the N x cap worst case and the exclusion step. Pinned in Task 4 (documentation assertion).

---

### Task 1: Samba image and entrypoint

**Files:**
- Create: `docker/timemachine/Dockerfile`
- Create: `docker/timemachine/smb.conf`
- Create: `docker/timemachine/entrypoint.sh`
- Modify: `.gitignore`
- Test: `tests/timemachine-wiring-test.sh`

**Interfaces:**
- Produces: image build context `docker/timemachine/` (Dockerfile copies `smb.conf` to `/etc/samba/smb.conf.tmpl` and `entrypoint.sh` to `/entrypoint.sh`, mode 755; `EXPOSE 445`; `HEALTHCHECK --interval=30s --timeout=5s --retries=3 CMD smbclient -N -L 127.0.0.1 >/dev/null 2>&1 || exit 1`; `ENTRYPOINT ["/entrypoint.sh"]`).
- Produces: entrypoint environment contract: `TIME_MACHINE_WORKGROUP`, `TIME_MACHINE_NETBIOS`, `TIME_MACHINE_MAX_SIZE`, `TIME_MACHINE_LOG_LEVEL`, `TIME_MACHINE_UID_BASE` (all with the spec defaults), users file at `/run/secrets/tm_users` (override with `TM_USERS_FILE`), data root `/shares/tm`.
- Produces: `smb.conf` placeholders `@@WORKGROUP@@`, `@@NETBIOS@@`, `@@MAX_SIZE@@`, `@@LOG_LEVEL@@` substituted by the entrypoint with `sed` into `/etc/samba/smb.conf`.

- [ ] **Step 1: Write the failing wiring test**

Create `tests/timemachine-wiring-test.sh` (bash, `set -euo pipefail`, `cd "$(dirname "$0")/.."`, `fail`, `assert_contains` as in `tests/ssh-integration-test.sh`) asserting with `assert_contains`:

- `docker/timemachine/Dockerfile`: `FROM debian:bookworm-slim`, `samba-vfs-modules`, `smbclient`, `COPY docker/timemachine/smb.conf /etc/samba/smb.conf.tmpl`, `COPY docker/timemachine/entrypoint.sh /entrypoint.sh`, `EXPOSE 445`, `HEALTHCHECK`.
- `docker/timemachine/smb.conf`: every fixed setting from Global Constraints, plus the four placeholders.
- `docker/timemachine/entrypoint.sh`: `groupadd -f tmusers`, `chmod 0755 /shares/tm`, `usermod -aG tmusers`, `smbpasswd -a -s`, `exec smbd --foreground --no-process-group --debug-stdout`, `IFS='='`, and the substitution of all four placeholders.
- `.gitignore`: lines `timemachine-users.txt` and `timemachine-data/`.
- `sh -n docker/timemachine/entrypoint.sh` passes.

End with `echo "Time Machine wiring tests passed"`.

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/timemachine-wiring-test.sh`
Expected: `FAIL: docker/timemachine/Dockerfile ...` (file missing).

- [ ] **Step 3: Create the three files from the PoC kit**

Copy `Dockerfile`, `smb.conf`, `entrypoint.sh` from `~/shopdev/timemachine-poc/`, then change exactly:

- `Dockerfile`: rename the copied config to `smb.conf.tmpl`; keep packages `samba samba-vfs-modules smbclient attr procps`; header comment "Time Machine target for macOS: Samba with vfs_fruit. Separate image (Samba is GPLv3), never part of the app image."
- `smb.conf`: replace `workgroup = MUCKISAFE`, `netbios name = muckisafe-timemachine`, `fruit:time machine max size = 200 G`, `log level = 3` by the placeholders; keep every other line and the PoC comments.
- `entrypoint.sh` (POSIX sh, `set -eu`): after `groupadd -f tmusers` run `chmod 0755 /shares/tm`; read the users file with `IFS='=' read -r user pass` (password = remainder of the line, so `=` inside it survives); strip `\r`; skip empty lines and `#` comments; validate `user` against `^[a-z][a-z0-9_-]{0,31}$` and a non-empty `pass`, otherwise print `timemachine: invalid line N in users file` to stderr and exit 1; fail with `timemachine: users file missing or empty` (exit 1) when no valid line exists; assign uids sequentially from `TIME_MACHINE_UID_BASE` (`useradd --no-create-home --shell /usr/sbin/nologin -u <uid>`); keep `mkdir -p`, `chown "$user:tmusers"`, `chmod 0700`, `smbpasswd -a -s`; before `exec smbd` substitute the four placeholders.

- [ ] **Step 4: Run test to verify it passes**

Run: `bash tests/timemachine-wiring-test.sh` -> `Time Machine wiring tests passed`; `docker build -t muckisafe-timemachine:test docker/timemachine` -> image built.

- [ ] **Step 5: Commit**

```bash
git add docker/timemachine tests/timemachine-wiring-test.sh .gitignore
git commit -m "Add Samba Time Machine image and entrypoint"
```

---

### Task 2: Compose override, environment variables, README section

**Files:**
- Create: `docker-compose.timemachine.yml`
- Modify: `.env.example` (new block after the `SSH_PUBLIC_KEYS` block)
- Modify: `README.md` (section "Time Machine targets (optional)" after "SSH access"; row in the Services table; lines in "Repository layout")
- Test: `tests/timemachine-wiring-test.sh` (extended); `tests/compose-config-test.sh` must still pass unchanged

**Interfaces:**
- Consumes: Task 1 image build context and entrypoint environment contract.
- Produces: service `timemachine` in `docker-compose.timemachine.yml` with `build: { context: ./docker/timemachine }`, `image: muckisafe-timemachine:${TIME_MACHINE_IMAGE_TAG:-local}`, `restart: unless-stopped`, `ports: ["${TIME_MACHINE_PORT:-1445}:445"]`, volumes `${TIME_MACHINE_PATH:-./timemachine-data}:/shares/tm` and `${TIME_MACHINE_USERS_FILE:-./timemachine-users.txt}:/run/secrets/tm_users:ro`, environment keys from Task 1 with spec defaults plus `TZ` handled like `scheduler` in `docker-compose.yml`, `cap_drop: ["ALL"]`, `cap_add: ["CHOWN","DAC_OVERRIDE","FOWNER","SETUID","SETGID","SETFCAP"]`, `security_opt: ["no-new-privileges:true"]`, no `container_name`.
- Produces: `.env.example` variables `TIME_MACHINE_PORT=1445`, `TIME_MACHINE_PATH=./timemachine-data`, `TIME_MACHINE_USERS_FILE=./timemachine-users.txt`, `TIME_MACHINE_MAX_SIZE=200G`, `TIME_MACHINE_WORKGROUP=MUCKISAFE`, `TIME_MACHINE_NETBIOS=muckisafe-timemachine`, `TIME_MACHINE_LOG_LEVEL=3`, `TIME_MACHINE_UID_BASE=2000`, `TIME_MACHINE_IMAGE_TAG=local`, each with a comment line; plus the comment that the service starts only with `-f docker-compose.timemachine.yml` (or `COMPOSE_FILE=docker-compose.yml:docker-compose.timemachine.yml`).

- [ ] **Step 1: Extend the failing test**

Append to `tests/timemachine-wiring-test.sh`: `assert_contains .env.example 'TIME_MACHINE_PORT=1445'` and the other eight variables; `assert_contains docker-compose.timemachine.yml '- "${TIME_MACHINE_PORT:-1445}:445"'`, `:/shares/tm`, `:/run/secrets/tm_users:ro`, `no-new-privileges:true`; and a rendered check like `tests/compose-config-test.sh`: export the mandatory variables, render `docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.timemachine.yml config --format json` and assert with `jq`: `.services.timemachine` exists; `.ports[0].target == 445` and `.published` is `1445` (string or number); both volumes with `.target` `/shares/tm` (not read-only) and `/run/secrets/tm_users` with `.read_only == true`; no volume in any service has `.source` ending in `docker.sock`; `.services.timemachine.cap_drop` contains `ALL`; `.services.timemachine.restart == "unless-stopped"`; `.services.timemachine | has("container_name") | not`; the nine environment keys exist; and the base file alone renders **without** `.services.timemachine`.

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/timemachine-wiring-test.sh` -> FAIL on the missing override file.

- [ ] **Step 3: Add the override, variables and README text**

Create `docker-compose.timemachine.yml` per Interfaces (header comment: usage `docker compose -f docker-compose.yml -f docker-compose.timemachine.yml up -d --build timemachine`, why the default port is 1445, that the users file holds `macuser=password` lines with mode 0600). Add the `.env.example` block. In `README.md` write the section: what it is, the start command, the variables, the pointer to `docs/time-machine/README.md`, the backup wiring (host system backup, further host path = `TIME_MACHINE_PATH` on the host, dedicated backup set recommended), the N x cap warning, and that the `mucki-safe` installer does not deliver the feature yet (git checkout required). Add `timemachine` to the Services table ("Optional Samba Time Machine target, started via `docker-compose.timemachine.yml`") and the two new files to "Repository layout".

- [ ] **Step 4: Run tests to verify they pass**

Run: `bash tests/timemachine-wiring-test.sh && bash tests/compose-config-test.sh` -> both print their "passed" line.

- [ ] **Step 5: Commit**

```bash
git add docker-compose.timemachine.yml .env.example README.md tests/timemachine-wiring-test.sh
git commit -m "Add optional timemachine Compose override"
```

---

### Task 3: Hardening proof - integration test

**Files:**
- Create: `tests/timemachine-integration-test.sh`

**Interfaces:**
- Consumes: Task 2 override and Task 1 image.
- Produces: exit 0 on success, exit 1 on failure, exit 0 with the line `Time Machine integration test skipped (Docker not available)` when `docker` is missing or `docker info` fails.

- [ ] **Step 1: Write the test**

Bash, `set -euo pipefail`, `REPO_ROOT` and `fail` as in `tests/ssh-integration-test.sh`. Steps: pick a free host port (loop from 14450 upward with bash `/dev/tcp` or `nc -z`); create a temp dir (`mktemp -d`, removed by a trap) holding `users.txt` (mode 600) written with `printf 'tmtest=S3cret=with=equals\r\n\n# comment\rtmuser2=second pass\r\n'` and a data dir created with `chmod 0700`; run `docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.timemachine.yml up -d --build timemachine` with environment `TIME_MACHINE_PORT`, `TIME_MACHINE_PATH`, `TIME_MACHINE_USERS_FILE`, `TIME_MACHINE_MAX_SIZE=2G`, `TIME_MACHINE_UID_BASE=2000`; wait up to 90 s for `State.Health.Status == healthy` (`docker inspect`); then assert:

- `exec -T timemachine testparm -s` contains `fruit:time machine = yes`, `smb encrypt = required`, `fruit:time machine max size = 2 G`, `path = /shares/tm/%U`.
- `exec -T timemachine pdbedit -L` lists `tmtest` and `tmuser2`; `id tmtest` inside the container shows uid 2000 and group `tmusers`; `id tmuser2` shows uid 2001.
- Write test from the spec recipe as `tmtest` (password `S3cret=with=equals`) and as `tmuser2` (`second pass`): `putting file` and `2097152 blocks available` (2 GiB in KiB), no `NT_STATUS` in the output.
- Wrong password: output contains `NT_STATUS_LOGON_FAILURE`; `docker compose logs timemachine` contains `Auth:` with `tmtest`.
- `smbstatus -b` inside the container while a session is open lists `AES-128-GCM` or `AES-256-GCM` (open the session with a backgrounded `smbclient ... -c 'sleep 5'`).
- Modes: `stat -c %a /shares/tm` = `755`, `/shares/tm/tmtest` = `700`.
- Capabilities: `docker exec timemachine sh -c 'grep CapEff /proc/1/status'` equals the value computed from the six `cap_add` names (the test documents the expected hex).
- Invalid user name: a users file line `Bad-User=x` makes the recreated container exit non-zero with `invalid line 1` in the log.
- Empty users file: the recreated container exits non-zero within 30 s and the log contains `users file missing or empty`.
- Finally `docker compose ... down -v --remove-orphans`.

- [ ] **Step 2: Run the test and let it settle the capability list**

Run: `bash tests/timemachine-integration-test.sh`
Expected: PASS. If the write test fails for a missing capability, add exactly one name to `cap_add` in the override and rerun; when it passes, remove one `cap_add` name at a time and keep the smallest list that passes. Record the final list in the override comment.

- [ ] **Step 3: Decide `read_only`**

Try `read_only: true` with tmpfs for `/run` and `/var/lib/samba` (plus any further path Samba writes, found via `docker logs`); keep it only if the full test passes, otherwise leave the root filesystem writable and write the reason as a comment.

- [ ] **Step 4: Commit**

```bash
git add tests/timemachine-integration-test.sh docker-compose.timemachine.yml
git commit -m "Prove the timemachine service end to end"
```

---

### Task 4: Operator and Mac documentation

**Files:**
- Create: `docs/time-machine/README.md`
- Create: `docs/time-machine/mac-fix-tm-keychain.sh`
- Test: `tests/timemachine-wiring-test.sh` (extended)

**Interfaces:**
- Consumes: Tasks 1-3 (variables, behaviour, caveats).
- Produces: the Mac-side procedure every later stage reuses.

- [ ] **Step 1: Extend the failing test**

Append assertions: `docs/time-machine/README.md` exists and contains `smb://<user>@<host>:<port>/timemachine`, `Add Volume`, `mac-fix-tm-keychain.sh`, `tmutil startbackup`, `N x`, `power loss`, `host system backup`, `git checkout`, `ss -ltnp`, `## Restore`, `stop timemachine`, `--sparse`, `chown -R --reference=`, `Migration Assistant`; `docs/time-machine/mac-fix-tm-keychain.sh` contains `-T /System/Library/CoreServices/NetAuthAgent.app`, `-T /System/Library/CoreServices/TimeMachine/backupd`, `-T /System/Library/CoreServices/TimeMachine/backupd-helper`, `-P "$TM_PORT"`, `/Library/Keychains/System.keychain`, and passes `sh -n`.

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/timemachine-wiring-test.sh` -> FAIL on the missing docs.

- [ ] **Step 3: Write the docs**

`docs/time-machine/README.md` in the repository's kit order: purpose; host detour (disk mount and `TIME_MACHINE_PATH`, port check `ss -ltnp | grep -E ':<port>\s'`, firewall rule from the Mac's network to the host port, a host Samba on 445 as the reason for 1445, `mucki-safe` installer users need a git checkout or a manual download of `docker-compose.timemachine.yml` and `docker/timemachine/`); flow; files; installation (users file `macuser=password`, mode 600, lower-case names, start command, `up -d --force-recreate timemachine` after changing users or variables); test (the in-container write test from the spec recipe); Mac steps (Finder mount with port, Time Machine GUI Add Volume, never `tmutil setdestination` with a URL, keychain script, `tmutil startbackup`, exclusions because every Mac sees the full cap and the disk must hold N x cap); wiring into MuckiSafe (host system backup, further host path, dedicated backup set, nightly schedule); behaviour and caveats (a snapshot during a Mac backup equals a power loss for the restored image; Stage 2 stops the container). Copy `~/Desktop/mac-fix-tm-keychain.sh` to `docs/time-machine/mac-fix-tm-keychain.sh` unchanged except the header comment pointing at this README.

- [ ] **Step 4: Write the restore section**

Add `## Restore` to `docs/time-machine/README.md` with the two cases from the spec: case A (sparsebundle intact: Time Machine or Migration Assistant on the Mac, MuckiSafe not involved) and case B (bring it back from restic, on the host as root). State why the MuckiSafe admin restore is unsuitable (`www-data`, uid 33, no write path to the folder), that the disk must hold both sparsebundles, and that restic 0.15 or newer is required. Case B, with the prerequisite that automatic backups are off on every Mac using the target, no backup is running and the backup set's schedule is paused:

```bash
# Run as root in the MuckiSafe checkout; adjust the first four values.
TM_PATH=/mnt/data/timemachine          # absolute host path of TIME_MACHINE_PATH
TM_USER=macuser                        # affected line of the users file
REPO=/path/to/backup-repos/host-timemachine
SNAPSHOT=latest                        # or an ID from "restic snapshots"
WORK="${TM_PATH}-restore"              # same filesystem, outside TM_PATH

restic version                         # must be 0.15 or newer
restic -r "$REPO" snapshots
restic -r "$REPO" ls "$SNAPSHOT" "/host$TM_PATH/$TM_USER"

# 1. Disconnect the Macs
docker compose -f docker-compose.yml -f docker-compose.timemachine.yml stop timemachine

# 2. Restore into the staging folder
install -d -m 0700 "$WORK" "$WORK/old"
restic -r "$REPO" restore "$SNAPSHOT" --target "$WORK/new" \
  --include "/host$TM_PATH/$TM_USER" --sparse
ls "$WORK/new/host$TM_PATH/$TM_USER"   # must list the .sparsebundle; stop here if not

# 3. Set the current sparsebundle aside, put the restored one in place
BUNDLE="Name of the Mac.sparsebundle"  # exactly as listed above
[ ! -e "$TM_PATH/$TM_USER/$BUNDLE" ] || mv "$TM_PATH/$TM_USER/$BUNDLE" "$WORK/old/"
mv "$WORK/new/host$TM_PATH/$TM_USER/$BUNDLE" "$TM_PATH/$TM_USER/"

# 4. Ownership from the user folder (uids may have changed since the snapshot)
chown -R --reference="$TM_PATH/$TM_USER" "$TM_PATH/$TM_USER/$BUNDLE"

# 5. Start the service again
docker compose -f docker-compose.yml -f docker-compose.timemachine.yml start timemachine
```

After the block: if the user folder itself is gone, start the container once before step 3 so the entrypoint creates it, then stop it again. On the Mac, mount the share in Finder, check the backup list in Time Machine, restore one file, and only then turn automatic backups and the backup set's schedule on again and delete `$WORK`. If the Mac rejects the image, repeat with an older snapshot (one taken during a Mac backup equals a power loss). Also state: append new Macs at the end of the users file, because uids follow the line order.

- [ ] **Step 5: Run tests to verify they pass**

Run: `bash tests/timemachine-wiring-test.sh && bash tests/timemachine-integration-test.sh` -> both pass.

- [ ] **Step 6: Commit**

```bash
git add docs/time-machine tests/timemachine-wiring-test.sh
git commit -m "Document the Time Machine service and the Mac setup"
```

---

### Task 5: Restore drill (with Torsten, real server and Mac)

**Files:**
- Modify: `docs/time-machine/README.md` (corrections and the drill result)

Needs a person at the Mac; an agent prepares the commands and must not mark this task done without the observed results. The drill interrupts Time Machine on the target, so agree on the time first.

- [ ] **Step 1:** With no Mac backup running, run the dedicated backup set once; note the snapshot ID, and pick a test file on the Mac that is contained in the Time Machine backup.
- [ ] **Step 2:** Follow `## Restore`, case B, literally as written in the README with that snapshot. The previous sparsebundle stays in `$WORK/old` as the way back.
- [ ] **Step 3:** Verify: owner of the restored sparsebundle equals the user folder's; `du -sh` of both copies is similar (holes kept); the Mac lists the backups; the test file restores with identical `shasum -a 256`; a new `tmutil startbackup` completes without starting a fresh backup history.
- [ ] **Step 4:** Check without restoring anything whether macOS Recovery can reach `smb://<user>@<host>:<port>/timemachine` on the non-default port; write the result into the README (until proven: Migration Assistant for a whole Mac).
- [ ] **Step 5:** If a check fails, move the previous sparsebundle back, fix the README and repeat. When all pass, delete `$WORK` with Torsten's consent, note date, macOS and restic version in the README and commit:

```bash
git add docs/time-machine/README.md
git commit -m "Verify the Time Machine restore procedure"
```

---

### Task 6: Whole-branch verification

- [ ] **Step 1:** On a clean checkout of the branch run `bash tests/compose-config-test.sh`, `bash tests/ssh-integration-test.sh`, `bash tests/timemachine-wiring-test.sh`, `bash tests/timemachine-integration-test.sh`; all print their passed line.
- [ ] **Step 2:** `docker compose -f docker-compose.yml -f docker-compose.timemachine.yml config --quiet` succeeds; `grep -n 'docker.sock' docker-compose.timemachine.yml` prints nothing.
- [ ] **Step 3:** Commit the spec and this plan if not yet committed (`git add docs/superpowers && git commit -m "Add Time Machine service design and plan"`), open the pull request against `main`, link the spec and paste the integration test output and the result of the restore drill into its description.
