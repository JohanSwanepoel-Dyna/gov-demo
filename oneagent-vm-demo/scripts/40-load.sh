#!/usr/bin/env bash
# Run on the EC2 host. Runs the gov-demo Locust load generator through nginx on this host (port 80, which proxies to the web VM),
# as a systemd service on the host, so nginx carries the load. Start it BEFORE OneAgent is installed on the host:
# a Locust started or restarted afterwards would be monitored (unless the rule from 36-tenant-eec.sh is in place).
#   40-load.sh start | stop | status
# The Locust UI listens on the VM network only (192.168.150.1:8089), not on the internet. View it with:
#   ssh -i <key> -L 8089:192.168.150.1:8089 ubuntu@<public-ip>   then open http://localhost:8089
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

GOV_DEMO_DIR=${GOV_DEMO_DIR:-$HOME/gov-demo}
SRC="$GOV_DEMO_DIR/gov-demo"; [ -d "$SRC/load" ] || SRC="$GOV_DEMO_DIR"
LOCUST_DIR="$SRC/load/locust"
VENV="$STATE/locust-venv"
UNIT=demo-locust

case "${1:-}" in
  start)
    [ -f "$STATE/app.env" ] && [ -f "$STATE/credentials.csv" ] || die "run 20-deploy-app.sh first"
    [ -d "$LOCUST_DIR" ] || die "locust files not found in $LOCUST_DIR"
    if [ ! -x "$VENV/bin/locust" ]; then
      log "installing locust"
      sudo apt-get install -y -qq python3-venv >/dev/null
      python3 -m venv "$VENV"; "$VENV/bin/pip" install -q locust==2.32.4
    fi
    # Let the presenter panel on the web VM reach Locust.
    if ! grep -q '^LOCUST_URL=' "$STATE/app.env"; then
      echo "LOCUST_URL=http://${NET_CIDR}.1:8089" >>"$STATE/app.env"
      vm_scp web "$STATE/app.env" /home/demo/app.env
      vm_ssh web 'sudo install -m 640 -o root -g app /home/demo/app.env /etc/gov-demo/app.env && rm /home/demo/app.env && sudo systemctl restart web'
    fi
    sudo tee /etc/systemd/system/$UNIT.service >/dev/null <<U
[Unit]
Description=gov-demo locust
After=network-online.target
[Service]
User=$USER
WorkingDirectory=$LOCUST_DIR
EnvironmentFile=$STATE/app.env
Environment=CREDENTIALS_CSV=$STATE/credentials.csv
ExecStart=$VENV/bin/locust -f locustfile.py --host http://${NET_CIDR}.1:80 --web-host ${NET_CIDR}.1 --web-port 8089 --autostart
Restart=on-failure
[Install]
WantedBy=multi-user.target
U
    sudo systemctl daemon-reload; sudo systemctl enable $UNIT; sudo systemctl restart $UNIT
    sleep 5; systemctl is-active $UNIT && log "load running (baseline profile, a few users)" ;;
  stop)   sudo systemctl disable --now $UNIT; log "load stopped" ;;
  status)
    systemctl is-active $UNIT || true
    q() { curl -fsS -m 5 "http://${NET_CIDR}.1:8089/stats/requests" 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); a=[r for r in d["stats"] if r["name"]=="Aggregated"][0]; print(a["num_requests"], a["num_failures"], d.get("user_count",0), round(d.get("total_rps",0),1))' 2>/dev/null; }
    a=$(q) || { echo "Locust UI not reachable"; exit 1; }
    sleep 10; b=$(q)
    set -- $a; r1=$1; set -- $b; r2=$1; f2=$2; u=$3; rps=$4
    echo "requests=$r2 failures=$f2 users=$u rps=$rps"
    if [ "$r2" -gt "$r1" ]; then echo "TRAFFIC FLOWING: +$((r2-r1)) requests in 10 seconds"; else echo "NO NEW REQUESTS in 10 seconds: load is idle or stuck"; fi ;;
  *) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
