#!/usr/bin/env bash
# =============================================================================
#  🏢 Open Workspace – Proxmox VE One-Click-Installer (LXC, nativ)
#  Repo:     https://github.com/HatchetMan111/OpenWorkspace-Proxmox
#  Upstream: https://github.com/dream-num/openworkspace (Apache-2.0, Beta)
#
#  Erstellt einen unprivilegierten Debian-13-LXC und installiert darin
#  Open Workspace (ows) – ein agentisches All-in-One-Workspace aus dem
#  Univer-Ökosystem: Office (Docs/Sheets/Slides/PDFs/Whiteboards/Tabellen),
#  Drive, Chat, Meet, Mail, Calendar, Projects, Flows und optionale KI-Agenten.
#
#  Kein Docker: Node.js 24 (offizielles NodeSource-Repo) + offizielles
#  npm-Paket openworkspace.io (GitHub-Release-Tarball, SHA-256-geprüft),
#  systemd-Service, SQLite standardmäßig, Web-UI auf Port 3010.
#
#  Aufruf (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh)"
#
#  Optionen (hinter dem schließenden Anführungszeichen bzw. mit --):
#    --id 150 --memory 8192 --disk 16 --admin-email du@example.org
#    --update | --status | --uninstall [--yes] | --debug | --non-interactive
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen in Kommentaren/Ausgaben sind Absicht
set -Eeuo pipefail

# ── Konstanten ──────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"
APP_NAME="Open Workspace"
APP_SLUG="openworkspace"
APP_PORT="3010"
UPSTREAM_URL="https://github.com/dream-num/openworkspace"
REPO_URL="https://github.com/HatchetMan111/OpenWorkspace-Proxmox"
RAW_URL="https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh"
NPM_PACKAGE="openworkspace.io"
NODE_MAJOR="24"
FALLBACK_VERSION="0.1.0-beta.3"
DATA_DIR="/var/lib/open-workspace"
ENV_FILE="/etc/open-workspace/server.env"
META_FILE="/etc/open-workspace/installer.env"
UNIT_PATH="/etc/systemd/system/openworkspace.service"
SERVICE_NAME="openworkspace"
SERVICE_USER="ows"
HEALTH_PATH="/workspace-api/health/ready"
LOGIN_PATH="/workspace-api/account/sign-in/password"
DEFAULT_OS="debian"
DEFAULT_OS_MAJOR="13"
ONE_LINER='bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh)"'

# ── Optionen (per Umgebungsvariable vorbelegbar, per Flag überschreibbar) ───
OPT_ID="${CTID:-}"
OPT_CORES="${CPU:-}"
OPT_MEMORY="${RAM:-${MEMORY:-}}"
OPT_DISK="${DISK:-}"
OPT_SWAP="${SWAP:-}"
OPT_BRIDGE="${BRIDGE:-}"
OPT_UNPRIV="${UNPRIV:-}"
OPT_STORAGE="${STORAGE:-}"
OPT_TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-}"
OPT_IP="${STATIC_IP:-}"
OPT_GATEWAY="${GATEWAY:-}"
OPT_CT_PASSWORD="${CT_PASSWORD:-}"
OPT_ADMIN_EMAIL="${ADMIN_EMAIL:-}"
OPT_ADMIN_NAME="${ADMIN_NAME:-}"
OPT_ADMIN_ORG="${ADMIN_ORG:-}"
OPT_ADMIN_PASSWORD="${APP_PASSWORD:-${ADMIN_PASSWORD:-}}"
OPT_VERSION="${APP_VERSION:-}"
OPT_HEAP_MB="${NODE_HEAP_MB:-}"

# ── Zustand ─────────────────────────────────────────────────────────────────
ACTION="install"
FORCE=0
ASSUME_YES=0
NON_INTERACTIVE=0
DEBUG=0
CURRENT_STAGE="Initialisierung"
LOG_FILE="${OPENWORKSPACE_LOG_FILE:-/tmp/openworkspace-install-$(date +%Y%m%d-%H%M%S).log}"
TMP_DIR=""
TEMPLATE_VOLID=""
CT_IP=""
CTID=""
CPU=4
RAM=8192
DISK=16
SWAP=2048
BRIDGE="vmbr0"
UNPRIV=1
STATIC_IP=""
GATEWAY=""
CT_PASSWORD=""
STORAGE=""
TEMPLATE_STORAGE="local"
ADMIN_EMAIL=""
ADMIN_NAME=""
ADMIN_ORG=""
ADMIN_PASSWORD=""
TARGET_VERSION=""
INSTALLED_VERSION=""
HEAP_MB=2048

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*"; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }
die()      { msg_err "$*"; exit 1; }

cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
on_error() {
  local ec=$1 line=$2 cmd=$3
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$ec"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CTID:-<noch nicht gesetzt>}"
    printf '================================================\n'
  } >&2
  if [[ -f "$LOG_FILE" ]]; then
    printf 'Letzte Logzeilen (%s):\n' "$LOG_FILE" >&2
    tail -n 25 "$LOG_FILE" 2>/dev/null | sed 's/^/    /' >&2 || true
  fi
  if [[ -n "${CTID:-}" ]] && pct status "$CTID" &>/dev/null; then
    printf 'Diagnose aus Container %s:\n' "$CTID" >&2
    pct exec "$CTID" -- bash -c '
      systemctl status openworkspace --no-pager -l 2>/dev/null | tail -n 15
      echo "--- journalctl -u openworkspace (letzte 30) ---"
      journalctl -u openworkspace -n 30 --no-pager 2>/dev/null | tail -n 30
      echo "--- Ports ---"
      ss -ltnp 2>/dev/null || true
    ' 2>/dev/null | sed 's/^/    /' >&2 || true
    printf 'Container %s wurde NICHT gelöscht. Inspektion: pct enter %s\n' "$CTID" "$CTID" >&2
  fi
  printf 'Vollständiges Log: %s\n' "$LOG_FILE" >&2
  printf 'Für vollen bash-Trace erneut mit --debug starten.\n' >&2
}

