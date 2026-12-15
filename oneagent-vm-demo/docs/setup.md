# OneAgent VM demo: setup and operations reference

Purpose: show OneAgent auto-instrumentation. The gov-demo services run natively on small VMs inside one EC2 instance.
First they run with no monitoring, then OneAgent is installed and the services restarted, and hosts, processes, logs
and traces appear with no code change.

## Architecture

```
Internet --(security group: 22 and 80 from your IP)--> EC2 host (nginx :80, KVM, Locust)
                                                          | private NAT (libvirt network demo-net)
   vm-web .11    vm-api .12              vm-llm .15     vm-legacy .13     vm-db .14
   Node 20       claims-api, payment-     llm-gateway    legacy-stub       PostgreSQL
                 worker (Python 3.12)     (Python)       (Java 21)
```

| VM | IP | Services (systemd unit names) | Ports |
|---|---|---|---|
| vm-web | 192.168.150.11 | `web` | 8080 |
| vm-api | 192.168.150.12 | `claims-api`, `payment-worker` | 8000, 8200 |
| vm-llm | 192.168.150.15 | `llm-gateway` | 8100 |
| vm-legacy | 192.168.150.13 | `legacy-stub` | 8300, 8301 |
| vm-db | 192.168.150.14 | `postgresql` | 5432 |

Host: nginx on :80 proxies to vm-web:8080. Locust (`demo-locust`) runs on the host, sends its requests through nginx (192.168.150.1:80), and listens on 192.168.150.1:8089
(VM network only). With OneAgent on the host, the rule `36-tenant-eec.sh` adds keeps Locust itself unmonitored. The VM table lives in `scripts/vms.sh`. App logs go to `/var/log/gov-demo/<service>.log` on each VM.

## Requirements

* EC2: Ubuntu Server x86_64, `m7i-flex.xlarge` (4 vCPU, 16 GiB), 100 GiB gp3, nested virtualization enabled, us-east-1.
  `ls /dev/kvm` must exist. The VMs need about 7 GiB.
* Security group: SSH (22) and HTTP (80) from your IP. Outbound open.
* Tenant: a Dynatrace tenant with OneAgent download rights. See "Tenant prerequisites".
* Laptop: only `ssh`/`scp` and your key file. The AWS CLI is optional.

Details and exact commands: `ec2-guide.md`.

## Scripts

Run from the EC2 host unless noted. Call them by full path.

| Script | What it does |
|---|---|
| `00-host-setup.sh` | Installs KVM, libvirt and nginx. Creates the VM network and the nginx proxy. |
| `10-create-vms.sh` | Creates the five VMs from the Ubuntu 24.04 cloud image. Skips VMs that exist. |
| `20-deploy-app.sh` | Clones gov-demo, generates secrets (kept in `.state/`), deploys all services as systemd units. No OneAgent. |
| `25-check.sh` | PASS or FAIL per layer, plus Locust request and failure counts. |
| `30-oneagent-install.sh <installer>` | One command, in parallel: installs OneAgent from the tenant UI installer on the EC2 host (restarts nginx) and on each VM. Skips hosts that already have it. |
| `31-oneagent-restart.sh [vm...]` | Restarts the app services so OneAgent attaches: PostgreSQL first, the other VMs in parallel. Waits for the agents. |
| `32-oneagent-uninstall.sh [vm...]` | Removes OneAgent and restarts the services, to repeat the demo. |
| `33-oneagent-diag.sh` | Read-only: agent state, tenant server, injection and Python module per process. |
| `34-python-check.sh` | Read-only: OneAgent libraries loaded into each Python service. |
| `37-tenant-config.sh logs\|spans\|slos\|security\|frontend\|dashboard [--dry-run]` | Laptop, dtctl. The demo's OpenPipeline pipelines (business events, deployment event, masking), their routing entries (appended to the shared routing tables, backup kept), the seven SLOs, Runtime Vulnerability Analytics for vm-legacy (only if the tenant has none), and the dashboard (built at run time with lookups, run it after the workload has produced data). Matches the host group, not a Kubernetes namespace. |
| `36-tenant-eec.sh [--dry-run]` | Laptop, dtctl. Enables the Extension Execution Controller on vm-api and vm-llm (newest host of that name), skips hosts already set. |
| `35-otlp-mode.sh on\|off\|status` | Switches the Python services between OneAgent mode and OTLP mode. See below. |
| `40-load.sh start\|stop\|status` | Locust background traffic. `status` shows whether requests are still increasing. |
| `access.sh status\|off\|on [2h]\|tunnel` | Run from the laptop. Switches nginx between serving everyone and serving only 127.0.0.1 and the VM network, over SSH. See below. |

## Running the demo

1. Launch the instance (`ec2-guide.md`), copy this folder to it, run `00`, log out and in, run `10`, then `20`.
2. `40-load.sh start`, wait a minute, run `25-check.sh`. Everything should pass before OneAgent goes on.
3. Tenant: Deploy OneAgent, Linux. Run the shown download command on the host.
4. `30-oneagent-install.sh <downloaded installer>`. Installs on the EC2 host and all VMs at once. Hosts appear, services are still not instrumented.
5. `31-oneagent-restart.sh`. Services are now instrumented.
6. To repeat: `32-oneagent-uninstall.sh`, then steps 4 and 5.

