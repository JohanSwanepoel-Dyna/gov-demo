#!/usr/bin/env python3
"""Builds the Dynatrace dashboard for the OneAgent VM demo (tenant/dashboard.json). Adapted from the Kubernetes demo's builder.

  python3 tenant/build_dashboard.py            write dashboard.json
  python3 tenant/build_dashboard.py --check    also run every tile query once with dtctl (one at a time)

Nothing tenant-specific is written into this file. At run time it looks up, with dtctl:
  - the demo services by name (for the problems tile),
  - the existing dashboard of the same name, so applying it again updates it in place and does not add a copy,
  - the RUM application whose name is in RUM_APP_NAME (default "gov-demo"), if browser data has reached the tenant.
If no RUM application is found the web experience tiles are left out. Set RUM_APP_NAME to pick another one.
Tile queries have no timeframe of their own, they follow the dashboard timeframe.
Token tiles read the chat spans, not the gen_ai.client.token.usage metric: OTLP mode does not deliver that metric.
"""
import json
import os
import subprocess
import sys
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "dashboard.json")
NAME = "Carer Support Portal demo (OneAgent VM demo)"
SERVICE_NAMES = ["claims-api", "web", "LegacyController", "llm-gateway", "payment-worker"]


def dtctl_json(*args):
    r = subprocess.run(["dtctl", *args, "-o", "json"], capture_output=True, text=True)
    try:
        return json.loads(r.stdout)
    except ValueError:
        sys.exit("dtctl " + " ".join(args) + " failed: " + (r.stderr or r.stdout)[:200])


def records(d):
    d = d.get("result", d) if isinstance(d, dict) else d
    return d.get("records", []) if isinstance(d, dict) else (d or [])


def lookup_services():
    names = ", ".join('"%s"' % n for n in SERVICE_NAMES)
    return sorted({r["id"] for r in records(dtctl_json("query", "smartscapeNodes \"SERVICE\" | filter in(name, %s) | fields id" % names))})


def lookup_dashboard():
    for d in records(dtctl_json("get", "dashboards")) or []:
        if d.get("name") == NAME:
            return d.get("id")
    return None


def lookup_rum(name):
    q = ('fetch user.events, from: now()-7d | filter dt.rum.application.name == "%s" | summarize n = count(), by: {dt.rum.application.entity} | sort n desc | limit 1' % name)
    rows = records(dtctl_json("query", q))
    return rows[0]["dt.rum.application.entity"] if rows else None


DASHBOARD_ID = lookup_dashboard()
BIZ = 'fetch bizevents\n| filter event.provider == "dcs.carer-portal"'
CHAT = ('fetch spans\n| filter service.name == "claims-api" and startsWith(toString(span.name), "chat ")')
RUM_APP = lookup_rum(os.environ.get("RUM_APP_NAME", "gov-demo"))
# Service entities of the demo (claims-api, web, LegacyController, llm-gateway, payment-worker).
SERVICES = lookup_services()
GOOD = "var(--dt-colors-charts-apdex-good-default, #1c520a)"
BAD = "var(--dt-colors-charts-loglevel-emergency-default, #ae132d)"

tiles, layouts = {}, {}
_n = [0]


def add(tile, x, y, w, h):
    key = str(_n[0])
    _n[0] += 1
    tiles[key] = tile
    layouts[key] = {"x": x, "y": y, "w": w, "h": h}


def md(text, x, y, w, h):
    add({"type": "markdown", "content": text}, x, y, w, h)


def rule(value, color):
    return {"field": "DT.name", "type": "string", "comparator": "= *value*", "value": value,
            "colorMode": "single-color", "color": color}


def data(title, query, viz, settings=None, x=0, y=0, w=6, h=6):
    vs = {"autoSelectVisualization": False}
    vs.update(settings or {})
    add({"title": title, "type": "data", "query": query, "visualization": viz, "visualizationSettings": vs,
         "querySettings": {"maxResultRecords": 1000, "defaultScanLimitGbytes": 500, "maxResultMegaBytes": 100,
                           "defaultSamplingRatio": 10, "enableSampling": False}}, x, y, w, h)


