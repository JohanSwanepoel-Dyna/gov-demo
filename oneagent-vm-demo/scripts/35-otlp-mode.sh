#!/usr/bin/env bash
# Run on the EC2 host. Switches the Python services (claims-api, payment-worker on vm-api; llm-gateway on vm-llm)
# between two ways of getting traces into Dynatrace:
#
#   35-otlp-mode.sh on     Same as the Kubernetes demo: the services export their OpenTelemetry spans over OTLP to
#                          OneAgent's local endpoint (127.0.0.1:14499, no token) and are started as "python main.py", so OneAgent's Python module is NOT loaded (no
#                          duplicate spans). Needs the Extension Execution Controller on in the tenant.
#   35-otlp-mode.sh off    Back to OneAgent mode: no OTLP export, started as "python -m main" so OneAgent loads its
#                          Python module and picks up the spans itself.
#   35-otlp-mode.sh status
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

SVC="api:claims-api api:payment-worker llm:llm-gateway"
OTLPF="$STATE/otlp.env"
mode=${1:-}

apply() { # vm unit mode
  local vm=$1 u=$2 m=$3
  vm_ssh "$vm" "u=/etc/systemd/system/$u.service
    sudo grep -q 'otlp.env' \$u || sudo sed -i '/^EnvironmentFile=\\/etc\\/gov-demo\\/app.env/a EnvironmentFile=-/etc/gov-demo/otlp.env' \$u
    if [ $m = on ]; then sudo sed -i 's# -m main\$# main.py#' \$u; else sudo sed -i 's# main.py\$# -m main#' \$u; fi
    sudo systemctl daemon-reload && sudo systemctl restart $u && systemctl is-active $u"
}

case "$mode" in
  on)
    # OneAgent's local OTLP trace endpoint: 127.0.0.1:14499, HTTP/protobuf, no token. Needs the Extension Execution
    # Controller enabled in the tenant. Traces only: the app's GenAI metrics are not accepted there.
    for vm in api llm; do
      vm_ssh "$vm" 'ss -ltn | grep -q 127.0.0.1:14499 || echo "WARNING: nothing listens on 127.0.0.1:14499 on vm-'$vm' (enable the Extension Execution Controller in the tenant, see README)" >&2
        printf "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:14499/otlp\nOTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf\n" | sudo tee /etc/gov-demo/otlp.env >/dev/null
        sudo chown root:app /etc/gov-demo/otlp.env && sudo chmod 640 /etc/gov-demo/otlp.env'
    done ;;
  off)
    for vm in api llm; do vm_ssh "$vm" 'sudo rm -f /etc/gov-demo/otlp.env'; done ;;
  status)
    for s in $SVC; do vm=${s%%:*}; u=${s##*:}
      echo "$u on vm-$vm: $(vm_ssh "$vm" "systemctl cat $u | grep -E '^ExecStart=' | sed 's#.*/python ##'")  otlp.env: $(vm_ssh "$vm" 'sudo test -f /etc/gov-demo/otlp.env && echo present || echo absent')"
    done; exit 0 ;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
for s in $SVC; do apply "${s%%:*}" "${s##*:}" "$mode"; done
log "mode $mode applied. Wait about 8 to 10 minutes (observed: 8), then look at the services and their connections."