usage() {
  cat <<EOF
${APP_NAME}-Installer für Proxmox VE (LXC, nativ mit Node.js ${NODE_MAJOR})

Aufruf:
  bash -c "\$(wget --no-cache --no-cookies -qLO - ${RAW_URL})"
  ... gefolgt von Optionen (mit -- davor), z. B.:
  ... " -- --non-interactive --id 150 --admin-email du@example.org

Aktionen:
  --update             Open Workspace auf die neueste Version aktualisieren, Daten/Konfiguration erhalten
  --status             CT, Dienst, HTTP-Health, Version und Admin-Konto anzeigen
  --uninstall          Container inkl. Daten entfernen (mit --yes ohne Rückfrage)
  --force              bestehenden eigenen CT löschen und neu installieren (braucht --yes bzw. Rückfrage)
  --yes, -y            Rückfragen automatisch mit ja beantworten
  --debug, -x          Bash-Trace (set -x)
  --non-interactive    keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  -h, --help           diese Hilfe

Ressourcen / Container:
  --id ID              Container-ID (Default: bestehender CT mit Hostname ${APP_SLUG}, sonst nächste freie ID)
  --cores N            vCPUs (Default: 4 – Upstream-Empfehlung für 1–50 Plätze)
  --memory MB          RAM in MB (Default: 8192 – Upstream-Minimum für 1–50 Plätze)
  --disk GB            Root-Disk in GB (Default: 16; produktiv ≥ 250 GB einplanen, per pct resize erweiterbar)
  --swap MB            Swap in MB (Default: 2048)
  --storage NAME       Storage für rootfs (Default: automatisch, Thin-Pool mit Reserve zuerst)
  --template-storage S Template-Storage (Default: local)
  --bridge BR          Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR            statische IP statt DHCP (z. B. 192.168.1.50/24)
  --gateway IP         Gateway (bei statischer IP)
  --ct-password PW     Root-Passwort des Containers (leer = generieren)
  --privileged         privilegierten Container statt unprivileged (nicht empfohlen)

Open-Workspace-Konfiguration:
  --admin-email MAIL   E-Mail des ersten Administrators (Default: admin@openworkspace.local)
  --admin-name NAME    Anzeigename des Administrators (Default: Administrator)
  --admin-org NAME     Name der Organisation (Default: Open Workspace)
  --admin-password PW  Admin-Passwort (≥ 12 Zeichen; Alias: --password; leer = generieren, wird in der Summary angezeigt)
  --heap-mb MB         NODE_OPTIONS=--max-old-space-size (Default: 2048)
  --version TAG        npm-Paketversion von ${NPM_PACKAGE} (Default: neueste vom npm-Registry, Fallback ${FALLBACK_VERSION})

Umgebungsvariablen: CTID CPU RAM MEMORY DISK SWAP STORAGE TEMPLATE_STORAGE BRIDGE UNPRIV
  STATIC_IP GATEWAY CT_PASSWORD ADMIN_EMAIL ADMIN_NAME ADMIN_ORG APP_PASSWORD ADMIN_PASSWORD
  APP_VERSION NODE_HEAP_MB

Ablauf nach dem Paste: Storage-/Template-Wahl → unprivilegierter Debian-13-LXC
(nesting=1,keyctl=1,onboot=1) → Node.js ${NODE_MAJOR} (NodeSource) → offizielles npm-Paket
${NPM_PACKAGE} (GitHub-Release-Tarball, SHA-256-geprüft), Web-UI auf Port ${APP_PORT} → Systembenutzer ${SERVICE_USER},
Datenverzeichnis ${DATA_DIR}, ${ENV_FILE} → systemd-Unit ${SERVICE_NAME} → Ersteinrichtung
des Administrator-Kontos über den Einmal-Setup-Link → Verifikation (Health + Login).

Beispiele:
  ${ONE_LINER} -- --non-interactive --id 150 --admin-email du@example.org --admin-password 'Geheim12345678'
  ${ONE_LINER} -- --update --id 150
  ${ONE_LINER} -- --status --id 150
  ${ONE_LINER} -- --uninstall --id 150 --yes
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
parse_args() {
  if [[ "$0" == -* && "$0" != "--" ]]; then
    set -- "$0" "$@"
  fi
  local arg val
  while (( $# > 0 )); do
    arg="$1"; shift
    case "$arg" in
      ""|"--"|"\""|"'") continue ;;
      --update) ACTION="update" ;;
      --status) ACTION="status" ;;
      --uninstall) ACTION="uninstall" ;;
      --force) FORCE=1 ;;
      --yes|-y) ASSUME_YES=1 ;;
      --debug|-x) DEBUG=1 ;;
      --non-interactive) NON_INTERACTIVE=1 ;;
      --privileged) OPT_UNPRIV="0" ;;
      -h|--help) usage; exit 0 ;;
      --id|--cores|--cpu|--memory|--disk|--swap|--storage|--template-storage|--bridge|--ip|--gateway|\
      --ct-password|--admin-email|--admin-name|--admin-org|--admin-password|--app-password|--password|\
      --version|--heap-mb)
        if (( $# < 1 )); then
          msg_err "Option $arg braucht einen Wert."; usage; exit 1
        fi
        val="$1"; shift
        case "$arg" in
          --id) OPT_ID="$val" ;;
          --cores|--cpu) OPT_CORES="$val" ;;
          --memory) OPT_MEMORY="$val" ;;
          --disk) OPT_DISK="$val" ;;
          --swap) OPT_SWAP="$val" ;;
          --storage) OPT_STORAGE="$val" ;;
          --template-storage) OPT_TEMPLATE_STORAGE="$val" ;;
          --bridge) OPT_BRIDGE="$val" ;;
          --ip) OPT_IP="$val" ;;
          --gateway) OPT_GATEWAY="$val" ;;
          --ct-password) OPT_CT_PASSWORD="$val" ;;
          --admin-email) OPT_ADMIN_EMAIL="$val" ;;
          --admin-name) OPT_ADMIN_NAME="$val" ;;
          --admin-org) OPT_ADMIN_ORG="$val" ;;
          --admin-password|--app-password|--password) OPT_ADMIN_PASSWORD="$val" ;;
          --version) OPT_VERSION="$val" ;;
          --heap-mb) OPT_HEAP_MB="$val" ;;
        esac
        ;;
      *)
        msg_err "Unbekannte Option: $arg"
        usage
        exit 1
        ;;
    esac
  done
}

# ── Prüfungen ───────────────────────────────────────────────────────────────
require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
}
require_pve() {
  local c
  for c in pct qm pvesh pvesm pveam; do
    command -v "$c" >/dev/null 2>&1 || die "$c nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
  done
}

validate_id_format() {
  local id=$1
  [[ "$id" =~ ^[1-9][0-9]*$ ]] || { msg_err "Ungültige Container-ID: '$id' (numerisch erwartet)."; return 1; }
  (( id >= 100 && id <= 999999999 )) || { msg_err "Ungültige Container-ID: $id (100–999999999)."; return 1; }
  return 0
}

