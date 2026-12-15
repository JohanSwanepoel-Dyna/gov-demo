#!/usr/bin/env bash
# STEP 1 of the OneAgent demo. Run on the EC2 host. One command: installs OneAgent on the EC2 host and on every nested VM,
# all in parallel. The host gets full-stack mode and an nginx restart, so nginx is monitored: it is the entry point,
# RUM needs it, and it shows at the front of the traces. The VMs get full-stack mode, the host group and tags.
# Processes on the VMs are NOT restarted, so the services keep running un-instrumented (that is the point of step 2).
# Locust is NOT restarted either, so it keeps running un-instrumented; restarting it (40-load.sh start) would instrument it.
#
# Workflow (the installer comes from the Dynatrace UI, the script never sees a token):
#   1. Dynatrace UI > Deploy OneAgent > Linux. Copy the wget command and run it ON THIS HOST (downloads the installer).
#      Always download a fresh one: the command gives the latest version, and an old installer upgrades itself after the install.
#   2. ./30-oneagent-install.sh ./Dynatrace-OneAgent-Linux-*.sh [extra installer args]
# Optional: FORCE=1 reinstalls where OneAgent is already present.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

INST=${1:-}; shift || true
echo "Reminder: Python FastAPI and Starlette sensors must be ON in the tenant, see the notice at the end." >&2
[ -n "$INST" ] && [ -f "$INST" ] || die "usage: $0 <Dynatrace-OneAgent-Linux-*.sh> [extra installer args]"
case "$(head -c 2 "$INST")" in "#!") ;; *) die "$INST does not look like the OneAgent installer shell script";; esac
# The installer name carries its build date. An old one makes OneAgent upgrade itself after the install, which is slow.
BUILD=$(basename "$INST" | grep -oE '[0-9]{8}-[0-9]{6}' | head -1 | cut -c1-8 || true)
if [ -n "$BUILD" ] && AGE=$(( ( $(date +%s) - $(date -d "$BUILD" +%s 2>/dev/null || echo "$(date +%s)") ) / 86400 )) && [ "$AGE" -gt 2 ]; then
  echo "WARNING: this installer is $AGE days old, so OneAgent will upgrade itself after the install. Download a fresh one from Deploy OneAgent in the tenant." >&2
fi
HG=${OA_HOST_GROUP:-oneagent-vm-demo}
TAG=${OA_TAG:-demo=oneagent-vm}
EXTRA=("$@")

install_host() {
  if [ -z "${FORCE:-}" ] && sudo test -x /opt/dynatrace/oneagent/agent/uninstall.sh; then
    log "ec2-host: OneAgent already installed, skipping (FORCE=1 to reinstall)"; return 0
  fi
  log "ec2-host: installing OneAgent (full-stack)"
  sudo /bin/sh "$INST" --set-monitoring-mode=fullstack --set-host-group="$HG" --set-host-tag="$TAG" \
    --set-host-tag=role=host --set-host-name=ec2-host ${EXTRA[@]+"${EXTRA[@]}"} >/tmp/oneagent-install.log 2>&1 \
    || { tail -20 /tmp/oneagent-install.log; return 1; }
  systemctl is-active oneagent >/dev/null && log "ec2-host: oneagent service active"
  log "ec2-host: restarting nginx so OneAgent attaches to it"
  sudo systemctl restart nginx
}

install_vm() { # name
  local n=$1
  if [ -z "${FORCE:-}" ] && vm_ssh "$n" 'sudo test -x /opt/dynatrace/oneagent/agent/uninstall.sh'; then
    log "vm-$n: OneAgent already installed, skipping (FORCE=1 to reinstall)"; return 0
  fi
  log "vm-$n: installing OneAgent"
  vm_scp "$n" "$INST" /home/demo/oneagent-installer.sh
  # Same tags on every host plus a role tag. Full-stack mode, so deep monitoring applies to new processes.
  vm_ssh "$n" "sudo /bin/sh /home/demo/oneagent-installer.sh --set-monitoring-mode=fullstack --set-host-group=$HG \
    --set-host-tag=$TAG --set-host-tag=role=$n --set-host-name=vm-$n --set-app-log-content-access=true ${EXTRA[*]-} >/tmp/oneagent-install.log 2>&1 \
    || { tail -20 /tmp/oneagent-install.log; exit 1; }; rm -f /home/demo/oneagent-installer.sh"
  vm_ssh "$n" 'systemctl is-active oneagent >/dev/null' && log "vm-$n: oneagent service active"
}

log "installing on the EC2 host and every VM at the same time, this takes 5 to 10 minutes"
par_init
par_start ec2-host install_host
for n in $VMS; do par_start "vm-$n" install_vm "$n"; done
par_wait || die "OneAgent install failed on at least one host, see above"
log "OneAgent installed on the EC2 host and all VMs. Hosts appear in the UI within a minute or two. Services are still un-instrumented: run 31-oneagent-restart.sh"

cat <<'NOTE'

TENANT PREREQUISITES (these decide what you will see, check them in the tenant):
  0. Master switch: Python "Monitor Python" must be ON (off by default), and not disabled in the vm-api host settings.
  1. Monitored technologies: Python FastAPI and Python Starlette must be ON. Otherwise claims-api, llm-gateway and
     payment-worker do not appear as services and web only shows unnamed outgoing calls.
  2. Log ingest must be enabled and must not exclude /var/log/gov-demo/ or /var/log/postgresql/.
  3. Known limit: Python to PostgreSQL calls (psycopg 3) are probably not traced by OneAgent.
  If you change a setting after the install, run: 31-oneagent-restart.sh api
NOTE
