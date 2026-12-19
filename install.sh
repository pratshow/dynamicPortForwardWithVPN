#!/usr/bin/env bash
# Installs the Proton VPN -> Deluge port-forward automation.
#
# Keep these files in the same directory as this script:
#   deluge-pf-update.sh   deluge-pf-update.service   deluge-pf-update.path   deluged.service
#
# Usage: ./install.sh [--user NAME] [--vpn-if IFACE] [--pf-file PATH] [--force]
#   --user NAME      user Deluge runs as (default: the user who ran sudo)
#   --vpn-if IFACE   VPN interface (default: proton0)
#   --pf-file PATH   Proton forwarded-port file
#                    (default: /run/user/<uid>/Proton/VPN/forwarded_port)
#   --force          continue even if the checks below fail
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UNIT_DIR=/etc/systemd/system
BIN=/usr/local/bin/deluge-pf-update

log() { echo "==> $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# Re-run as root (sudo records who you are in SUDO_USER)
[[ $EUID -eq 0 ]] || exec sudo bash "$0" "$@"

TARGET_USER="${SUDO_USER:-}"
VPN_IF=proton0
PF_FILE=""
FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --user)    TARGET_USER="${2:?--user needs a value}"; shift 2 ;;
    --vpn-if)  VPN_IF="${2:?--vpn-if needs a value}"; shift 2 ;;
    --pf-file) PF_FILE="${2:?--pf-file needs a value}"; shift 2 ;;
    --force)   FORCE=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *)         die "unknown option: $1" ;;
  esac
done

[[ -n "$TARGET_USER" && "$TARGET_USER" != root ]] || die "run via sudo as your normal user, or pass --user NAME"
id "$TARGET_USER" >/dev/null 2>&1 || die "no such user: $TARGET_USER"
for f in deluge-pf-update.sh deluge-pf-update.service deluge-pf-update.path deluged.service; do
  [[ -f "$HERE/$f" ]] || die "missing $f next to this script"
done

TARGET_GROUP="$(id -gn "$TARGET_USER")"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
CFG_DIR="$TARGET_HOME/.config/deluge"
PF_FILE="${PF_FILE:-/run/user/$(id -u "$TARGET_USER")/Proton/VPN/forwarded_port}"

# ---- Checks (nothing gets installed for you) --------------------------------
bad=0
need() { command -v "$1" >/dev/null 2>&1 || { echo "  - '$1' not found. $2" >&2; bad=1; }; }
echo "Checking prerequisites for user '$TARGET_USER'..."
need systemctl      "This needs systemd."
need deluged        "Install Deluge's daemon with your package manager."
need deluge-console "Install Deluge's console with your package manager."

command -v iptables >/dev/null 2>&1 || command -v firewall-cmd >/dev/null 2>&1 \
  || { echo "  - Neither 'iptables' nor 'firewall-cmd' found. Install one of them." >&2; bad=1; }

proton=0
for c in protonvpn-app protonvpn protonvpn-cli; do command -v "$c" >/dev/null 2>&1 && proton=1; done
[[ "$(flatpak list 2>/dev/null || true)" == *[Pp]roton* ]] && proton=1
(( proton )) || { echo "  - Proton VPN not found. Install the Proton VPN app first." >&2; bad=1; }

[[ -s "$PF_FILE" ]] || { echo "  - $PF_FILE is missing or empty. Connect to a P2P server with Port Forwarding on in Proton VPN (or pass --pf-file)." >&2; bad=1; }
ip link show "$VPN_IF" >/dev/null 2>&1 || echo "  (note: interface '$VPN_IF' isn't up right now; check the name with 'ip link')"

if (( bad )); then
  (( FORCE )) || die "fix the items above and re-run (or use --force to continue anyway)"
  echo "Continuing because of --force."
fi

# ---- Install ------------------------------------------------------------------
log "Stopping deluged if it's running"
systemctl stop deluged.service 2>/dev/null || true
pkill -x deluged 2>/dev/null || true

install -d -o "$TARGET_USER" -g "$TARGET_GROUP" "$CFG_DIR"

# Copy a template, filling in the @TOKENS@
render() {
  local s; s="$(<"$1")"
  s="${s//@USER@/"$TARGET_USER"}"
  s="${s//@GROUP@/"$TARGET_GROUP"}"
  s="${s//@CFG_DIR@/"$CFG_DIR"}"
  s="${s//@PF_FILE@/"$PF_FILE"}"
  s="${s//@VPN_IF@/"$VPN_IF"}"
  s="${s//@DELUGED@/"$(command -v deluged || echo /usr/bin/deluged)"}"
  printf '%s\n' "$s" > "$2"
  chmod 0644 "$2"
}

log "Installing $BIN"
install -m 0755 "$HERE/deluge-pf-update.sh" "$BIN"

log "Installing systemd units to $UNIT_DIR"
# deluged.service in /etc takes priority over a packaged one; keep a copy of any previous one
[[ -f "$UNIT_DIR/deluged.service" && ! -f "$UNIT_DIR/deluged.service.bak" ]] \
  && cp "$UNIT_DIR/deluged.service" "$UNIT_DIR/deluged.service.bak"
render "$HERE/deluged.service"           "$UNIT_DIR/deluged.service"
render "$HERE/deluge-pf-update.service"  "$UNIT_DIR/deluge-pf-update.service"
render "$HERE/deluge-pf-update.path"     "$UNIT_DIR/deluge-pf-update.path"

# Some distros (e.g. Arch) ship a drop-in that forces deluged to run as a 'deluge' user, which
# overrides the User= in our unit. A drop-in with the same name in /etc replaces the packaged one.
for d in /usr/lib/systemd/system /lib/systemd/system; do
  if [[ -f "$d/deluged.service.d/user.conf" ]]; then
    install -d "$UNIT_DIR/deluged.service.d"
    printf '[Service]\nUser=%s\nGroup=%s\n' "$TARGET_USER" "$TARGET_GROUP" > "$UNIT_DIR/deluged.service.d/user.conf"
    log "Overrode packaged $d/deluged.service.d/user.conf"
    break
  fi
done

systemctl daemon-reload
systemctl reset-failed deluged.service 2>/dev/null || true
log "Starting deluged and the port-file watcher"
systemctl enable --now deluged.service
systemctl enable --now deluge-pf-update.path

if [[ -s "$PF_FILE" ]]; then
  log "Applying the current port"
  systemctl start deluge-pf-update.service || echo "Initial run failed: journalctl -u deluge-pf-update -e" >&2
fi

echo
journalctl -u deluge-pf-update -n 15 --no-pager 2>/dev/null || true
echo
log "Done. In the Deluge GUI, turn off Classic Mode so it connects to the daemon."
log "Optional: make Deluge VPN-only (see README)."
