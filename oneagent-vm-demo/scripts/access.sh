#!/usr/bin/env bash
# External access kill switch for the demo. Run from your laptop. Needs only SSH to the instance, no AWS API.
#
#   access.sh status        is the demo served right now, and is a stop timer pending
#   access.sh off           STOP serving: stops nginx on the host (port 80 closes, live connections are cut)
#   access.sh on [2h]       START serving; optional duration after which it switches itself off (30m, 2h, ...)
#   access.sh tunnel [port] use the demo yourself while it is OFF, through SSH (default http://localhost:8080)
#
# Options (before the command): -i FILE, --key FILE   SSH key file (overrides SSH_KEY_FILE)
#                               -H USER@IP, --host USER@IP   SSH target (overrides SSH_HOST)
#   access.sh -i ~/.ssh/key.pem status
#
# How it works: the only thing that listens for the demo is nginx on the host. The five VMs sit on a private NAT
# network with no inbound path from outside. Stopping nginx therefore removes all external access to the demo.
# SSH is untouched, so you can always get back in. Your security group is not changed.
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

cmd_status() {
  local state timers ip
  state=$(rsh 'systemctl is-active nginx || true')
  timers=$(rsh "systemctl list-timers $TIMER.timer --no-legend 2>/dev/null | awk '{print \$1, \$2, \$3}'" || true)
  if [ "$state" = active ]; then echo "EXTERNAL ACCESS: ON  (nginx serving on port 80)"; else echo "EXTERNAL ACCESS: OFF (nginx is $state)"; fi
  [ -n "$timers" ] && echo "auto-off scheduled: $timers"
  ip=${SSH_HOST#*@}
  printf 'probe from this machine -> http://%s/ : ' "$ip"
  if curl -s -o /dev/null -m 5 "http://$ip/"; then echo "reachable"; else echo "no answer"; fi
  echo "(note: the probe also depends on the security group allowing port 80 from your IP)"
}

cmd_off() {
  rsh "sudo systemctl stop $TIMER.timer 2>/dev/null; sudo systemctl stop nginx"
  [ "$(rsh 'systemctl is-active nginx || true')" != active ] || die "nginx is still running"
  log "external access is OFF. Use it yourself with: access.sh tunnel"
}

cmd_on() {
  local dur=${1:-}
  rsh "sudo systemctl stop $TIMER.timer 2>/dev/null; sudo systemctl start nginx"
  if [ -n "$dur" ]; then
    rsh "sudo systemd-run --quiet --unit=$TIMER --on-active=$dur /bin/systemctl stop nginx"
    log "external access is ON, switches itself off in $dur"
  else
    log "external access is ON until you run: access.sh off   (tip: 'access.sh on 2h' switches off by itself)"
  fi
}

cmd_tunnel() {
  local lp=${1:-8080}
  log "http://localhost:$lp -> demo web VM through SSH (Ctrl+C to stop). Works while access is OFF."
  ssh "${SSHO[@]}" -N -L "$lp:192.168.150.11:8080" "$SSH_HOST"
}

case "${1:-}" in
  status) cmd_status ;;
  off)    cmd_off ;;
  on)     shift; cmd_on "${1:-}" ;;
  tunnel) shift; cmd_tunnel "${1:-}" ;;
  *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
