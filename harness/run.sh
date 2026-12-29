#!/usr/bin/env bash
# =============================================================================
#  🏢 OpenWorkspace-Proxmox – Mock-Harness
#  Testet install/openworkspace.sh gegen eine gemockte Proxmox- und
#  Container-Umgebung (unshare -r, Fake-Binaries für Host + CT).
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/openworkspace.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

MK=$(mktemp -d /tmp/openworkspace-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
  if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi
}
trap cleanup EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
MOCKS="$MK/mocks-inner"
CASES="$MK/cases"
CT_IP="10.120.5.42"
VERBOSE="${HARNESS_VERBOSE:-0}"
mkdir -p "$HS/templates" "$HOSTBIN" "$MOCKS" "$CASES" "$MK/etc" "$MK/usr/bin" \
         "$MK/usr/lib" "$MK/usr/local/bin" "$MK/opt" "$MK/var/lib" "$MK/var/log" \
         "$MK/root" "$MK/tmp"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; CASE_N=0
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }
t()    { CASE_N=$((CASE_N + 1)); CUR_NAME="$1"; CUR_DIR="$CASES/case.$(printf %02d "$CASE_N")"; mkdir -p "$CUR_DIR"; }

assert_exit() {
  local want="$1" got="$2"
  if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
  else fail "exit=$got, erwartet $want"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_nonzero() {
  local got="$1"
  if [[ "$got" != "0" ]]; then pass "exit=$got (≠0, erwartet)"
  else fail "exit=0, Fehler erwartet"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
  else fail "Ausgabe enthält NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_no_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
  else pass "Ausgabe enthält nicht: $1"; fi
}
assert_out_re() {
  if /bin/grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe matcht: $1"
  else fail "Ausgabe matcht NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_file() {
  if [[ -f "$1" ]]; then pass "Datei: ${1#"$MK"}"
  else fail "Datei fehlt: ${1#"$MK"}"; fi
}
assert_no_file() {
  if [[ ! -e "$1" ]]; then pass "Datei fehlt (korrekt): ${1#"$MK"}"
  else fail "Datei existiert (sollte nicht): ${1#"$MK"}"; fi
}
assert_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
  else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_no_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
  else pass "$(basename "$1") enthält nicht (korrekt): $2"; fi
}
assert_fnotexists_or_notcontains() {
  if [[ ! -f "$1" ]] || ! /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält nicht: $2"
  else fail "$(basename "$1") enthält (unerwartet): $2"; fi
}
assert_calls() {
  local want="$1" needle="$2" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
  else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_no_calls() {
  local needle="$1" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "$got" -eq 0 ]]; then pass "Calls 0: $needle"
  else fail "Calls >0 (unerwartet): $needle (ist $got)"; fi
}
dump_case() {
  echo "---- out.log ($CUR_NAME) ----"; tail -n 120 "$CUR_DIR/out.log" 2>/dev/null
  echo "---- calls.log ----"; tail -n 80 "$HS/calls.log" 2>/dev/null
}

# ── Host-Mocks ──────────────────────────────────────────────────────────────
cat > "$HOSTBIN/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$HOSTBIN/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
  printf '"%s"\n' "$(cat "$HS/nextid" 2>/dev/null || echo 150)"
  exit 0
fi
exit 0
EOF

cat > "$HOSTBIN/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
case "${1:-}" in
  list) printf '      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n'; cat "$HS/qm_list" 2>/dev/null; exit 0 ;;
  status) if /bin/grep -qE "^[[:space:]]*${2:-}[[:space:]]" "$HS/qm_list" 2>/dev/null; then exit 0; else exit 2; fi ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
cat "$HS/pvesm_rows"
EOF

