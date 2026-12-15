# OneAgent auto-instrumentation demo (single EC2, nested KVM)

Shows the power of OneAgent auto-instrumentation: the gov-demo services run on five small VMs inside one EC2 instance,
first with no monitoring at all, then OneAgent is installed and the processes restarted, and traces, service flow,
code-level data and RUM appear with no code or config change. Separate from the Rancher app, but reuses its services.

```
Internet --(your existing SG)--> EC2 host (Ubuntu 24.04, KVM, nginx :80)
                                              |  private NAT network
        vm-web (Node)  vm-api (Python x2)  vm-llm (Python)  vm-legacy (Java 21)  vm-db (PostgreSQL)
```

Full reference (architecture, every script, modes, troubleshooting): `docs/setup.md`.

## Prepare for a demo

1. **Days before: build it all and check it works.** Do the whole build and the full run once (`docs/ec2-guide.md`, TL;DR at the top): VMs, app, traffic, tenant configuration, OneAgent install, the controller step, restart, then check the services, traces, Smartscape, logs and dashboard in the tenant.
2. **At least 2 hours before the demo: uninstall OneAgent.** On the host: `/home/ubuntu/oneagent-vm-demo/scripts/32-oneagent-uninstall.sh`. The app and the traffic keep running, unmonitored, and all tenant settings stay in place.
3. **During the demo you only install OneAgent and restart.** Download a fresh installer from Deploy OneAgent in the tenant, then on the host:
```
/home/ubuntu/oneagent-vm-demo/scripts/30-oneagent-install.sh ~/Dynatrace-OneAgent-Linux-<version>.sh
/home/ubuntu/oneagent-vm-demo/scripts/31-oneagent-restart.sh
```
If the OTLP check (`35-otlp-mode.sh status`) warns that nothing listens on port 14499, run `scripts/36-tenant-eec.sh` on the laptop and check again.

## Tenant prerequisites (check BEFORE installing OneAgent)

The services only show up as real services with traces if the tenant has these enabled:

0. Master switch: Settings, Python, "Monitor Python" ON (Python monitoring is off by default on all hosts). Also check
   that the hosts `vm-api` do not have Python monitoring disabled in their own host settings.
1. Monitored technologies: Python FastAPI and Python Starlette ON. `claims-api`, `llm-gateway` and `payment-worker` are
   FastAPI apps. With these off, `web` shows calls to them as unnamed outgoing calls, not as services, and traces stop at `web`.
2. Log monitoring: log ingest enabled, and the ingest rules must not exclude `/var/log/gov-demo/` (app logs) or
   `/var/log/postgresql/`.
3. Start Python services as `python -m main`, not `python main.py`. With `main.py` OneAgent loads only
   its generic library and no Python spans arrive; with `-m main` it loads the Python module.
   `20-deploy-app.sh` does this already.

4. Extension Execution Controller on `vm-api` and `vm-llm`, needed for OTLP mode (full Smartscape). Run `scripts/36-tenant-eec.sh` on your laptop after every install (it sets the controller for the host group and for the two hosts) (needs dtctl logged in to the tenant; `--dry-run` previews).

5. The Python services run in OTLP mode by default, as in the Kubernetes demo, so the tenant has one kind of Python service and the full Smartscape. `20-deploy-app.sh` deploys them exporting OpenTelemetry to OneAgent's local

6. Browser monitoring: create a frontend named `gov-demo` once in the tenant UI (Experience Vitals, add a frontend). `scripts/37-tenant-config.sh frontend` (part of the full run) then adds the detection rules that send this demo's browser sessions, from the instance address and the SSH tunnel, to it instead of the tenant's catch-all frontend.
   OTLP endpoint (127.0.0.1:14499, no token), started as `python main.py` so OneAgent's Python module is not loaded
   and spans are not duplicated. The endpoint only exists once OneAgent is installed and the Extension Execution Controller is enabled in the tenant (item 4). Traces only, no metrics.
   In plain OneAgent mode Smartscape shows only `web` to `claims-api`. `35-otlp-mode.sh off` switches to OneAgent mode and `on` back; the mode you choose is remembered and a redeploy keeps it. `35-otlp-mode.sh status` shows it.

If you enable a sensor after the install, restart the services: `31-oneagent-restart.sh api`.

### After switching to OTLP mode (`35-otlp-mode.sh on`, or a fresh deploy once OneAgent is running)