validate_ipv4_cidr() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
  local ip=${1%/*} o
  local IFS=.
  # shellcheck disable=SC2086
  for o in $ip; do
    (( 10#$o <= 255 )) || return 1
  done
  return 0
}
validate_ipv4() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local o
  local IFS=.
  # shellcheck disable=SC2086
  for o in $1; do
    (( 10#$o <= 255 )) || return 1
  done
  return 0
}
validate_email() {
  [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]
}
no_newline() { [[ ! "$1" =~ $'\n' && ! "$1" =~ $'\r' ]]; }
no_whitespace() { [[ ! "$1" =~ [[:space:]] ]]; }

validate_options() {
  local mode="${1:-install}"   # install|update
  [[ "$mode" == "install" || "$mode" == "update" ]] || { msg_err "Interner Fehler: Modus $mode"; return 1; }
  if [[ -n "$OPT_ID" ]]; then
    validate_id_format "$OPT_ID" || return 1
  fi
  if [[ -n "$OPT_CORES" ]]; then
    [[ "$OPT_CORES" =~ ^[0-9]+$ ]] && (( OPT_CORES >= 1 && OPT_CORES <= 64 )) || { msg_err "--cores muss 1–64 sein."; return 1; }
  fi
  if [[ -n "$OPT_MEMORY" ]]; then
    [[ "$OPT_MEMORY" =~ ^[0-9]+$ ]] && (( OPT_MEMORY >= 1024 && OPT_MEMORY <= 262144 )) || { msg_err "--memory muss 1024–262144 MB sein."; return 1; }
  fi
  if [[ -n "$OPT_DISK" ]]; then
    [[ "$OPT_DISK" =~ ^[0-9]+$ ]] && (( OPT_DISK >= 4 && OPT_DISK <= 4096 )) || { msg_err "--disk muss 4–4096 GB sein."; return 1; }
  fi
  if [[ -n "$OPT_SWAP" ]]; then
    [[ "$OPT_SWAP" =~ ^[0-9]+$ ]] && (( OPT_SWAP >= 0 && OPT_SWAP <= 262144 )) || { msg_err "--swap muss 0–262144 MB sein."; return 1; }
  fi
  if [[ -n "$OPT_HEAP_MB" ]]; then
    [[ "$OPT_HEAP_MB" =~ ^[0-9]+$ ]] && (( OPT_HEAP_MB >= 512 && OPT_HEAP_MB <= 16384 )) || { msg_err "--heap-mb muss 512–16384 sein."; return 1; }
  fi
  if [[ -n "$OPT_UNPRIV" ]]; then
    [[ "$OPT_UNPRIV" == "0" || "$OPT_UNPRIV" == "1" ]] || { msg_err "UNPRIV muss 0 oder 1 sein."; return 1; }
  fi
  if [[ -n "$OPT_IP" ]]; then
    validate_ipv4_cidr "$OPT_IP" || { msg_err "Ungültige statische IP/CIDR: '$OPT_IP' (z. B. 192.168.1.50/24)."; return 1; }
  fi
  if [[ -n "$OPT_GATEWAY" ]]; then
    validate_ipv4 "$OPT_GATEWAY" || { msg_err "Ungültiges Gateway: '$OPT_GATEWAY'."; return 1; }
    [[ -n "$OPT_IP" ]] || { msg_err "--gateway braucht auch --ip."; return 1; }
  fi
  if [[ -n "$OPT_STORAGE" ]] && ! no_whitespace "$OPT_STORAGE"; then msg_err "Storage-Name darf keine Leerzeichen enthalten."; return 1; fi
  if [[ -n "$OPT_TEMPLATE_STORAGE" ]] && ! no_whitespace "$OPT_TEMPLATE_STORAGE"; then msg_err "Template-Storage darf keine Leerzeichen enthalten."; return 1; fi
  if [[ -n "$OPT_BRIDGE" ]] && ! no_whitespace "$OPT_BRIDGE"; then msg_err "Bridge darf keine Leerzeichen enthalten."; return 1; fi
  if [[ -n "$OPT_VERSION" ]] && ! [[ "$OPT_VERSION" =~ ^[0-9A-Za-z][0-9A-Za-z.+-]*$ ]]; then
    msg_err "Ungültige Version: '$OPT_VERSION'."; return 1
  fi
  if [[ -n "$OPT_ADMIN_EMAIL" ]]; then
    validate_email "$OPT_ADMIN_EMAIL" || { msg_err "Ungültige Admin-E-Mail: '$OPT_ADMIN_EMAIL'."; return 1; }
  fi
  if [[ -n "$OPT_ADMIN_NAME" ]]; then
    no_newline "$OPT_ADMIN_NAME" && [[ -n "${OPT_ADMIN_NAME// }" ]] || { msg_err "--admin-name darf nicht leer sein."; return 1; }
  fi
  if [[ -n "$OPT_ADMIN_ORG" ]]; then
    no_newline "$OPT_ADMIN_ORG" && [[ -n "${OPT_ADMIN_ORG// }" ]] || { msg_err "--admin-org darf nicht leer sein."; return 1; }
  fi
  if [[ -n "$OPT_ADMIN_PASSWORD" ]]; then
    no_newline "$OPT_ADMIN_PASSWORD" || { msg_err "--admin-password darf keinen Zeilenumbruch enthalten."; return 1; }
    (( ${#OPT_ADMIN_PASSWORD} >= 12 )) || { msg_err "--admin-password muss mindestens 12 Zeichen lang sein."; return 1; }
    (( ${#OPT_ADMIN_PASSWORD} <= 128 )) || { msg_err "--admin-password darf höchstens 128 Zeichen lang sein."; return 1; }
  fi
  if [[ -n "$OPT_CT_PASSWORD" ]] && ! no_newline "$OPT_CT_PASSWORD"; then
    msg_err "--ct-password darf keinen Zeilenumbruch enthalten."; return 1
  fi
  return 0
}

apply_option_defaults() {
  if [[ -n "$OPT_ID" ]]; then CTID="$OPT_ID"; fi
  if [[ -n "$OPT_CORES" ]]; then CPU="$OPT_CORES"; fi
  if [[ -n "$OPT_MEMORY" ]]; then RAM="$OPT_MEMORY"; fi
  if [[ -n "$OPT_DISK" ]]; then DISK="$OPT_DISK"; fi
  if [[ -n "$OPT_SWAP" ]]; then SWAP="$OPT_SWAP"; fi
  if [[ -n "$OPT_BRIDGE" ]]; then BRIDGE="$OPT_BRIDGE"; fi
  if [[ -n "$OPT_UNPRIV" ]]; then UNPRIV="$OPT_UNPRIV"; fi
  if [[ -n "$OPT_STORAGE" ]]; then STORAGE="$OPT_STORAGE"; fi
  if [[ -n "$OPT_TEMPLATE_STORAGE" ]]; then TEMPLATE_STORAGE="$OPT_TEMPLATE_STORAGE"; fi
  if [[ -n "$OPT_IP" ]]; then STATIC_IP="$OPT_IP"; fi
  if [[ -n "$OPT_GATEWAY" ]]; then GATEWAY="$OPT_GATEWAY"; fi
  if [[ -n "$OPT_CT_PASSWORD" ]]; then CT_PASSWORD="$OPT_CT_PASSWORD"; fi
  if [[ -n "$OPT_ADMIN_EMAIL" ]]; then ADMIN_EMAIL="$OPT_ADMIN_EMAIL"; fi
  if [[ -n "$OPT_ADMIN_NAME" ]]; then ADMIN_NAME="$OPT_ADMIN_NAME"; fi
  if [[ -n "$OPT_ADMIN_ORG" ]]; then ADMIN_ORG="$OPT_ADMIN_ORG"; fi
  if [[ -n "$OPT_ADMIN_PASSWORD" ]]; then ADMIN_PASSWORD="$OPT_ADMIN_PASSWORD"; fi
  if [[ -n "$OPT_HEAP_MB" ]]; then HEAP_MB="$OPT_HEAP_MB"; fi
  return 0
}

gen_password() {
  openssl rand -hex 12 2>/dev/null || printf '%s%s' "$(date +%s%N)" "$RANDOM" | sha256sum | cut -c1-24
}

# ── Proxmox-Helfer ──────────────────────────────────────────────────────────
ct_exists() { pct status "$1" &>/dev/null; }
qm_exists() { qm status "$1" &>/dev/null; }
container_running() {
  local st
  st=$(pct status "$CTID" 2>/dev/null) || return 1
  [[ "$st" == *running* ]]
}
pct_hostname() {
  pct config "$1" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname:/ {print $2; exit}' || true
}
find_ct_by_hostname() {
  pct list 2>/dev/null | LC_ALL=C awk -v n="$APP_SLUG" '
    NR > 1 && $NF == n { print $1 }' | sed -n '1p' || true
}
next_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  [[ "$id" =~ ^[1-9][0-9]*$ ]] || id=100
  while ct_exists "$id" || qm_exists "$id"; do
    id=$((id + 1))
  done
  printf '%s\n' "$id"
}
get_ct_ip() {
  pct exec "$1" -- ip -4 -o addr show dev eth0 2>/dev/null \
    | LC_ALL=C awk '$2 == "eth0" && $3 == "inet" && !found { split($4, a, "/"); print a[1]; found = 1 }' || true
}
wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i
  for (( i = 1; i <= 60; i++ )); do
    container_running && break
    sleep 1
  done
  if ! container_running; then
    msg_err "Container ${CTID} läuft nach 60 s nicht."
    pct status "$CTID" || true
    exit 1
  fi
  CT_IP=""
  for (( i = 1; i <= 90; i++ )); do
    CT_IP=$(get_ct_ip "$CTID")
    [[ -n "$CT_IP" ]] && break
    sleep 1
  done
  if [[ -z "$CT_IP" ]]; then
    msg_err "Container ${CTID} hat keine IPv4-Adresse erhalten."
    pct exec "$CTID" -- ip addr || true
    exit 1
  fi
  msg_ok "Container-IP: ${CT_IP}"
}

# Führt ein Skript (von stdin) im Container aus; Argumente als $1…$n.
ct_run() {
  local script
  script=$(cat)
  pct exec "$CTID" -- bash -c "$script" -- "$@"
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
pvesm_rows() {
  pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR == 1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4; avail = $(NF - 1)
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }'
}
select_storage() {
  CURRENT_STAGE="Storage-Wahl"
  local rows name type total avail reserve fits row
  if [[ -n "$STORAGE" ]]; then
    rows=$(pvesm_rows)
    row=$(printf '%s\n' "$rows" | LC_ALL=C awk -v n="$STORAGE" '$1 == n { print; exit }')
    [[ -n "$row" ]] || {
      msg_err "Storage '${STORAGE}' existiert nicht, ist inaktiv oder unterstützt kein rootdir."
      exit 1
    }
    read -r name type total avail <<< "$row"
    fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
    (( fits )) || {
      msg_err "Storage '${name}' hat nur ${avail} GB frei, ${DISK} GB sind nötig."
      exit 1
    }
    reserve=$(LC_ALL=C awk -v t="$total" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
    fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
    if (( ! fits )); then
      msg_warn "Storage '${name}' explizit vorgegeben – Reserve-Regel (${reserve} GB) nicht erfüllt: nach ${DISK} GB bleiben nur $(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { printf "%.1f", a - d }') GB frei."
    fi
    msg_info "Storage explizit gewählt: ${STORAGE} (${avail} GB frei)"
    return 0
  fi

  rows=$(pvesm_rows)
  local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
  while IFS= read -r row; do
    [[ -n "$row" ]] || continue
    read -r name type total avail <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        reserve=$(LC_ALL=C awk -v t="$total" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        if (( fits )) && [[ -z "$thin_pick" ]]; then
          thin_pick="$name"; thin_pick_avail="$avail"
        fi
        ;;
      dir|lvm)
        fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
        if (( fits )) && [[ -z "$other_pick" ]]; then
          other_pick="$name"; other_pick_avail="$avail"
        fi
        ;;
    esac
  done <<< "$rows"

  if [[ -n "$thin_pick" ]]; then
    STORAGE="$thin_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
  elif [[ -n "$other_pick" ]]; then
    STORAGE="$other_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (${other_pick_avail} GB frei)"
    msg_info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${STORAGE}."
  else
    msg_err "Kein Storage hat genug freien Platz für ${DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    msg_info "pvesm status prüfen, aufräumen, kleineres --disk wählen oder --storage explizit setzen."
    exit 1
  fi
}

select_template() {
  CURRENT_STAGE="Template"
  msg_info "Aktualisiere Template-Liste (pveam update)"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Liste"

  local arch tpl="" ver
  arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  for ver in "$DEFAULT_OS_MAJOR" 12; do
    tpl=$(pveam available --section system 2>/dev/null \
      | LC_ALL=C awk -v p="^${DEFAULT_OS}-${ver}-standard_" -v a="_${arch}.tar" \
          '$2 ~ p && index($2, a) { print $2 }' | sort -V | tail -n1)
    [[ -n "$tpl" ]] && break
  done
  [[ -n "$tpl" ]] || { msg_err "Kein Template ${DEFAULT_OS}-${DEFAULT_OS_MAJOR}/12-standard (${arch}) verfügbar."; exit 1; }

  local tpl_storage="$TEMPLATE_STORAGE"
  msg_info "Lade Template ${tpl} nach ${tpl_storage}"
  pveam download "$tpl_storage" "$tpl" >/dev/null 2>&1 || true

  TEMPLATE_VOLID=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
    {
      line = $0
      sub(/^.*\//, "", line)
      sub(/[[:space:]].*$/, "", line)
      if (line == b) { print $1; exit }
    }') || true
  [[ -n "$TEMPLATE_VOLID" ]] || {
    msg_err "Template ${tpl} wurde nicht in '${tpl_storage}' gefunden (pveam list ${tpl_storage})."
    exit 1
  }
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE}"
  if [[ -n "$STATIC_IP" ]]; then
    net+=",ip=${STATIC_IP}"
    [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CTID" "$TEMPLATE_VOLID"
    --hostname "$APP_SLUG"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$SWAP"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged "$UNPRIV"
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 0
    --description "${APP_SLUG} - ${REPO_URL}"
  )
  [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

  msg_info "Erstelle Container ${CTID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Disk, ${STORAGE}"
  pct create "${args[@]}"
  pct set "$CTID" --onboot 1 >/dev/null
  pct start "$CTID"
  local onboot_val
  onboot_val=$(pct config "$CTID" 2>/dev/null | LC_ALL=C awk -F': ' '/^onboot:/ { print $2; exit }' || true)
  if [[ "$onboot_val" != "1" ]]; then
    msg_warn "onboot steht nicht auf 1 – setze erneut."
    pct set "$CTID" --onboot 1 >/dev/null
  fi
  msg_ok "Container ${CTID} erstellt und gestartet"
}

# ── In-Container-Setup ──────────────────────────────────────────────────────
install_base_inner() {
  CURRENT_STAGE="Basis & Node.js ${NODE_MAJOR}"
  msg_info "Installiere Basis-Pakete und Node.js ${NODE_MAJOR}.x aus dem offiziellen NodeSource-Repo"
  ct_run "$NODE_MAJOR" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive
NODE_MAJOR="$1"

apt_retry() {
  local n
  for n in 1 2 3 4 5; do
    if apt-get -o Acquire::Retries=3 "$@"; then return 0; fi
    echo "apt-get $* fehlgeschlagen (Versuch ${n}/5, evtl. apt-Lock) – warte 10 s" >&2
    sleep 10
  done
  return 1
}

echo ">>> Paketliste aktualisieren"
apt_retry update -qq
apt_retry install -y -qq ca-certificates curl gnupg passwd

if ! node -e 'const [a,b]=process.versions.node.split(".").map(Number); process.exit(a>24||(a===24&&b>=7)?0:1)' >/dev/null 2>&1; then
  echo ">>> Node.js ${NODE_MAJOR}.x aus dem offiziellen NodeSource-Repo installieren"
  install -d -m 0755 /etc/apt/keyrings /etc/apt/sources.list.d
  curl -fsSL --retry 3 --retry-delay 2 https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
    | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  chmod 0644 /etc/apt/keyrings/nodesource.gpg
  echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
    > /etc/apt/sources.list.d/nodesource.list
  apt_retry update -qq
  apt_retry install -y -qq nodejs
else
  echo ">>> Node.js bereits vorhanden: $(node --version 2>/dev/null || echo unbekannt)"
fi

dpkg -s nodejs >/dev/null 2>&1 || { echo "nodejs ist nach der Installation nicht registriert." >&2; exit 1; }
apt-get check >/dev/null
command -v node >/dev/null 2>&1 || { echo "node-Binary fehlt nach der Installation." >&2; exit 1; }
command -v npm >/dev/null 2>&1 || { echo "npm fehlt nach der Installation." >&2; exit 1; }
node -e 'const [a,b]=process.versions.node.split(".").map(Number); if (!(a>24 || (a===24 && b>=7))) { console.error("Node >= 24.7 wird benötigt, ist " + process.versions.node); process.exit(1); }'
timedatectl set-timezone Europe/Berlin >/dev/null 2>&1 || true
echo ">>> Node.js $(node --version), npm $(npm --version)"
SCRIPT
}

resolve_latest_version() {
  local v=""
  if [[ -n "$OPT_VERSION" ]]; then
    printf '%s\n' "$OPT_VERSION"
    return 0
  fi
  v=$(pct exec "$CTID" -- node -e '
    const t = setTimeout(() => process.exit(1), 20000);
    fetch("https://registry.npmjs.org/openworkspace.io")
      .then((r) => r.json())
      .then((j) => { clearTimeout(t); const v = j["dist-tags"] && j["dist-tags"].latest; if (!v) process.exit(2); console.log(v); })
      .catch(() => process.exit(4));
  ' 2>/dev/null || true)
  if [[ "$v" =~ ^[0-9A-Za-z][0-9A-Za-z.+-]*$ ]]; then
    printf '%s\n' "$v"
  else
    msg_warn "npm-Registry nicht erreichbar – verwende gepinnten Fallback ${FALLBACK_VERSION}"
    printf '%s\n' "$FALLBACK_VERSION"
  fi
}

install_package_inner() { # $1 = Version
  local ver="$1"
  CURRENT_STAGE="Open-Workspace-Paket ${ver}"
  msg_info "Lade und installiere ${NPM_PACKAGE}@${ver} (offizielles GitHub-Release, SHA-256-geprüft)"
  ct_run "$ver" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
VER="$1"
mkdir -p /tmp/ows-install
TGZ="/tmp/ows-install/openworkspace.io-${VER}.tgz"
BASE="https://github.com/dream-num/openworkspace/releases/download/v${VER}"
dl=0
if curl -fsSL --retry 3 --retry-delay 2 --max-time 300 -o "$TGZ" "${BASE}/openworkspace.io-${VER}.tgz" \
   && curl -fsSL --retry 3 --retry-delay 2 --max-time 60 -o /tmp/ows-install/SHA256SUMS "${BASE}/SHA256SUMS"; then
  if grep -E "[[:space:]]openworkspace\.io-${VER}\.tgz\$" /tmp/ows-install/SHA256SUMS > /tmp/ows-install/entry.sha256 \
     && (cd /tmp/ows-install && sha256sum -c entry.sha256 >/dev/null 2>&1); then
    echo ">>> SHA-256 gegen die SHA256SUMS des GitHub-Releases geprüft"
    dl=1
  else
    echo ">>> WARNUNG: SHA-256-Prüfung gegen SHA256SUMS fehlgeschlagen – nutze npm-Registry-Fallback" >&2
    rm -f "$TGZ"
  fi
fi
npm_retry() {
  local n
  for n in 1 2 3; do
    if npm install -g --no-audit --no-fund --fetch-retries=3 --fetch-timeout=120000 "$@"; then return 0; fi
    echo "npm install fehlgeschlagen (Versuch ${n}/3, evtl. Registry-Publish-Race) – warte 10 s" >&2
    sleep 10
  done
  return 1
}
if [ "$dl" -eq 0 ]; then
  echo ">>> Installiere aus der npm-Registry (Integritätsprüfung durch npm): openworkspace.io@${VER}"
  npm_retry "openworkspace.io@${VER}"
else
  npm_retry "$TGZ"
fi
rm -rf /tmp/ows-install
command -v ows >/dev/null 2>&1 || { echo "ows-Befehl fehlt nach npm install -g" >&2; exit 1; }
[ -f "/usr/lib/node_modules/openworkspace.io/bin/open-workspace.mjs" ] || { echo "Paketpfad /usr/lib/node_modules/openworkspace.io fehlt" >&2; exit 1; }
echo ">>> Installiert: $(ows --version 2>/dev/null || echo unbekannt)"
SCRIPT
}

setup_service_inner() {
  CURRENT_STAGE="Benutzer, Konfiguration & systemd-Unit"
  msg_info "Lege Systembenutzer ${SERVICE_USER}, Datenverzeichnis ${DATA_DIR} und /etc an"
  ct_run <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
if ! id -u ows >/dev/null 2>&1; then
  useradd --system --user-group --home-dir /var/lib/open-workspace --shell /usr/sbin/nologin ows
fi
mkdir -p /var/lib/open-workspace /etc/open-workspace /etc/systemd/system
chown ows:ows /var/lib/open-workspace /etc/open-workspace
chmod 0750 /var/lib/open-workspace /etc/open-workspace
SCRIPT

  msg_info "Schreibe ${ENV_FILE} (0600, Besitzer ${SERVICE_USER})"
  cat <<EOF | pct exec "$CTID" -- tee "$ENV_FILE" >/dev/null
# Open Workspace – Konfiguration (Proxmox-Installer ${INSTALLER_VERSION})
# --update erhält diese Datei; eigene Änderungen bleiben stehen.
# HOST=0.0.0.0 bindet an alle Interfaces; WORKSPACE_AUTH=accounts = eigene Benutzerkonten.
HOST=0.0.0.0
WORKSPACE_AUTH=accounts
NODE_OPTIONS=--max-old-space-size=${HEAP_MB}
# Optional: automatische Univer-Office-Lizenz (Standard an; nur lokale/private IPs, keine Dokumente/Daten):
# WORKSPACE_EXCHANGE_AUTOMATIC_LICENSE=false
# Optional: feste Workspace-URL statt automatisch http://<CT-IP>:${APP_PORT}:
# WORKSPACE_URL=http://${CT_IP}:${APP_PORT}
EOF
  pct exec "$CTID" -- chown "${SERVICE_USER}:${SERVICE_USER}" "$ENV_FILE"
  pct exec "$CTID" -- chmod 0600 "$ENV_FILE"

  msg_info "Schreibe systemd-Unit ${SERVICE_NAME}.service"
  cat <<UNIT | pct exec "$CTID" -- tee "$UNIT_PATH" >/dev/null
[Unit]
Description=Open Workspace (OWS) – agentisches Workspace
Documentation=${UPSTREAM_URL}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
EnvironmentFile=${ENV_FILE}
ExecStart=/usr/bin/node /usr/lib/node_modules/${NPM_PACKAGE}/bin/open-workspace.mjs start --service --data ${DATA_DIR} --port ${APP_PORT}
Restart=always
RestartSec=3
TimeoutStopSec=45
KillSignal=SIGTERM
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full

[Install]
WantedBy=multi-user.target
UNIT
  pct exec "$CTID" -- chmod 0644 "$UNIT_PATH"
  pct exec "$CTID" -- systemctl daemon-reload
  pct exec "$CTID" -- systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
  pct exec "$CTID" -- systemctl restart "$SERVICE_NAME"
  msg_ok "Service ${SERVICE_NAME} aktiviert und gestartet"
}

write_meta_inner() { # $1 = Version
  cat <<EOF | pct exec "$CTID" -- tee "$META_FILE" >/dev/null
INSTALLER_VERSION=${INSTALLER_VERSION}
ADMIN_EMAIL=${ADMIN_EMAIL}
ADMIN_NAME=${ADMIN_NAME}
ADMIN_ORG=${ADMIN_ORG}
INSTALLED_VERSION=$1
EOF
  pct exec "$CTID" -- chmod 0600 "$META_FILE"
}

read_meta() { # $1 = Schlüssel
  pct exec "$CTID" -- cat "$META_FILE" 2>/dev/null | sed -n "s/^$1=//p" | head -n 1 || true
}

package_version_inner() {
  pct exec "$CTID" -- node -p 'JSON.parse(require("fs").readFileSync("/usr/lib/node_modules/openworkspace.io/package.json","utf8")).version' 2>/dev/null || true
}

wait_ready() {
  local i code="000"
  for (( i = 1; i <= 90; i++ )); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
    [[ "$code" == "200" ]] && return 0
    sleep 2
  done
  msg_err "Health-Check antwortet nach 180 s nicht (letzter HTTP-Code: ${code:-000})."
  return 1
}

get_setup_link() {
  pct exec "$CTID" -- bash -c '
    set -Eeuo pipefail
    export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    link=""
    for _ in $(seq 1 45); do
      link=$(journalctl -u openworkspace.service --no-pager -o cat 2>/dev/null | sed -n "s/^Set up the workspace: //p" | tail -n 1 || true)
      if [ -n "$link" ]; then printf "%s\n" "$link"; exit 0; fi
      sleep 2
    done
    exit 1
  ' 2>/dev/null || true
}

run_ows_setup() { # $1 = Link (leer = vorhandene Setup-Session nutzen), $2 = Passwort
  local link="$1" password="$2" rc=0
  if [[ -n "$link" ]]; then
    printf '%s\n' "$password" | pct exec "$CTID" -- bash -c '
      set -Eeuo pipefail
      export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
      exec ows setup "$1" --name "$2" --email "$3" --organization "$4" --password-stdin
    ' -- "$link" "$ADMIN_NAME" "$ADMIN_EMAIL" "$ADMIN_ORG" || rc=$?
  else
    printf '%s\n' "$password" | pct exec "$CTID" -- bash -c '
      set -Eeuo pipefail
      export PATH="${PATH:-}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
      exec ows setup --password-stdin
    ' || rc=$?
  fi
  return "$rc"
}

setup_admin() {
  CURRENT_STAGE="Ersteinrichtung (Administrator)"
  msg_info "Richte Administrator-Konto ${ADMIN_EMAIL} ein (Organisation: ${ADMIN_ORG})"
  local link rc=0 attempt=1
  link=$(get_setup_link)
  [[ -n "$link" ]] || die "Setup-Link nicht im Journal gefunden (journalctl -u ${SERVICE_NAME} -n 100 ansehen)."
  msg_ok "Einmal-Setup-Link vom Server gelesen"

  while true; do
    rc=0
    if (( attempt == 1 )); then
      run_ows_setup "$link" "$ADMIN_PASSWORD" || rc=$?
    else
      run_ows_setup "" "$ADMIN_PASSWORD" || rc=$?
    fi
    if (( rc == 0 )); then
      msg_ok "Administrator-Konto erstellt: ${ADMIN_EMAIL} (${ADMIN_ORG})"
      pct exec "$CTID" -- rm -rf /root/.config/open-workspace >/dev/null 2>&1 || true
      return 0
    fi
    if (( rc == 8 && attempt == 1 && ! NON_INTERACTIVE )); then
      msg_warn "Open Workspace hat das Passwort abgelehnt (zu häufig oder zu persönlich). Bitte ein anderes wählen."
      ask_password "Admin-Passwort für ${APP_NAME}" ADMIN_PASSWORD
      [[ -n "$ADMIN_PASSWORD" ]] || ADMIN_PASSWORD=$(gen_password)
      attempt=2
      continue
    fi
    die "Administrator-Einrichtung fehlgeschlagen (ows setup Exit ${rc}). Recovery: pct enter ${CTID} → ows setup --password-stdin"
  done
}

# ── Verifikation ────────────────────────────────────────────────────────────
json_escape() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

verify() {
  CURRENT_STAGE="Verifikation"
  local ok=1 i active=0 code="000" root_code="000" login_code="000" resp="" payload_file=""
  for (( i = 1; i <= 45; i++ )); do
    if pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
      active=1
      break
    fi
    sleep 2
  done
  if (( active )); then
    msg_ok "Service ${SERVICE_NAME} ist aktiv"
  else
    msg_err "Service ${SERVICE_NAME} ist NICHT aktiv"
    ok=0
  fi

  if (( ok )); then
    if wait_ready; then
      msg_ok "Health-Check: http://${CT_IP}:${APP_PORT}${HEALTH_PATH} → HTTP 200"
    else
      ok=0
    fi
  fi

  if (( ok )); then
    root_code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "http://${CT_IP}:${APP_PORT}/" 2>/dev/null || true)
    if [[ "$root_code" =~ ^(200|302|307)$ ]]; then
      msg_ok "Web-UI: http://${CT_IP}:${APP_PORT}/ → HTTP ${root_code}"
    else
      msg_err "Web-UI antwortet mit HTTP ${root_code:-000}"
      ok=0
    fi
  fi

  if (( ok )) && [[ -n "${ADMIN_EMAIL:-}" && -n "${ADMIN_PASSWORD:-}" ]]; then
    payload_file="$TMP_DIR/login.json"
    printf '{"email":"%s","password":"%s"}' "$(json_escape "$ADMIN_EMAIL")" "$(json_escape "$ADMIN_PASSWORD")" > "$payload_file"
    chmod 0600 "$payload_file"
    for (( i = 1; i <= 15; i++ )); do
      resp=$(curl -s --max-time 15 -X POST -H 'Content-Type: application/json' \
        -H "Origin: http://${CT_IP}:${APP_PORT}" \
        --data-binary "@${payload_file}" -w '\n%{http_code}' \
        "http://${CT_IP}:${APP_PORT}${LOGIN_PATH}" 2>/dev/null || true)
      login_code="${resp##*$'\n'}"
      [[ "$login_code" == "200" ]] && break
      sleep 2
    done
    rm -f "$payload_file"
    if [[ "$login_code" == "200" && "$resp" == *'"step":"done"'* ]]; then
      msg_ok "Login-Check (${ADMIN_EMAIL}) → HTTP 200, Session gestartet"
    elif [[ "$login_code" == "404" || "$login_code" == "405" ]]; then
      msg_warn "Login-Check: Endpoint ${LOGIN_PATH} antwortet ${login_code} – Upstream-API evtl. geändert, bitte UI prüfen."
    else
      msg_err "Login-Check fehlgeschlagen (HTTP ${login_code:-000}, Antwort: ${resp:0:160})"
      ok=0
    fi
  elif (( ok )); then
    msg_warn "Login-Check übersprungen (kein Admin-Passwort in diesem Lauf bekannt)."
  fi

  if (( ! ok )); then
    msg_info "---- Diagnose ----"
    pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l || true
    pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 100 --no-pager || true
    pct exec "$CTID" -- bash -c 'ss -ltnp 2>/dev/null || true; ls -la /var/lib/open-workspace 2>/dev/null || true' || true
    msg_err "Installation unvollständig – siehe Ausgabe oben."
    exit 1
  fi
}

# ── Summary ─────────────────────────────────────────────────────────────────
summary() {
  local cfg cores mem rootfs size st ver admin_email admin_org admin_pw_line
  cfg=$(pct config "$CTID" 2>/dev/null || true)
  cores=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^cores:/ { print $2; exit }')
  mem=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^memory:/ { print $2; exit }')
  rootfs=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^rootfs:/ { print $2; exit }')
  size=$(printf '%s' "$rootfs" | sed -n 's/.*size=\([^,]*\).*/\1/p')
  st=${rootfs%%:*}
  ver="${INSTALLED_VERSION:-$(package_version_inner)}"
  [[ -n "$ver" ]] || ver="unbekannt"
  admin_email="${ADMIN_EMAIL:-$(read_meta ADMIN_EMAIL)}"
  admin_org="${ADMIN_ORG:-$(read_meta ADMIN_ORG)}"
  [[ -n "$admin_org" ]] || admin_org="Open Workspace"
  admin_pw_line=""
  if [[ -n "${ADMIN_PASSWORD:-}" ]]; then
    admin_pw_line="${GN}${ADMIN_PASSWORD}${CL}"
  fi

  printf '\n'
  msg_ok "${APP_NAME} wurde erfolgreich installiert."
  printf '  URL       : %shttp://%s:%s/%s\n' "$GN" "$CT_IP" "$APP_PORT" "$CL"
  printf '  Anmeldung : %s%s%s%s\n' "$GN" "$admin_email" "$CL" \
    "$([[ -n "$admin_pw_line" ]] && printf ' / Passwort %s' "$admin_pw_line" || printf ' (Passwort unverändert – beim Update nicht zurückgesetzt)')"
  printf '  Organisation: %s\n' "$admin_org"
  printf '  Version   : %s (%s@%s, Upstream %s – Beta)\n' "$ver" "$NPM_PACKAGE" "$ver" "$UPSTREAM_URL"
  printf '  Hostname  : %s\n' "$APP_SLUG"
  printf '  CTID      : %s\n' "$CTID"
  printf '  Ressourcen: %s vCPU, %s MB RAM, %s Disk' "${cores:-$CPU}" "${mem:-$RAM}" "${size:-${DISK}G}"
  [[ -n "$st" ]] && printf ' (%s)' "$st"
  printf '\n'
  printf '  Daten     : %s (SQLite: workspace.sqlite, collaboration.sqlite, blobs/, files/)\n' "$DATA_DIR"
  printf '  Konfig    : %s (0600, Besitzer %s)\n' "$ENV_FILE" "$SERVICE_USER"
  if [[ -n "$CT_PASSWORD" ]]; then
    printf '  Root-PW   : %s (wird im Klartext angezeigt – danach ändern!)\n' "$CT_PASSWORD"
  fi
  printf '  Update    : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --update --id %s\n' "$RAW_URL" "$CTID"
  printf '  Status    : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --status --id %s\n' "$RAW_URL" "$CTID"
  printf '  Entfernen : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --uninstall --id %s --yes\n' "$RAW_URL" "$CTID"
  printf '  Konsole   : pct enter %s\n' "$CTID"
  printf '\n'
  printf '%sHinweise:%s\n' "$YW" "$CL"
  printf '  • Passwort: einmalig sichtbar – sicher speichern. Änderbar in der UI unter Settings › Signing in and security.\n'
  printf '  • Office-Lizenz: ohne eigene Univer-Lizenz holt sich der Server automatisch die kostenlose Lizenz für\n'
  printf '    lokale/private IPs (univer.ai; keine Dokumente/Daten). Offline abschaltbar in %s.\n' "$ENV_FILE"
  printf '  • Meet: Audio/Video braucht den optionalen Media-Service (nicht Teil dieses Installers); Chat, Drive,\n'
  printf '    Office, Mail, Kalender und Projekte laufen ohne Zusatzdienst.\n'
  printf '  • Speicher: Upstream empfiehlt für 1–50 Plätze ≥ 250 GB (Drive/Mail/Backups). Disk vergrößern:\n'
  printf '    pct resize %s rootfs +100G   (danach im CT: resize2fs /dev/mapper/… bzw. System-Disk)\n' "$CTID"
}