def stat(title, query, field, label, x):
    data(title, query, "singleValue", {"singleValue": {"label": label, "recordField": field}}, x=x, y=2, w=4, h=4)


def lines(title, query, x, y, w, h=7, rules=None, viz="lineChart"):
    cs = {"chartSettings": {"legend": {"position": "bottom"}}}
    if rules:
        cs["coloring"] = {"colorRules": rules}
    data(title, query, viz, cs, x=x, y=y, w=w, h=h)


def bars(title, query, x, y, w, h=7, palette="purple-rain"):
    data(title, query, "categoricalBarChart",
         {"chartSettings": {"legend": {"position": "bottom"}},
          "coloring": {"colorRules": [{"colorMode": "color-palette", "colorPalette": palette, "comparator": "= *value*",
                                       "field": "DT.name", "type": "string", "value": ""}]}}, x=x, y=y, w=w, h=h)


def table(title, query, x, y, w, h=7):
    data(title, query, "table", {"table": {}}, x=x, y=y, w=w, h=h)


md("# Carer Support Portal (fictional demonstration)\n"
   "Department of Community Services demo. All policy, amounts and citizens are invented. "
   "Run scenarios with `make scenario NAME=...`, see `docs/runbook.md`.", 0, 0, 24, 2)

# Headline numbers
stat("Claims submitted", BIZ + '\n| filter event.type == "claim.submitted"\n| summarize submitted = count()',
     "submitted", "Submitted", 0)
stat("Payments posted", BIZ + '\n| filter event.type == "claim.payment_posted"\n| summarize posted = count()',
     "posted", "Paid", 4)
stat("Payments failed", BIZ + '\n| filter event.type == "claim.payment_failed"\n| summarize failed = count()',
     "failed", "Failed", 8)
stat("Average queue wait (ms)", BIZ + '\n| filter event.type == "claim.payment_posted"\n| summarize wait = avg(queue_wait_ms)',
     "wait", "Queue wait ms", 12)
stat("Tokens used", CHAT + "\n| summarize input = sum(`gen_ai.usage.input_tokens`), output = sum(`gen_ai.usage.output_tokens`)\n| fieldsAdd total = input + output\n| fields total",
     "total", "Tokens", 16)
stat("Prompts blocked by guardrails",
     CHAT + '\n| summarize blocked = countIf(matchesPhrase(toString(gen_ai.response.finish_reasons), "content_filter"))',
     "blocked", "Blocked", 20)

# Claims and payments
md("## Claims and payments", 0, 6, 24, 1)
bars("Claim journey, events by step",
     BIZ + "\n| summarize events = count(), by: {event.type}\n| sort events desc", 0, 7, 8)
lines("Claims over time",
      BIZ + '\n| filter in(event.type, "claim.submitted", "claim.payment_posted", "claim.payment_failed")\n'
            "| makeTimeseries events = count(), by: {event.type}", 8, 7, 16,
      rules=[rule("claim.payment_posted", GOOD), rule("claim.payment_failed", BAD)])
lines("Payment queue wait (ms)",
      BIZ + '\n| filter event.type == "claim.payment_posted"\n'
            "| makeTimeseries average = avg(queue_wait_ms), p95 = percentile(queue_wait_ms, 95)", 0, 14, 10)
bars("Failed payments by error",
     BIZ + '\n| filter event.type == "claim.payment_failed"\n| summarize failed = count(), by: {error}', 10, 14, 6, palette="fireplace")
# The OneAgent-monitored services (web, nginx, the Java stub) have no service.name on their spans, only dt.service.name,
# so select by host instead.
HOSTS = '"ec2-host", "vm-web", "vm-api", "vm-llm", "vm-legacy"'
lines("Server response time p95 by service (ms)",
      f'fetch spans\n| filter in(host.name, {HOSTS}) and span.kind == "server" and isNotNull(dt.service.name)\n'
      "| makeTimeseries p95 = percentile(duration, 95), by: {dt.service.name}\n"
      "| fieldsAdd p95 = p95[] / 1000000.0", 16, 14, 8)