- If the script prints `WARNING: nothing listens on 127.0.0.1:14499 on vm-<name>`, the Extension Execution Controller is not active on that VM. Run `scripts/36-tenant-eec.sh` on your laptop, wait a minute or two, then run `on` again. Until then the Smartscape does not change.
- No warning: wait about 8 minutes (observed), then open the Service dependency graph, last 30 minutes. Expect `claims-api` calling `llm-gateway` and `LegacyController`, and `web` calling `claims-api`; with nginx monitored, nginx (`gov-demo:80`) sits in front.
- Still one connection (`web` to `claims-api`) after 10 minutes: run `35-otlp-mode.sh status`. It must show `main.py` and `otlp.env: present` for all three services.
- After switching mode, `claims-api` and `llm-gateway` can appear twice: the old entries stop reporting and only drop out of the graph once they are older than its time range. Set the graph to the last 30 minutes and wait.
- Run `25-check.sh` afterwards to confirm the services still work.

## Run order

Exact commands with the LAPTOP and HOST split are in `docs/ec2-guide.md`. The work is split in two: pre-demo is done in advance, the demo starts when OneAgent is installed.

### Pre-demo (app running, nothing monitored, traffic flowing)

| Step | Where | Command | Est. time |
|---|---|---|---|
| 0 | laptop, once | Security group (SSH 22 and HTTP 80 from your IP) and an EC2 key pair: `docs/ec2-guide.md` section 2 | 2 min |
| 1 | laptop, once | Provision the EC2 instance: region us-east-1, Ubuntu Server 24.04 LTS x86_64, type `m7i-flex.xlarge` (4 vCPU, 16 GiB) with nested virtualization enabled, 100 GiB gp3 disk, login user `ubuntu`. Check with `ls /dev/kvm`. `docs/ec2-guide.md` sections 1 and 3 | 5 min |
| 2 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/00-host-setup.sh`, log out and in once | 3 to 5 min |
| 3 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/10-create-vms.sh` | 10 to 15 min |
| 4 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/20-deploy-app.sh` | 15 to 25 min |
| 5 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/40-load.sh start` (background traffic; also `stop`, `status`) | seconds |
| 6 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/25-check.sh` (PASS or FAIL per layer, must all pass) | 1 to 2 min |
| 7 | Dynatrace UI, laptop | Tenant prerequisites above, then on the laptop (needs dtctl), one command: `scripts/37-tenant-config.sh` (keeps Locust unmonitored, business events, masking, SLOs, vulnerability analytics, dashboard; safe to run again, `--dry-run` previews). Run it with the workload going | 5 min |

### Demo (starts with the OneAgent install)

| Step | Where | Command | Est. time |
|---|---|---|---|
| 8 | Dynatrace UI | Deploy OneAgent > Linux, run the shown download command on the EC2 host | 1 min |
| 9 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/30-oneagent-install.sh /home/ubuntu/Dynatrace-OneAgent-Linux-<version>.sh` (one command, all in parallel: the EC2 host itself, full-stack, restarts nginx so RUM and the front of the trace work, shows as `ec2-host`; and the five VMs. Hosts appear, services still blind) | 2 min |
| 10 | laptop | `scripts/36-tenant-eec.sh` once the hosts show in the tenant (needs dtctl) | 1 min |
| 11 | Dynatrace UI | Show: hosts, processes and logs are there, `web` and `LegacyController` are not, Python services already are in OTLP mode (`docs/ec2-guide.md` step 10) | 5 min |
| 12 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/31-oneagent-restart.sh` (services now instrumented) | 1 min, services in about 3, Smartscape in 5 to 8 (observed) |
| 13 | Dynatrace UI | Show: services, traces, Smartscape (`docs/ec2-guide.md` step 12) | 5 min |
| 14 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/35-otlp-mode.sh status` to confirm OTLP mode (the default; `on` after an `off`) | 8 min (observed) |
| reset | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/32-oneagent-uninstall.sh`, then repeat steps 9 to 14 | 5 min |

Times are estimates, not measurements. Pre-demo is about 50 minutes. A repeat of the demo (reset, then steps 9 to 14) is about 15 minutes.

Steps 10 and 13 are separate on purpose: the gap between them is the demo.

## External access kill switch (from your laptop, over SSH)

```
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh status     # ON or OFF, pending auto-off, plus a probe
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh off        # port 80 closes to the outside and live connections are cut; nginx keeps running locally
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh on 2h      # open port 80; it switches itself off after 2h ("on" alone stays on)
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh tunnel     # use the demo yourself, on or off, over SSH and nginx, http://localhost:8080
```

Design: the only thing serving the demo is nginx on the host. The five VMs sit on a private NAT network with no inbound
path. Off makes nginx listen only on 127.0.0.1 and the private VM network, so nothing outside can connect, while nginx keeps running: the tunnel and Locust still go through it, so nginx and RUM see them. SSH stays up, so you can always get back in. It needs only your key
file, and it changes neither your security group nor any IAM role. Give the key and host on the command line (`access.sh -i KEYFILE -H user@ip status`) or set `SSH_KEY_FILE` and `SSH_HOST` in `config.env`.
Limit: it does not close SSH, and if your security group allows other ports to other services, those are not covered.
