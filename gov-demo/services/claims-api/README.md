# claims-api

| Variable | Default | Purpose |
|---|---|---|
| `DATABASE_URL` | required | Postgres DSN |
| `ACCESS_LOG` | off | Set to `on` to log every HTTP request (health probes included). Off keeps log volume low |
| `PORT` | 8000 | Listen port |
| `LEGACY_URL` | http://legacy-stub:8300 | Legacy stub base URL |
| `LEGACY_TIMEOUT_S` | 15 | Legacy call timeout |
| `CONTROL_TOKEN` | none | Shared secret for the toggle API, sent as header `X-Demo-Control`. The API is disabled when unset |
| `CAPTURE_CONTENT` | on | Initial value of the `capture_content` toggle. When on, `chat` spans record `gen_ai.input.messages` and `gen_ai.output.messages`, including any PII in prompts |
| `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE` | unset | Set to `delta` for Dynatrace histograms |
| `DT_ENRICHMENT_DIR` | /var/lib/dynatrace/enrichment | Folder where the Dynatrace Operator writes `dt_metadata.json` (and OneAgent `dt_host_metadata.json`). `telemetry.py` merges them into the OTel resource, as described in the Dynatrace docs. Missing files are skipped, so local runs work without them |

Eligibility rules are in `eligibility.py`. All values are fictional.
| `LLM_GATEWAY_URL` | http://llm-gateway:8100 | Assistant calls this gateway |
| `LLM_GATEWAY_TIMEOUT_S` | 30 | Gateway call timeout |
| `GENAI_PROVIDER_NAME` | azure.ai.openai | `gen_ai.provider.name` on agent spans |
| `GENAI_MODEL` | gpt-4o-mini | Model sent to the gateway |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | unset | OTLP/HTTP endpoint. Tracing export is off when unset |

## Toggle API

`GET /control/toggles` and `PUT /control/toggles` with header `X-Demo-Control`. State is in memory and resets on restart. 
| Toggle | Values | Effect |
|---|---|---|
| `capture_content` | on, off | on: `chat` spans record prompts and outputs, including any PII |
| `eligibility_release` | v1, v2 | v2: reads the rate schedule on every check (0.4 to 1.2 s) and fails for ages 45 to 54 (no rate factor for that band). Changing it logs a deployment event |
| `upload_fault` | none, slow, error | slow: 3 to 8 s. error: 15% HTTP 500 |
| `log_pii` | on, off | on: login and eligibility logs include TFN and Medicare number in clear |
 These paths are not under `/api`, so the web proxy does not expose them.
