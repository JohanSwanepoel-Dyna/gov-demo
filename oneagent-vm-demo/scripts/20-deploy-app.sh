#!/usr/bin/env bash
# Run on the EC2 host. Deploys the gov-demo services natively (no containers) onto the nested VMs, with NO OneAgent.
# That is the "before" picture. The Python services are deployed in OTLP mode (see 35-otlp-mode.sh): they are set up to
# send traces to OneAgent's local endpoint, which only exists once OneAgent is installed, so nothing is sent before that.
# The mode is on by default and a switch made with 35-otlp-mode.sh is kept. OTLP_MODE=on|off overrides it. Safe to re-run.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

GOV_DEMO_REPO=${GOV_DEMO_REPO:-https://github.com/JohanSwanepoel-Dyna/gov-demo}
GOV_DEMO_DIR=${GOV_DEMO_DIR:-$HOME/gov-demo}

if [ -d "$GOV_DEMO_DIR/.git" ]; then git -C "$GOV_DEMO_DIR" pull -q --ff-only; else git clone -q "$GOV_DEMO_REPO" "$GOV_DEMO_DIR"; fi
SRC="$GOV_DEMO_DIR/gov-demo"
[ -d "$SRC/services" ] || SRC="$GOV_DEMO_DIR"
[ -d "$SRC/services/web" ] || die "gov-demo services not found under $GOV_DEMO_DIR"

# Secrets: generated once, kept in .state (gitignored, mode 600), never printed.
ENVF="$STATE/app.env"
if [ ! -f "$ENVF" ]; then
  pw=$(openssl rand -hex 16); tok=$(openssl rand -hex 16); pass=$(openssl rand -hex 4)
  umask 077
  cat >"$ENVF" <<ENV
DATABASE_URL=postgres://gov:$pw@vm-db:5432/gov
POSTGRES_PASSWORD=$pw
CONTROL_TOKEN=$tok
PANEL_PASSCODE=$pass
LEGACY_URL=http://vm-legacy:8300
LEGACY_STUB_CONTROL_URL=http://vm-legacy:8301
CLAIMS_API_URL=http://vm-api:8000
LLM_GATEWAY_URL=http://vm-llm:8100
PAYMENT_WORKER_URL=http://vm-api:8200
SCENARIOS_FILE=/opt/gov-demo/scenarios/scenarios.yaml
ENV
fi
# The gateway moved from vm-api to vm-llm: fix older env files too.
sed -i "s#^LLM_GATEWAY_URL=.*#LLM_GATEWAY_URL=http://vm-llm:8100#" "$ENVF"
set -a; . "$ENVF"; set +a

MODE=$(otlp_mode)
case "$MODE" in
  on)  PYRUN="main.py"; OTLPUNIT="EnvironmentFile=-/etc/gov-demo/otlp.env" ;;
  off) PYRUN="-m main"; OTLPUNIT="" ;;   # "-m main": OneAgent only loads its Python module for the -m form
  *)   die "OTLP_MODE must be on or off, got '$MODE'" ;;
esac
log "Python services in OTLP mode: $MODE"
otlp_env() { if [ "$MODE" = on ]; then otlp_env_write "$1"; else otlp_env_remove "$1"; fi; }

