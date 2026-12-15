#!/usr/bin/env bash
# Run on the LAPTOP. Needs dtctl logged in to the tenant OneAgent reports to.
#
# The demo-specific tenant configuration the Kubernetes version of the demo has, adapted to the VMs (matched by host
# group oneagent-vm-demo instead of a Kubernetes namespace).
#
#   37-tenant-config.sh          do everything below, in this order, after the Locust rule from 36-tenant-eec.sh --rule. Safe to run again: it only adds what is missing.
#   37-tenant-config.sh --dry-run  show what it would do, write nothing
#
# One section can also be run on its own:
#
#   37-tenant-config.sh logs     OpenPipeline logs pipeline: masks TFN and Medicare, turns the app's business_event log lines
#                                into business events (provider dcs.carer-portal) and the release change into a deployment event
#   37-tenant-config.sh spans    OpenPipeline spans pipeline: masks a TFN in the recorded prompts and answers
#   37-tenant-config.sh slos     the seven SLOs (skips any whose name already exists)
#   37-tenant-config.sh frontend browser traffic detection: adds two frontend detection rules that send this demo's browser sessions to
#                                a frontend named gov-demo (RUM_APP_NAME to change the name) instead of the catch-all frontend: one for
#                                the instance address (DEMO_HOST, or SSH_HOST from config.env), one for the SSH tunnel (localhost:8080).
#                                Create the frontend first, once, in the tenant UI (Experience Vitals, add a frontend named gov-demo):
#                                the script finds it by name and says so if it is missing (it then does nothing and the rest of a full run carries on). Skips rules that exist. Rules take priority over
#                                the catch-all, so only matching traffic moves.
#   37-tenant-config.sh dashboard the demo dashboard. Run it last, once the app has had traffic for a while: it looks up the
#                                services and the RUM application in the tenant, and the RUM tiles are left out until browser
#                                sessions have come through nginx. Run it again later to add them (it updates in place).
#   37-tenant-config.sh security Runtime Vulnerability Analytics, scoped to vm-legacy, so the Log4j finding shows. Only for a tenant
#                                where it is not set up yet: an existing tenant-wide setting is never changed
#   add --dry-run to any of them to show what would be written, write nothing
#
# The logs and spans routing tables are shared tenant settings. The script appends one entry and leaves the rest alone, and
# saves a copy of the original to the temp folder first. Running it again does not add a second entry.
#
# Security: the setting is tenant-wide and shared. The script only creates it when none exists. If one exists and is on, there
# is nothing to do (the Log4j finding on vm-legacy shows up by itself). If one exists and is off, it says so and changes
# nothing: turn it on yourself, because other demos in the tenant may depend on the current setting.
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
T="$HERE/tenant"
HG=${OA_HOST_GROUP:-oneagent-vm-demo}
SECTION=; DRY=
for a in "$@"; do case "$a" in --dry-run) DRY=1;; logs|spans|slos|security|frontend|dashboard) SECTION=$a;; *) echo "usage: $0 [--dry-run] logs|spans|slos|security|frontend|dashboard" >&2; exit 1;; esac; done
if [ -z "$SECTION" ]; then
  "$(dirname "$0")/36-tenant-eec.sh" ${DRY:+--dry-run} --rule || exit 1; echo
  for s in logs spans slos security frontend dashboard; do "$0" ${DRY:+--dry-run} "$s" || exit 1; echo; done
  exit 0
fi

