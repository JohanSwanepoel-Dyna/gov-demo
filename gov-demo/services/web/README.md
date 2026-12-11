# web

| Variable | Default | Purpose |
|---|---|---|
| `PORT` | 8080 | Listen port |
| `ACCESS_LOG` | off | Set to `on` to log every request. Off logs only errors and requests slower than 1 s |
| `CLAIMS_API_URL` | http://claims-api:8000 | Target for `/api/*` proxy |
| `CONTROL_TOKEN` | none | Shared secret for the toggle APIs of the other services. The presenter console is disabled when unset |
| `PANEL_PASSCODE` | none | Passcode for the presenter console at `/demo-control`. The console is disabled when unset |
| `SCENARIOS_FILE` | /scenarios/scenarios.yaml | Scenario definitions (ConfigMap `gov-demo-scenarios`) |
| `LEGACY_STUB_CONTROL_URL`, `LLM_GATEWAY_URL`, `PAYMENT_WORKER_URL`, `LOCUST_URL` | in-cluster service URLs | Where the console sends toggle and load profile changes. `CLAIMS_API_URL` is used too |

## Presenter console

`GET /demo-control` serves a page that lists the scenarios from `scenarios.yaml`. `POST /demo-control/api/login` exchanges the passcode for an HttpOnly cookie (HMAC of the passcode, signed with the control token, 8 hours, 5 failed attempts per minute per address). `GET /demo-control/api/state` reads every toggle and the Locust profile and names the scenario that matches. `POST /demo-control/api/scenario` applies one with the same steps as `scenarios/run_scenario.py` and verifies each service by reading it back. Requests under `/demo-control/api` are never cached and the control token is never sent to the browser.