push_tree() { # vm  local_dir  remote_name
  rsync -az --delete --exclude node_modules --exclude __pycache__ --exclude target -e "ssh ${SSH_OPTS[*]}" \
    "$2/" "demo@${VM_IP[$1]}:/home/demo/stage/$3/" --mkpath
  vm_ssh "$1" "sudo mkdir -p /opt/gov-demo/$3 && sudo rsync -a --delete /home/demo/stage/$3/ /opt/gov-demo/$3/ && sudo chown -R app:app /opt/gov-demo"
}
base_vm() { # vm: app user, env file
  vm_ssh "$1" 'sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -qq rsync >/dev/null; id app >/dev/null 2>&1 || sudo useradd --system --create-home app; sudo mkdir -p /etc/gov-demo /opt/gov-demo /var/log/gov-demo && sudo chown app:app /var/log/gov-demo && printf "/var/log/gov-demo/*.log {\\n  daily\\n  rotate 3\\n  maxsize 50M\\n  copytruncate\\n  missingok\\n  notifempty\\n}\\n" | sudo tee /etc/logrotate.d/gov-demo >/dev/null'
  for h in $VMS; do vm_ssh "$1" "grep -q ' vm-$h\$' /etc/hosts || echo '${VM_IP[$h]} vm-$h' | sudo tee -a /etc/hosts >/dev/null"; done
  vm_scp "$1" "$ENVF" /home/demo/app.env
  vm_ssh "$1" 'sudo install -m 640 -o root -g app /home/demo/app.env /etc/gov-demo/app.env && rm /home/demo/app.env'
}
unit() { # vm name workdir execstart [extra]
  vm_ssh "$1" "sudo tee /etc/systemd/system/$2.service >/dev/null" <<U
[Unit]
Description=gov-demo $2
After=network-online.target
Wants=network-online.target
[Service]
User=app
WorkingDirectory=$3
EnvironmentFile=/etc/gov-demo/app.env
${5:-}
StandardOutput=append:/var/log/gov-demo/$2.log
StandardError=append:/var/log/gov-demo/$2.log
ExecStart=$4
Restart=on-failure
RestartSec=3
[Install]
WantedBy=multi-user.target
U
}
wait_http() { # vm url
  for _ in $(seq 1 40); do vm_ssh "$1" "curl -fsS -o /dev/null $2" 2>/dev/null && return 0; sleep 3; done
  die "$2 did not become healthy on vm-$1"
}
APT="sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -qq"

log "vm-db: PostgreSQL"
base_vm db
vm_ssh db "sudo apt-get update -qq && $APT postgresql >/dev/null"
vm_ssh db 'v=$(ls /etc/postgresql); c=/etc/postgresql/$v/main
  sudo sed -i "s/^#\?listen_addresses.*/listen_addresses = '"'*'"'/" $c/postgresql.conf
  sudo grep -q "192.168.150.0/24" $c/pg_hba.conf || echo "host all all 192.168.150.0/24 scram-sha-256" | sudo tee -a $c/pg_hba.conf >/dev/null
  sudo systemctl restart postgresql'
vm_scp db "$SRC/db/schema.sql" /tmp/schema.sql
vm_ssh db "sudo -u postgres psql -qtc \"select 1 from pg_roles where rolname='gov'\" | grep -q 1 || sudo -u postgres psql -qc \"create role gov login password '$POSTGRES_PASSWORD'\"
  sudo -u postgres psql -qtc \"select 1 from pg_database where datname='gov'\" | grep -q 1 || { sudo -u postgres createdb -O gov gov && sudo -u postgres psql -q -d gov -c 'grant all on schema public to gov'; PGPASSWORD='$POSTGRES_PASSWORD' psql -q -h 127.0.0.1 -U gov -d gov -f /tmp/schema.sql; }"

log "vm-legacy: Java 21, Spring Boot legacy stub (built on the VM)"
base_vm legacy
vm_ssh legacy "sudo apt-get update -qq && $APT openjdk-21-jdk-headless maven curl >/dev/null"
push_tree legacy "$SRC/services/legacy-stub" legacy-stub
vm_ssh legacy 'cd /opt/gov-demo/legacy-stub && sudo -u app mvn -q -B -DskipTests package && sudo -u app cp target/legacy-stub-0.1.0.jar app.jar'
unit legacy legacy-stub /opt/gov-demo/legacy-stub "/usr/bin/java -Xmx384m -jar /opt/gov-demo/legacy-stub/app.jar"
vm_ssh legacy 'sudo systemctl daemon-reload && sudo systemctl enable legacy-stub && sudo systemctl restart legacy-stub'
wait_http legacy http://localhost:8301/healthz

