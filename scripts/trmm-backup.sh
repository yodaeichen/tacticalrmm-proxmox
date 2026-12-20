#!/usr/bin/env bash
# =============================================================================
#  trmm-backup.sh – Tactical RMM Backup-Hilfscript  (Community Script)
#  Wird in /usr/local/bin/trmm-backup installiert (via Cloud-Init)
#
#  DISCLAIMER: Dieses Script ist ein unabhängiges Community-Projekt und steht
#  in keiner Verbindung zu AmidaWare LLC. "Tactical RMM" ist eine eingetragene
#  Marke von AmidaWare LLC.
#
#  Aufruf im TRMM-Container:
#    sudo trmm-backup           – Interaktiv
#    sudo trmm-backup --auto    – Automatisch (für Cron), kein Bestätigungsdialog
#    sudo trmm-backup --list    – Vorhandene Backups anzeigen
#    sudo trmm-backup --restore – Backup wiederherstellen
#
#  Backup-Ziel: /opt/trmm-backups/ (lokal im Container)
#  Retention:   7 Backups (älteste werden automatisch gelöscht)
# =============================================================================

set -euo pipefail
umask 077   # Backups enthalten Passwörter und private Schlüssel

# ─── Farben ───────────────────────────────────────────────────────────────────
YW="\033[33m"; BL="\033[36m"; RD="\033[01;31m"
GN="\033[1;92m"; CL="\033[m"; BOLD="\033[1m"; DIM="\033[2m"
BFR="\\r\\033[K"; HOLD=" "
CM="${GN}✓${CL}"; CROSS="${RD}✗${CL}"; INFO="${BL}ℹ${CL}"; WARN="${YW}⚠${CL}"

msg_info()  { local msg="$1"; echo -ne " ${HOLD} ${YW}${msg}...${CL}"; }
msg_ok()    { local msg="$1"; echo -e "${BFR} ${CM} ${GN}${msg}${CL}"; }
msg_error() { local msg="$1"; echo -e "${BFR} ${CROSS} ${RD}${msg}${CL}"; exit 1; }
msg_warn()  { local msg="$1"; echo -e " ${WARN} ${YW}${msg}${CL}"; }
divider()   { echo -e "${DIM}$(printf '━%.0s' {1..58})${CL}"; }

# ─── Konfiguration ────────────────────────────────────────────────────────────
BACKUP_BASE="/opt/trmm-backups"
RETENTION=7          # Anzahl Backups die behalten werden
DB_NAME="tacticalrmm"
MESH_DB="meshcentral"
LOCAL_SETTINGS="/rmm/api/tacticalrmm/tacticalrmm/local_settings.py"
SETTINGS="/rmm/api/tacticalrmm/tacticalrmm/settings.py"
MESH_CONFIG="/meshcentral/meshcentral-data/config.json"
FEHLER=0
TS=$(date +%Y%m%d_%H%M%S)
BACKUP_DIR="${BACKUP_BASE}/${TS}"
AUTO_MODE=false
LIST_MODE=false
RESTORE_MODE=false

# ─── Argumente auswerten ──────────────────────────────────────────────────────
for arg in "$@"; do
  case "$arg" in
    --auto)    AUTO_MODE=true ;;
    --list)    LIST_MODE=true ;;
    --restore) RESTORE_MODE=true ;;
  esac
done

# ─── Root-Check ───────────────────────────────────────────────────────────────
if [[ "$(id -u)" -ne 0 ]]; then
  exec sudo "$0" "$@"
fi

# ─── Header (nicht im Auto-Modus) ─────────────────────────────────────────────
if [[ "$AUTO_MODE" == false ]]; then
  clear 2>/dev/null || true
  echo ""
  echo -e " ${BOLD}${YW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${CL}"
  echo -e " ${BOLD}   Tactical RMM – Backup  ${DIM}(Community Script)${CL}"
  echo -e " ${DIM}   $(date '+%d.%m.%Y %H:%M:%S')${CL}"
  echo -e " ${BOLD}${YW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${CL}"
  echo ""
fi

