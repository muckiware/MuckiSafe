# Host-System sichern — `/etc` und `/var` des Hosts mit MuckiSafe

Jede MuckiSafe-Instanz mit dem offiziellen `docker-compose.yml` kann das
Dateisystem des **Docker-Hosts** (z. B. `/etc` und `/var` eines Ubuntu-Servers)
sichern. restic läuft dabei weiterhin im Container. Der Host wird nur lesend
hineingereicht. Ein Schritt auf dem Server ist nicht nötig; eingerichtet wird
in der Administration.

## Was fest eingebaut ist

| Baustein | Wirkung |
|---|---|
| Mount `/` → `/host` (read-only) in `app` und `scheduler` | Der Host ist unter `/host` sichtbar (`/host/etc` = `/etc` des Hosts). Der Container kann nichts schreiben. |
| `tmpfs` über `/host/run` in `app` und `scheduler` | Verdeckt `/run` des Hosts mit einem leeren Dateisystem. Dort liegen die Sockets von Docker, containerd und D-Bus; read-only verhindert kein `connect()` auf einen Socket, und Zugriff auf den Docker-Socket ist root auf dem Host. |
| `cap_add: DAC_READ_SEARCH` in `app` und `scheduler` | Erlaubt das Lesen root-eigener Dateien (`/etc/shadow`, `/etc/ssl/private`, große Teile von `/var`). Ohne sie bricht ein Backup als `www-data` mit Exit-Code 3 ab (`at least one source file could not be read`). |
| `/usr/bin/restic` ist ein Startskript im Image | Hat der Container `DAC_READ_SEARCH` im Bounding-Set, startet `/usr/lib/muckisafe/restic-host` (Datei-Capability `cap_dac_read_search=ep`), sonst das normale `/usr/lib/muckisafe/restic`. Andere Prozesse (PHP, Apache) bekommen keine Datei-Capability. Instanzen mit älterem Compose (ohne `cap_add`) sichern unverändert weiter. |
| Mounts `/var/backups/muckisafe` und `/var/restores/muckisafe` | Repositories und Restore-Ziele liegen auf dem Host (`BACKUP_REPOS_PATH`, `RESTORE_REPOS_PATH`, Standard `./backup-repos`). |

```
┌──────────── Docker-Host ────────────┐
│ /  ────────┐  bind mount, read-only  │
│            ▼                         │
│ ┌──── MuckiSafe app + scheduler ────┐│
│ │ /host/etc, /host/var, ...  (ro)   ││
│ │ restic (+ DAC_READ_SEARCH)        ││
│ │   └─► /var/backups/muckisafe/...  ││──► ./backup-repos (Host)
│ └───────────────────────────────────┘│
└──────────────────────────────────────┘
```

## Voraussetzungen

- Aktuelles `docker-compose.yml` von MuckiSafe (mit `/host`-Mount und
  `cap_add`) und ein neu erstelltes Image: `docker compose pull` und
  `docker compose up -d`. Ein `restart` übernimmt neue Mounts und Capabilities
  **nicht**.
- Docker Engine ≥ 25 empfohlen. Ab dieser Version macht Docker read-only-Binds
  automatisch rekursiv (Kernel ≥ 5.12): Auch Unter-Mounts des Hosts (z. B.
  weitere Platten unter `/mnt`) sind dann schreibgeschützt. Ältere Engines
  lassen Unter-Mounts beschreibbar, soweit die Dateirechte es erlauben.
- Kein `security_opt: no-new-privileges` auf `app`/`scheduler`: Der Kernel
  verwirft damit Datei-Capabilities, restic könnte nicht mehr alles lesen.
- MuckiSafeAgentPlugin ab `0.5.0` (Tab „Systemsicherung“) mit
  `muckiware/facility-plugin` ab `0.12.0`.

Leserechte prüfen (immer **als `www-data`**, ein Test als root wäre ein falsches
Grün):

