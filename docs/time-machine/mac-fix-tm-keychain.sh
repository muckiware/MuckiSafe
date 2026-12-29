#!/bin/sh
# Mac-Seite: Traegt das Passwort fuer das Time-Machine-Ziel auf dem Server im
# System-Schluesselbund ein und gibt den Time-Machine-Programmen Lesezugriff.
# Vorgaben oben anpassen (Server, Benutzer, Share), dann starten mit:
#   sudo sh mac-fix-tm-keychain.sh
# Das Passwort wird beim Start abgefragt und nicht ausgegeben.
# Vollstaendige Anleitung: README.md in diesem Ordner (docs/time-machine/).
set -eu

TM_HOST="${TM_HOST:-192.168.10.11}"
TM_USER="${TM_USER:-torsten}"
TM_SHARE="${TM_SHARE:-timemachine}"
TM_PORT="${TM_PORT:-1445}"   # 445 ist auf dem Server belegt; leer lassen nur bei Port 445

[ "$(id -u)" -eq 0 ] || { echo "Bitte mit sudo starten." >&2; exit 1; }

printf 'SMB-Passwort fuer %s@%s: ' "$TM_USER" "$TM_HOST"
stty -echo 2>/dev/null; read -r TM_PW; stty echo 2>/dev/null; echo
[ -n "$TM_PW" ] || { echo "Kein Passwort eingegeben." >&2; exit 1; }

KC=/Library/Keychains/System.keychain
# alle frueheren Eintraege fuer diesen Server und Benutzer entfernen
while security delete-internet-password -s "$TM_HOST" -a "$TM_USER" "$KC" >/dev/null 2>&1; do :; done

GRANTS="-T /System/Library/CoreServices/NetAuthAgent.app
-T /System/Library/CoreServices/NetAuthAgent.app/Contents/MacOS/NetAuthSysAgent
-T /System/Library/PrivateFrameworks/SystemAdministration.framework/XPCServices/writeconfig.xpc
-T /System/Library/CoreServices/TimeMachine/backupd
-T /System/Library/CoreServices/TimeMachine/backupd-helper"

# ohne Portangabe und mit Portangabe; welches Time Machine abfragt, ist offen
# shellcheck disable=SC2086
security add-internet-password -a "$TM_USER" -s "$TM_HOST" -p "/$TM_SHARE" -r "smb " \
    -D 'Time Machine Network Password' $GRANTS -w "$TM_PW" "$KC" >/dev/null
if [ -n "$TM_PORT" ]; then
    # shellcheck disable=SC2086
    security add-internet-password -a "$TM_USER" -s "$TM_HOST" -p "/$TM_SHARE" -r "smb " -P "$TM_PORT" \
        -D 'Time Machine Network Password' $GRANTS -w "$TM_PW" "$KC" >/dev/null
fi
unset TM_PW

security find-internet-password -s "$TM_HOST" -a "$TM_USER" "$KC" >/dev/null
echo "Eintrag fuer $TM_USER@$TM_HOST im System-Schluesselbund angelegt."