# ── Bestehende Installation ─────────────────────────────────────────────────
resolve_existing_ctid() {
  [[ -n "$CTID" ]] && return 0
  local id=""
  id=$(find_ct_by_hostname)
  if [[ -n "$id" ]]; then
    CTID="$id"
    msg_info "Container ${CTID} (${APP_SLUG}) automatisch gefunden"
    return 0
  fi
  if (( NON_INTERACTIVE )); then
    die "Kein Container für '${APP_SLUG}' gefunden – CTID=<id> oder --id setzen."
  fi
  ask "Container-ID der bestehenden Installation" "" CTID
  [[ -n "$CTID" ]] || die "Keine Container-ID angegeben."
}

# ── Update ──────────────────────────────────────────────────────────────────
update_script() {
  CURRENT_STAGE="Update"
  resolve_existing_ctid
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  if ! container_running; then
    msg_info "Starte gestoppten Container ${CTID}"
    pct start "$CTID"
  fi
  wait_for_container

  pct exec "$CTID" -- test -f "$ENV_FILE" || die "Keine Open-Workspace-Installation in CT ${CTID} (${ENV_FILE} fehlt)."

  local old_ver new_ver env_before env_after inst_before inst_after
  old_ver=$(package_version_inner)
  [[ -n "$old_ver" ]] || old_ver="unbekannt"
  new_ver=$(resolve_latest_version)
  [[ -n "$new_ver" ]] || new_ver="$FALLBACK_VERSION"
  msg_info "Version: ${old_ver} → ${new_ver}"

  ADMIN_EMAIL="${ADMIN_EMAIL:-$(read_meta ADMIN_EMAIL)}"
  ADMIN_NAME="${ADMIN_NAME:-$(read_meta ADMIN_NAME)}"
  ADMIN_ORG="${ADMIN_ORG:-$(read_meta ADMIN_ORG)}"
  ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"

  env_before=$(pct exec "$CTID" -- sha256sum "$ENV_FILE" 2>/dev/null | awk '{print $1}' || true)
  inst_before=$(pct exec "$CTID" -- sha256sum "${DATA_DIR}/installation.json" 2>/dev/null | awk '{print $1}' || true)
  local secret_before
  secret_before=$(pct exec "$CTID" -- sha256sum "${DATA_DIR}/secret.key" 2>/dev/null | awk '{print $1}' || true)

  install_package_inner "$new_ver"
  CURRENT_STAGE="Service-Neustart"
  pct exec "$CTID" -- systemctl restart "$SERVICE_NAME"
  verify

  env_after=$(pct exec "$CTID" -- sha256sum "$ENV_FILE" 2>/dev/null | awk '{print $1}' || true)
  inst_after=$(pct exec "$CTID" -- sha256sum "${DATA_DIR}/installation.json" 2>/dev/null | awk '{print $1}' || true)
  local secret_after db_ok="nein"
  secret_after=$(pct exec "$CTID" -- sha256sum "${DATA_DIR}/secret.key" 2>/dev/null | awk '{print $1}' || true)
  if pct exec "$CTID" -- test -f "${DATA_DIR}/workspace.sqlite" 2>/dev/null; then db_ok="ja"; fi

  [[ -n "$env_before" && "$env_before" == "$env_after" ]] && msg_ok "Konfiguration unverändert erhalten (${ENV_FILE})" || msg_warn "Konfiguration wurde geändert oder fehlt."
  [[ -n "$inst_before" && "$inst_before" == "$inst_after" ]] && msg_ok "Feature-Auswahl/Installationsdaten unverändert erhalten" || msg_warn "installation.json hat sich geändert."
  [[ -n "$secret_before" && "$secret_before" == "$secret_after" ]] && msg_ok "Secret-Key unverändert erhalten (Datenbank bleibt lesbar)" || msg_warn "secret.key hat sich geändert – Backups/DB prüfen!"
  [[ "$db_ok" == "ja" ]] && msg_ok "Datenbank ${DATA_DIR}/workspace.sqlite vorhanden" || msg_warn "workspace.sqlite nicht gefunden."

  INSTALLED_VERSION="$new_ver"
  write_meta_inner "$new_ver"
  summary
  msg_ok "Update abgeschlossen."
}

