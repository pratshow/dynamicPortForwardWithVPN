#!/usr/bin/env bash
# Applies the Proton forwarded port to Deluge, iptables and (if running) firewalld.
# Installed as /usr/local/bin/deluge-pf-update and run by deluge-pf-update.service,
# which supplies the variables below (filled in by install.sh).
set -euo pipefail

PF_FILE="${PF_FILE:?PF_FILE not set}"
VPN_IF="${VPN_INTERFACE:?VPN_INTERFACE not set}"
DELUGE_USER="${DELUGE_USER:?DELUGE_USER not set}"
DELUGE_CFG_DIR="${DELUGE_CFG_DIR:?DELUGE_CFG_DIR not set}"
DELUGE_HOME="$(getent passwd "$DELUGE_USER" | cut -d: -f6)"
# Remembers the zone:port we last opened in firewalld (lives in /run, like the runtime rules)
FW_STATE=/run/deluge-pf-firewalld

log() { printf '[%(%F %T)T] %s\n' -1 "$*"; }
die() { log "ERR: $*"; exit 1; }
dc()  { runuser -u "$DELUGE_USER" -- env HOME="$DELUGE_HOME" deluge-console -c "$DELUGE_CFG_DIR" "$@"; }

# Proton rewrites the port file by emptying it and then writing the new number, so the
# first trigger can see it empty. Wait briefly for a port to appear instead of failing.
PF_PORT=""
for _ in {1..20}; do
  [[ -r "$PF_FILE" ]] || die "cannot read $PF_FILE"
  PF_PORT="$(tr -d '[:space:]' < "$PF_FILE")"
  [[ -n "$PF_PORT" ]] && break
  sleep 0.5
done
if [[ -z "$PF_PORT" ]]; then
  log "Port file is empty (no forwarded port yet); nothing to do"
  exit 0
fi
[[ "$PF_PORT" =~ ^[0-9]+$ ]] && (( PF_PORT >= 1 && PF_PORT <= 65535 )) \
  || die "invalid port: '$PF_PORT'"
log "Forwarded port ${PF_PORT} via ${VPN_IF}"

# Wait for the daemon to accept RPC connections
ready=0
for _ in {1..30}; do
  if dc "info" >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
(( ready )) || die "cannot reach deluged (running as ${DELUGE_USER} with -c ${DELUGE_CFG_DIR}?)"

log "Setting Deluge listen_ports=(${PF_PORT}, ${PF_PORT}), random_port=False"
dc "config -s random_port False; config -s listen_ports (${PF_PORT}, ${PF_PORT}); config listen_ports"

# Firewall (iptables): remove previously tagged rules (any port/interface), then add fresh ones
if command -v iptables >/dev/null 2>&1; then
  mapfile -t nums < <(iptables -w -L INPUT --line-numbers -n | awk '/DELUGE_PF/{print $1}' | sort -rn)
  for n in ${nums[@]+"${nums[@]}"}; do
    log "Deleting old rule #${n}"
    iptables -w -D INPUT "$n"
  done
  for proto in tcp udp; do
    log "Allowing ${proto} ${VPN_IF}:${PF_PORT}"
    iptables -w -A INPUT -i "$VPN_IF" -p "$proto" --dport "$PF_PORT" \
      -m conntrack --ctstate NEW -m comment --comment DELUGE_PF -j ACCEPT
  done
  log "Active DELUGE_PF rules:"
  iptables -w -S INPUT | grep DELUGE_PF || true
fi

# Firewall (firewalld): its rules are separate from iptables, so an iptables ACCEPT
# doesn't help if firewalld rejects the packet. Open the port at runtime only (the port
# changes on every VPN reconnect, so nothing is made permanent) and close the old one.
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  zone="$(firewall-cmd --get-zone-of-interface="$VPN_IF" 2>/dev/null || true)"
  if [[ -z "$zone" || "$zone" == "no zone" ]]; then
    zone="$(firewall-cmd --get-default-zone)"
  fi
  if [[ -r "$FW_STATE" ]]; then
    IFS=: read -r old_zone old_port < "$FW_STATE" || true
    if [[ -n "${old_zone:-}" && -n "${old_port:-}" ]]; then
      for proto in tcp udp; do
        firewall-cmd --zone="$old_zone" --remove-port="${old_port}/${proto}" >/dev/null 2>&1 || true
      done
      log "firewalld: closed old port ${old_port} in zone ${old_zone}"
    fi
  fi
  for proto in tcp udp; do
    firewall-cmd --zone="$zone" --add-port="${PF_PORT}/${proto}" >/dev/null \
      || log "WARN: firewalld could not open ${PF_PORT}/${proto} in zone ${zone}"
  done
  echo "${zone}:${PF_PORT}" > "$FW_STATE"
  log "firewalld: opened ${PF_PORT}/tcp+udp in zone ${zone} (runtime)"
fi

log "Deluge now reports:"
dc "config listen_ports"
log "Done"
