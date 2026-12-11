#!/usr/bin/env bash
# STEP 2 of the OneAgent demo. Restarts the app processes, in dependency order, so OneAgent injects into them.
# Run on the EC2 host. Optional: pass VM names to restart only those (for example: 31-oneagent-restart.sh api).
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

TARGETS=${*:-$VMS}
for n in $TARGETS; do
  vm_ssh "$n" 'systemctl is-active oneagent >/dev/null' || die "OneAgent is not active on vm-$n, run 30-oneagent-install.sh first"
done
for n in $TARGETS; do
  log "vm-$n: restarting ${VM_UNITS[$n]}"
  vm_ssh "$n" "sudo systemctl restart ${VM_UNITS[$n]}"
done
log "done. New traffic should now produce traces, service flow and code-level data. Give it 1 to 2 minutes."

cat <<'NOTE'

TENANT PREREQUISITES (these decide what you will see, check them in the tenant):
  0. Master switch: Python "Monitor Python" must be ON (off by default), and not disabled in the vm-api host settings.
  1. Monitored technologies: Python FastAPI and Python Starlette must be ON. Otherwise claims-api, llm-gateway and
     payment-worker do not appear as services and web only shows unnamed outgoing calls.
  2. Log ingest must be enabled and must not exclude /var/log/gov-demo/ or /var/log/postgresql/.
  3. Known limit: Python to PostgreSQL calls (psycopg 3) are probably not traced by OneAgent.
  If you change a setting after the install, run: 31-oneagent-restart.sh api
NOTE