cat > "$HOSTBIN/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
  update) exit 0 ;;
  available) cat "$HS/pveam_available"; exit 0 ;;
  list)
    for f in "$HS/templates"/*; do
      [[ -e "$f" ]] || continue
      printf 'local:vztmpl/%s  123.93MB\n' "$(basename "$f")"
    done
    exit 0 ;;
  download)
    [[ -f "$HS/download_fail" ]] && exit 1
    touch "$HS/templates/$(basename "${*: -1}")"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
if [[ "${1:-}" == "--print-architecture" ]]; then
  cat "$HARNESS_STATE/arch" 2>/dev/null || echo amd64
fi
exit 0
EOF

cat > "$HOSTBIN/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
shift || true; shift || true

case "$cmd" in
  list)
    printf 'VMID       Status     Lock Name\n'
    cat "$HS/ct_list" 2>/dev/null
    exit 0 ;;
  status)
    f="$HS/ct_${id}.status"
    [[ -f "$f" ]] || exit 2
    echo "status: $(cat "$f")"; exit 0 ;;
  config)
    [[ -f "$HS/ct_${id}.status" ]] || exit 2
    echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
    echo "cores: $(cat "$HS/ct_${id}.cores" 2>/dev/null || echo 2)"
    echo "memory: $(cat "$HS/ct_${id}.memory" 2>/dev/null || echo 4096)"
    echo "swap: $(cat "$HS/ct_${id}.swap" 2>/dev/null || echo 2048)"
    echo "onboot: $(cat "$HS/ct_${id}.onboot" 2>/dev/null || echo 0)"
    echo "unprivileged: $(cat "$HS/ct_${id}.unpriv" 2>/dev/null || echo 1)"
    echo "features: $(cat "$HS/ct_${id}.features" 2>/dev/null || echo nesting=1,keyctl=1)"
    echo "rootfs: $(cat "$HS/ct_${id}.rootfs" 2>/dev/null || echo local-lvm:vm-$id-disk-0,size=16G)"
    echo "description: $(cat "$HS/ct_${id}.description" 2>/dev/null || echo openworkspace)"
    exit 0 ;;
  set)
    prev=""
    for a in "$@"; do
      case "$a" in
        --onboot) prev="onboot" ;;
        --memory) prev="memory" ;;
        --cores) prev="cores" ;;
        *)
          case "$prev" in
            onboot) echo "$a" > "$HS/ct_${id}.onboot" ;;
            memory) echo "$a" > "$HS/ct_${id}.memory" ;;
            cores) echo "$a" > "$HS/ct_${id}.cores" ;;
          esac
          prev=""
          ;;
      esac
    done
    exit 0 ;;
  create)
    if [[ -f "$HS/create_fail" ]]; then echo "mock: pct create fehlgeschlagen" >&2; exit 255; fi
    tmpl="$1"; shift
    tmpl_base="${tmpl##*/}"
    if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
      echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
    fi
    hostname="ct-$id"; rootfs="local-lvm:vm-$id-disk-0,size=16G"; cores=2; memory=4096
    swap=2048; net0=""; unpriv=1; features=""; desc=""; startflag=0
    prev=""
    for a in "$@"; do
      case "$prev" in
        --hostname) hostname="$a" ;;
        --cores) cores="$a" ;;
        --memory) memory="$a" ;;
        --swap) swap="$a" ;;
        --rootfs) st="${a%%:*}"; sz="${a##*:}"; rootfs="${st}:vm-${id}-disk-0,size=${sz}G" ;;
        --net0) net0="$a" ;;
        --unprivileged) unpriv="$a" ;;
        --features) features="$a" ;;
        --description) desc="$a" ;;
        --start) startflag="$a" ;;
      esac
      prev="$a"
    done
    printf 'TEMPLATE=%s\nARGS=%s\n' "$tmpl" "$*" > "$HS/ct_${id}.create"
    echo "$hostname" > "$HS/ct_${id}.hostname"
    echo "$cores" > "$HS/ct_${id}.cores"
    echo "$memory" > "$HS/ct_${id}.memory"
    echo "$swap" > "$HS/ct_${id}.swap"
    echo "$rootfs" > "$HS/ct_${id}.rootfs"
    echo "$net0" > "$HS/ct_${id}.net0"
    echo "$unpriv" > "$HS/ct_${id}.unpriv"
    echo "$features" > "$HS/ct_${id}.features"
    echo "$desc" > "$HS/ct_${id}.description"
    echo "0" > "$HS/ct_${id}.onboot"
    if [[ "$startflag" == "1" ]]; then
      echo "running" > "$HS/ct_${id}.status"
      echo "$id running $hostname" >> "$HS/ct_list"
    else
      echo "stopped" > "$HS/ct_${id}.status"
      echo "$id stopped $hostname" >> "$HS/ct_list"
    fi
    c=$(cat "$HS/create_count" 2>/dev/null || echo 0); echo $((c + 1)) > "$HS/create_count"
    exit 0 ;;
  start)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo "running" > "$HS/ct_${id}.status"
    /bin/sed -i "s|^$id .*|$id running $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
    exit 0 ;;
  stop)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo "stopped" > "$HS/ct_${id}.status"
    /bin/sed -i "s|^$id .*|$id stopped $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
    rm -f "$HS/svc_openworkspace.active"
    exit 0 ;;
  destroy)
    /bin/sed -i "/^$id /d" "$HS/ct_list"
    rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname \
          "$HS/ct_${id}".onboot "$HS/ct_${id}".cores "$HS/ct_${id}".memory \
          "$HS/ct_${id}".swap "$HS/ct_${id}".rootfs "$HS/ct_${id}".net0 \
          "$HS/ct_${id}".unpriv "$HS/ct_${id}".features "$HS/ct_${id}".description
    # Container weg = Daten/Software/Service weg (wie im echten CT)
    rm -f "$HS/admin_created" "$HS/admin_password" "$HS/node_installed" \
          "$HS/installed_version" "$HS/user_ows" "$HS/svc_openworkspace.active" "$HS/npm_source.log"
    exit 0 ;;
  exec)
    [[ "${1:-}" == "--" ]] && shift
    if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
      echo "mock: CT $id läuft nicht" >&2
      exit 255
    fi
    rewrite_path() {
      local a="$1"
      case "$a" in "$MK"/*|"$MK") printf '%s' "$a"; return ;; esac
      a="${a//\/tmp\//$MK/tmp/}"
      a="${a//\/var\/lib\/open-workspace/$MK/var/lib/open-workspace}"
      a="${a//\/etc\//$MK/etc/}"
      a="${a//\/var\/log\//$MK/var/log/}"
      a="${a//\/root\//$MK/root/}"
      a="${a//\/usr\/lib\//$MK/usr/lib/}"
      a="${a//\/usr\/local\//$MK/usr/local/}"
      a="${a//\/usr\/bin\//$MK/usr/bin/}"
      printf '%s' "$a"
    }
    newargs=()
    for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
    exec env -i PATH="$MK/mocks-inner:$MK/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" MKROOT="$MK" HOME=/root TERM=dumb LANG=C.UTF-8 "${newargs[@]}"
    ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
orig="$*"
url=""; outfile=""; writefmt=""; data_file=""; data_inline=""
while (( $# > 0 )); do
  case "$1" in
    -o|--output) outfile="${2:-}"; shift 2 ;;
    -w|--write-out) writefmt="${2:-}"; shift 2 ;;
    --data-binary|--data|--data-raw|-d)
      case "${2:-}" in
        @*) data_file="${2#@}" ;;
        *) data_inline="${2:-}" ;;
      esac
      shift 2 ;;
    -X|--request) shift 2 ;;
    --max-time|-m|--connect-timeout|--retry|--retry-delay|-H|--header) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "curl $orig" >> "$HS/calls.log" 2>/dev/null || true
emit_body() {
  if [[ -n "$outfile" ]]; then
    [[ "$outfile" != "/dev/null" ]] && printf '%s' "$1" > "$outfile"
  else
    printf '%s' "$1"
  fi
}
emit_tail() { # code
  if [[ "$writefmt" == *http_code* ]]; then
    if [[ -z "$outfile" && "$writefmt" == *'\n'* ]]; then printf '\n'; fi
    printf '%s' "$1"
  fi
}

case "$url" in
  "http://${CT_IP:-10.120.5.42}:3010/workspace-api/health/ready"|http://10.120.*:3010/workspace-api/health/ready)
    if [[ -f "$HS/health_fail" || ! -f "$HS/svc_openworkspace.active" ]]; then emit_tail 503; exit 0; fi
    if [[ -n "$outfile" ]]; then
      [[ "$outfile" != "/dev/null" ]] && printf '%s' '{"ready":true}' > "$outfile"
    else
      printf '%s' '{"ready":true}'
    fi
    emit_tail 200; exit 0 ;;
  http://10.120.*:3010/)
    if [[ -f "$HS/root_fail" || ! -f "$HS/svc_openworkspace.active" ]]; then emit_tail 503; exit 0; fi
    emit_body '<html><title>Open Workspace</title></html>'; emit_tail 200; exit 0 ;;
  http://10.120.*:3010/workspace-api/account/sign-in/password)
    if [[ -f "$HS/login_fail" || ! -f "$HS/svc_openworkspace.active" || ! -f "$HS/admin_created" ]]; then
      emit_body '{"message":"wrong"}'; emit_tail 401; exit 0
    fi
    payload="$data_inline"
    [[ -n "$data_file" && -f "$data_file" ]] && payload=$(cat "$data_file")
    email=$(printf '%s' "$payload" | /bin/sed -n 's/.*"email":"\([^"]*\)".*/\1/p')
    pass=$(printf '%s' "$payload" | /bin/sed -n 's/.*"password":"\([^"]*\)".*/\1/p')
    want_email=$(cat "$HS/admin_created" 2>/dev/null | cut -d'|' -f1)
    want_pass=$(cat "$HS/admin_password" 2>/dev/null || true)
    if [[ -n "$email" && "$email" == "$want_email" && -n "$pass" && "$pass" == "$want_pass" ]]; then
      emit_body '{"step":"done"}'; emit_tail 200; exit 0
    fi
    emit_body '{"message":"wrong"}'; emit_tail 401; exit 0 ;;
esac
echo "curl mock: unerwartete URL: ${url:-<leer>}" >&2
emit_tail 000
exit 22
EOF

# ── Inner-Container-Mocks ───────────────────────────────────────────────────
cat > "$MOCKS/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$MOCKS/apt-get" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "apt-get $*" >> "$HS/calls.log"
while [[ "${1:-}" == "-o" || "${1:-}" == "-q" || "${1:-}" == "-qq" || "${1:-}" == "-y" ]]; do
  if [[ "$1" == "-o" ]]; then shift 2; else shift; fi
done
if [[ "${1:-}" == "update" ]]; then
  if [[ -f "$HS/apt_fail" ]]; then exit 100; fi
  if [[ -f "$HS/apt_update_fail_once" ]]; then rm -f "$HS/apt_update_fail_once"; exit 100; fi
  exit 0
fi
if [[ "${1:-}" == "install" ]]; then
  if [[ -f "$HS/apt_install_fail" ]]; then exit 100; fi
  for a in "$@"; do
    case "$a" in
      nodejs) echo "$a" >> "$HS/installed_pkgs"; touch "$HS/node_installed" ;;
      ca-certificates|curl|gnupg|passwd) echo "$a" >> "$HS/installed_pkgs" ;;
    esac
  done
  exit 0
