#!/usr/bin/env bash
# Run on the EC2 host. Read-only. Shows, per VM: is OneAgent running and connected, which tenant it points to
# (host name only, no tokens), and whether each app process actually has the OneAgent library loaded.
set -uo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

for n in $VMS; do
  echo "=== vm-$n"
  vm_ssh "$n" 'bash -s' "${VM_UNITS[$n]}" <<'REMOTE'
units="$*"
echo "oneagent service: $(systemctl is-active oneagent 2>&1)"
ctl=/opt/dynatrace/oneagent/agent/tools/oneagentctl
if sudo test -x $ctl; then
  echo "server:  $(sudo $ctl --get-server 2>&1 | sed 's#//\([^/]*\).*#//\1#' | head -1)"
  echo "tenant:  $(sudo $ctl --get-tenant 2>&1 | head -1)"
  echo "mode:    $(sudo $ctl --get-monitoring-mode 2>&1 | head -1)"
  echo "hostgrp: $(sudo $ctl --get-host-group 2>&1 | head -1)"
else echo "oneagentctl not found: OneAgent not installed here"; fi
for u in $units; do
  pid=$(systemctl show -p MainPID --value "$u" 2>/dev/null)
  [ "$u" = postgresql ] && pid=$(pgrep -o -u postgres -x postgres)
  if [ -z "$pid" ] || [ "$pid" = 0 ]; then echo "$u: not running"; continue; fi
  hits=$(sudo grep -c liboneagentproc /proc/$pid/maps 2>/dev/null || echo 0)
  started=$(ps -o lstart= -p "$pid")
  if [ "$hits" -gt 0 ]; then echo "$u: INJECTED (pid $pid)"; else echo "$u: NOT injected (pid $pid, started $started)"; fi
  case "$(sudo readlink -f /proc/$pid/exe 2>/dev/null)" in
    *python*)
      if sudo grep -q liboneagentpython /proc/$pid/maps 2>/dev/null; then echo "   python module: LOADED"
      else echo "   python module: NOT LOADED (start the service as: python -m main, see README)"; fi ;;
  esac
done
echo "recent oneagent log problems:"
sudo sh -c 'tail -n 400 /var/log/dynatrace/oneagent/*.log 2>/dev/null' | grep -iE "error|fail|refus|cannot|unable" | tail -5
echo "recent app errors:"
sudo sh -c 'tail -qn 50 /var/log/gov-demo/*.log 2>/dev/null' | grep -iE '"level": ?"(error|critical)"|traceback|exception' | tail -3
REMOTE
done
