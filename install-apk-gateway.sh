#!/usr/bin/env bash
# install-apk-gateway.sh — take a machine from nothing to "ready to scan QR".
#
# :8443 runs the C++ ariadne device gateway (ariadne-gateway.service) — the
# ONLY generation this script installs (2026-12-17). It used to fall back to
# this repo's Python gateway, which serves the OLD dashboard at / and predates
# W13; customers saw that dashboard after the Android update shipped because
# nothing ever migrated the desktop side. The Python generation is deleted —
# a machine without a gateway-capable ariadne ABORTS with build instructions
# instead of silently serving the old page.
#
# Identity carries over: provision-apk.sh mints the token + cert in
# ~/.mazemaker-gateway, ariadne --gateway-adopt consumes exactly those files,
# and the mDNS unit advertises the cert's fingerprint — which the C++ gateway
# keeps — so paired phones survive the migration untouched.
#
# History, for the record: every step below was performed by hand on
# alca-desk 2026-09-20 after the app failed to connect, and each was a way a
# customer pod silently ends up un-pairable — a pre-TLS /opt build squatting
# :8443 and answering /status while being the wrong process; a missing
# gateway.token (/pair answers 503 "gateway not hardened"); a missing TLS cert
# (the app's URL is hardcoded "https://"); no mDNS advertisement (the app
# reports "could not find the gateway on this device").
#
# Idempotent — safe to re-run. --dry-run prints every action without taking it.
#
# Usage:  bash install-apk-gateway.sh [--dry-run] [--force]
#           --force  regenerate the token + cert even if they exist

set -euo pipefail

DRY=0; FORCE=0
for a in "$@"; do
  case "$a" in
    --dry-run) DRY=1 ;;
    --force)   FORCE=1 ;;
    -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HC="${MAZEMAKER_GATEWAY_HOME:-$HOME/.mazemaker-gateway}"
UD="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
PORT="${MM_GATEWAY_PORT:-8443}"
SVC_USER="${SUDO_USER:-${USER:-$(id -un)}}"

