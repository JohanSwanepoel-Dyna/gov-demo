#!/usr/bin/env bash
# STEP 1 of the OneAgent demo. Run on the EC2 host. Copies the OneAgent installer to every nested VM and installs it.
# Processes are NOT restarted here, so the services keep running un-instrumented (that is the point of step 2).
#
# Workflow (the installer comes from the Dynatrace UI, the script never sees a token):
#   1. Dynatrace UI > Deploy OneAgent > Linux. Copy the wget command and run it ON THIS HOST (downloads the installer).
#   2. ./30-oneagent-install.sh ./Dynatrace-OneAgent-Linux-*.sh [extra installer args]
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

INST=${1:-}; shift || true
echo "Reminder: Python FastAPI and Starlette sensors must be ON in the tenant, see the notice at the end." >&2
[ -n "$INST" ] && [ -f "$INST" ] || die "usage: $0 <Dynatrace-OneAgent-Linux-*.sh> [extra installer args]"
case "$(head -c 2 "$INST")" in "#!") ;; *) die "$INST does not look like the OneAgent installer shell script";; esac
HG=${OA_HOST_GROUP:-oneagent-vm-demo}
TAG=${OA_TAG:-demo=oneagent-vm}

for n in $VMS; do
  if [ -z "${FORCE:-}" ] && vm_ssh "$n" 'sudo test -x /opt/dynatrace/oneagent/agent/uninstall.sh'; then log "vm-$n: OneAgent already installed, skipping (FORCE=1 to reinstall)"; continue; fi
  log "vm-$n: installing OneAgent"
  vm_scp "$n" "$INST" /home/demo/oneagent-installer.sh
  # Same tags on every host plus a role tag. Full-stack mode, so deep monitoring applies to new processes.
  vm_ssh "$n" "sudo /bin/sh /home/demo/oneagent-installer.sh --set-monitoring-mode=fullstack --set-host-group=$HG \
    --set-host-tag=$TAG --set-host-tag=role=$n --set-host-name=vm-$n --set-app-log-content-access=true $* >/tmp/oneagent-install.log 2>&1 \
    || { tail -20 /tmp/oneagent-install.log; exit 1; }; rm -f /home/demo/oneagent-installer.sh"
  vm_ssh "$n" 'systemctl is-active oneagent >/dev/null && echo "  oneagent service active"'
done
log "OneAgent installed on all VMs. Hosts appear in the UI within a minute or two. Services are still un-instrumented: run 31-oneagent-restart.sh"

cat <<'NOTE'

TENANT PREREQUISITES (these decide what you will see, check them in the tenant):
  0. Master switch: Python "Monitor Python" must be ON (off by default), and not disabled in the vm-api host settings.
  1. Monitored technologies: Python FastAPI and Python Starlette must be ON. Otherwise claims-api, llm-gateway and
     payment-worker do not appear as services and web only shows unnamed outgoing calls.
  2. Log ingest must be enabled and must not exclude /var/log/gov-demo/ or /var/log/postgresql/.
  3. Known limit: Python to PostgreSQL calls (psycopg 3) are probably not traced by OneAgent.
  If you change a setting after the install, run: 31-oneagent-restart.sh api
NOTE
