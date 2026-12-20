#!/usr/bin/env bash
# =============================================================================
#  trmm-update.sh – Tactical RMM Update-Hilfscript  (Community Script)
#  Wird in /usr/local/bin/trmm-update installiert (via Cloud-Init)
#
#  DISCLAIMER: Dieses Script ist ein unabhängiges Community-Projekt und steht
#  in keiner Verbindung zu AmidaWare LLC. Es ruft das offizielle Update-Script
#  von amidaware/tacticalrmm auf GitHub auf, ohne es zu verändern.
#
#  Aufruf im TRMM-Container:
#    sudo trmm-update         – mit Rückfrage
#    sudo trmm-update --yes   – ohne Rückfrage
#
#  Oder direkt vom Proxmox-Host via SSH:
#    bash -c "$(curl -fsSL https://raw.githubusercontent.com/yodaeichen/tacticalrmm-proxmox/main/scripts/trmm-update.sh)"
# =============================================================================

set -euo pipefail
umask 077

JA=false
[[ "${1:-}" == "--yes" ]] && JA=true
LOCAL_SETTINGS="/rmm/api/tacticalrmm/tacticalrmm/local_settings.py"
SETTINGS="/rmm/api/tacticalrmm/tacticalrmm/settings.py"
BACKUP_DIR="/opt/trmm-backups/pre-update-$(date +%Y%m%d_%H%M%S)"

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

# ─── Root-Check ───────────────────────────────────────────────────────────────
if [[ "$(id -u)" -ne 0 ]]; then
  exec sudo "$0" "$@"
fi

# ─── Header ───────────────────────────────────────────────────────────────────
clear 2>/dev/null || true
echo ""
echo -e " ${BOLD}${BL}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${CL}"
echo -e " ${BOLD}   Tactical RMM – Update  ${DIM}(Community Script)${CL}"
echo -e " ${DIM}   $(date '+%d.%m.%Y %H:%M:%S')${CL}"
echo -e " ${BOLD}${BL}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${CL}"
echo ""

# ─── TRMM-Installation prüfen ─────────────────────────────────────────────────
check_trmm_installed() {
  if [[ ! -d /rmm ]]; then
    msg_error "Tactical RMM ist nicht installiert! (/rmm nicht gefunden)"
  fi
  if ! id tactical &>/dev/null; then
    msg_error "User 'tactical' nicht gefunden. TRMM korrekt installiert?"
  fi
}

# ─── Services stoppen ─────────────────────────────────────────────────────────
stop_services() {
  msg_info "Stoppe TRMM-Services"
  local services=(
    "rmm.service"
    "daphne.service"
    "celery.service"
    "celerybeat.service"
    "meshcentral.service"
  )
  for svc in "${services[@]}"; do
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
      systemctl stop "$svc" 2>/dev/null || true
    fi
  done
  msg_ok "Services gestoppt"
}

# ─── Backup vor Update ────────────────────────────────────────────────────────
pre_update_backup() {
  msg_info "Erstelle Pre-Update-Backup"
  local db conf_backup="${BACKUP_DIR}/config"
  mkdir -p "$conf_backup"
  chmod 700 /opt/trmm-backups

  for db in tacticalrmm meshcentral; do
    # MeshCentral liegt nur bei neueren Installationen in PostgreSQL
    if [[ "$db" == meshcentral ]] && ! grep -qs postgres /meshcentral/meshcentral-data/config.json; then continue; fi
    if ! (cd / && sudo -u postgres pg_dump "$db") | gzip > "${BACKUP_DIR}/${db}.sql.gz"; then
      msg_error "Datenbank ${db} konnte nicht gesichert werden. Das Update wurde nicht gestartet."
    fi
  done
  cp -a "$LOCAL_SETTINGS" "$conf_backup/" || msg_error "local_settings.py konnte nicht gesichert werden. Das Update wurde nicht gestartet."
  cp -a /etc/nginx/sites-available/{rmm,frontend,meshcentral}.conf "$conf_backup/" 2>/dev/null || true
  msg_ok "Pre-Update-Backup: ${BACKUP_DIR}"
}

