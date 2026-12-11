#!/usr/bin/env bash
# Run on the EC2 host. Read-only. For each Python service on vm-api and vm-llm: which Python it runs, which OneAgent libraries
# are loaded into the process, and when it started. Use it when the Python services do not show up in the tenant.
set -uo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

for vm in api llm; do
echo "##### vm-$vm"
vm_ssh "$vm" 'bash -s' "${VM_UNITS[$vm]}" <<'REMOTE'
units="$*"
echo "python: $(python3 --version 2>&1), $(readlink -f /usr/bin/python3)"
echo "oneagent installed: $(ls /opt/dynatrace/oneagent/agent/conf/ruxitagentproc.conf >/dev/null 2>&1 && echo yes || (sudo test -d /opt/dynatrace/oneagent && echo yes || echo NO))"
for u in $units; do
  pid=$(systemctl show -p MainPID --value $u)
  echo "=== $u pid=$pid started: $(ps -o lstart= -p "$pid")"
  echo "exe: $(sudo readlink -f /proc/$pid/exe)"
  echo "oneagent libraries loaded:"
  sudo grep -i oneagent /proc/$pid/maps | awk '{print "  " $6}' | sort -u
  if sudo grep -q liboneagentpython /proc/$pid/maps 2>/dev/null; then echo "PYTHON MODULE: LOADED"; else echo "PYTHON MODULE: NOT LOADED (needs: python -m main)"; fi
  echo "command line: $(sudo cat /proc/$pid/cmdline | tr '\0' ' ')"
done
echo "python lines in oneagent logs:"
sudo grep -rhi "python" /var/log/dynatrace/oneagent/ 2>/dev/null | tail -8
REMOTE
done
