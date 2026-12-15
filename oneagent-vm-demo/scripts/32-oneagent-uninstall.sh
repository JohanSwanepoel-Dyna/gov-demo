#!/usr/bin/env bash
# Run on the EC2 host. Removes OneAgent from every nested VM and restarts the app services so they run
# un-instrumented again. After this you can repeat step 5 (30-oneagent-install.sh) and step 6 (31-oneagent-restart.sh).
# Optional: pass VM names to clean only those (for example: 32-oneagent-uninstall.sh api).
# PURGE=1 also deletes the leftover OneAgent directories (logs, runtime data) for a completely clean slate.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

TARGETS=${*:-$VMS}
# With no VM names given, the EC2 host's own OneAgent (30-oneagent-install.sh) is removed too.
if [ $# -eq 0 ] && sudo test -x /opt/dynatrace/oneagent/agent/uninstall.sh; then
  log "ec2-host: uninstalling OneAgent"
  sudo /opt/dynatrace/oneagent/agent/uninstall.sh >/tmp/oneagent-uninstall.log 2>&1 || { tail -20 /tmp/oneagent-uninstall.log; exit 1; }
  [ -z "${PURGE:-}" ] || sudo rm -rf /opt/dynatrace /var/lib/dynatrace /var/log/dynatrace /etc/dynatrace
fi
for n in $TARGETS; do
  if vm_ssh "$n" 'sudo test -x /opt/dynatrace/oneagent/agent/uninstall.sh'; then
    log "vm-$n: uninstalling OneAgent"
    vm_ssh "$n" 'sudo /opt/dynatrace/oneagent/agent/uninstall.sh >/tmp/oneagent-uninstall.log 2>&1 || { tail -20 /tmp/oneagent-uninstall.log; exit 1; }'
  else
    log "vm-$n: OneAgent not installed, skipping uninstall"
  fi
  vm_ssh "$n" 'sudo rm -f /home/demo/oneagent-installer.sh /tmp/oneagent-install.log'
  if [ -n "${PURGE:-}" ]; then
    log "vm-$n: PURGE: deleting /opt/dynatrace /var/lib/dynatrace /var/log/dynatrace /etc/dynatrace"
    vm_ssh "$n" 'sudo rm -rf /opt/dynatrace /var/lib/dynatrace /var/log/dynatrace /etc/dynatrace'
  fi
  # Running processes keep the injected agent until they restart.
  log "vm-$n: restarting ${VM_UNITS[$n]}"
  vm_ssh "$n" "sudo systemctl restart ${VM_UNITS[$n]}"
done

# Verify every VM. FAIL means OneAgent is still there. NOTE lines are leftovers that do not stop a reinstall.
BAD=0
for n in $TARGETS; do
  echo "=== vm-$n"
  out=$(vm_ssh "$n" 'bash -s' "${VM_UNITS[$n]}" <<'REMOTE'
units="$*"; f=0
chk() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; f=1; fi; }
chk "OneAgent uninstaller and agent files removed" '! sudo test -e /opt/dynatrace/oneagent/agent/uninstall.sh && ! sudo test -d /opt/dynatrace/oneagent/agent'
test -d /opt/dynatrace/oneagent && echo "NOTE  /opt/dynatrace/oneagent directory remains: $(sudo find /opt/dynatrace/oneagent -maxdepth 2 2>/dev/null | head -5 | tr '\n' ' ')"
chk "no oneagent systemd unit" '! systemctl list-unit-files 2>/dev/null | grep -qi oneagent'
chk "no oneagent entry in /etc/ld.so.preload" '! grep -qi oneagent /etc/ld.so.preload 2>/dev/null'
chk "no oneagent process running" '! pgrep -f oneagent >/dev/null'
for u in $units; do
  pid=$(systemctl show -p MainPID --value "$u" 2>/dev/null)
  [ "$u" = postgresql ] && pid=$(pgrep -o -u postgres -x postgres)
  [ -n "$pid" ] && [ "$pid" != 0 ] && chk "$u has no OneAgent library loaded (pid $pid)" '! sudo grep -qi oneagent /proc/$pid/maps'
  chk "$u is active" 'systemctl is-active --quiet "$u" || systemctl is-active --quiet "postgresql@*-main" 2>/dev/null || pgrep -x postgres >/dev/null'
done
for d in /var/lib/dynatrace /var/log/dynatrace /etc/dynatrace; do test -e $d && echo "NOTE  $d still exists"; done
exit $f
REMOTE
  ) || BAD=1
  echo "$out"
done
[ "$BAD" -eq 0 ] && log "all clean. Ready to repeat the install: 30-oneagent-install.sh, then 31-oneagent-restart.sh." || { log "SOME CHECKS FAILED, see above"; exit 1; }