Wait 3 to 5 minutes after a restart before judging traces. After switching modes with `35-otlp-mode.sh`, wait about
8 minutes: that is how long the service list took to settle and drop the old duplicate entries (observed once). The newest traces can look incomplete because spans from
different services arrive at different speeds.

## Tenant prerequisites

* Python: "Monitor Python" ON (off by default), and not disabled in the vm-api and vm-llm host settings. Python FastAPI and
  Starlette sensors ON. The Python technologies page flags inconsistent rows (for example an opt-in sensor with its feature on and
  instrumentation off). Fix those before saving; an error there may block the whole page.
* Logs: log ingest enabled and not excluding `/var/log/gov-demo/` or `/var/log/postgresql/`. Verified: app files,
  PostgreSQL, syslog and journald logs all arrive.
* Extension Execution Controller on for vm-api and vm-llm, only needed for OTLP mode. Set for the host group and per host by `36-tenant-eec.sh` (laptop, dtctl): run it after every rebuild.

## Two ways to get Python traces

| | OneAgent mode | OTLP mode (default) |
|---|---|---|
| Start command | `python -m main` | `python main.py` |
| OneAgent Python module | Loaded: it picks up the app's OpenTelemetry spans | Not loaded |
| Export | None | OTLP to OneAgent's local endpoint `127.0.0.1:14499` |
| Metrics | Not exported | Not accepted by that endpoint (traces only) |

Why the start command matters: with `python main.py`, OneAgent loaded only its generic library, and no Python spans arrived.
With `python -m main`, it loaded `liboneagentpython` and spans arrived. This was verified on vm-llm, then applied to all.
Why OTLP mode exists: in Kubernetes the Python spans arrived over OTLP, and Smartscape showed service-to-service
connections. In OneAgent mode only web to claims-api was connected. The leading explanation is that OneAgent-sourced spans
lack `server.address`, which the OTLP route adds.

Result, checked in the tenant after switching to OTLP mode: Smartscape service-to-service edges went from 1 to 5
(web to claims-api, claims-api to LegacyController, claims-api to llm-gateway, payment-worker to LegacyController, plus a
stale duplicate claims-api that ages out). The OTLP spans carry `server.address` and `server.port` (also on the database
spans), which the app does not set, so the tenant adds them on the OTLP route. OneAgent mode produced only the one
web to claims-api edge. The older services from OneAgent mode stay listed without throughput until they age out.

## External access switch

`access.sh` (laptop) switches nginx on the host between listening on all addresses (on) and listening only on 127.0.0.1 and the private VM network (off). Off closes port 80 to the outside and drops live connections, but nginx keeps running, so Locust's load and the tunnel still pass through it. The first use installs a small helper `/usr/local/sbin/demo-access` on the host and moves nginx's listen line into `/etc/nginx/demo-listen.inc`. The VMs have no
inbound path from outside. SSH is untouched and security groups are not changed. `on 2h` switches itself off. `tunnel`
reaches the demo through SSH and nginx, whether access is on or off. Config in `config.env` (`SSH_HOST`, `SSH_KEY_FILE`).

## Known behaviours

* The database is not drawn as its own service node. Because vm-db has OneAgent, the Python database calls resolve to the
  vm-db host and PostgreSQL process (calls edges to HOST and PROCESS), not to a separate database service as in Kubernetes,
  where the database had no agent. Look for it under the host or process view of claims-api. This is an explanation from the
  edge types seen in the tenant, not something verified in the UI.

* The Python services use psycopg 3. OneAgent has a psycopg2 sensor, so database calls from Python come from the app's own
  OpenTelemetry instrumentation, not OneAgent.
* The tenant may name `payment-worker` "Requests executed in background threads of main" and show a stray `localhost`
  service. All Python process groups are named `main`.
* Locust baseline: 4 users. A few failures are normal (about 0.5% observed).
* Re-running `20-deploy-app.sh` restarts every service and puts the start commands back to `python -m main`. Run
  `35-otlp-mode.sh on` again afterwards if you use OTLP mode.

## Troubleshooting

| Symptom | Check |
|---|---|
| `qemu-kvm` has no installation candidate | Package is `qemu-system-x86` on current Ubuntu (already fixed). |
| libvirt network will not start, "already in use" | The default libvirt network owns another private range. This demo uses its own network (see `scripts/vms.sh`).|
| Python services missing in the tenant | `34-python-check.sh`: is `PYTHON MODULE: LOADED`? If not, check the start command and the Python master switch. |
| Traces stop at web | `33-oneagent-diag.sh`, then check the Python settings and that the services were restarted after changing them. |
| Locust looks stuck | `40-load.sh status` shows whether requests increase. Old log lines are normal. |
| `35-otlp-mode.sh on` warns about port 14499 | Extension Execution Controller not active for that host. Services export to a closed port until it is: run `36-tenant-eec.sh` on the laptop, wait, run `on` again, or run `off`. |
| App page unreachable | `25-check.sh`, then `access.sh status`. Port 80 also needs the security group rule. |

## Secrets and the repo

`config.env` and `.state/` are git-ignored. Never commit tenant IDs, server addresses, tokens or key paths. The installer
file is not a secret, but the download command in the UI contains a token: do not paste it anywhere.
