#!/usr/bin/env bash
# STEP 2 of the OneAgent demo. Run on the EC2 host. One command: restarts the app services on every VM so OneAgent
# injects into them. Waits up to 2 minutes for OneAgent to be active on each VM first, so it can run right after the install.
# PostgreSQL restarts first (seconds), then the other VMs restart in parallel.
# Optional: pass VM names to restart only those (for example: 31-oneagent-restart.sh api).
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

TARGETS=${*:-$VMS}

wait_agent() { # name
  local i
  for i in $(seq 1 24); do
    vm_ssh "$1" 'systemctl is-active oneagent >/dev/null' && return 0
    sleep 5
  done
  echo "OneAgent is not active on vm-$1 after 2 minutes, run 30-oneagent-install.sh first"; return 1
}
restart_vm() { # name
  log "vm-$1: restarting ${VM_UNITS[$1]}"
  vm_ssh "$1" "sudo systemctl restart ${VM_UNITS[$1]}"
}

par_init
for n in $TARGETS; do par_start "vm-$n" wait_agent "$n"; done
par_wait || die "OneAgent is not ready on every VM, nothing was restarted"

case " $TARGETS " in *" db "*) par_init; par_start vm-db restart_vm db; par_wait || die "PostgreSQL restart failed" ;; esac
par_init
for n in $TARGETS; do [ "$n" = db ] || par_start "vm-$n" restart_vm "$n"; done
par_wait || die "restart failed on at least one VM, see above"
log "done. New traffic should now produce traces, service flow and code-level data. Give it 2 to 3 minutes."

cat <<'NOTE'

TENANT PREREQUISITES (these decide what you will see, check them in the tenant):
  0. Master switch: Python "Monitor Python" must be ON (off by default), and not disabled in the vm-api host settings.
  1. Monitored technologies: Python FastAPI and Python Starlette must be ON. Otherwise claims-api, llm-gateway and
     payment-worker do not appear as services and web only shows unnamed outgoing calls.
  2. Log ingest must be enabled and must not exclude /var/log/gov-demo/ or /var/log/postgresql/.
  3. Known limit: Python to PostgreSQL calls (psycopg 3) are probably not traced by OneAgent.
  If you change a setting after the install, run: 31-oneagent-restart.sh api
NOTE