# ── Status ──────────────────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  resolve_existing_ctid
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  local state="stopped" svc="inactive" code="000" ver="unbekannt" admin_email="?" admin_org="?" ip=""
  container_running && state="running"
  if [[ "$state" == "running" ]]; then
    pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null && svc="active" || true
    ip=$(get_ct_ip "$CTID")
    if [[ -n "$ip" ]]; then
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${ip}:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
      [[ -n "$code" ]] || code="000"
    fi
    ver=$(package_version_inner)
    [[ -n "$ver" ]] || ver="unbekannt"
    admin_email=$(read_meta ADMIN_EMAIL)
    admin_org=$(read_meta ADMIN_ORG)
    [[ -n "$admin_email" ]] || admin_email="?"
    [[ -n "$admin_org" ]] || admin_org="?"
  fi
  printf '  Container : %s (%s)\n' "$CTID" "$APP_SLUG"
  printf '  Zustand   : %s\n' "$state"
  printf '  Service   : %s (%s)\n' "$svc" "$SERVICE_NAME"
  printf '  IP        : %s\n' "${ip:-<keine>}"
  printf '  HTTP      : %s → http://%s:%s%s\n' "$code" "${ip:-<ip>}" "$APP_PORT" "$HEALTH_PATH"
  printf '  Version   : %s\n' "$ver"
  printf '  Admin     : %s (Organisation: %s)\n' "$admin_email" "$admin_org"
  [[ "$state" == "running" && "$svc" == "active" && "$code" == "200" ]] || exit 1
}