fi
if [[ "${1:-}" == "check" ]]; then exit 0; fi
exit 0
EOF
cat > "$MOCKS/dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "--print-architecture" ]]; then
  cat "$HS/arch" 2>/dev/null || echo amd64
  exit 0
fi
if [[ "${1:-}" == "-s" ]]; then
  /bin/grep -qx -- "${2:-}" "$HS/installed_pkgs" 2>/dev/null && exit 0
  exit 1
fi
exit 0
EOF
cat > "$MOCKS/gpg" <<'EOF'
#!/usr/bin/env bash
set -u
out=""
while (( $# > 0 )); do
  case "$1" in
    --dearmor|--yes|--batch) shift ;;
    -o|--output) out="${2:-}"; shift 2 ;;
    *) shift ;;
  esac
done
cat >/dev/null 2>&1 || true
if [[ -n "$out" ]]; then printf 'MOCK-GPG-KEY\n' > "$out"; else printf 'MOCK-GPG-KEY\n'; fi
exit 0
EOF
cat > "$MOCKS/timedatectl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$MOCKS/journalctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/journal_fail" ]]; then exit 1; fi
echo "Open Workspace is starting (mock journal)"
if [[ -f "$HS/svc_openworkspace.active" && ! -f "$HS/no_setup_link" && ! -f "$HS/admin_created" ]]; then
  ipaddr=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
  echo "Set up the workspace: http://${ipaddr}:3010/#/setup/mock-setup-token-0123456789abcdef"
fi
exit 0
EOF
cat > "$MOCKS/ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
ipaddr=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
if [[ "${1:-}" == "-4" ]]; then
  echo "2: eth0    inet ${ipaddr}/24 brd 10.120.5.255 scope global eth0"
  exit 0
fi
echo "1: lo: <LOOPBACK,UP> inet 127.0.0.1/8"
echo "2: eth0: <BROADCAST,MULTICAST,UP> inet ${ipaddr}/24"
EOF
cat > "$MOCKS/hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-I" ]]; then cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42; else echo openworkspace; fi
exit 0
EOF
cat > "$MOCKS/systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "systemctl $*" >> "$HS/calls.log"
sub="${1:-}"; shift || true
quiet=0; svc=""
for a in "$@"; do
  case "$a" in
    --quiet|-q|--now|--no-pager|-l) [[ "$a" == "--quiet" || "$a" == "-q" ]] && quiet=1 ;;
    -*) ;;
    *) [[ -z "$svc" ]] && svc="$a" ;;
  esac
done
svc="${svc%.service}"
start_unit() {
  [[ -n "$svc" ]] || return 0
  if [[ "$svc" == "openworkspace" ]]; then
    if [[ -f "$HS/systemctl_fail" ]]; then echo "mock: systemctl start openworkspace fehlgeschlagen" >&2; return 1; fi
    touch "$HS/svc_openworkspace.active"
  fi
}
stop_unit() {
  [[ -n "$svc" ]] || return 0
  rm -f "$HS/svc_${svc}.active"
}
case "$sub" in
  daemon-reload) exit 0 ;;
  enable) echo "$svc" >> "$HS/enabled_units"; exit 0 ;;
  start) start_unit; exit $? ;;
  stop) stop_unit; exit 0 ;;
  restart) stop_unit; start_unit; rc=$?; echo "restart $svc" >> "$HS/restarts.log"; exit $rc ;;
  is-active)
    if [[ -f "$HS/svc_${svc}.active" ]]; then (( quiet )) || echo "active"; exit 0; fi
    (( quiet )) || echo "inactive"; exit 3 ;;
  is-enabled) exit 0 ;;
  status) echo "mock: ${svc:-unknown} active (mock)"; exit 0 ;;
  *) exit 0 ;;
esac
EOF
cat > "$MOCKS/useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
if [[ -f "$HS/useradd_fail" ]]; then exit 1; fi
touch "$HS/user_ows"
exit 0
EOF
cat > "$MOCKS/id" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-u" && "${2:-}" == "ows" ]]; then
  [[ -f "$HS/user_ows" ]] && { echo 998; exit 0; }
  exit 1
fi
/bin/id "$@"
EOF
cat > "$MOCKS/chown" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log"
exit 0
EOF
cat > "$MOCKS/node" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
[[ -f "$HS/node_installed" ]] || exit 127
if [[ "${1:-}" == "--version" || "${1:-}" == "-v" ]]; then echo "v24.24.0"; exit 0; fi
if [[ "${1:-}" == "-e" ]]; then
  code="${2:-}"
  case "$code" in
    *registry.npmjs.org*)
      if [[ -f "$HS/registry_fail" ]]; then exit 4; fi
      cat "$HS/latest_version" 2>/dev/null || echo 0.1.0-beta.3
      exit 0 ;;
    *process.versions.node*) exit 0 ;;
  esac
  exit 0
fi
if [[ "${1:-}" == "-p" ]]; then
  code="${2:-}"
  case "$code" in
    *package.json*) cat "$HS/installed_version" 2>/dev/null || exit 1 ;;
    *) exit 0 ;;
  esac
  exit 0
