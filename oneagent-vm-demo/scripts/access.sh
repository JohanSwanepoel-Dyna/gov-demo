#!/usr/bin/env bash
# External access kill switch for the demo. Run from your laptop. Needs only SSH to the instance, no AWS API.
#
#   access.sh status        is the demo served right now, and is a stop timer pending
#   access.sh off           STOP serving: nginx keeps running but listens only on 127.0.0.1 and the private VM network
#                           (port 80 closes to the outside, live connections are cut, Locust keeps its load going)
#   access.sh on [2h]       START serving; optional duration after which it switches itself off (30m, 2h, ...)
#   access.sh tunnel [port] use the demo yourself, on or off, through SSH and nginx (default http://localhost:8080)
#
# Options (before the command): -i FILE, --key FILE   SSH key file (overrides SSH_KEY_FILE)
#                               -H USER@IP, --host USER@IP   SSH target (overrides SSH_HOST)
#   access.sh -i ~/.ssh/key.pem status
#
# How it works: the only thing that listens for the demo is nginx on the host. The five VMs sit on a private NAT
# network with no inbound path from outside. OFF rewrites nginx's listen addresses to 127.0.0.1 and the private VM
# network address and restarts it, so nothing outside can connect, while nginx (and so its monitoring and RUM) keeps
# serving the tunnel and the load generator. SSH is untouched, so you can always get back in. Your security group is not changed.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

while [ $# -gt 0 ]; do
  case "$1" in
    -i|--key)  [ $# -ge 2 ] || die "$1 needs a file"; SSH_KEY_FILE=$2; shift 2 ;;
    -H|--host) [ $# -ge 2 ] || die "$1 needs user@ip"; SSH_HOST=$2; shift 2 ;;
    *) break ;;
  esac
done

[ -n "${SSH_HOST:-}" ] && [ -n "${SSH_KEY_FILE:-}" ] || die "give -H user@ip and -i keyfile, or set SSH_HOST and SSH_KEY_FILE in config.env"
KEY=${SSH_KEY_FILE/#\~/$HOME}
[ -f "$KEY" ] || die "key file not found: $KEY"
SSHO=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8)
rsh() { ssh "${SSHO[@]}" "$SSH_HOST" "$@"; }
TIMER=demo-access-off
HELPER=/usr/local/sbin/demo-access

# Small root helper on the host: demo-access on|off. Installed (and the nginx config migrated) on every use.
install_helper() {
  rsh "sudo tee $HELPER >/dev/null && sudo chmod 755 $HELPER" <<'HELPER_EOF'
#!/bin/sh
set -e
INC=/etc/nginx/demo-listen.inc
CONF=/etc/nginx/conf.d/demo.conf
grep -q demo-listen.inc "$CONF" || sed -i 's|^[[:space:]]*listen 80 default_server;|    include /etc/nginx/demo-listen.inc;|' "$CONF"
case "$1" in
  on)  echo 'listen 80 default_server;' > "$INC" ;;
  off) echo 'listen 127.0.0.1:80 default_server; listen 192.168.150.1:80;' > "$INC" ;;
  *)   echo "usage: demo-access on|off" >&2; exit 1 ;;
esac
nginx -t >/dev/null
systemctl restart nginx
HELPER_EOF
}

# ON when nginx is active and listens on all addresses.
is_on() { [ "$(rsh 'systemctl is-active nginx || true')" = active ] && ! rsh 'grep -q "127.0.0.1:80" /etc/nginx/demo-listen.inc 2>/dev/null'; }

cmd_status() {
  local timers ip
  timers=$(rsh "systemctl list-timers $TIMER.timer --no-legend 2>/dev/null | awk '{print \$1, \$2, \$3}'" || true)
  if is_on; then echo "EXTERNAL ACCESS: ON  (nginx serving on port 80)"; else echo "EXTERNAL ACCESS: OFF (nginx listens on 127.0.0.1 and the VM network only)"; fi
  [ -n "$timers" ] && echo "auto-off scheduled: $timers"
  ip=${SSH_HOST#*@}
  printf 'probe from this machine -> http://%s/ : ' "$ip"
  if curl -s -o /dev/null -m 5 "http://$ip/"; then echo "reachable"; else echo "no answer"; fi
  echo "(note: the probe also depends on the security group allowing port 80 from your IP)"
}

cmd_off() {
  install_helper
  rsh "sudo systemctl stop $TIMER.timer 2>/dev/null; sudo $HELPER off"
  ! is_on || die "nginx is still serving externally"
  log "external access is OFF (nginx still runs locally). Use it yourself with: access.sh tunnel"
}

cmd_on() {
  local dur=${1:-}
  install_helper
  rsh "sudo systemctl stop $TIMER.timer 2>/dev/null; sudo $HELPER on"
  if [ -n "$dur" ]; then
    rsh "sudo systemd-run --quiet --unit=$TIMER --on-active=$dur $HELPER off"
    log "external access is ON, switches itself off in $dur"
  else
    log "external access is ON until you run: access.sh off   (tip: 'access.sh on 2h' switches off by itself)"
  fi
}

cmd_tunnel() {
  local lp=${1:-8080}
  log "http://localhost:$lp -> nginx on the host -> web VM, through SSH (Ctrl+C to stop). Works while access is on or off."
  ssh "${SSHO[@]}" -N -L "$lp:127.0.0.1:80" "$SSH_HOST"
}

case "${1:-}" in
  status) cmd_status ;;
  off)    cmd_off ;;
  on)     shift; cmd_on "${1:-}" ;;
  tunnel) shift; cmd_tunnel "${1:-}" ;;
  *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