```bash
# Capability im Bounding-Set (Bit 2 von CapBnd muss gesetzt sein, z. B. ...ff)
docker compose exec -u www-data scheduler sh -c 'grep CapBnd /proc/self/status; ls /host/etc/os-release'

# Datei-Capability am Binary
docker compose exec scheduler getcap /usr/lib/muckisafe/restic-host
#    → /usr/lib/muckisafe/restic-host cap_dac_read_search=ep

# Gegenprobe: ohne restic ist /etc/shadow NICHT lesbar (so soll es sein)
docker compose exec -u www-data app cat /host/etc/shadow
#    → Permission denied

# restic liest alles: Probe-Backup in ein Wegwerf-Repository
docker compose exec -u www-data scheduler sh -c '
  export RESTIC_PASSWORD=probe RESTIC_REPOSITORY=/tmp/probe-repo
  restic init -q && restic backup -q /host/etc; rc=$?
  rm -rf /tmp/probe-repo; echo "restic exit code: $rc"'
#    → restic exit code: 0   (3 = Dateien nicht lesbar → Capability greift nicht)
```

Der Tab zeigt dieselben Prüfungen als Status und bietet „Leserechte prüfen“.

## Einrichtung in der Administration

Die Systemsicherung wird unter **Mucki Agent → Systemsicherung**
(MuckiSafeAgentPlugin) eingerichtet. Sie braucht das Recht
`muwa_agent.system_backup`.

1. **Schalter** „Systemsicherung“ einschalten. Das geht nur, wenn der Status
   `/host` als eingehängt erkennt.
2. Pro Sicherung (feste Sets `/etc` und `/var`, weitere über „Weiteren
   Host-Pfad hinzufügen“) einen von drei Wegen wählen:
   - **Neu anlegen:** legt ein neues restic-Repository an.
   - **restic-Repository übernehmen:** übernimmt ein bestehendes Repository
     (Pfad und Passwort nötig).
   - **Verknüpfen:** ordnet ein bereits in Facility vorhandenes Repository der
     Sicherung zu, ohne Vorgaben zu schreiben (für Instanzen mit der alten
     manuellen Anleitung).
3. Eintragen: **Repository-Pfad** (Vorschlag
   `/var/backups/muckisafe/host-<name>`), **Passwort** (bei „Neu anlegen“ mit
   Wiederholung) und **Restore-Pfad** (Vorschlag
   `/var/restores/muckisafe/host-<name>`). Die Pfade dürfen nicht unter `/host`
   liegen. Passwort sicher notieren: Ohne Passwort ist das Repository auch auf
   dem Host nicht lesbar.

Alles Übrige ist vorbelegt und wird nur beim Anlegen/Übernehmen geschrieben.
Feinanpassungen (Excludes, Zeitplan, Aufbewahrung) erfolgen danach in Facility
und werden vom Plugin nie überschrieben:

| Einstellung | `/etc` | `/var` | weitere |
|---|---|---|---|
| Quelle | `/host/etc` | `/host/var` | `/host<pfad>` |
| Zeitplan (UTC) | `30 2 * * *` | `0 3 * * *` | `30 3 * * *` |
| Aufbewahrung | 7 täglich, 4 wöchentlich, 6 monatlich, 0 jährlich | gleich | gleich |
| Excludes | keine | siehe unten | keine |

Excludes für `/var` (Images, Caches, Snap-Pakete und laufende Datenbankdateien
sind groß, regenerierbar oder als Dateikopie inkonsistent):

```
/host/var/lib/docker
/host/var/lib/containerd
/host/var/lib/lxcfs
/host/var/lib/snapd/snaps
/host/var/snap
/host/var/cache
/host/var/tmp
/host/var/crash
/host/var/lib/apt/lists
/host/var/lib/mucki-agent/wakeup
/host/var/lib/mysql
/host/var/lib/postgresql
```

Dazu kommen automatisch die Host-Quellen der Mounts `/var/backups/muckisafe`
und `/var/restores/muckisafe`, wenn sie unter `/var` liegen (sonst sichert sich
das Repository selbst), mit Fallback `/host/var/backups/muckisafe`.