command -v dtctl >/dev/null || { echo "dtctl not found in PATH" >&2; exit 1; }
echo "dtctl context: $(dtctl config current-context)"
dtctl get settings-schemas builtin:eec.local -o json >/dev/null 2>&1 \
  || { echo "dtctl cannot reach the tenant: run dtctl auth login, then run this again" >&2; exit 1; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

apply() { # file
  if [ -n "$DRY" ]; then dtctl apply -f "$1" --dry-run >/dev/null && echo "  (dry run) would apply $(basename "$1")"; else dtctl apply -f "$1" >/dev/null && echo "  applied $(basename "$1")"; fi
}

# Create or update one OpenPipeline pipeline from a yaml file, print its objectId on the last line.
pipeline() { # schema yaml customId
  local schema=$1 yaml=$2 cid=$3 oid
  oid=$(dtctl get settings --schema "$schema" -o json | python3 -c '
import json,sys
for o in json.load(sys.stdin) or []:
    if o["value"].get("customId")==sys.argv[1]: print(o["objectId"]); break' "$cid")
  if [ -n "$oid" ]; then
    echo "  pipeline $cid exists, updating" >&2
    { echo "objectid: $oid"; cat "$yaml"; } > "$TMP/pipe.yaml"
    apply "$TMP/pipe.yaml" >&2
  else
    echo "  pipeline $cid not there, creating" >&2
    apply "$yaml" >&2
    oid=$(dtctl get settings --schema "$schema" -o json | python3 -c '
import json,sys
for o in json.load(sys.stdin) or []:
    if o["value"].get("customId")==sys.argv[1]: print(o["objectId"]); break' "$cid")
  fi
  echo "$oid"
}

# Append one routing entry to the shared routing object (create the object if there is none). Idempotent by description.
route() { # schema description matcher pipelineObjectId backupName
  local schema=$1 desc=$2 matcher=$3 pid=$4 backup=$5
  dtctl get settings --schema "$schema" -o json > "$TMP/routing.json"
  python3 - "$schema" "$desc" "$matcher" "$pid" "$TMP/routing.json" "$TMP/routing-new.json" "${TMPDIR:-/tmp}/$backup" <<'PY'
import json,sys,shutil
schema,desc,matcher,pid,src,out,backup=sys.argv[1:8]
objs=json.load(open(src)) or []
entry={"description":desc,"enabled":True,"matcher":matcher,"pipelineId":pid,"pipelineType":"custom"}
if objs:
    shutil.copy(src,backup); print("  backup of the current routing table: "+backup)
    o=objs[0]; entries=o["value"]["routingEntries"]
    same=[e for e in entries if e.get("description")==desc]
    if same and same[0]==entry: print("  routing entry already present"); open(out,"w").write(""); sys.exit(0)
    entries[:]=[e for e in entries if e.get("description")!=desc]+[entry]
    doc={"objectid":o["objectId"],"schemaid":schema,"scope":"environment","value":o["value"]}
else:
    doc={"schemaid":schema,"scope":"environment","value":{"routingEntries":[entry]}}
json.dump(doc,open(out,"w"))
PY
  [ -s "$TMP/routing-new.json" ] && apply "$TMP/routing-new.json" || true
}

case "$SECTION" in
  logs)
    echo "== Logs pipeline and routing"
    pid=$(pipeline builtin:openpipeline.logs.pipelines "$T/logs-pipeline.yaml" pipeline_gov_demo_bizevents | tail -1)
    [ -n "$pid" ] || { [ -n "$DRY" ] && pid="<id of the new pipeline>" || { echo "pipeline not found after apply" >&2; exit 1; }; }
    route builtin:openpipeline.logs.routing "gov-demo business events (oneagent-vm-demo)" \
      "matchesValue(dt.host_group.id, \"$HG\")" \
      "$pid" oneagent-vm-demo-logs-routing-backup.json
    echo "  check in a few minutes: fetch bizevents, from: now()-15m | filter event.provider == \"dcs.carer-portal\" | summarize n = count(), by: {event.type}" ;;
  frontend)
    echo "== Frontend detection rules"
    FE=${RUM_APP_NAME:-gov-demo}
    HOST=${DEMO_HOST:-}
    [ -n "$HOST" ] || HOST=$(grep -E '^SSH_HOST=' "$HERE/config.env" 2>/dev/null | head -1 | cut -d= -f2- | sed 's/^"//; s/"$//; s/.*@//' || true)
    appid=$(dtctl get settings --schema builtin:rum.frontend.name -o json | python3 -c '
import base64,json,re,sys
for o in json.load(sys.stdin) or []:
    if o["value"].get("frontendName")==sys.argv[1]:
        raw=base64.urlsafe_b64decode(o["objectId"]+"="*(-len(o["objectId"])%4))
        m=re.search(rb"APPLICATION\x00\x10([0-9A-F]{16})",raw)
        if m: print("APPLICATION-"+m.group(1).decode()); break' "$FE")
    if [ -z "$appid" ]; then
      echo "  no frontend named $FE in the tenant. Create it once in the tenant UI (Experience Vitals, add a frontend named $FE), then run this again." >&2
      exit 0
    fi
    echo "  frontend $FE found ($appid)"
    dtctl get settings --schema builtin:rum.web.app-detection -o json > "$TMP/fe-rules.json"
    rule() { # description matcher pattern
      if python3 -c '
import json,sys
sys.exit(0 if any(o["value"].get("description")==sys.argv[1] for o in json.load(open(sys.argv[2])) or []) else 1)' "$1" "$TMP/fe-rules.json"; then
        echo "  rule already present, skipping: $1"; return 0
      fi
      printf 'schemaId: builtin:rum.web.app-detection\nscope: environment\nvalue:\n  applicationId: %s\n  description: "%s"\n  matcher: %s\n  pattern: "%s"\n' "$appid" "$1" "$2" "$3" > "$TMP/fe-rule.yaml"
      apply "$TMP/fe-rule.yaml"
    }
    if [ -n "$HOST" ]; then rule "gov-demo instance (oneagent-vm-demo)" DOMAIN_EQUALS "$HOST"
    else echo "  no instance address: set DEMO_HOST or SSH_HOST in config.env to add the rule for the instance" >&2; fi
    rule "gov-demo tunnel localhost:8080 (oneagent-vm-demo)" URL_CONTAINS "localhost:8080"
    echo "  roll back: delete the two rules in Settings, Web and mobile monitoring, frontend detection rules. Sessions go back to the catch-all frontend." ;;
  spans)
    echo "== Spans pipeline and routing"
    pid=$(pipeline builtin:openpipeline.spans.pipelines "$T/spans-pipeline.yaml" pipeline_gov_demo_spans | tail -1)
    [ -n "$pid" ] || { [ -n "$DRY" ] && pid="<id of the new pipeline>" || { echo "pipeline not found after apply" >&2; exit 1; }; }
    route builtin:openpipeline.spans.routing "gov-demo span masking (oneagent-vm-demo)" \
      'matchesValue(service.name, "claims-api") and (isNotNull(`gen_ai.input.messages`) or isNotNull(`gen_ai.output.messages`))' \
      "$pid" oneagent-vm-demo-spans-routing-backup.json ;;
  slos)
    echo "== SLOs"
    dtctl get slos -o json > "$TMP/slos.json" 2>/dev/null || echo '{"result":null}' > "$TMP/slos.json"
    for f in "$T"/slos/*.yaml; do
      name=$(python3 -c '
import sys,re
for l in open(sys.argv[1]):
    m=re.match(r"name:\s*\"?(.*?)\"?\s*$", l)
    if m: print(m.group(1)); break' "$f")
      if grep -qF "\"$name\"" "$TMP/slos.json"; then echo "  exists, skipping: $name"
      elif [ -n "$DRY" ]; then echo "  (dry run) would create: $name"
      else dtctl create slo -f "$f" >/dev/null 2>&1 && echo "  created: $name"; fi
    done ;;
  dashboard)
    echo "== Dashboard"
    python3 "$T/build_dashboard.py" && apply "$T/dashboard.json"
    echo "  tiles fill in as data arrives; the business event tiles need the logs section and some traffic first" ;;
  security)
    echo "== Runtime Vulnerability Analytics"
    cur=$(dtctl get settings --schema builtin:appsec.runtime-vulnerability-detection -o json | python3 -c '
import json,sys
d=json.load(sys.stdin) or []
print(("on" if d[0]["value"].get("enableRuntimeVulnerabilityDetection") else "off") if d else "none")')
    case "$cur" in
      on)  echo "  already enabled tenant-wide, nothing to do. The finding on vm-legacy should show up by itself." ;;
      off) echo "  a tenant-wide setting exists but is OFF. Not changing it (other demos may depend on it). Turn it on in Settings, Application Security, Runtime vulnerability detection, then check the finding." ;;
      none) echo "  not set up in this tenant, creating the rule for vm-legacy and the scoped setting"
            apply "$T/security-tpv-rule.yaml"; apply "$T/security-runtime.yaml"
            echo "  restart legacy-stub so the JVM picks it up: on the host, 31-oneagent-restart.sh legacy" ;;
    esac
    echo "  check: fetch security.events, from: now()-24h | filter event.type == \"VULNERABILITY_FINDING\" and host.name == \"vm-legacy\" | summarize n = count(), by: {component.name}" ;;
esac
