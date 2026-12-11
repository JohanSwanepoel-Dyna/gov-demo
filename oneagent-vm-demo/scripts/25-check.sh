#!/usr/bin/env bash
# Run on the EC2 host. Checks the whole app BEFORE OneAgent: VMs, services, health endpoints, nginx path,
# and (if 40-load.sh is running) real user traffic through every tier. Prints PASS or FAIL per check.
set -uo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"
FAILS=0
ok()   { printf 'PASS  %s\n' "$*"; }
bad()  { printf 'FAIL  %s\n' "$*"; FAILS=$((FAILS+1)); }
chk()  { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

for n in $VMS; do
  chk "vm-$n is running" bash -c "sudo virsh domstate vm-$n | grep -q running"
  for u in ${VM_UNITS[$n]}; do chk "vm-$n service $u active" vm_ssh "$n" "systemctl is-active --quiet $u"; done
done
chk "vm-db accepts connections from vm-api" vm_ssh api "bash -c '</dev/tcp/vm-db/5432'"
chk "legacy-stub health" curl -fsS -m 5 "http://${VM_IP[legacy]}:8301/healthz"
chk "claims-api health" curl -fsS -m 5 "http://${VM_IP[api]}:8000/healthz"
for vmu in "api claims-api" "api payment-worker" "llm llm-gateway"; do
  set -- $vmu
  chk "$2 starts as python -m main (OneAgent mode) or main.py (OTLP mode)" vm_ssh "$1" "systemctl cat $2 | grep -qE 'python -m main|main.py'"
done
chk "llm-gateway health (vm-llm)" curl -fsS -m 5 "http://${VM_IP[llm]}:8100/healthz"
chk "vm-api reaches llm-gateway on vm-llm" vm_ssh api "curl -fsS -m 5 http://vm-llm:8100/healthz"
chk "llm-gateway no longer on vm-api" bash -c "! curl -fsS -m 3 http://${VM_IP[api]}:8100/healthz"
chk "payment-worker health" curl -fsS -m 5 "http://${VM_IP[api]}:8200/healthz"
chk "web health" curl -fsS -m 5 "http://${VM_IP[web]}:8080/healthz"
chk "web page through nginx on this host" curl -fsS -m 5 http://localhost/
chk "web proxies to claims-api (/api/ answers, any status below 500)" bash -c "c=\$(curl -s -o /dev/null -m 5 -w '%{http_code}' http://localhost/api/healthz); [ \"\$c\" -lt 500 ] && [ \"\$c\" -gt 0 ]"

if systemctl is-active --quiet demo-locust 2>/dev/null; then
  s=$(curl -fsS -m 5 "http://${NET_CIDR}.1:8089/stats/requests" 2>/dev/null || true)
  if [ -n "$s" ]; then
    python3 - "$s" <<'PY' && ok "locust traffic" || bad "locust traffic"
import json,sys
d=json.loads(sys.argv[1]); t=d.get("stats",[])
tot=[r for r in t if r.get("name")=="Aggregated"]
r=tot[0] if tot else {}
n=r.get("num_requests",0); f=r.get("num_failures",0)
print(f"      requests={n} failures={f}")
sys.exit(0 if n>0 and f/n<0.05 else 1)
PY
  else bad "locust stats not reachable"; fi
else
  echo "SKIP  locust not running (start it: 40-load.sh start, wait 1 minute, run this check again for the end-to-end test)"
fi
echo; [ "$FAILS" -eq 0 ] && echo "ALL CHECKS PASSED" || { echo "$FAILS CHECK(S) FAILED"; exit 1; }
