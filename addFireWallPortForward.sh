#!/usr/bin/env bash
set -euo pipefail

# ---- Config (overridable with env) ----
PF_FILE="${PF_FILE:-/run/user/1000/Proton/VPN/forwarded_port}"
# ProtonVPN network interface. Update if your network interface is named differently.
VPN_IF="${VPN_INTERFACE:-proton0}"
DELUGE_USER="${DELUGE_USER:-deluge}"
DELUGE_CFG_DIR="${DELUGE_CFG_DIR:-/var/lib/deluged/config}"
DELUGE_HOST="${DELUGE_HOST:-127.0.0.1}"

log(){ printf '[%(%Y/%m/%d %H:%M:%S)T] %s\n' -1 "$*"; }
die(){ log "ERR: $*"; exit 1; }

# ---- Read Proton port (as current user/root) ----
# If adapting this to a differnt VPN client this will need to be updated to read the forwarded port, where ever that's stored for your VPN client.
[[ -r "$PF_FILE" ]] || die "cannot read PF_FILE: $PF_FILE"
PF_PORT="$(tr -d '\n' < "$PF_FILE")" || die "failed to read PF_FILE"
[[ "$PF_PORT" =~ ^[0-9]+$ ]] || die "PF_PORT not numeric: '$PF_PORT'"
log "Forwarded PF_PORT=$PF_PORT via $VPN_IF"

# ---- Deluge auth + RPC port (read as root) ----
AUTH_FILE="$DELUGE_CFG_DIR/auth"
CORE_CONF="$DELUGE_CFG_DIR/core.conf"
[[ -r "$AUTH_FILE" ]] || die "cannot read $AUTH_FILE"
[[ -r "$CORE_CONF" ]] || die "cannot read $CORE_CONF"

LOCALCLIENT_PASS="$(awk -F: '$1=="localclient"{print $2}' "$AUTH_FILE")"
[[ -n "$LOCALCLIENT_PASS" ]] || die "missing localclient in $AUTH_FILE"
DELUGE_PORT="$(grep -oE '"daemon_port"[[:space:]]*:[[:space:]]*[0-9]+' "$CORE_CONF" | grep -oE '[0-9]+')"
[[ -n "$DELUGE_PORT" ]] || DELUGE_PORT=58846
log "Deluge RPC ${DELUGE_HOST}:${DELUGE_PORT} (cfg=$DELUGE_CFG_DIR user=$DELUGE_USER)"

# ---- Quiesce writers: stop web & GUI ----
log "Stopping deluge-web and any GUI to avoid preference races"
sudo systemctl stop deluge-web 2>/dev/null || true
pkill -x deluge-gtk 2>/dev/null || true

# ---- Wait for RPC to accept ----
for _ in {1..30}; do
  (exec 3<>/dev/tcp/"$DELUGE_HOST"/"$DELUGE_PORT") 2>/dev/null && { exec 3>&- 3<&-; break; }
  sleep 1
done

# ---- Apply port (as deluge) and verify in daemon + file ----
log "Applying listen_ports=($PF_PORT,$PF_PORT) and random_port=False"
sudo -u "$DELUGE_USER" -H \
  deluge-console -c "$DELUGE_CFG_DIR" -s "$DELUGE_HOST" -p "$DELUGE_PORT" \
  -U localclient -P "$LOCALCLIENT_PASS" \
  "config -s random_port False; config -s listen_ports ($PF_PORT, $PF_PORT); config random_port; config listen_ports"

log "Verifying persisted values in core.conf"
grep -E '"random_port"| "listen_ports"' "$CORE_CONF" || true

# ---- Firewall rules ----
log "[BEFORE] matching INPUT rules"
sudo iptables -S INPUT | grep -E "(DELUGE_PF|$VPN_IF|$PF_PORT)" || true

# Clear old tagged rules
while read -r R; do
  [[ -z "$R" ]] && continue
  log "Del: $R"
  sudo iptables ${R/-A /-D }
done < <(sudo iptables -S INPUT | grep -F "DELUGE_PF" || true)

log "Add: TCP ${VPN_IF}:$PF_PORT"
sudo iptables -A INPUT -i "$VPN_IF" -p tcp --dport "$PF_PORT" \
  -m conntrack --ctstate NEW -m comment --comment DELUGE_PF -j ACCEPT

log "Add: UDP ${VPN_IF}:$PF_PORT"
sudo iptables -A INPUT -i "$VPN_IF" -p udp --dport "$PF_PORT" \
  -m conntrack --ctstate NEW -m comment --comment DELUGE_PF -j ACCEPT

log "[AFTER] matching INPUT rules"
sudo iptables -S INPUT | grep -E "(DELUGE_PF|$VPN_IF|$PF_PORT)" || true

# ---- Kernel listener check (peer port) ----
if sudo lsof -iTCP -sTCP:LISTEN -Pn | grep -q ":$PF_PORT\b.*deluged"; then
  log "Kernel shows deluged listening on $PF_PORT ✔"
else
  log "WARN: kernel does NOT show deluged on $PF_PORT yet; will re-check once"
  sleep 2
  sudo lsof -iTCP -sTCP:LISTEN -Pn | grep deluged || true
fi

# ---- Optionally restart web ----
sudo systemctl start deluge-web 2>/dev/null || true

# ---- Final “do they match?” print ----
log "---------- Finished (iptables + deluge view) ----------"
sudo iptables -S INPUT
sudo -u "$DELUGE_USER" -H \
  deluge-console -c "$DELUGE_CFG_DIR" -s "$DELUGE_HOST" -p "$DELUGE_PORT" \
  -U localclient -P "$LOCALCLIENT_PASS" \
  "config random_port; config listen_ports"
