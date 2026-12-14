#!/usr/bin/env bash
# Run on the LAPTOP, not the EC2 host. Needs dtctl logged in to the tenant OneAgent reports to.
#
# Enables the Extension Execution Controller (and its local ingest endpoint on 127.0.0.1:14499) for the OTLP VMs.
# The setting belongs to a host, and a rebuilt VM is a new host, so run this after every install.
#
#   36-tenant-eec.sh            write the settings (hosts that already have them enabled are skipped)
#   36-tenant-eec.sh --dry-run  show what would be set, write nothing
#
# A rebuilt VM leaves its old host in the tenant under the same name, so the host that reported most recently is used.
#
# Other tenant prerequisites (Python monitoring, FastAPI and Starlette sensors) are tenant-wide and survive rebuilds,
# so this script only checks them.
set -euo pipefail

DRY=; [ "${1:-}" = --dry-run ] && DRY=1

HOSTS=${HOSTS:-"vm-api vm-llm"}
SCHEMA=builtin:eec.local
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

command -v dtctl >/dev/null || { echo "dtctl not found in PATH" >&2; exit 1; }
echo "dtctl context: $(dtctl config current-context)"

echo "== Tenant-wide prerequisites (read-only)"
dtctl get settings --schema builtin:monitored-technologies.python -o json | python3 -c '
import json,sys
objs=json.load(sys.stdin)
print("  Python monitoring objects:", [o["value"]["enabled"] for o in objs])'
dtctl get settings --schema builtin:oneagent.features -o json | python3 -c '
import json,sys
want={"SENSOR_PYTHON_FASTAPI","SENSOR_PYTHON_STARLETTE"}
for o in json.load(sys.stdin):
    k=o["value"].get("key")
    if k in want: print("  %s enabled=%s" % (k,o["value"].get("enabled")))'

echo "== Extension Execution Controller"
for h in $HOSTS; do
  id=$(dtctl query "smartscapeNodes \"HOST\" | filter name == \"$h\" | fieldsAdd e = lifetime[end] | sort e desc | fields id_classic | limit 1" -o json \
       | python3 -c 'import json,sys; r=json.load(sys.stdin)["records"]; print(r[0]["id_classic"] if r else "")')
  if [ -z "$id" ]; then echo "  $h: no host of that name in the tenant yet (install OneAgent first)"; continue; fi
  cur=$(dtctl get settings --schema $SCHEMA --scope "$id" -o json | python3 -c '
import json,sys
o=json.load(sys.stdin)
print(o[0]["objectId"]+" "+str(o[0]["value"].get("enabled"))+" "+str(o[0]["value"].get("ingestActive")) if o else "")')
  oid=${cur%% *}; state=${cur#* }
  if [ "$state" = "True True" ]; then echo "  $h ($id): already enabled, skipping"; continue; fi
  if [ -n "$cur" ]; then echo "  $h ($id): present but not fully enabled ($state), updating"; else echo "  $h ($id): no setting yet, creating"; fi
  f="$TMP/$h.yaml"
  {
    [ -n "$cur" ] && echo "objectid: $oid"
    cat <<EOF
schemaid: $SCHEMA
scope: $id
value:
  enabled: true
  ingestActive: true
  performanceProfile: DEFAULT
  statsdActive: false
EOF
  } > "$f"
  if [ -n "$DRY" ]; then dtctl apply -f "$f" --dry-run; else dtctl apply -f "$f"; fi
done
[ -z "$DRY" ] || echo "(dry run: nothing written)"