Datenbanken brauchen einen Dump, eine Dateikopie von `/var/lib/mysql` reicht
nicht: MySQL/MariaDB als externe Datenbank per Datenbank-Backup dumpen (README,
Abschnitt [Backing up external databases](../../README.md#backing-up-external-databases))
oder per [Host-Agent](../host-agent/README.md) vor dem Backup dumpen und das
Dump-Verzeichnis mitsichern.

Prüfen Sie nach dem ersten manuellen Lauf im Log: kein Exit-Code 3 und keine
`permission denied`-Meldungen.

## Wiederherstellen

**Wichtig:** Ein Restore aus dem Container läuft als `www-data`. Dabei
entstehen Dateien mit Besitzer UID 33. Originalbesitzer, Gruppen und ggf.
Rechte gehen verloren. Für Systemdateien aus `/etc` und `/var` ist das
**ungeeignet**, und die Administration stellt Systemdateien deshalb nicht auf
den Host zurück. Stellen Sie **auf dem Host als root** mit einem dort
installierten restic wieder her. Das Repository liegt unter `./backup-repos`
(bzw. `BACKUP_REPOS_PATH`) auf dem Host.

```bash
sudo apt-get install -y restic          # einmalig; liest Repositories von restic 0.18
REPO=./backup-repos/host-etc            # bzw. Ihr BACKUP_REPOS_PATH + Repository-Pfad

# Snapshots ansehen (fragt nach dem Repository-Passwort)
sudo restic -r "$REPO" snapshots
sudo restic -r "$REPO" ls latest /host/etc/nginx

# Ausgewählte Pfade in ein Zwischenverzeichnis zurückholen (Besitzer/Rechte bleiben erhalten)
sudo restic -r "$REPO" restore latest --target /root/restore --include /host/etc/nginx

# Prüfen, dann gezielt zurückkopieren
sudo diff -r /root/restore/host/etc/nginx /etc/nginx
sudo rsync -aHAX --numeric-ids /root/restore/host/etc/nginx/ /etc/nginx/
```

Hinweise:

- Snapshot-Pfade beginnen mit `/host/...`. Das Präfix lassen Sie beim
  Zurückkopieren weg.
- Spielen Sie **nie** ein komplettes `/etc` oder `/var` über ein laufendes
  System zurück. Arbeiten Sie gezielt pro Dienst, stoppen Sie den Dienst
  vorher und starten Sie ihn danach wieder.
- Bei einer Neuinstallation des Hosts: erst Ubuntu und Pakete installieren
  (eine Paketliste vorher mit
  `dpkg --get-selections > /etc/package-selections.txt` in `/etc` ablegen),
  dann Konfiguration und Daten selektiv zurückspielen.
- Für schnelle Einzeldatei-Restores ohne Besitzer-Relevanz (z. B. eine
  Textkonfiguration ansehen) reicht der Restore in der Administration nach
  `/var/restores/muckisafe`.

## Abschalten

- **Nur die Sicherungen pausieren:** Schalter im Tab ausschalten. Das merkt sich
  den Zustand von Repositories und Zeitplänen und schaltet sie ab. Repositories,
  Snapshots und Daten bleiben erhalten; Einschalten stellt den gemerkten Zustand
  wieder her.
- **Die Freigabe des Hosts entfernen:** In `docker-compose.yml` bei `app` und
  `scheduler` die Volumes `/` → `/host` und `tmpfs` `/host/run` sowie
  `cap_add: DAC_READ_SEARCH` löschen
  und mit `docker compose up -d` neu erstellen. Die Capability wird dann nicht
  mehr genutzt, restic läuft über das normale Binary. Bestehende
  `/host`-Sicherungen schlagen danach fehl, weil der Quellpfad fehlt. Auf dem Host bleibt nichts verändert zurück.

## Sicherheit

- **Wirkung der Capability:** Mit `cap_add` kann **jeder Prozess, der als
  `www-data` im Container läuft**, über restic jede Datei lesen, die er
  erreicht: den Host über `/host` (`/etc/shadow`, private TLS-Schlüssel,
  SSH-Host-Keys) **und** Geheimnisse im Container selbst. Schreibzugriff auf den
  Host gibt es dank read-only-Mount nicht.
- **Sperre für `/host`-Quellen:** Nur Systemsicherungen des Agent-Plugins dürfen
  Quellen unter `/host` haben. Das Plugin weist jedes andere Schreiben eines
  Facility-Repositories mit einer Quelle `/host` oder darunter ab (Fehlercode
  `MUWA_AGENT_HOST_SOURCE_FORBIDDEN`), auch mit dem Recht „Repository
  anlegen/bearbeiten“.
- **root im Container ist wie root auf dem Host zu behandeln:** Wer als root im
  Container arbeitet (Entrypoint, SSH-Zugang zur Instanz, `docker compose exec`),
  hat über `/host` und `DAC_READ_SEARCH` weitreichenden Lesezugriff auf den
  Host. Die Sperre für `/host`-Quellen schützt davor nicht. `/host/run` ist per
  `tmpfs` verdeckt, damit die Sockets von Docker und containerd nicht erreichbar
  sind; das macht root im Container aber nicht harmlos. SSH-Zugang deshalb nur
  für wenige, vertrauenswürdige Schlüssel einrichten.
- **Restore, Download und Batch-Hooks lesen den Host:** Wer bei
  Systemsicherungs-Repositories Snapshots in Facility zurückspielen
  (`muwa_backup_repository:restore`) oder herunterladen darf, kommt an
  Host-Dateien (`/etc/shadow`, private Schlüssel). Zurückgespielte Dateien
  gehören UID 33 und landen unter dem Restore-Pfad; halten Sie
  `RESTORE_REPOS_PATH` auf dem Host privat. Auch
  `muwa_backup_repository:execute_commands` (Batch-Hooks als `www-data`)
  erlaubt, den Host über restic zu lesen. Diese Rechte nur vertrauenswürdigen
  Admins geben.
- Administration nur im LAN bzw. hinter einem Reverse-Proxy mit TLS betreiben,
  starke Passwörter, wenige Admin-Benutzer.
- **Backups enthalten Geheimnisse:** Die Repositories sind restic-verschlüsselt.
  Passwort und `MUWA_FACILITY_SECRET` sicher und getrennt vom Host
  aufbewahren. Ein S3-Mirror erhält dieselben verschlüsselten Daten.
- **Warum keine ACLs?** Die Alternative `setfacl -R -m u:33:rX /etc /var` ist
  für das ganze System **nicht empfehlenswert**. UID 33 ist auch auf dem Host
  `www-data`. Jeder Webserver und jedes PHP-Skript auf dem Host könnte danach
  `/etc/shadow` und private Schlüssel lesen, und ACLs ändern dauerhaft Rechte im
  gesamten System. Die Capability wirkt dagegen nur im Container.

## Hinweis für Instanzen mit der alten Anleitung

Frühere Versionen dieser Anleitung verlangten ein abgeleitetes Image
(`hostbackup/` mit eigenem Dockerfile) und ein erweitertes
`docker-compose.override.yml` mit `cap_add` und Einzel-Mounts `/etc:/host/etc:ro`
und `/var:/host/var:ro`. Das ist nicht mehr nötig:

1. Aus dem Override die Services `app`/`scheduler` mit `image:`/`build:`,
   `pull_policy`, `cap_add` und den Mounts `/host/etc`, `/host/var` entfernen.
   Das Override selbst bleibt: Es ist weiterhin der Ort für eigene Mounts
   (z. B. `/scripts` und die Pfade aus den `docs/*-backup-prep`-Anleitungen)
   und zusätzliche Netzwerke. Die Repository-/Restore-Mounts stehen jetzt
   auch in `docker-compose.yml`; doppelte Einträge mit gleichem Ziel führt
   Compose zusammen.
2. Ordner `hostbackup/` löschen, das lokale Image `muckisafe-hostbackup:local`
   entfernen und `docker compose pull && docker compose up -d` ausführen.
3. Im Tab „Systemsicherung“ die bestehenden Repositories per **Verknüpfen**
   zuordnen. Die alten Quellen `/host/etc` und `/host/var` bleiben gültig, weil
   der neue `/`-Mount dieselben Pfade liefert. Es werden keine Vorgaben
   überschrieben.
