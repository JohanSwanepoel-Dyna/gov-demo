#!/usr/bin/env bash
# First step of the demo. Run on the EC2 host. Installs OneAgent on the EC2 host itself in full-stack mode and restarts
# nginx so OneAgent attaches to it. nginx is the entry point to the app, so it must be monitored for RUM to be injected
# and for it to show at the front of the traces. The five VMs come next (30-oneagent-install.sh).
# Locust is NOT restarted, so it keeps running un-instrumented; restarting it (40-load.sh start) would instrument it.
#
# Same installer as 30: Dynatrace UI > Deploy OneAgent > Linux, run the download command on this host, then
#   29-oneagent-host.sh ./Dynatrace-OneAgent-Linux-*.sh [extra installer args]
set -euo pipefail
. "$(dirname "$0")/lib.sh"

INST=${1:-}; shift || true
[ -n "$INST" ] && [ -f "$INST" ] || die "usage: $0 <Dynatrace-OneAgent-Linux-*.sh> [extra installer args]"
case "$(head -c 2 "$INST")" in "#!") ;; *) die "$INST does not look like the OneAgent installer shell script";; esac
HG=${OA_HOST_GROUP:-oneagent-vm-demo}
TAG=${OA_TAG:-demo=oneagent-vm}

if [ -z "${FORCE:-}" ] && sudo test -x /opt/dynatrace/oneagent/agent/uninstall.sh; then
  log "ec2-host: OneAgent already installed, skipping (FORCE=1 to reinstall)"; exit 0
fi
log "ec2-host: installing OneAgent (full-stack)"
sudo /bin/sh "$INST" --set-monitoring-mode=fullstack --set-host-group="$HG" --set-host-tag="$TAG" \
  --set-host-tag=role=host --set-host-name=ec2-host "$@" >/tmp/oneagent-install.log 2>&1 \
  || { tail -20 /tmp/oneagent-install.log; exit 1; }
systemctl is-active oneagent >/dev/null && log "ec2-host: oneagent service active"
log "ec2-host: restarting nginx so OneAgent attaches to it"
sudo systemctl restart nginx
log "Host appears in the tenant within a minute or two as ec2-host."