# ── Uninstall ───────────────────────────────────────────────────────────────
uninstall_script() {
  CURRENT_STAGE="Uninstall"
  resolve_existing_ctid
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  if (( ! ASSUME_YES )); then
    if (( NON_INTERACTIVE )); then
      die "Uninstall im non-interactive Modus benötigt --yes."
    fi
    local answer=""
    printf 'Container %s (%s) inkl. Datenbank und Dateien wirklich löschen? [j/N]: ' "$CTID" "$APP_NAME"
    read -r answer || true
    [[ "$answer" =~ ^[jJyY]$ ]] || { msg_info "Abgebrochen."; exit 0; }
  fi
  if container_running; then
    pct stop "$CTID" --timeout 60 || true
  fi
  pct destroy "$CTID" --purge
  msg_ok "Container ${CTID} (${APP_NAME}) entfernt."
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <Prompt> <Default> <Zielvariable>
  local prompt=$1 default=$2 __var=$3 answer=""
  if (( NON_INTERACTIVE )); then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer || answer=""
  else
    read -erp "${prompt}: " answer || answer=""
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}
ask_yes_no() { # <Prompt> <Default y|n>
  local prompt=$1 default=${2:-n} answer="" hint="[j/N]"
  [[ "$default" == "y" ]] && hint="[J/n]"
  if (( NON_INTERACTIVE )); then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} ${hint}: " answer || answer=""
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}
ask_password() { # <Prompt> <Zielvariable>
  local prompt=$1 __var=$2 p1="" p2=""
  if (( NON_INTERACTIVE )); then
    return 0
  fi
  while true; do
    read -rsp "${prompt} (leer = automatisch generieren): " p1 || p1=""; echo
    if [[ -z "$p1" ]]; then
      printf -v "$__var" ''
      return 0
    fi
    if (( ${#p1} < 12 )); then
      msg_warn "Mindestens 12 Zeichen."
      continue
    fi
    if (( ${#p1} > 128 )); then
      msg_warn "Höchstens 128 Zeichen."
      continue
    fi
    read -rsp "Passwort wiederholen: " p2 || p2=""; echo
    if [[ "$p1" == "$p2" ]]; then
      printf -v "$__var" '%s' "$p1"
      return 0
    fi
    msg_warn "Passwörter stimmen nicht überein."
  done
}

interactive_prompts() {
  local input
  if (( NON_INTERACTIVE )); then
    ADMIN_EMAIL="${ADMIN_EMAIL:-admin@openworkspace.local}"
    ADMIN_NAME="${ADMIN_NAME:-Administrator}"
    ADMIN_ORG="${ADMIN_ORG:-Open Workspace}"
    return 0
  fi
  ask "Container-ID" "$CTID" input
  while ! validate_ctid "$input"; do
    ask "Container-ID" "$CTID" input
  done
  CTID="$input"

  ask "CPU-Kerne" "$CPU" CPU
  ask "RAM in MB" "$RAM" RAM
  ask "Disk in GB" "$DISK" DISK

  if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
    UNPRIV=1
  else
    UNPRIV=0
    msg_warn "Privileged Container: mehr Rechte im Host-Kernel. Nur wenn die App es zwingend braucht."
  fi

  ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
  if [[ -n "$STATIC_IP" ]]; then
    ask "Gateway" "$GATEWAY" GATEWAY
  fi
  ask_password "Root-Passwort für Container ${CTID}" CT_PASSWORD
  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)

  ask "E-Mail des ersten Administrators" "${ADMIN_EMAIL:-admin@openworkspace.local}" ADMIN_EMAIL
  while ! validate_email "$ADMIN_EMAIL"; do
    msg_warn "Ungültige E-Mail-Adresse."
    ask "E-Mail des ersten Administrators" "${ADMIN_EMAIL:-admin@openworkspace.local}" ADMIN_EMAIL
  done
  ask "Anzeigename des Administrators" "${ADMIN_NAME:-Administrator}" ADMIN_NAME
  ask "Name der Organisation" "${ADMIN_ORG:-Open Workspace}" ADMIN_ORG
  ask_password "Admin-Passwort für ${APP_NAME}" ADMIN_PASSWORD
  [[ -n "$ADMIN_PASSWORD" ]] || ADMIN_PASSWORD=$(gen_password)
}

validate_ctid() {
  local id=$1
  validate_id_format "$id" || return 1
  if ct_exists "$id" || qm_exists "$id"; then
    msg_err "ID $id ist bereits belegt (CT oder VM)."
    return 1
  fi
  return 0
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  parse_args "$@"
  require_root
  require_pve
  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
  touch "$LOG_FILE" 2>/dev/null || true
  chmod 0600 "$LOG_FILE" 2>/dev/null || true
  exec > >(tee "$LOG_FILE") 2>&1
  if (( DEBUG )); then set -x; fi
  TMP_DIR=$(mktemp -d)
  trap cleanup EXIT
  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  apply_option_defaults
  msg_info "${APP_NAME}-Installer ${INSTALLER_VERSION} (Log: ${LOG_FILE})"

  case "$ACTION" in
    status)
      validate_options update || exit 1
      status_script
      exit 0
      ;;
    uninstall)
      validate_options update || exit 1
      uninstall_script
      exit 0
      ;;
    update)
      validate_options update || exit 1
      resolve_existing_ctid
      validate_id_format "$CTID" || exit 1
      update_script
      exit 0
      ;;
  esac

  # Installations-Pfad: bestehenden eigenen CT finden oder neue ID wählen
  if [[ -n "$CTID" ]]; then
    validate_id_format "$CTID" || exit 1
    if ct_exists "$CTID" || qm_exists "$CTID"; then
      if ct_exists "$CTID" && [[ "$(pct_hostname "$CTID")" == "$APP_SLUG" ]]; then
        : # eigener CT → unten behandelt
      else
        die "ID ${CTID} ist bereits belegt (CT/VM) – bitte andere --id wählen."
      fi
    fi
  else
    existing=$(find_ct_by_hostname)
    if [[ -n "$existing" ]]; then
      CTID="$existing"
      msg_info "Bestehende Installations-Container ${CTID} (${APP_SLUG}) gefunden"
    else
      CTID=$(next_free_id)
    fi
  fi

  if ct_exists "$CTID"; then
    if (( FORCE )); then
      if (( ! ASSUME_YES )) && (( ! NON_INTERACTIVE )); then
        ask_yes_no "Container ${CTID} inkl. Daten löschen und neu installieren?" n || { msg_info "Abgebrochen."; exit 0; }
      elif (( NON_INTERACTIVE && ! ASSUME_YES )); then
        die "--force im non-interactive Modus benötigt --yes."
      fi
      local forced_id="$CTID"
      pct stop "$CTID" --timeout 60 2>/dev/null || true
      pct destroy "$CTID" --purge
      msg_ok "Alter Container ${forced_id} entfernt – Neuinstallation folgt."
      CTID="$forced_id"
    else
      msg_warn "Container ${CTID} existiert bereits."
      if (( NON_INTERACTIVE )) || ask_yes_no "Update von ${APP_NAME} in ${CTID} durchführen?" y; then
        validate_options update || exit 1
        update_script
        exit 0
      fi
      msg_info "Kein Update gewünscht – beende."
      exit 0
    fi
  fi

  interactive_prompts
  validate_options install || exit 1
  CT_PASSWORD="${CT_PASSWORD:-$(gen_password)}"
  ADMIN_PASSWORD="${ADMIN_PASSWORD:-$(gen_password)}"

  select_storage
  select_template
  create_container
  wait_for_container

  install_base_inner
  TARGET_VERSION=$(resolve_latest_version)
  [[ -n "$TARGET_VERSION" ]] || TARGET_VERSION="$FALLBACK_VERSION"
  msg_info "Open-Workspace-Version: ${TARGET_VERSION}"

  install_package_inner "$TARGET_VERSION"
  setup_service_inner
  write_meta_inner "$TARGET_VERSION"

  if wait_ready; then
    msg_ok "Server ist bereit (${HEALTH_PATH} → HTTP 200)"
  else
    pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l || true
    pct exec "$CTID" -- journalctl -u "$SERVICE_NAME" -n 100 --no-pager || true
    die "Open Workspace wird nach 180 s nicht bereit – siehe Diagnose oben."
  fi

  setup_admin
  INSTALLED_VERSION="$TARGET_VERSION"
  verify
  summary
}

main "$@"