step() { printf '\n== %s\n' "$*"; }
say()  { printf '  %s\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*" >&2; }
die()  { printf '\n\033[31mABORT:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [[ $DRY == 1 ]]; then printf '  [dry-run] %s\n' "$*"; else "$@"; fi; }

[[ -f "$REPO/provision-apk.sh" ]] || die "provision-apk.sh not found in $REPO — run from the mazemaker-gateway checkout"
[[ -f "$REPO/systemd/user/mazemaker-apk-gateway-mdns.service" ]] || die "missing the mDNS unit in $REPO/systemd/user/ — this checkout predates the versioned units"
[[ -f "$REPO/mdns-advertise.sh" ]] || die "mdns-advertise.sh not found in $REPO"

step "Preconditions"
command -v openssl >/dev/null || die "openssl is required (token + self-signed cert)"
if ! command -v avahi-publish-service >/dev/null; then
  warn "avahi-publish-service not found — the app discovers the gateway over mDNS,"
  warn "so without it pairing fails with 'could not find the gateway on this device'."
  if   command -v pacman  >/dev/null; then run sudo pacman -S --noconfirm avahi nss-mdns
  elif command -v apt-get >/dev/null; then run sudo apt-get install -y avahi-daemon avahi-utils
  else die "install avahi manually (need avahi-publish-service), then re-run"; fi
else
  ok "avahi present"
fi
command -v qrencode >/dev/null || warn "qrencode missing — no QR will be rendered (the code still prints)"

# ---------------------------------------------------------------- generation
# The C++ device gateway is the only generation: the ariadne binary in
# --gateway mode serves the "Pair Mazemaker" screen, token auth and the W13
# /health counter, and does its AES-GCM in-binary — no python crypto library,
# no EnvironmentFile, no DLM. The mazemaker installer builds ariadne from
# github.com/itsXactlY/ariadne (to-go profile), so a current machine always
# has one; a stale one gets the build instructions below instead of a silent
# downgrade to the retired Python gateway.
GW_BIN="${ARIADNE_HOME:-$HOME/ariadne}/ariadne"
GW_HOME="${ARIADNE_HOME:-$HOME/ariadne}/gateway"
# The release bundle stages its own gateway binary (host-staging.list ->
# ~/.local/bin/mazemaker-ariadne); a machine that never built ariadne can
# still be provisioned from it (2026-12-17).
if ! [[ -x "$GW_BIN" ]] || ! "$GW_BIN" --help 2>/dev/null | grep -q -- '--gateway-adopt'; then
  BUNDLED_GW="$HOME/.local/bin/mazemaker-ariadne"
  if [[ -x "$BUNDLED_GW" ]] && "$BUNDLED_GW" --help 2>/dev/null | grep -q -- '--gateway-adopt'; then
    GW_BIN="$BUNDLED_GW"
  fi
fi
if [[ -x "$GW_BIN" ]] && "$GW_BIN" --help 2>/dev/null | grep -q -- '--gateway-adopt'; then
  ok "gateway-capable ariadne found ($GW_BIN) — :$PORT will run the C++ device gateway"
else
  die "no gateway-capable ariadne at $GW_BIN.
  Build it from github.com/itsXactlY/ariadne:  make install-all INSTALL_DIR=$HOME/ariadne
  (or re-run the mazemaker installer with --reconfigure; or let one release update
  stage ~/.local/bin/mazemaker-ariadne), then re-run this script.
  Refusing to install the retired Python gateway — it serves the old dashboard
  at / and predates W13."
fi

step "Retire the stale /opt service (it squats :$PORT and looks healthy)"
# mazemaker-gateway@ is the OLD /opt deployment: pre-TLS, no /pair, no token auth.
# It must not hold the port the app is paired against. Only touched when it is
# actually installed — this is not the same unit as the APK gateway.
if systemctl list-unit-files "mazemaker-gateway@${SVC_USER}.service" >/dev/null 2>&1 \
   && systemctl is-active --quiet "mazemaker-gateway@${SVC_USER}.service" 2>/dev/null; then
  run sudo systemctl disable --now "mazemaker-gateway@${SVC_USER}.service"
  ok "stopped + disabled mazemaker-gateway@${SVC_USER} (the /opt pre-TLS build)"
else
  ok "mazemaker-gateway@${SVC_USER} not active — nothing squatting :$PORT"
fi

step "Secrets: bearer token + self-signed TLS cert (provision-apk.sh)"
# Test the VALUE, not setness: `${FORCE:+ --force}` emits the flag for FORCE=0
# too, because 0 is a set, non-empty value — a dry-run then claims it is about
# to force-regenerate live secrets it will not touch.
PROV_ARGS=()
if [[ $FORCE == 1 ]]; then PROV_ARGS+=(--force); fi
if [[ $DRY == 1 ]]; then
  say "[dry-run] bash $REPO/provision-apk.sh ${PROV_ARGS[*]:-}"
else
  MM_PROVISION_QUIET=1 bash "$REPO/provision-apk.sh" ${PROV_ARGS[@]+"${PROV_ARGS[@]}"} | sed 's/^/  /'
fi

step "Install the user units"
run mkdir -p "$UD"
# The C++ gateway's unit + the Python unit's retirement drop-in. The drop-in
# skips (not fails) a Python unit left over on older machines while
# ariadne-gateway.service exists, so nothing that Wants= it can pull it back
# up and race for the port.
if [[ $DRY == 1 ]]; then
  say "[dry-run] write $UD/ariadne-gateway.service + the retirement drop-in"
  say "[dry-run] $GW_BIN --init --home $GW_HOME (only if no config.yaml) then --gateway-adopt $HC"
else
  cat > "$UD/ariadne-gateway.service" <<EOF
[Unit]
Description=Ariadne device gateway — paired phones reach this machine's agent, memory and model (TLS + token + AES)
Documentation=https://github.com/itsXactlY/ariadne
After=network-online.target
Wants=network-online.target
# Retires mazemaker-apk-gateway.service via its drop-in condition. To go back:
# delete this unit and the drop-in, daemon-reload, then start the Python unit.
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Type=simple
WorkingDirectory=$GW_HOME
ExecStart=$GW_BIN --home $GW_HOME --gateway 0.0.0.0:$PORT
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
  chmod 644 "$UD/ariadne-gateway.service"; ok "installed ariadne-gateway.service"
  mkdir -p "$UD/mazemaker-apk-gateway.service.d"
  cat > "$UD/mazemaker-apk-gateway.service.d/retired-by-ariadne.conf" <<EOF
# :$PORT is the C++ ariadne gateway now (ariadne-gateway.service, identity and
# token adopted from $HC, so paired phones carry on and the mDNS fingerprint
# never changes). This unit is skipped -- not failed -- while that unit exists.
# To go back: delete this file, daemon-reload, stop ariadne-gateway, start
# mazemaker-apk-gateway.
[Unit]
ConditionPathExists=!$UD/ariadne-gateway.service
EOF
  ok "installed the Python gateway's retirement drop-in"
  # The gateway home: ariadne needs a config.yaml, then adopts the cert/token
  # provision-apk.sh minted in $HC. Both steps are idempotent — adopt prints
  # "already adopted" and changes nothing on a second run.
  mkdir -p "$GW_HOME"
  [[ -f "$GW_HOME/config.yaml" ]] || "$GW_BIN" --init --home "$GW_HOME" >/dev/null
  "$GW_BIN" --home "$GW_HOME" --gateway-adopt "$HC" | sed 's/^/  /'
fi
for u in mazemaker-apk-gateway-mdns.service; do
  if [[ $DRY == 1 ]]; then say "[dry-run] install -m644 $REPO/systemd/user/$u $UD/"
  # The units name the developer checkout; they run from THIS one, wherever it is
  # (mazemaker's installer clones into ~/.mazemaker/gateway).
  else sed "s|%h/projects/mazemaker-stack/gateway|$REPO|g" "$REPO/systemd/user/$u" > "$UD/$u"
       chmod 644 "$UD/$u"; ok "installed $u"; fi
done
run systemctl --user daemon-reload

step "Retire the old /opt-style system copy so the user unit is what runs"
if [[ -f /etc/systemd/system/mazemaker-apk-gateway.service ]]; then
  run sudo systemctl disable --now mazemaker-apk-gateway.service 2>/dev/null || true
  warn "a SYSTEM mazemaker-apk-gateway.service existed and was disabled"
fi

step "Start + enable"
GW_UNIT=ariadne-gateway.service
# The Python unit must let go of :$PORT before the C++ one binds it. The
# drop-in already skips it; disable --now also stops a copy that was active
# before this script ever ran.
run systemctl --user disable --now mazemaker-apk-gateway.service 2>/dev/null || true
run systemctl --user enable "$GW_UNIT"
run systemctl --user restart "$GW_UNIT"
run systemctl --user enable mazemaker-apk-gateway-mdns.service
run systemctl --user restart mazemaker-apk-gateway-mdns.service

if [[ $DRY == 1 ]]; then
  printf '\n== Dry run complete — nothing was changed.\n'
  exit 0
fi

step "Verify"

# POLL, do not sleep-and-hope. The gateway needs a moment to complete its DLM
# session handshake, and avahi a moment to register the service. A fixed
# `sleep 2` reported a fully healthy gateway (listening on :8443, advertising
# with 4 resolved records) as broken on 2026-09-20 — the check was wrong, not
# the service. Anything that reports a false failure here trains the operator
# to ignore the one time it is real.
_poll() {  # _poll <timeout-s> <label> <cmd...>
  local timeout="$1" label="$2"; shift 2
  local deadline=$(( $(date +%s) + timeout ))
  until "$@" >/dev/null 2>&1; do
    if (( $(date +%s) >= deadline )); then return 1; fi
    sleep 1
  done
  return 0
}

fail=0
for u in "$GW_UNIT" mazemaker-apk-gateway-mdns.service; do
  st="$(systemctl --user is-active "$u" 2>/dev/null || true)"
  printf '  %-42s %s\n' "$u" "$st"
  [[ "$st" == active ]] || fail=1
done

# Fingerprint the GENERATION, not just the port: the C++ gateway reports
# agent=ariadne on /health (the retired Python one reported no agent field).
if _poll 30 "gateway" bash -c "curl -sk --max-time 5 'https://127.0.0.1:$PORT/health' 2>/dev/null | grep -q '\"agent\":\"ariadne\"'"; then
  ok "C++ device gateway on :$PORT — /health reports agent=ariadne, / serves the pairing screen"
else
  warn "https://127.0.0.1:$PORT/health did not report agent=ariadne within 30s"
  warn "  journalctl --user -u ariadne-gateway.service -n 40"
  fail=1
fi

if command -v avahi-browse >/dev/null; then
  if _poll 20 "mdns" bash -c "timeout 5 avahi-browse -rtp _mazemaker-gw._tcp 2>/dev/null | grep -q _mazemaker-gw"; then
    ok "mDNS advertising _mazemaker-gw._tcp (the app can discover it)"
  else
    warn "nothing advertising _mazemaker-gw._tcp within 20s — the app will not find the gateway"
    warn "  journalctl --user -u mazemaker-apk-gateway-mdns.service -n 40"
    fail=1
  fi
fi

cat <<EOF

== Pair your phone
   Open  https://127.0.0.1:$PORT/pair  in a browser ON THIS HOST.
   (Loopback-only by design — a LAN origin gets 403, because the page carries
   the bearer token.) Scan the QR from the app:
       Settings > Secure Gateway > SCAN QR
EOF

if [[ $fail != 0 ]]; then
  die "one or more checks failed — see the warnings above"
fi
ok "gateway is up and discoverable"