fi
exit 0
EOF
cat > "$MOCKS/npm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
[[ -f "$HS/node_installed" ]] || exit 127
echo "npm $*" >> "$HS/calls.log"
if [[ "${1:-}" == "--version" || "${1:-}" == "-v" ]]; then echo "11.6.0"; exit 0; fi
if [[ "${1:-}" == "install" ]]; then
  if [[ -f "$HS/npm_fail_once" ]]; then rm -f "$HS/npm_fail_once"; echo "mock: npm install fehlgeschlagen (einmalig)" >&2; exit 1; fi
  [[ -f "$HS/npm_fail" ]] && { echo "mock: npm install fehlgeschlagen" >&2; exit 1; }
  spec=""
  for a in "$@"; do
    case "$a" in
      -g|--no-audit|--no-fund|install|--fetch-retries=*|--fetch-timeout=*) ;;
      *) spec="$a" ;;
    esac
  done
  if [[ -z "$spec" ]]; then echo "mock: npm install ohne Paket" >&2; exit 1; fi
  if [[ "$spec" == *.tgz ]]; then
    [[ -f "$spec" ]] || { echo "mock: Tarball $spec fehlt" >&2; exit 1; }
    ver=$(basename "$spec" | sed -n 's/^openworkspace\.io-\(.*\)\.tgz$/\1/p')
    echo "tgz" >> "$HS/npm_source.log"
  else
    ver="${spec#openworkspace.io@}"
    [[ "$ver" != "$spec" && -n "$ver" ]] || { echo "mock: unerwartete npm-Spec $spec" >&2; exit 1; }
    echo "registry" >> "$HS/npm_source.log"
  fi
  [[ -n "$ver" ]] || { echo "mock: Version nicht erkennbar ($spec)" >&2; exit 1; }
  echo "$ver" > "$HS/installed_version"
  mkdir -p "$MK/usr/lib/node_modules/openworkspace.io/bin"
  printf '#!/usr/bin/env node\n// mock\n' > "$MK/usr/lib/node_modules/openworkspace.io/bin/open-workspace.mjs"
  printf '{"name":"openworkspace.io","version":"%s"}\n' "$ver" > "$MK/usr/lib/node_modules/openworkspace.io/package.json"
  exit 0
fi
exit 0
EOF
cat > "$MOCKS/ows" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "--version" || "${1:-}" == "-v" || "${1:-}" == "version" ]]; then
  echo "ows $(cat "$HS/installed_version" 2>/dev/null || echo 0.0.0)"
  exit 0
fi
if [[ "${1:-}" == "setup" ]]; then
  shift
  link=""; name=""; email=""; org=""; pass_stdin=0
  while (( $# > 0 )); do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --email) email="$2"; shift 2 ;;
      --organization) org="$2"; shift 2 ;;
      --password-stdin) pass_stdin=1; shift ;;
      --*) shift ;;
      *)
        [[ -z "$link" && "$1" == http* ]] && link="$1"
        shift ;;
    esac
  done
  echo "ows setup link=${link:-<session>} email=${email:-?} org=${org:-?}" >> "$HS/calls.log"
  if [[ "${link:-}" == http* ]]; then
    if [[ "$link" != *"/#/setup/"* ]]; then echo "mock: ungültiger Setup-Link" >&2; exit 1; fi
  fi
  password=""
  if (( pass_stdin )); then
    IFS= read -r password || true
  fi
  if [[ -f "$HS/setup_fail" ]]; then echo "mock: ows setup fehlgeschlagen" >&2; exit 1; fi
  if [[ -f "$HS/bad_password" ]] && [[ "$password" == "$(cat "$HS/bad_password")" ]]; then
    echo "invalid_input: Das Passwort ist zu häufig." >&2
    exit 8
  fi
  if [[ -z "$password" ]]; then echo "mock: kein Passwort auf stdin" >&2; exit 8; fi
  if [[ -n "${email:-}" ]]; then
    printf '%s|%s|%s\n' "$email" "$name" "$org" > "$HS/admin_created"
  fi
  printf '%s' "$password" > "$HS/admin_password"
  echo "ok: setup (mock)"
  exit 0
fi
exit 0
EOF
cat > "$MOCKS/curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
outfile=""; url=""
while (( $# > 0 )); do
  case "$1" in
    -o|--output) outfile="${2:-}"; shift 2 ;;
    --retry|--retry-delay|--max-time|-m|-H|--header) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
case "$url" in
  https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key)
    if [[ -n "$outfile" ]]; then printf 'MOCK-NODESOURCE-KEY\n' > "$outfile"; else printf 'MOCK-NODESOURCE-KEY\n'; fi
    exit 0 ;;
