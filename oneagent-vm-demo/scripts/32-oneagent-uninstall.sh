#!/usr/bin/env bash
# Run on the EC2 host. Removes OneAgent from every nested VM and restarts the app services so they run
# un-instrumented again. After this you can repeat step 5 (30-oneagent-install.sh) and step 6 (31-oneagent-restart.sh).
# Optional: pass VM names to clean only those (for example: 32-oneagent-uninstall.sh api).
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

TARGETS=${*:-$VMS}
for n in $TARGETS; do
  if vm_ssh "$n" 'test -x /opt/dynatrace/oneagent/agent/uninstall.sh'; then
    log "vm-$n: uninstalling OneAgent"
    vm_ssh "$n" 'sudo /opt/dynatrace/oneagent/agent/uninstall.sh >/tmp/oneagent-uninstall.log 2>&1 || { tail -20 /tmp/oneagent-uninstall.log; exit 1; }'
  else
    log "vm-$n: OneAgent not installed, skipping uninstall"
  fi
  vm_ssh "$n" 'sudo rm -f /home/demo/oneagent-installer.sh /tmp/oneagent-install.log'
  # Running processes keep the injected agent until they restart.
  log "vm-$n: restarting ${VM_UNITS[$n]}"
  vm_ssh "$n" "sudo systemctl restart ${VM_UNITS[$n]}"
done
vm_ssh "${TARGETS%% *}" 'test ! -d /opt/dynatrace/oneagent' && log "clean. Ready to repeat the install." || log "WARNING: /opt/dynatrace/oneagent still present on vm-${TARGETS%% *}"