# ─── Backup-Liste anzeigen ────────────────────────────────────────────────────
list_backups() {
  echo ""
  divider
  echo -e " ${BOLD}Vorhandene Backups in ${BACKUP_BASE}:${CL}"
  divider

  if [[ ! -d "$BACKUP_BASE" ]] || [[ -z "$(ls -A "$BACKUP_BASE" 2>/dev/null)" ]]; then
    echo -e " ${DIM}Keine Backups gefunden.${CL}"
    echo ""
    return
  fi

  local count=0
  while IFS= read -r dir; do
    if [[ -d "$dir" ]]; then
      local size; size=$(du -sh "$dir" 2>/dev/null | cut -f1)
      printf "  ${BL}%-20s${CL}  %s\n" "$(basename "$dir")" "${size}"
      count=$((count + 1))
    fi
  done < <(ls -d "${BACKUP_BASE}"/[0-9]* 2>/dev/null | sort -r)

  echo ""
  echo -e "  ${DIM}${count} Backup(s) gesamt | Retention: ${RETENTION}${CL}"
  divider
  echo ""
}

# ─── TRMM-Installation prüfen ─────────────────────────────────────────────────
check_trmm() {
  if [[ ! -d /rmm ]]; then
    msg_error "Tactical RMM nicht gefunden (/rmm fehlt)!"
  fi
}

# ─── Datenbanken sichern ──────────────────────────────────────────────────────
fehler() { msg_warn "$1"; FEHLER=$((FEHLER + 1)); }

dump_db() {
  local db="$1" ziel="$2"
  msg_info "Sichere Datenbank ${db}"
  # pipefail: Sonst fiele nicht auf, wenn pg_dump scheitert und gzip eine leere Datei schreibt
  if (cd / && sudo -u postgres pg_dump "$db") 2>"${BACKUP_DIR}/${db}.log" | gzip > "$ziel" && gzip -t "$ziel"; then
    rm -f "${BACKUP_DIR:?}/${db:?}.log"
    msg_ok "Datenbank ${db} gesichert ($(du -sh "$ziel" | cut -f1))"
  else
    fehler "Datenbank ${db} NICHT gesichert: $(tail -n 1 "${BACKUP_DIR}/${db}.log" 2>/dev/null)"
  fi
}

backup_database() {
  dump_db "$DB_NAME" "${BACKUP_DIR}/db.sql.gz"
  if [[ -f "$MESH_CONFIG" ]] && grep -q postgres "$MESH_CONFIG"; then
    dump_db "$MESH_DB" "${BACKUP_DIR}/mesh-db.sql.gz"
  elif [[ -f "$MESH_CONFIG" ]]; then
    fehler "MeshCentral nutzt kein PostgreSQL. Diese Datenbank sichert das Script nicht, bitte /rmm/backup.sh verwenden."
  fi
}

# ─── Konfigurationsdateien sichern ────────────────────────────────────────────
backup_config() {
  msg_info "Sichere Konfigurationsdateien"
  local conf_dir="${BACKUP_DIR}/config" f ok=true
  mkdir -p "$conf_dir"
  if [[ ! -f "$LOCAL_SETTINGS" ]]; then
    fehler "${LOCAL_SETTINGS} nicht gefunden"
    ok=false
  fi

  local files=(
    "$LOCAL_SETTINGS"
    "$MESH_CONFIG"
    /etc/nginx/sites-available/{rmm,frontend,meshcentral}.conf
    /etc/systemd/system/{rmm,daphne,celery,celerybeat,nats,nats-api,meshcentral}.service
    /etc/conf.d
    /etc/letsencrypt
    /etc/ssl/tactical
  )
  # Eigene Zertifikate (CERT_FILE/KEY_FILE in local_settings.py)
  if [[ -f "$LOCAL_SETTINGS" ]]; then
    while IFS= read -r f; do files+=("$f"); done \
      < <(sed -nE "s/^(CERT_FILE|KEY_FILE)[[:space:]]*=[[:space:]]*[\"']([^\"']+)[\"'].*/\2/p" "$LOCAL_SETTINGS")
  fi

  for f in "${files[@]}"; do
    [[ -e "$f" ]] || continue
    # Verzeichnisstruktur beibehalten
    mkdir -p "${conf_dir}$(dirname "$f")"
    cp -a "$f" "${conf_dir}$(dirname "$f")/" || { fehler "${f} nicht gesichert"; ok=false; }
  done
  [[ "$ok" == false ]] || msg_ok "Konfiguration gesichert"
}