esac
if [[ "$url" =~ ^https://github\.com/dream-num/openworkspace/releases/download/v(.+)/openworkspace\.io-(.+)\.tgz$ ]]; then
  ver="${BASH_REMATCH[2]}"
  [[ -f "$HS/download_fail" ]] && exit 22
  if [[ -n "$outfile" ]]; then printf 'MOCK-TARBALL-%s\n' "$ver" > "$outfile"; else printf 'MOCK-TARBALL-%s\n' "$ver"; fi
  exit 0
fi
if [[ "$url" =~ ^https://github\.com/dream-num/openworkspace/releases/download/v(.+)/SHA256SUMS$ ]]; then
  ver="${BASH_REMATCH[1]}"
  [[ -f "$HS/sums_fail" ]] && exit 22
  if [[ -f "$HS/sha_fail" ]]; then
    hash="0000000000000000000000000000000000000000000000000000000000000000"
  else
    hash=$(printf 'MOCK-TARBALL-%s\n' "$ver" | sha256sum | cut -d' ' -f1)
  fi
  if [[ -n "$outfile" ]]; then
    printf '%s  openworkspace.io-%s.tgz\n' "$hash" "$ver" > "$outfile"
  else
    printf '%s  openworkspace.io-%s.tgz\n' "$hash" "$ver"
  fi
  exit 0
fi
echo "inner-curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF
chmod +x "$HOSTBIN"/mock-* "$MOCKS"/*
ln -sf "$HOSTBIN/mock-curl"  "$HOSTBIN/curl"
ln -sf "$HOSTBIN/mock-pct"   "$HOSTBIN/pct"
ln -sf "$HOSTBIN/mock-qm"    "$HOSTBIN/qm"
ln -sf "$HOSTBIN/mock-pvesh" "$HOSTBIN/pvesh"
ln -sf "$HOSTBIN/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$HOSTBIN/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$HOSTBIN/mock-dpkg"  "$HOSTBIN/dpkg"
ln -sf "$HOSTBIN/mock-sleep" "$HOSTBIN/sleep"

# ── State-Reset ─────────────────────────────────────────────────────────────
reset_state() {
  rm -rf "$HS" "${MK:?}/var/lib/open-workspace" "${MK:?}/etc" "${MK:?}/usr/lib" "${MK:?}/root" \
         "${MK:?}/tmp" "${MK:?}/var/log"
  mkdir -p "$HS/templates" "$MK/etc" "$MK/usr/lib" "$MK/root" "$MK/tmp" "$MK/var/lib" "$MK/var/log"
  echo "$CT_IP" > "$HS/ct_ip"
  echo "150" > "$HS/nextid"
  echo "0.1.0-beta.3" > "$HS/latest_version"
  echo "amd64" > "$HS/arch"
  : > "$HS/ct_list"
  : > "$HS/qm_list"
  : > "$HS/calls.log"
  : > "$HS/installed_pkgs"
  : > "$HS/enabled_units"
  touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
  touch "$HS/templates/debian-12-standard_12.12-1_amd64.tar.zst"
  cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        47526168        23600000   66.80%
local-lvm     lvmthin     active       165195776        20000000       145195776   12.11%
ROWS
  cat > "$HS/pveam_available" <<'AVAIL'
system          debian-13-standard_13.6-1_amd64.tar.zst
system          debian-13-standard_13.6-1_arm64.tar.zst
system          debian-12-standard_12.12-1_amd64.tar.zst
AVAIL
}

run_installer() {
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPENWORKSPACE_LOG_FILE="$CUR_DIR/installer.log" \
      bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15   # tee-Prozess des Installers auslaufen lassen (Log-Race)
  echo "$ec"
}
run_installer_env() {
  local envs="$1"; shift
  local -a ev=()
  read -r -a ev <<< "$envs"
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPENWORKSPACE_LOG_FILE="$CUR_DIR/installer.log" "${ev[@]}" \
      bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15
  echo "$ec"
}
run_installer_bash_c() {
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPENWORKSPACE_LOG_FILE="$CUR_DIR/installer.log" \
      bash -c "$(cat "$SCRIPT")" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15
  echo "$ec"
}

UNIT_MOCK="$MK/etc/systemd/system/openworkspace.service"
ENV_MOCK="$MK/etc/open-workspace/server.env"
META_MOCK="$MK/etc/open-workspace/installer.env"
DATA_MOCK="$MK/var/lib/open-workspace"
LOG_MOCK="$CUR_DIR/installer.log"

# ── Standard-Install-Helfer ─────────────────────────────────────────────────
do_install() { # non-interactive Standard-Install (ID 150)
  run_installer --non-interactive --id 150 --admin-email admin@example.org \
    --admin-name "Ada Admin" --admin-org "Nordlicht GmbH" --admin-password "SicheresPasswort-2026" "$@"
}

exec > >(tee "$MK/harness.log") 2>&1
echo "════════════════════════════════════════════════════════════"
echo " 🏢 OpenWorkspace-Proxmox Harness – $(date +%H:%M:%S)"
echo "════════════════════════════════════════════════════════════"

# ════════════════ A. Argumente & Validierung ════════════════
t "--help"
reset_state
ec=$(run_installer --help); assert_exit 0 "$ec"
assert_out "--update"; assert_out "--admin-email"; assert_out "--non-interactive"; assert_out "--heap-mb"; assert_out "3010"

t "unbekannte Option"
reset_state
ec=$(run_installer --bogus); assert_exit 1 "$ec"; assert_out "Unbekannte Option"

t "--id ungültig / belegt (CT)"
reset_state
ec=$(run_installer --non-interactive --id abc); assert_exit 1 "$ec"; assert_out "Ungültige Container-ID"
ec=$(run_installer --non-interactive --id 99); assert_exit 1 "$ec"; assert_out "100–999999999"
echo "100 running other" >> "$HS/ct_list"; touch "$HS/ct_100.status"
ec=$(run_installer --non-interactive --id 100); assert_exit 1 "$ec"; assert_out "bereits belegt"
echo "101 stopped win" > "$HS/qm_list"
ec=$(run_installer --non-interactive --id 101); assert_exit 1 "$ec"; assert_out "bereits belegt"

t "ungültige Ressourcen"
reset_state
ec=$(run_installer --non-interactive --cores 0); assert_exit 1 "$ec"; assert_out "--cores"
ec=$(run_installer --non-interactive --memory 512); assert_exit 1 "$ec"; assert_out "--memory"
ec=$(run_installer --non-interactive --disk 2); assert_exit 1 "$ec"; assert_out "--disk"
ec=$(run_installer --non-interactive --swap 999999); assert_exit 1 "$ec"; assert_out "--swap"
ec=$(run_installer --non-interactive --heap-mb 64); assert_exit 1 "$ec"; assert_out "--heap-mb"
ec=$(run_installer --non-interactive --heap-mb 32768); assert_exit 1 "$ec"; assert_out "--heap-mb"

t "ungültige IP/Gateway"
reset_state
ec=$(run_installer --non-interactive --ip 999.1.1.1/24); assert_exit 1 "$ec"; assert_out "statische IP"
ec=$(run_installer --non-interactive --ip 10.0.0.5/33); assert_exit 1 "$ec"; assert_out "statische IP"
ec=$(run_installer --non-interactive --gateway 10.0.0.1); assert_exit 1 "$ec"; assert_out "--gateway braucht auch --ip"
ec=$(run_installer --non-interactive --ip 10.0.0.5/24 --gateway 300.1.1.1); assert_exit 1 "$ec"; assert_out "Gateway"

t "ungültige Admin-Angaben / kurzes Passwort"
reset_state
ec=$(run_installer --non-interactive --admin-email "kein-mail"); assert_exit 1 "$ec"; assert_out "Admin-E-Mail"
ec=$(run_installer --non-interactive --admin-email "a@b.de" --admin-password "kurz"); assert_exit 1 "$ec"; assert_out "mindestens 12"
ec=$(run_installer --non-interactive --admin-email "a@b.de" --admin-password "$(printf 'x%.0s' $(seq 1 129))"); assert_exit 1 "$ec"; assert_out "höchstens 128"
ec=$(run_installer --non-interactive --version "bad/ver"); assert_exit 1 "$ec"; assert_out "Ungültige Version"
ec=$(run_installer --non-interactive --storage "local lvm"); assert_exit 1 "$ec"; assert_out "Leerzeichen"

t "--force im non-interactive ohne --yes"
reset_state
echo "150 stopped openworkspace" >> "$HS/ct_list"; echo "openworkspace" > "$HS/ct_150.hostname"; echo "stopped" > "$HS/ct_150.status"
ec=$(run_installer --non-interactive --force --id 150); assert_exit 1 "$ec"; assert_out "--force"; assert_out "--yes"

# ════════════════ B. Storage-Wahl ════════════════
t "Storage: Thin-Pool mit Reserve wird bevorzugt"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local-lvm"
assert_fcontains "$HS/ct_150.create" "--rootfs local-lvm:16"
assert_calls 1 "pvesm status --content rootdir"

t "Storage: Thin-Pool zu voll → dir-Storage"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        47526168        23600000   66.80%
local-lvm     lvmthin     active       165195776       151000000        14195776   91.41%
ROWS
ec=$(do_install); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local "
assert_fcontains "$HS/ct_150.create" "--rootfs local:16"

t "Storage: alles zu voll → Abbruch vor pct create"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        70000000         1126168   98.42%
local-lvm     lvmthin     active       165195776       163000000         2195776   98.67%
ROWS
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Kein Storage hat genug freien Platz"
assert_no_file "$HS/ct_150.create"

t "Storage: PVE-9-KiB-Format + explizit --storage"
reset_state
ec=$(run_installer --non-interactive --id 150 --storage local --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_out "Storage explizit gewählt: local"
assert_fcontains "$HS/ct_150.create" "--rootfs local:16"

t "Storage: unbekannter Storage / inaktiver Storage"
reset_state
ec=$(run_installer --non-interactive --id 150 --storage gibtsnicht); assert_exit 1 "$ec"; assert_out "existiert nicht"
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
offsite           dir  inactive        71126168        47526168        23600000   66.80%
ROWS
ec=$(run_installer --non-interactive --id 150 --storage offsite); assert_exit 1 "$ec"; assert_out "existiert nicht"

t "Storage: Bytes-Format (ohne KiB-Header) + zfspool-Thin"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status           Total          Used     Available     %
local             dir     active     76200000000   50000000000   26200000000   65
tank          zfspool     active   200000000000   50000000000  150000000000   25
ROWS
ec=$(do_install); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: tank"
assert_fcontains "$HS/ct_150.create" "--rootfs tank:16"

# ════════════════ C. Template-Wahl ════════════════
t "Template: Debian 13 bevorzugt, arm64 ignoriert"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.create" "TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_out "Template: local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"

t "Template: Fallback Debian 12 wenn 13 fehlt"
reset_state
rm -f "$HS/templates"/debian-13-*
cat > "$HS/pveam_available" <<'AVAIL'
system          debian-12-standard_12.12-1_amd64.tar.zst
system          debian-13-standard_13.6-1_arm64.tar.zst
AVAIL
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.create" "TEMPLATE=local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"

t "Template: keins verfügbar → Abbruch"
reset_state
rm -f "$HS/templates"/*
: > "$HS/pveam_available"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Kein Template"
assert_no_file "$HS/ct_150.create"

# ════════════════ D. Container-Erstellung ════════════════
t "Container: Defaults 4 vCPU / 8192 MB / 16 GB / unprivileged / onboot"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.hostname" "openworkspace"
assert_fcontains "$HS/ct_150.cores" "4"
assert_fcontains "$HS/ct_150.memory" "8192"
assert_fcontains "$HS/ct_150.swap" "2048"
assert_fcontains "$HS/ct_150.rootfs" "size=16G"
assert_fcontains "$HS/ct_150.unpriv" "1"
assert_fcontains "$HS/ct_150.features" "nesting=1,keyctl=1"
assert_fcontains "$HS/ct_150.onboot" "1"
assert_fcontains "$HS/ct_150.net0" "ip=dhcp"
assert_fcontains "$HS/ct_150.description" "openworkspace - https://github.com/HatchetMan111/OpenWorkspace-Proxmox"

t "Container: statische IP + Gateway"
reset_state
ec=$(run_installer --non-interactive --id 150 --ip 192.168.50.20/24 --gateway 192.168.50.1 --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.net0" "ip=192.168.50.20/24"
assert_fcontains "$HS/ct_150.net0" "gw=192.168.50.1"
assert_fcontains "$HS/ct_150.net0" "bridge=vmbr0"

t "Container: onboot wird nachgesetzt, wenn pct config 0 zeigt"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
# Mock setzt onboot beim set-Command; prüfen, dass set aufgerufen wurde
assert_calls 1 "pct set 150 --onboot 1"
assert_fcontains "$HS/ct_150.onboot" "1"

t "Container: privilegiert per --privileged"
reset_state
ec=$(run_installer --non-interactive --id 150 --privileged --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.unpriv" "0"

t "Container: nächste freie ID bei belegter nächster ID"
reset_state
echo "150 stopped other" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_150.status"; echo "other" > "$HS/ct_150.hostname"
ec=$(run_installer --non-interactive --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_file "$HS/ct_151.status"
assert_fcontains "$HS/ct_151.hostname" "openworkspace"

# ════════════════ E. Installations-Ablauf ════════════════
t "Install: NodeSource-Repo + nodejs installiert"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_calls 1 "install -y -qq nodejs"
assert_file "$HS/node_installed"
assert_fcontains "$MK/etc/apt/keyrings/nodesource.gpg" "MOCK-GPG-KEY"
assert_fcontains "$MK/etc/apt/sources.list.d/nodesource.list" "deb.nodesource.com/node_24.x nodistro main"
assert_fcontains "$MK/etc/apt/sources.list.d/nodesource.list" "nodesource.gpg"

t "Install: apt-Lock-Retry (erstes update schlägt fehl)"
reset_state
touch "$HS/apt_update_fail_once"
ec=$(do_install); assert_exit 0 "$ec"
assert_out "Versuch 1/5"

t "Install: Version vom npm-Registry, GitHub-Tarball + SHA256 geprüft"
reset_state
echo "0.2.0-beta.9" > "$HS/latest_version"
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/installed_version" "0.2.0-beta.9"
assert_fcontains "$HS/npm_source.log" "tgz"
assert_no_fcontains "$HS/npm_source.log" "registry"
assert_out "SHA-256 gegen die SHA256SUMS des GitHub-Releases geprüft"
assert_out "Open-Workspace-Version: 0.2.0-beta.9"

t "Install: Fallback auf npm-Registry, wenn SHA256 nicht passt"
reset_state
touch "$HS/sha_fail"
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/npm_source.log" "registry"
assert_out "SHA-256-Prüfung gegen SHA256SUMS fehlgeschlagen"

t "Install: Fallback auf npm-Registry, wenn Release-Download fehlschlägt"
reset_state
touch "$HS/download_fail"
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/npm_source.log" "registry"

t "Install: fehlende Registry → gepinnter Fallback 0.1.0-beta.3"
reset_state
touch "$HS/registry_fail"
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/installed_version" "0.1.0-beta.3"
assert_out "Fallback 0.1.0-beta.3"

t "Install: --version pinnt die Paketversion"
reset_state
ec=$(run_installer --non-interactive --id 150 --version "0.1.0-beta.2" --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_fcontains "$HS/installed_version" "0.1.0-beta.2"
assert_out "Open-Workspace-Version: 0.1.0-beta.2"

t "Install: npm install schlägt fehl → Exit 1 + Fehlerkette"
reset_state
touch "$HS/npm_fail"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "FEHLER"; assert_out "Phase     : Open-Workspace-Paket"

t "Install: npm-Retry bei einmaligem Registry-Fehler (Publish-Race)"
reset_state
touch "$HS/npm_fail_once"
ec=$(do_install); assert_exit 0 "$ec"
assert_out "npm install fehlgeschlagen (Versuch 1/3"
assert_fcontains "$HS/installed_version" "0.1.0-beta.3"

t "Install: Benutzer, Datenverzeichnis, env-Datei"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_file "$HS/user_ows"
if [[ -d "$DATA_MOCK" ]]; then pass "Datenverzeichnis /var/lib/open-workspace da"; else fail "Datenverzeichnis fehlt"; fi
assert_file "$ENV_MOCK"
assert_fcontains "$ENV_MOCK" "HOST=0.0.0.0"
assert_fcontains "$ENV_MOCK" "WORKSPACE_AUTH=accounts"
assert_fcontains "$ENV_MOCK" "NODE_OPTIONS=--max-old-space-size=2048"
assert_fcontains "$ENV_MOCK" "Proxmox-Installer 1.0.0"
assert_fcontains "$ENV_MOCK" "WORKSPACE_EXCHANGE_AUTOMATIC_LICENSE"
[[ "$(stat -c %a "$ENV_MOCK")" == "600" ]] && pass "env-Datei Rechte 600" || fail "env-Datei Rechte: $(stat -c %a "$ENV_MOCK")"
assert_calls 1 "chown ows:ows"

t "Install: --heap-mb überschreibt NODE_OPTIONS"
reset_state
ec=$(run_installer --non-interactive --id 150 --heap-mb 4096 --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_fcontains "$ENV_MOCK" "NODE_OPTIONS=--max-old-space-size=4096"

t "Install: systemd-Unit"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_file "$UNIT_MOCK"
assert_fcontains "$UNIT_MOCK" "User=ows"
assert_fcontains "$UNIT_MOCK" "Group=ows"
assert_fcontains "$UNIT_MOCK" "EnvironmentFile=/etc/open-workspace/server.env"
assert_fcontains "$UNIT_MOCK" "ExecStart=/usr/bin/node /usr/lib/node_modules/openworkspace.io/bin/open-workspace.mjs start --service --data /var/lib/open-workspace --port 3010"
assert_fcontains "$UNIT_MOCK" "Restart=always"
assert_fcontains "$UNIT_MOCK" "RestartSec=3"
assert_fcontains "$UNIT_MOCK" "UMask=0077"
assert_fcontains "$UNIT_MOCK" "After=network-online.target"
assert_fcontains "$UNIT_MOCK" "Wants=network-online.target"
assert_fcontains "$UNIT_MOCK" "WantedBy=multi-user.target"
assert_calls 1 "systemctl daemon-reload"
assert_calls 1 "systemctl enable openworkspace"
assert_calls 1 "systemctl restart openworkspace"
assert_fcontains "$HS/enabled_units" "openworkspace"

t "Install: Einmal-Setup-Link + Administrator-Konto"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_fcontains "$HS/admin_created" "admin@example.org|Ada Admin|Nordlicht GmbH"
assert_fcontains "$HS/admin_password" "SicheresPasswort-2026"
assert_out "Einmal-Setup-Link vom Server gelesen"
assert_out "Administrator-Konto erstellt: admin@example.org (Nordlicht GmbH)"
assert_out "Login-Check (admin@example.org) → HTTP 200, Session gestartet"
assert_calls 1 "ows setup link=http://10.120.5.42:3010/#/setup/mock-setup-token-0123456789abcdef email=admin@example.org org=Nordlicht GmbH"
assert_no_file "$MK/root/.config/open-workspace"
# Passwort darf nicht in Kommandozeilen/Calls stehen
if /bin/grep -qF "SicheresPasswort-2026" "$HS/calls.log"; then fail "Passwort in calls.log/Argumenten"; else pass "Passwort nicht in Kommandozeilen-Argumenten"; fi

t "Install: health/root/login-Verifikation"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_out "Service openworkspace ist aktiv"
assert_out "Health-Check: http://10.120.5.42:3010/workspace-api/health/ready → HTTP 200"
assert_out "Web-UI: http://10.120.5.42:3010/ → HTTP 200"
assert_out "Open Workspace wurde erfolgreich installiert."
assert_out "URL       : http://10.120.5.42:3010/"
assert_out "admin@example.org"
assert_out "SicheresPasswort-2026"
assert_out "--update --id 150"
assert_out "--status --id 150"
assert_out "--uninstall --id 150 --yes"
assert_out "pct enter 150"

t "Install: Standard-Defaults (Admin-Konto/Org/Passwort generiert)"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_fcontains "$HS/admin_created" "admin@openworkspace.local|Administrator|Open Workspace"
pw=$(cat "$HS/admin_password" 2>/dev/null || true)
if (( ${#pw} >= 24 )); then pass "Zufallspasswort generiert (${#pw} Zeichen)"; else fail "Passwortlänge: ${#pw}"; fi
assert_out "Anmeldung : admin@openworkspace.local / Passwort $pw"

t "Fehler: Service startet nicht (systemctl restart schlägt fehl)"
reset_state
touch "$HS/systemctl_fail"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "FEHLER"
assert_out "Phase     : Benutzer, Konfiguration & systemd-Unit"
assert_no_file "$HS/admin_created"

# ════════════════ F. Fehlerfälle der Ersteinrichtung/Verifikation ════════════════
t "Fehler: Setup-Link fehlt im Journal"
reset_state
touch "$HS/no_setup_link"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Setup-Link nicht im Journal gefunden"

t "Fehler: ows setup schlägt fehl (Exit 1)"
reset_state
touch "$HS/setup_fail"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Administrator-Einrichtung fehlgeschlagen"

t "Fehler: Passwort von Open Workspace abgelehnt (non-interactive)"
reset_state
echo "SicheresPasswort-2026" > "$HS/bad_password"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Administrator-Einrichtung fehlgeschlagen"; assert_out "ows setup --password-stdin"

t "Fehler: Health-Check antwortet nicht"
reset_state
touch "$HS/health_fail"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Health-Check"

t "Fehler: Login schlägt fehl (401)"
reset_state
touch "$HS/login_fail"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Login-Check fehlgeschlagen"; assert_out "Diagnose"

t "Fehler: Web-UI / antwortet nicht"
reset_state
touch "$HS/root_fail"
ec=$(do_install); assert_exit 1 "$ec"; assert_out "Web-UI antwortet mit HTTP"

# ════════════════ G. One-Liner-Formen ════════════════
t "One-Liner: bash -c ohne Argumente"
reset_state
ec=$(run_installer_bash_c); assert_exit 0 "$ec"
assert_out "Open Workspace wurde erfolgreich installiert."

t "One-Liner: bash -c ... --id 150 (\$0=--id)"
reset_state
ec=$(run_installer_bash_c --id 150); assert_exit 0 "$ec"
assert_file "$HS/ct_150.create"

t "One-Liner: bash -c ... -- --id 151"
reset_state
ec=$(run_installer_bash_c -- --id 151); assert_exit 0 "$ec"
assert_file "$HS/ct_151.create"

t "One-Liner: Copy-Paste-Anführungszeichen toleriert"
reset_state
ec=$(run_installer_bash_c '"' --id 152 '"'); assert_exit 0 "$ec"
assert_file "$HS/ct_152.create"

t "Option mit '=' wird nicht unterstützt (klare Fehlermeldung)"
reset_state
ec=$(run_installer "--id=150"); assert_exit 1 "$ec"; assert_out "Unbekannte Option"

# ════════════════ H. Update ════════════════
t "Update: über bestehenden CT (Auto-Find per Hostname), Daten erhalten"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
# Daten/Config simulieren
printf '{"features":["drive","office"],"chosenAt":1}\n' > "$DATA_MOCK/installation.json"
printf 'secret-key-content\n' > "$DATA_MOCK/secret.key"
printf 'sqlite-db\n' > "$DATA_MOCK/workspace.sqlite"
env_before=$(sha256sum "$ENV_MOCK" | cut -d' ' -f1)
echo "0.3.0-beta.1" > "$HS/latest_version"
ec=$(run_installer --non-interactive --update --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_out "Version: 0.1.0-beta.3 → 0.3.0-beta.1"
assert_out "Konfiguration unverändert erhalten"
assert_out "Feature-Auswahl/Installationsdaten unverändert erhalten"
assert_out "Secret-Key unverändert erhalten"
assert_out "Datenbank /var/lib/open-workspace/workspace.sqlite vorhanden"
assert_out "Update abgeschlossen."
assert_fcontains "$HS/installed_version" "0.3.0-beta.1"
assert_fcontains "$META_MOCK" "INSTALLED_VERSION=0.3.0-beta.1"
assert_fcontains "$META_MOCK" "ADMIN_ORG=Nordlicht GmbH"
assert_fcontains "$META_MOCK" "ADMIN_NAME=Ada Admin"
assert_out "Organisation: Nordlicht GmbH"
[[ "$(sha256sum "$ENV_MOCK" | cut -d' ' -f1)" == "$env_before" ]] && pass "env-Datei unverändert" || fail "env-Datei verändert"
assert_calls 1 "systemctl restart openworkspace" || true
assert_fcontains "$HS/restarts.log" "restart openworkspace"

t "Update: gestoppter Container wird gestartet"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
echo "stopped" > "$HS/ct_150.status"
ec=$(run_installer --non-interactive --update --id 150); assert_exit 0 "$ec"
assert_out "Starte gestoppten Container 150"
[[ "$(cat "$HS/ct_150.status")" == "running" ]] && pass "CT läuft wieder" || fail "CT-Status: $(cat "$HS/ct_150.status")"

t "Update: ohne APP_PASSWORD → Login-Check übersprungen (Warnung)"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
ec=$(run_installer --non-interactive --update --id 150); assert_exit 0 "$ec"
assert_out "Login-Check übersprungen"

t "Update: keine Installation im CT → Fehler"
reset_state
echo "150 running openworkspace" >> "$HS/ct_list"; echo "openworkspace" > "$HS/ct_150.hostname"; echo "running" > "$HS/ct_150.status"
ec=$(run_installer --non-interactive --update --id 150); assert_exit 1 "$ec"; assert_out "Keine Open-Workspace-Installation"

t "Update: unbekannter CT → Fehler"
reset_state
ec=$(run_installer --non-interactive --update --id 150); assert_exit 1 "$ec"; assert_out "existiert nicht"

t "Update: Version-Pin per --version"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
ec=$(run_installer --non-interactive --update --id 150 --version "0.1.0-beta.1"); assert_exit 0 "$ec"
assert_fcontains "$HS/installed_version" "0.1.0-beta.1"
assert_out "Version: 0.1.0-beta.3 → 0.1.0-beta.1"

# ════════════════ I. Status ════════════════
t "Status: laufende Installation"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
ec=$(run_installer --status --id 150); assert_exit 0 "$ec"
assert_out "Zustand   : running"
assert_out "Service   : active (openworkspace)"
assert_out "HTTP      : 200 → http://10.120.5.42:3010/workspace-api/health/ready"
assert_out "Version   : 0.1.0-beta.3"
assert_out "Admin     : admin@example.org (Organisation: Nordlicht GmbH)"

t "Status: Auto-Find über Hostname"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "automatisch gefunden"

t "Status: gestoppter CT → Exit 1"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
echo "stopped" > "$HS/ct_150.status"
ec=$(run_installer --status --id 150); assert_exit 1 "$ec"
assert_out "Zustand   : stopped"

t "Status: kein CT vorhanden (non-interactive)"
reset_state
ec=$(run_installer --non-interactive --status); assert_exit 1 "$ec"; assert_out "Kein Container"

# ════════════════ J. Uninstall ════════════════
t "Uninstall: non-interactive ohne --yes → Fehler"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
ec=$(run_installer --non-interactive --uninstall --id 150); assert_exit 1 "$ec"; assert_out "benötigt --yes"
assert_file "$HS/ct_150.status"

t "Uninstall: --yes stoppt und zerstört mit --purge"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
ec=$(run_installer --non-interactive --uninstall --id 150 --yes); assert_exit 0 "$ec"
assert_out "entfernt"
assert_no_file "$HS/ct_150.status"
assert_calls 1 "pct stop 150 --timeout 60"
assert_calls 1 "pct destroy 150 --purge"

t "Uninstall: unbekannter CT"
reset_state
ec=$(run_installer --non-interactive --uninstall --id 150 --yes); assert_exit 1 "$ec"; assert_out "existiert nicht"

# ════════════════ K. Idempotenz / --force ════════════════
t "Idempotenz: bestehender eigener CT → Update läuft automatisch"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
echo "0.4.0" > "$HS/latest_version"
ec=$(run_installer --non-interactive --id 150 --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_out "existiert bereits"
assert_out "Version: 0.1.0-beta.3 → 0.4.0"
assert_out "Update abgeschlossen."

t "--force --yes löscht und installiert neu"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
ec=$(run_installer --non-interactive --id 150 --force --yes --admin-password "SicheresPasswort-2026"); assert_exit 0 "$ec"
assert_out "Alter Container 150 entfernt – Neuinstallation folgt."
assert_calls 1 "pct destroy 150 --purge"
assert_out "Open Workspace wurde erfolgreich installiert."

t "Fremder CT mit gleicher ID → Abbruch"
reset_state
echo "150 running other" >> "$HS/ct_list"; echo "other" > "$HS/ct_150.hostname"; echo "running" > "$HS/ct_150.status"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"; assert_out "bereits belegt"
assert_no_calls "pct destroy 150"

# ════════════════ L. Robustheit ════════════════
t "Logdatei wird geschrieben (0600)"
reset_state
ec=$(do_install); assert_exit 0 "$ec"
assert_file "$CUR_DIR/installer.log"
[[ "$(stat -c %a "$CUR_DIR/installer.log")" == "600" ]] && pass "Log-Rechte 600" || fail "Log-Rechte: $(stat -c %a "$CUR_DIR/installer.log")"

t "Inner-Skripte: bash -n (extrahiert aus Heredocs)"
reset_state
awk '
  /<<\x27SCRIPT\x27/ { inside=1; buf=""; next }
  /^SCRIPT$/ && inside { print buf > ("'"$CUR_DIR"'/inner." n++ ".sh"); inside=0; next }
  inside { buf = buf $0 "\n" }
' "$SCRIPT"
inner_ok=1
for f in "$CUR_DIR"/inner.*.sh; do
  [[ -f "$f" ]] || continue
  bash -n "$f" || inner_ok=0
done
(( inner_ok )) && pass "alle $(ls "$CUR_DIR"/inner.*.sh 2>/dev/null | wc -l | tr -d ' ') Inner-Skripte bash -n sauber" || fail "bash -n Fehler in Inner-Skript"

t "Keine pipefail-Falle: grep -q | pipe in inner? (statisch)"
reset_state
if /bin/grep -nE '\|[[:space:]]*grep[[:space:]]+(-[A-Za-z]*q|--quiet)' "$SCRIPT" >/dev/null 2>&1; then
  fail "grep -q in Pipeline gefunden"
else
  pass "keine grep -q-Pipelines"
fi

echo
echo "════════════════════════════════════════════════════════════"
echo " Ergebnis: ${PASSED} bestanden, ${FAILED} fehlgeschlagen (von $((PASSED + FAILED)))"
echo "════════════════════════════════════════════════════════════"
[[ "$FAILED" -eq 0 ]]
