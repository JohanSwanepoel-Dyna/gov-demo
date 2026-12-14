#!/usr/bin/env bash
# Run on the LAPTOP, not the EC2 host. Needs dtctl logged in to the tenant OneAgent reports to.
#
# Enables the Extension Execution Controller (and its local ingest endpoint on 127.0.0.1:14499) for the OTLP VMs.
# The setting belongs to a host, and a rebuilt VM is a new host, so run this after every install.
#
#   36-tenant-eec.sh            write the settings (hosts that already have them enabled are skipped)
#   36-tenant-eec.sh --dry-run  show what would be set, write nothing
#   36-tenant-eec.sh --rule     only the Locust rule (pre-demo: the hosts do not exist in the tenant yet)
#
# A rebuilt VM leaves its old host in the tenant under the same name, so the host that reported most recently is used.
#
# It also adds a process monitoring rule that turns monitoring off for this demo's Locust process (the load generator on
# the EC2 host), so it never shows up as a service. The rule is environment-wide because the schema does not take a host
# scope, and it matches only the Locust command line of this demo ("--web-host 192.168.150.1").
#
# Other tenant prerequisites (Python monitoring, FastAPI and Starlette sensors) are tenant-wide and survive rebuilds,
# so this script only checks them.
set -euo pipefail

DRY=; RULE_ONLY=; for a in "$@"; do case "$a" in --dry-run) DRY=1;; --rule) RULE_ONLY=1;; esac; done

HOSTS=${HOSTS:-"vm-api vm-llm"}
SCHEMA=builtin:eec.local
HG=${OA_HOST_GROUP:-oneagent-vm-demo}
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

command -v dtctl >/dev/null || { echo "dtctl not found in PATH" >&2; exit 1; }
echo "dtctl context: $(dtctl config current-context)"
dtctl get settings-schemas builtin:eec.local -o json >/dev/null 2>&1 \
  || { echo "dtctl cannot reach the tenant: run dtctl auth login, then run this again" >&2; exit 1; }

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

echo "== Ignore Locust"
RULE_SCHEMA=builtin:process.custom-process-monitoring-rule
RULE_MATCH="--web-host 192.168.150.1"
have=$(dtctl get settings --schema $RULE_SCHEMA -o json | python3 -c '
import json,sys
m=sys.argv[1]
print("yes" if any(o["value"]["condition"].get("value")==m for o in json.load(sys.stdin)) else "")' "$RULE_MATCH")
if [ -n "$have" ]; then
  echo "  rule already present, skipping"
else
  echo "  creating rule: command line contains \"$RULE_MATCH\" -> monitoring off"
  cat > "$TMP/locust.yaml" <<EOF
schemaid: $RULE_SCHEMA
scope: environment
value:
  enabled: true
  mode: MONITORING_OFF
  condition:
    item: COMMAND_LINE_ARGS
    operator: CONTAINS
    value: "$RULE_MATCH"
    envVar: ""
EOF
  if [ -n "$DRY" ]; then dtctl apply -f "$TMP/locust.yaml" --dry-run; else dtctl apply -f "$TMP/locust.yaml"; fi
fi

[ -z "$RULE_ONLY" ] || { [ -z "$DRY" ] || echo "(dry run: nothing written)"; exit 0; }

echo "== Extension Execution Controller"
# Once for the whole host group, so a rebuilt VM (a new host) is covered without another run. Hosts also get their own
# setting below, because that is what has been verified to open the local endpoint.
HGID=$(dtctl query "fetch logs, from: now()-6h | filter dt.host_group.id == \"$HG\" | fields dt.entity.host_group | limit 1" -o json \
       | python3 -c 'import json,sys; r=json.load(sys.stdin)["records"]; print(r[0].get("dt.entity.host_group") or "" if r else "")')
if [ -n "$HGID" ]; then
  hcur=$(dtctl get settings --schema $SCHEMA --scope "$HGID" -o json | python3 -c '
import json,sys
o=json.load(sys.stdin)
print(o[0]["objectId"]+" "+str(o[0]["value"].get("enabled"))+" "+str(o[0]["value"].get("ingestActive")) if o else "")')
  if [ "${hcur#* }" = "True True" ]; then echo "  host group $HG: already enabled, skipping"
  else
    echo "  host group $HG: ${hcur:+updating}${hcur:-creating}"
    { [ -n "$hcur" ] && echo "objectid: ${hcur%% *}"
      cat <<EOF
schemaid: $SCHEMA
scope: $HGID
value:
  enabled: true
  ingestActive: true
  performanceProfile: DEFAULT
  statsdActive: false
EOF
    } > "$TMP/hostgroup.yaml"
    if [ -n "$DRY" ]; then dtctl apply -f "$TMP/hostgroup.yaml" --dry-run; else dtctl apply -f "$TMP/hostgroup.yaml"; fi
  fi
else
  echo "  host group $HG: no logs from it yet, skipping the group setting (per-host below)"
fi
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