# ─── Ordner packen ────────────────────────────────────────────────────────────
# tar meldet 1, wenn sich eine Datei während des Lesens geändert hat. Das ist im laufenden Betrieb normal.
packe() {
  local name="$1" ziel="$2" rc=0; shift 2
  msg_info "Sichere ${name}"
  tar -czf "$ziel" "$@" 2>"${ziel}.log" || rc=$?
  if [[ $rc -le 1 ]]; then
    rm -f "${BACKUP_DIR:?}/$(basename "${ziel:?}").log"
    msg_ok "${name} gesichert"
  else
    fehler "${name} NICHT gesichert: $(tail -n 1 "${ziel}.log")"
  fi
}

backup_meshcentral() {
  if [[ -d /meshcentral/meshcentral-data ]]; then
    packe "MeshCentral-Daten" "${BACKUP_DIR}/meshcentral-data.tar.gz" -C /meshcentral meshcentral-data
  else
    msg_warn "MeshCentral-Daten nicht gefunden (übersprungen)"
  fi
}

backup_codebase() {
  # Nur wichtige Teile, kein virtualenv
  packe "TRMM-API" "${BACKUP_DIR}/rmm-api.tar.gz" \
    --exclude='rmm/api/env' --exclude='rmm/api/.git' --exclude='__pycache__' --exclude='*.pyc' \
    -C / rmm/api
}

# ─── Backup-Manifest erstellen ────────────────────────────────────────────────
create_manifest() {
  local version=""
  [[ -f "$SETTINGS" ]] && \
    version=$(grep -oP "(?<=TRMM_VERSION = \")[^\"]*" "$SETTINGS" 2>/dev/null || echo "unbekannt")

  cat > "${BACKUP_DIR}/MANIFEST.txt" <<MANIFEST
Tactical RMM Backup
===================
Datum:      $(date '+%d.%m.%Y %H:%M:%S')
Hostname:   $(hostname)
TRMM-Ver.:  ${version:-unbekannt}
OS:         $(lsb_release -ds 2>/dev/null || uname -sr)

Enthaltene Dateien:
$(ls -lh "${BACKUP_DIR}" 2>/dev/null)

Backup erstellt von: trmm-backup.sh
MANIFEST
  msg_ok "Manifest erstellt"
}