# ─── Offizielles TRMM-Update ──────────────────────────────────────────────────
run_official_update() {
  msg_info "Lade offizielles Update-Script"
  local update_script; update_script=$(mktemp /tmp/trmm_update.XXXXXX)
  if ! curl -fsSL https://raw.githubusercontent.com/amidaware/tacticalrmm/master/update.sh \
    -o "$update_script" 2>/dev/null; then
    msg_error "Konnte Update-Script nicht herunterladen!"
  fi
  chown tactical "$update_script"
  msg_ok "Update-Script geladen"

  echo ""
  divider
  echo -e " ${BL}Führe offizielles TRMM-Update aus...${CL}"
  divider
  echo ""

  # Als tactical-User ausführen (wie von TRMM vorgeschrieben)
  if (cd /home/tactical 2>/dev/null || cd /; sudo -H -u tactical bash "$update_script"); then
    rm -f "/tmp/$(basename "${update_script:?}")"
    return 0
  else
    rm -f "/tmp/$(basename "${update_script:?}")"
    return 1
  fi
}

# ─── Services neu starten ─────────────────────────────────────────────────────
start_services() {
  msg_info "Starte TRMM-Services neu"
  local services=(
    "meshcentral.service"
    "rmm.service"
    "daphne.service"
    "celery.service"
    "celerybeat.service"
    "nginx.service"
  )
  for svc in "${services[@]}"; do
    if systemctl list-unit-files "$svc" &>/dev/null; then
      systemctl start "$svc" 2>/dev/null || true
      sleep 1
    fi
  done
  msg_ok "Services gestartet"
}

# ─── Status-Check ─────────────────────────────────────────────────────────────
check_services_status() {
  echo ""
  divider
  echo -e " ${BOLD}Service-Status nach Update:${CL}"
  divider
  local services=("rmm" "daphne" "celery" "celerybeat" "meshcentral" "nginx")
  for svc in "${services[@]}"; do
    if systemctl is-active --quiet "${svc}.service" 2>/dev/null; then
      printf "  ${CM} %-18s ${GN}aktiv${CL}\n" "${svc}"
    elif systemctl list-unit-files "${svc}.service" &>/dev/null 2>&1; then
      printf "  ${CROSS} %-18s ${RD}INAKTIV${CL}\n" "${svc}"
    fi
  done

  # TRMM-Version ermitteln
  local version=""
  if [[ -f $SETTINGS ]]; then
    version=$(grep -oP "(?<=TRMM_VERSION = \")[^\"]*" $SETTINGS 2>/dev/null || echo "unbekannt")
  fi
  echo ""
  [[ -n "$version" ]] && echo -e "  ${INFO} Installierte Version: ${BOLD}${version}${CL}"
  divider
  echo ""
}

# ─── Hauptprogramm ────────────────────────────────────────────────────────────
check_trmm_installed

echo -e " ${INFO} Dieses Script:"
echo -e "   1. Erstellt ein Pre-Update-Backup"
echo -e "   2. Führt das offizielle TRMM-Update aus"
echo -e "   3. Zeigt den Service-Status danach"
echo ""
if [[ "$JA" == false ]]; then
  read -rp " Update jetzt starten? [J/n]: " confirm
  [[ "${confirm,,}" == "n" ]] && { echo " Abgebrochen."; exit 0; }
fi
echo ""

pre_update_backup

if run_official_update; then
  msg_ok "Update erfolgreich abgeschlossen!"
  start_services
  check_services_status
  echo -e " ${DIM}Pre-Update-Backup verfügbar unter: ${BACKUP_DIR}${CL}"
  echo ""
else
  msg_error "Update fehlgeschlagen! Backup verfügbar: ${BACKUP_DIR}"
fi