# AI assistant
md("## AI assistant", 0, 21, 24, 1)
lines("Tokens by type", CHAT + "\n| makeTimeseries input = sum(`gen_ai.usage.input_tokens`), output = sum(`gen_ai.usage.output_tokens`)", 0, 22, 8, viz="areaChart")
lines("Chat completion latency (ms)",
      CHAT + "\n| makeTimeseries p50 = percentile(duration, 50), p95 = percentile(duration, 95)\n"
             "| fieldsAdd p50 = p50[] / 1000000.0, p95 = p95[] / 1000000.0", 8, 22, 8)
bars("Guardrail outcome per chat",
     CHAT + '\n| fieldsAdd outcome = if(matchesPhrase(toString(gen_ai.response.finish_reasons), "content_filter"), "blocked", else: "allowed")\n'
            "| summarize chats = count(), by: {outcome}", 16, 22, 4)
bars("Chat errors by type", CHAT + "\n| filter isNotNull(error.type)\n| summarize failed = count(), by: {error.type}", 20, 22, 4,
     palette="fireplace")


EVAL = ('fetch bizevents\n| filter event.type == "gen_ai.evaluation.result" and `gen_ai.evaluation.name` == "groundedness"')
data("Answer groundedness, pass rate", EVAL + "\n| summarize passed = countIf(`gen_ai.evaluation.score.label` == \"pass\"), total = count()\n| fieldsAdd rate = passed * 100.0 / total\n| fields rate",
     "singleValue", {"singleValue": {"label": "Grounded %", "recordField": "rate"}}, x=0, y=29, w=4, h=6)
data("Failed groundedness evaluations", EVAL + "\n| summarize failed = countIf(`gen_ai.evaluation.score.label` == \"fail\")",
     "singleValue", {"singleValue": {"label": "Failed", "recordField": "failed"}}, x=4, y=29, w=4, h=6)
lines("Evaluation results over time (synthetic rule, not a judge model)",
      EVAL + "\n| makeTimeseries results = count(), by: {`gen_ai.evaluation.score.label`}", 8, 29, 16, h=6,
      rules=[rule("pass", GOOD), rule("fail", BAD)])

# Web experience (RUM): vitals and journey completion
RUM = f'fetch user.events\n| filter dt.rum.application.entity == "{RUM_APP or "none"}"'
VIEWS = RUM + "\n| filter characteristics.has_view_summary == true"
md("## Web experience (browser sessions)", 0, 36, 24, 1)
for title, field, label, x in (("Largest contentful paint, p75", "web_vitals.largest_contentful_paint", "LCP", 0),
                               ("Interaction to next paint, p75", "web_vitals.interaction_to_next_paint", "INP", 4),
                               ("Cumulative layout shift, p75", "web_vitals.cumulative_layout_shift", "CLS", 8),
                               ("Time to first byte, p75", "web_vitals.time_to_first_byte", "TTFB", 12)):
    data(title, RUM + f"\n| filter isNotNull({field})\n| summarize value = percentile({field}, 75)", "singleValue",
         {"singleValue": {"label": label, "recordField": "value"}}, x=x, y=37, w=4, h=4)
SESSIONS = (VIEWS + '\n| summarize logins = countIf(view.detected_name == "/login"), statuses = countIf(view.detected_name == "/status"), '
            "by: {dt.rum.session.id}\n| filter logins > 0\n| summarize sessions = count(), completed = countIf(statuses > 0)")
data("Journey completion rate", SESSIONS + "\n| fieldsAdd completion = completed * 100.0 / sessions\n| fields completion", "singleValue",
     {"singleValue": {"label": "Completed %", "recordField": "completion"}}, x=16, y=37, w=4, h=4)
data("Journey abandonment rate", SESSIONS + "\n| fieldsAdd abandonment = (sessions - completed) * 100.0 / sessions\n| fields abandonment",
     "singleValue", {"singleValue": {"label": "Abandoned %", "recordField": "abandonment"}}, x=20, y=37, w=4, h=4)
bars("RUM funnel, sessions per step",
     VIEWS + "\n| summarize sessions = countDistinct(dt.rum.session.id), by: {view.detected_name}\n| sort sessions desc", 0, 41, 8)
STEPS = ["/login", "/payment-type", "/details", "/eligibility", "/upload", "/review", "/status"]