# ─── Alte Backups bereinigen ──────────────────────────────────────────────────
cleanup_old_backups() {
  msg_info "Bereinige alte Backups (Retention: ${RETENTION})"
  local dirs=()
  while IFS= read -r d; do
    dirs+=("$d")
  done < <(ls -d "${BACKUP_BASE}"/[0-9]* 2>/dev/null | sort)

  local count=${#dirs[@]}
  if [[ $count -gt $RETENTION ]]; then
    local to_delete=$((count - RETENTION))
    for ((i=0; i<to_delete; i++)); do
      rm -rf "${BACKUP_BASE:?}/$(basename "${dirs[$i]:?}")"
    done
    msg_ok "${to_delete} alte(s) Backup(s) gelöscht"
  else
    msg_ok "Keine alten Backups zu löschen (${count}/${RETENTION})"
  fi
}

# ─── Backup wiederherstellen ──────────────────────────────────────────────────
restore_backup() {
  echo ""
  divider
  echo -e " ${BOLD}${RD}BACKUP WIEDERHERSTELLEN${CL}"
  divider
  echo -e " ${WARN} Dies überschreibt die aktuelle TRMM-Installation!"
  echo ""

  list_backups

  local -a BACKUPS=()
  while IFS= read -r d; do
    BACKUPS+=("$(basename "$d")")
  done < <(ls -d "${BACKUP_BASE}"/[0-9]* 2>/dev/null | sort -r)

  if [[ ${#BACKUPS[@]} -eq 0 ]]; then
    msg_error "Keine Backups vorhanden!"
  fi

  echo -e " Verfügbare Backups:"
  PS3=" Auswahl: "
  select b in "${BACKUPS[@]}"; do
    [[ -n "$b" ]] && { RESTORE_TARGET="${BACKUP_BASE}/${b}"; break; }
  done

  echo ""
  echo -e " ${WARN} Backup ${BOLD}$(basename "$RESTORE_TARGET")${CL} wiederherstellen?"
  read -rp " Fortfahren? [ja/N]: " confirm
  [[ "${confirm}" != "ja" ]] && { echo " Abgebrochen."; exit 0; }

  # Erst prüfen, dann etwas anfassen
  [[ -f "${RESTORE_TARGET}/db.sql.gz" ]] || msg_error "In diesem Backup fehlt die Datenbank (db.sql.gz)."
  local f
  for f in "${RESTORE_TARGET}"/*.gz; do
    gzip -t "$f" || msg_error "Beschädigte Datei im Backup: ${f}. Es wurde nichts geändert."
  done

  # Zuerst in neue Datenbanken einspielen. Die laufenden bleiben unberührt, bis das geklappt hat.
  lade_db "$DB_NAME" "${RESTORE_TARGET}/db.sql.gz"
  if [[ -f "${RESTORE_TARGET}/mesh-db.sql.gz" ]]; then lade_db "$MESH_DB" "${RESTORE_TARGET}/mesh-db.sql.gz"; fi

  msg_info "Stoppe TRMM-Services"
  for svc in rmm daphne celery celerybeat nats-api nats meshcentral; do
    systemctl stop "${svc}.service" 2>/dev/null || true
  done
  msg_ok "Services gestoppt"

  tausche_db "$DB_NAME"
  if [[ -f "${RESTORE_TARGET}/mesh-db.sql.gz" ]]; then tausche_db "$MESH_DB"; fi

  local gesichert="${RESTORE_TARGET}/config${LOCAL_SETTINGS}"
  if [[ -f "$gesichert" ]]; then
    if [[ -f "$LOCAL_SETTINGS" ]]; then cp -a "$LOCAL_SETTINGS" "${LOCAL_SETTINGS}.vor_restore_${TS}"; fi
    cp -a "$gesichert" "$LOCAL_SETTINGS"
    msg_ok "local_settings.py wiederhergestellt"
  else
    msg_warn "local_settings.py ist nicht im Backup"
  fi

  if [[ -f "${RESTORE_TARGET}/meshcentral-data.tar.gz" ]]; then
    if [[ -d /meshcentral/meshcentral-data ]]; then
      mv /meshcentral/meshcentral-data "/meshcentral/meshcentral-data.vor_restore_${TS}"
    fi
    tar -xzpf "${RESTORE_TARGET}/meshcentral-data.tar.gz" -C /meshcentral
    msg_ok "MeshCentral-Daten wiederhergestellt"
  fi

  msg_info "Starte Services neu"
  for svc in nats nats-api rmm daphne celery celerybeat meshcentral nginx; do
    systemctl start "${svc}.service" 2>/dev/null || true
  done
  msg_ok "Services gestartet"

  echo ""
  msg_ok "Wiederherstellung abgeschlossen!"
  echo -e " ${INFO} Der vorherige Stand liegt noch mit 'vor_restore_${TS}' im Namen vor (Datenbanken, Dateien)."
  echo -e " ${INFO} Nginx, Zertifikate und Programmcode wurden nicht zurückgespielt. Sie liegen unter ${RESTORE_TARGET}."
  echo ""
}

# cd /: psql warnt sonst, wenn der Benutzer postgres das aktuelle Verzeichnis nicht lesen darf
pg() { (cd / && sudo -u postgres "$@"); }

lade_db() {
  local db="$1" datei="$2" neu="${1}_restore" owner
  msg_info "Spiele ${db} in eine neue Datenbank ein"
  pg dropdb --if-exists "$neu" 2>/dev/null || true
  pg createdb --template=template0 "$neu" || msg_error "Datenbank ${neu} nicht angelegt. Es wurde nichts geändert."
  if ! gzip -dc "$datei" | pg psql -q -v ON_ERROR_STOP=1 -d "$neu" >/dev/null; then
    pg dropdb --if-exists "$neu" || true
    msg_error "Einspielen von ${db} fehlgeschlagen. Die bisherige Installation ist unverändert."
  fi
  # Eigentümer wie bisher, sonst fehlen TRMM nach dem Tausch Rechte
  owner=$(pg psql -XtA -d postgres -c "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname='${db}'")
  if [[ -n "$owner" ]]; then pg psql -q -d postgres -c "ALTER DATABASE \"${neu}\" OWNER TO \"${owner}\""; fi
  msg_ok "${db} eingespielt"
}

tausche_db() {
  local db="$1" alt="${1}_vor_restore_${TS}"
  pg psql -q -v ON_ERROR_STOP=1 -d postgres >/dev/null <<SQL || msg_error "Tausch der Datenbank ${db} fehlgeschlagen. Die eingespielte Fassung liegt unter ${db}_restore."
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ('${db}', '${db}_restore') AND pid <> pg_backend_pid();
SELECT 'ALTER DATABASE "${db}" RENAME TO "${alt}"' WHERE EXISTS (SELECT 1 FROM pg_database WHERE datname='${db}') \gexec
ALTER DATABASE "${db}_restore" RENAME TO "${db}";
SQL
  msg_ok "Datenbank ${db} wiederhergestellt"
}

# ─── Hauptprogramm ────────────────────────────────────────────────────────────

# Modus: Liste anzeigen
if [[ "$LIST_MODE" == true ]]; then
  list_backups
  exit 0
fi

# Modus: Wiederherstellen
if [[ "$RESTORE_MODE" == true ]]; then
  restore_backup
  exit 0
fi

# Modus: Backup erstellen
check_trmm

if [[ "$AUTO_MODE" == false ]]; then
  echo -e " ${INFO} Backup-Inhalt:"
  echo -e "   • PostgreSQL-Datenbanken (TRMM und MeshCentral)"
  echo -e "   • Nginx-Konfiguration"
  echo -e "   • TRMM local_settings.py"
  echo -e "   • Let's Encrypt Zertifikate"
  echo -e "   • MeshCentral-Daten"
  echo -e "   • TRMM-API-Codebase"
  echo -e " ${INFO} Ziel: ${BOLD}${BACKUP_BASE}/${TS}${CL}"
  echo -e " ${INFO} Retention: ${BOLD}${RETENTION} Backups${CL}"
  echo ""
  read -rp " Backup jetzt erstellen? [J/n]: " confirm
  [[ "${confirm,,}" == "n" ]] && { echo " Abgebrochen."; exit 0; }
  echo ""
fi

# Backup-Verzeichnis anlegen
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_BASE"
[[ "$AUTO_MODE" == true ]] && echo "[$(date '+%d.%m.%Y %H:%M')] Starte automatisches Backup..."

backup_database
backup_config
backup_meshcentral
backup_codebase
create_manifest

# Ein unvollständiges Backup verdrängt keine guten und meldet einen Fehler. Behalten werden die letzten zwei davon.
if [[ $FEHLER -gt 0 ]]; then
  mv "$BACKUP_DIR" "${BACKUP_BASE}/unvollstaendig-${TS}"
  while IFS= read -r d; do
    rm -rf "${BACKUP_BASE:?}/unvollstaendig-${d:?}"
  done < <(find "$BACKUP_BASE" -maxdepth 1 -type d -name 'unvollstaendig-*' | sed 's/.*unvollstaendig-//' | sort -r | tail -n +3)
  echo "[$(date '+%d.%m.%Y %H:%M')] Backup UNVOLLSTÄNDIG (${FEHLER} Fehler): ${BACKUP_BASE}/unvollstaendig-${TS}" >&2
  exit 1
fi
cleanup_old_backups

# Abschluss
local_size=$(du -sh "$BACKUP_DIR" 2>/dev/null | cut -f1)

if [[ "$AUTO_MODE" == true ]]; then
  echo "[$(date '+%d.%m.%Y %H:%M')] Backup abgeschlossen: ${BACKUP_DIR} (${local_size})"
else
  echo ""
  divider
  echo -e " ${CM} ${BOLD}Backup erfolgreich erstellt!${CL}"
  divider
  echo -e "  Pfad:    ${BOLD}${BACKUP_DIR}${CL}"
  echo -e "  Größe:   ${BOLD}${local_size}${CL}"
  echo ""
  list_backups
fi