log "vm-llm: Python 3.12, llm-gateway"
base_vm llm
vm_ssh llm "sudo apt-get update -qq && $APT python3-venv curl >/dev/null"
push_tree llm "$SRC/services/llm-gateway" llm-gateway
vm_ssh llm "sudo -u app python3 -m venv /opt/gov-demo/llm-gateway/.venv && sudo -u app /opt/gov-demo/llm-gateway/.venv/bin/pip install -q -r /opt/gov-demo/llm-gateway/requirements.txt"
otlp_env llm
unit llm llm-gateway /opt/gov-demo/llm-gateway "/opt/gov-demo/llm-gateway/.venv/bin/python $PYRUN" "$OTLPUNIT"
vm_ssh llm 'sudo systemctl daemon-reload && sudo systemctl enable llm-gateway && sudo systemctl restart llm-gateway'
wait_http llm http://localhost:8100/healthz

log "vm-api: Python 3.12, claims-api, payment-worker (cleanup: llm-gateway moved to vm-llm)"
base_vm api
vm_ssh api "sudo apt-get update -qq && $APT python3-venv curl >/dev/null"
otlp_env api
for s in claims-api payment-worker; do
  push_tree api "$SRC/services/$s" "$s"
  vm_ssh api "sudo -u app python3 -m venv /opt/gov-demo/$s/.venv && sudo -u app /opt/gov-demo/$s/.venv/bin/pip install -q -r /opt/gov-demo/$s/requirements.txt"
  unit api "$s" "/opt/gov-demo/$s" "/opt/gov-demo/$s/.venv/bin/python $PYRUN" "$OTLPUNIT"
done
push_tree api "$SRC/db" seed
vm_ssh api 'sudo -u app python3 -m venv /opt/gov-demo/seed/.venv && sudo -u app /opt/gov-demo/seed/.venv/bin/pip install -q "psycopg[binary]==3.2.3"'
vm_ssh api 'sudo mkdir -p /opt/gov-demo/seed/out && sudo chown app:app /opt/gov-demo/seed/out
  sudo -u app bash -c "set -a; . /etc/gov-demo/app.env; set +a; CREDENTIALS_CSV=/opt/gov-demo/seed/out/credentials.csv /opt/gov-demo/seed/.venv/bin/python /opt/gov-demo/seed/seed.py"'
vm_ssh api 'sudo cat /opt/gov-demo/seed/out/credentials.csv' >"$STATE/credentials.csv" 2>/dev/null || true
chmod 600 "$STATE/credentials.csv" 2>/dev/null || true
# Cleanup of the old llm-gateway on vm-api (no-op when it is already gone).
vm_ssh api 'sudo systemctl disable --now llm-gateway 2>/dev/null; sudo rm -f /etc/systemd/system/llm-gateway.service /var/log/gov-demo/llm-gateway.log; sudo rm -rf /opt/gov-demo/llm-gateway'
vm_ssh api 'sudo systemctl daemon-reload && sudo systemctl enable claims-api payment-worker && sudo systemctl restart claims-api payment-worker'
wait_http api http://localhost:8000/healthz

log "vm-web: Node 20 web frontend"
base_vm web
vm_ssh web "curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash - >/dev/null 2>&1 && $APT nodejs curl >/dev/null"
push_tree web "$SRC/services/web" web
mkdir -p "$STATE/scen" && cp "$SRC/scenarios/scenarios.yaml" "$STATE/scen/" 2>/dev/null && push_tree web "$STATE/scen" scenarios || true
vm_ssh web 'cd /opt/gov-demo/web && sudo -u app npm install --omit=dev --no-audit --no-fund --silent'
unit web web /opt/gov-demo/web "/usr/bin/node server.js"
vm_ssh web 'sudo systemctl daemon-reload && sudo systemctl enable web && sudo systemctl restart web'
wait_http web http://localhost:8080/healthz

log "deployed WITHOUT OneAgent (Python services in OTLP mode $MODE). Check: curl -s http://localhost/healthz on this host. Presenter passcode and logins are in $STATE (not printed)."