def nested_if(field, mapping, default, quote=True):
    """DQL has no lookup in a tile query, so build the nested if() for a value to label mapping."""
    out = default
    for key, label in reversed(list(mapping.items())):
        shown = f'"{key}"' if quote else str(key)
        out = f'if({field} == {shown}, {label}, else: {out})'
    return out


step_no = nested_if("view.detected_name", {v: i + 1 for i, v in enumerate(STEPS)}, "0")
step_label = nested_if("furthest", {i + 1: f'"{i + 1} {v.strip("/")}"' for i, v in enumerate(STEPS)}, '"other"', quote=False)
bars("Furthest step reached per session",
     VIEWS + f"\n| fieldsAdd step = {step_no}\n| summarize furthest = max(step), by: {{dt.rum.session.id}}\n| filter furthest > 0\n"
             f"| fieldsAdd reached = {step_label}\n| summarize sessions = count(), by: {{reached}}\n| sort reached asc", 8, 41, 8)
lines("Web vitals over time, p75",
      RUM + "\n| makeTimeseries lcp = percentile(web_vitals.largest_contentful_paint, 75), "
            "fcp = percentile(web_vitals.first_contentful_paint, 75), ttfb = percentile(web_vitals.time_to_first_byte, 75)", 16, 41, 8)
lines("Browser errors over time",
      RUM + "\n| makeTimeseries javascript = sum(error.exception_count), http_4xx = sum(error.http_4xx_count), "
            "http_5xx = sum(error.http_5xx_count)", 0, 48, 12, h=6)

# Change and problems
md("## Change and problems", 0, 54, 24, 1)
table("Deployment events",
      'fetch events\n| filter event.type == "CUSTOM_DEPLOYMENT"\n'
      "| fields timestamp, event.name, event.description\n| sort timestamp desc\n| limit 10", 0, 55, 12)
ids = " or ".join(f'contains(toString(affected_entity_ids), "{i}")' for i in SERVICES)
table("Problems on the demo services",
      f"fetch dt.davis.problems\n| filter {ids}\n| fields timestamp, display_id, event.name, event.status\n| sort timestamp desc\n| limit 10",
      12, 55, 12)

dashboard = {"version": 21, "variables": [], "tiles": tiles, "layouts": layouts, "annotations": [], "settings": {},
             "importedWithCode": False}
if not RUM_APP:
    print("no RUM application found: leaving the web experience tiles out (set RUM_APP_NAME to pick one)")
    drop = [k for k, t in tiles.items() if "user.events" in t.get("query", "") or "Web experience" in t.get("content", "")]
    for k in drop:
        tiles.pop(k); layouts.pop(k)
document = {"name": NAME, "type": "dashboard", "content": dashboard}
if DASHBOARD_ID:
    document["id"] = DASHBOARD_ID
with open(OUT, "w") as f:
    json.dump(document, f, indent=1)
print(f"wrote {OUT} with {sum(t['type'] == 'data' for t in tiles.values())} data tiles")

if "--check" in sys.argv:
    end = datetime.now(timezone.utc)
    start = end - timedelta(hours=2)
    bad = 0
    for key, t in tiles.items():
        if t["type"] != "data":
            continue
        r = subprocess.run(["dtctl", "query", t["query"], "-o", "json",
                            "--default-timeframe-start", start.strftime("%Y-%m-%dT%H:%M:%SZ"),
                            "--default-timeframe-end", end.strftime("%Y-%m-%dT%H:%M:%SZ")],
                           capture_output=True, text=True)
        try:
            d = json.loads(r.stdout)
            res = d.get("result", d)
            rows = res.get("records", res) if isinstance(res, dict) else res
            ok = isinstance(rows, list)
            note = f"{len(rows)} rows" if ok else "ERROR " + json.dumps(d.get("error", d))[:180]
        except Exception:
            ok, note = False, "ERROR " + (r.stdout or r.stderr)[:180].replace("\n", " ")
        bad += not ok
        print(f"  {'ok  ' if ok else 'FAIL'} {t['title'][:42]:42} {note}")
    sys.exit(1 if bad else 0)
