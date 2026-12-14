# OneAgent auto-instrumentation demo (single EC2, nested KVM)

Shows the power of OneAgent auto-instrumentation: the gov-demo services run on five small VMs inside one EC2 instance,
first with no monitoring at all, then OneAgent is installed and the processes restarted, and traces, service flow,
code-level data and RUM appear with no code or config change. Separate from the Rancher app, but reuses its services.

```
Internet --(your existing SG)--> EC2 host (Ubuntu 24.04, KVM, nginx :80)
                                              |  NAT 192.168.150.0/24
        vm-web (Node)  vm-api (Python x2)  vm-llm (Python)  vm-legacy (Java 21)  vm-db (PostgreSQL)
```

Full reference (architecture, every script, modes, troubleshooting): `docs/setup.md`.

## Tenant prerequisites (check BEFORE installing OneAgent)

The services only show up as real services with traces if the tenant has these enabled:

0. Master switch: Settings, Python, "Monitor Python" ON (Python monitoring is off by default on all hosts). Also check
   that the hosts `vm-api` do not have Python monitoring disabled in their own host settings.
1. Monitored technologies: Python FastAPI and Python Starlette ON. `claims-api`, `llm-gateway` and `payment-worker` are
   FastAPI apps. With these off, `web` shows calls to them as unnamed outgoing calls, not as services, and traces stop at `web`.
2. Log monitoring: log ingest enabled, and the ingest rules must not exclude `/var/log/gov-demo/` (app logs) or
   `/var/log/postgresql/`.
3. Known limit: the Python services use psycopg 3. There is probably no OneAgent sensor for it, so Python to PostgreSQL
   calls are likely not traced. PostgreSQL itself is still monitored as a process on `vm-db`.

4. Start Python services as `python -m main`, not `python main.py`. Verified on vm-llm: with `main.py` OneAgent loaded only
   its generic library and no Python spans arrived; with `-m main` it loaded the Python module and spans appeared.
   `20-deploy-app.sh` does this already.

5. Extension Execution Controller on `vm-api` and `vm-llm`, needed for OTLP mode (full Smartscape). It is a per-host setting and a rebuilt VM is a new host, so run `scripts/36-tenant-eec.sh` on your laptop after every install (needs dtctl logged in to the tenant; `--dry-run` previews).

6. Needed for the full Smartscape, as in the Kubernetes demo. In plain OneAgent mode Smartscape shows only `web` to `claims-api`. `35-otlp-mode.sh on` makes the Python services export OpenTelemetry to OneAgent's local
   OTLP endpoint (127.0.0.1:14499, no token) and start as `python main.py`, so OneAgent's Python module is not loaded
   and spans are not duplicated. Needs the Extension Execution Controller enabled in the tenant. Traces only, no metrics.
   `35-otlp-mode.sh off` returns to OneAgent mode.

If you enable a sensor after the install, restart the services: `31-oneagent-restart.sh api`.

### After `35-otlp-mode.sh on`

- If the script prints `WARNING: nothing listens on 127.0.0.1:14499 on vm-<name>`, the Extension Execution Controller is not active on that VM. Run `scripts/36-tenant-eec.sh` on your laptop, wait a minute or two, then run `on` again. Until then the Smartscape does not change.
- No warning: wait about 8 minutes (observed), then open the Service dependency graph, last 30 minutes. Expect 5 service-to-service connections.
- Still one connection (`web` to `claims-api`) after 10 minutes: run `35-otlp-mode.sh status`. It must show `main.py` and `otlp.env: present` for all three services.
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
| 7 | Dynatrace UI | Tenant prerequisites above | 5 min |

### Demo (starts with the OneAgent install)

| Step | Where | Command | Est. time |
|---|---|---|---|
| 8 | Dynatrace UI | Deploy OneAgent > Linux, run the shown download command on the EC2 host | 1 min |
| 9 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/30-oneagent-install.sh /home/ubuntu/Dynatrace-OneAgent-Linux-<version>.sh` (hosts appear, services still blind) | 5 to 10 min |
| 10 | laptop | `scripts/36-tenant-eec.sh` once the hosts show in the tenant (needs dtctl) | 1 min |
| 11 | Dynatrace UI | Show: hosts, processes and logs are there, Python services are not (`docs/ec2-guide.md` step 10) | 5 min |
| 12 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/31-oneagent-restart.sh` (services now instrumented) | 1 min, services in about 3, Smartscape in 5 to 8 (observed) |
| 13 | Dynatrace UI | Show: services, traces, Smartscape (`docs/ec2-guide.md` step 12) | 5 min |
| 14 | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/35-otlp-mode.sh on` for the full Smartscape | 8 min (observed) |
| reset | EC2 host | `/home/ubuntu/oneagent-vm-demo/scripts/32-oneagent-uninstall.sh`, then repeat steps 9 to 13 | 5 min |

Times are estimates, not measurements. Pre-demo is about 50 minutes. A repeat of the demo (reset, then steps 9 to 13) is about 15 minutes.

Steps 9 and 12 are separate on purpose: the gap between them is the demo.

## External access kill switch (from your laptop, over SSH)

```
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh status     # ON or OFF, pending auto-off, plus a probe
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh off        # stop nginx on the host: port 80 closes and live connections are cut
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh on 2h      # start nginx; it switches itself off after 2h ("on" alone stays on)
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh tunnel     # use the demo yourself while OFF, over SSH, http://localhost:8080
```

Design: the only thing serving the demo is nginx on the host. The five VMs sit on a private NAT network with no inbound
path, so stopping nginx removes all external access. SSH stays up, so you can always get back in. It needs only your key
file, and it changes neither your security group nor any IAM role. Set `SSH_HOST` and `SSH_KEY_FILE` in `config.env`.
Limit: it does not close SSH, and if your security group allows other ports to other services, those are not covered.

## Not verified yet

* Scripts were syntax-checked and `access.sh` was exercised against a stub `ssh`, not against real AWS or a real
  host. Expect first-run fixes in steps 1 to 3.
* Nested virtualization: the user runs it on `m7i-flex.xlarge`, so that is the default. Fallback is a `.metal` instance.
* Python services: the tenant must have the OneAgent Python FastAPI and Starlette sensors enabled. In the earlier gov tenant
  they were disabled (see gov_app/PROGRESS.md), which would hide those services. Use a tenant where they are on.
* OneAgent is not installed on the EC2 host itself, so nginx is not visible. Optional extra.
