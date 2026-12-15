# Launching the EC2 instance

Region: us-east-1.

## TL;DR

Replace `<key>` and `<public-ip>`. HOST lines run on the instance, LAPTOP lines on your Mac. Details for each step follow below.

```
# LAPTOP: copy the folder, log in
scp -i <key> -r ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo ubuntu@<public-ip>:/home/ubuntu/
ssh -i <key> ubuntu@<public-ip>

# HOST: build (log out and in again after 00)
S=/home/ubuntu/oneagent-vm-demo/scripts
$S/00-host-setup.sh; exit
$S/10-create-vms.sh
$S/20-deploy-app.sh
$S/40-load.sh start && $S/25-check.sh

# LAPTOP: tenant configuration
scripts/37-tenant-config.sh

# HOST: demo (download a fresh installer from Deploy OneAgent in the tenant first, an old one upgrades itself after the install)
$S/30-oneagent-install.sh ~/Dynatrace-OneAgent-Linux-<version>.sh

# LAPTOP: once the five hosts show in the tenant
scripts/36-tenant-eec.sh

# HOST: about 10 minutes after the install (it waits for the agents itself), then give it 3 minutes
$S/31-oneagent-restart.sh
$S/35-otlp-mode.sh status

# Repeat: $S/32-oneagent-uninstall.sh, then 30 and 31 again. Start over: $S/99-teardown.sh

# LAPTOP: access switch and SSH tunnel (from the demo folder)
scripts/access.sh -i <key> -H ubuntu@<public-ip> status    # off, on [2h]
scripts/access.sh -i <key> -H ubuntu@<public-ip> tunnel    # http://localhost:8080 through nginx, on or off
```

Timings from the clean run (observed): install on the host and all five VMs about 2 minutes (1 min 41 s, with an installer 6 days old); the Python services were in the tenant within minutes of the install, before any restart; `web` and `LegacyController` appeared 2 to 3 minutes after the restart. Wait for the install to finish before the restart: the script refuses to run if OneAgent is not yet active on a VM, and then restarts nothing. Run it again.

## 1. Instance

* Image: Ubuntu Server 24.04 LTS, x86_64
* Type: `m7i-flex.xlarge` (4 vCPU, 16 GiB) with nested virtualization enabled
* Disk: 100 GiB gp3
* Login user: `ubuntu`

## 2. Security group

Inbound: SSH (22) and HTTP (80), both from your IP. Outbound: default (all).

```
MYIP=$(curl -s https://checkip.amazonaws.com)
SG=$(aws ec2 create-security-group --region us-east-1 --group-name oneagent-demo \
      --description "oneagent demo" --vpc-id <vpc-id> --query GroupId --output text)
aws ec2 authorize-security-group-ingress --region us-east-1 --group-id $SG --protocol tcp --port 22 --cidr $MYIP/32
aws ec2 authorize-security-group-ingress --region us-east-1 --group-id $SG --protocol tcp --port 80 --cidr $MYIP/32
```

## 3. Launch

```
aws ec2 run-instances --region us-east-1 --image-id <ubuntu-24.04-ami> --instance-type m7i-flex.xlarge \
  --cpu-options NestedVirtualization=enabled --key-name <your-key> --security-group-ids $SG \
  --subnet-id <public-subnet> --associate-public-ip-address \
  --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=100,VolumeType=gp3}'
```

The console works too.

## 4. Pre-demo: build the environment

Do this before anyone is watching. It ends with the app running, nothing monitored and traffic flowing. About 50 minutes from a bare instance. Timings are estimates, not measurements, except where marked observed.

LAPTOP lines run on your Mac, HOST lines on the instance. Replace `~/.ssh/your-key.pem` with your key file and
`<public-ip>` with the instance IP. Scripts live in `/home/ubuntu/oneagent-vm-demo/scripts/`.

**1. Copy the folder to the instance and log in** (LAPTOP)
```
scp -i ~/.ssh/your-key.pem -r ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo ubuntu@<public-ip>:/home/ubuntu/
ssh -i ~/.ssh/your-key.pem ubuntu@<public-ip>
```
Puts the scripts on the instance. Run the `scp` again whenever a script changes. It never copies `.state/`, which exists only on the instance.

**2. Check nested virtualization** (HOST)
```
ls /dev/kvm
```
Takes seconds. Must print `/dev/kvm`. If not, the instance was launched without nested virtualization and nothing below will work.

**3. Host setup** (HOST)
```
/home/ubuntu/oneagent-vm-demo/scripts/00-host-setup.sh
exit
```
Installs KVM, QEMU, libvirt and nginx. Creates the private VM network, the nginx proxy from port 80 to the web VM, and the SSH key the host uses to log in to the VMs. Log out afterwards so the new `libvirt` group applies. Estimate: 3 to 5 minutes.

**4. Create the VMs** (LAPTOP, then HOST)
```
ssh -i ~/.ssh/your-key.pem ubuntu@<public-ip>
/home/ubuntu/oneagent-vm-demo/scripts/10-create-vms.sh
```
Downloads the Ubuntu 24.04 cloud image once, then creates five VMs (`vm-db`, `vm-legacy`, `vm-llm`, `vm-api`, `vm-web`) with fixed IPs and your host's key, and waits until each answers SSH. Existing VMs are skipped. Estimate: 10 to 15 minutes, mostly the image download and five first boots.

**5. Deploy the app** (HOST)
```
/home/ubuntu/oneagent-vm-demo/scripts/20-deploy-app.sh
```
Clones gov-demo, generates secrets in `.state/`, then installs and starts each service as a systemd unit: PostgreSQL with seeded users on `vm-db`, the Java legacy stub on `vm-legacy`, `llm-gateway` on `vm-llm`, `claims-api` and `payment-worker` on `vm-api`, and the Node web app on `vm-web`. Nothing is monitored yet: this is the "before" picture. Estimate: 15 to 25 minutes, mostly package installs and the Java build.

**6. Start traffic and check** (HOST)
```
/home/ubuntu/oneagent-vm-demo/scripts/40-load.sh start
/home/ubuntu/oneagent-vm-demo/scripts/25-check.sh
```
`40-load.sh` runs Locust in the background so the app has steady traffic. Locust sends its requests through nginx on the host, so nginx carries the load. Start it before step 8, do not restart it afterwards. Wait a minute or two, then `25-check.sh` prints PASS or FAIL for every VM, service and health endpoint, and for Locust's request and failure counts. Everything should pass before you install OneAgent.

**7. Tenant settings** (Dynatrace UI, and LAPTOP for the script)

Set these before the demo. Tenant settings are applied with dtctl, so that part runs on the laptop only, never on the EC2 host. Without them the Python services show up wrongly or not at all.
- Settings, Python, "Monitor Python": ON. It is off by default. Also check the `vm-api` and `vm-llm` host settings do not disable Python.
- Monitored technologies: Python FastAPI and Python Starlette ON. `claims-api`, `llm-gateway` and `payment-worker` are FastAPI apps. With these off, `web` shows calls to them as unnamed outgoing calls and traces stop at `web`.
- The Python technologies page must show no row in an inconsistent state (a red error there blocks Python monitoring).
- Logs: log ingest enabled, and ingest rules must not exclude `/var/log/gov-demo/` or `/var/log/postgresql/`.
- Browser monitoring: create a frontend named `gov-demo` once (Experience Vitals, add a frontend). Without it, browser sessions go to the tenant's catch-all frontend and the dashboard has no web experience tiles. The script below adds the detection rules that send this demo's sessions to it.

If you change a setting after the install, restart the services (step 11).

From the demo folder on the laptop, with dtctl logged in to the tenant, one command does the demo's tenant configuration. Run it once the workload from step 6 is running (`--dry-run` shows what it would do):
```
scripts/37-tenant-config.sh
```
It is safe to run again and only adds what is missing. It does, in order: the rule that keeps Locust (the load generator on the EC2 host) out of the monitored services, which must be in place before OneAgent goes on the host; the log pipeline that creates the business events and the deployment event and masks TFN and Medicare numbers; the span pipeline that masks a TFN in recorded prompts; the seven SLOs; two frontend detection rules (the instance address from `SSH_HOST` in `config.env` or `DEMO_HOST`, and the SSH tunnel at `localhost:8080`) that send browser sessions to the `gov-demo` frontend instead of the catch-all one, which does nothing and says so if the frontend does not exist yet; Runtime Vulnerability Analytics for `vm-legacy` (only if the tenant has none: it never changes an existing setting); and the dashboard. The routing tables are shared tenant settings: the script adds one entry, keeps a backup of the original in your temp folder and does nothing if the entry is already there. Any section can be run alone, for example `scripts/37-tenant-config.sh dashboard`.

The dashboard looks up the services and the RUM application in the tenant, so nothing tenant-specific is stored in the repo. The web experience tiles are left out until browser sessions have come through nginx; run the command again after some real visits to add them. It updates the same dashboard in place.

The Extension Execution Controller is the one prerequisite that cannot be set in advance: it is per host, so it is done in the demo, step 9.

## 5. Demo

Starts when you install OneAgent. Pre-demo must have passed `25-check.sh`.

**8. Install OneAgent on the host and the VMs** (HOST)

In the tenant open Deploy OneAgent, Linux, and run the download command it shows in `/home/ubuntu`. Do not paste that command anywhere else, it contains a token. Download a fresh installer every time you run this step: the command always gives the latest version, while an older file makes OneAgent upgrade itself after the install, which adds minutes. The install script prints a warning if the installer is more than 2 days old (by the date in its file name).
```
/home/ubuntu/oneagent-vm-demo/scripts/30-oneagent-install.sh /home/ubuntu/Dynatrace-OneAgent-Linux-<version>.sh
```
One command installs OneAgent on the EC2 host and on all five VMs at the same time. On the host it uses full-stack monitoring and restarts nginx, so nginx is monitored: it is the entry point, and RUM needs it. The host appears as `ec2-host`. Locust keeps running un-instrumented unless you restart it. On the VMs it uses full-stack monitoring, host group `oneagent-vm-demo` and tags. Hosts appear in the tenant, but the running services are still not instrumented. Do not restart yet: step 10 is the demo of this state. Hosts that already have OneAgent are skipped. Estimate: about 2 minutes.

**9. Enable the Extension Execution Controller** (LAPTOP)

Once the five hosts show in the tenant, from the demo folder with dtctl logged in to the tenant:
```
scripts/36-tenant-eec.sh
```
Sets the controller for the whole host group and for `vm-api` and `vm-llm`, which OTLP mode (step 13) needs. Skips anything already set. Run it after the hosts show in the tenant, including after a rebuild. `--dry-run` previews. Run it while you wait for the next step.

**10. Demo: before the restart** (Dynatrace UI)

OneAgent is installed but the services were started before it, so they are not instrumented yet. Wait about 10 minutes after the install, then show:
- Hosts: `ec2-host` and five new hosts named `vm-web`, `vm-api`, `vm-llm`, `vm-legacy`, `vm-db`, in host group `oneagent-vm-demo`, with the tags set by the install. Open one: CPU, memory, disk and network are there already.
- Processes: each host lists its processes, including the services and PostgreSQL.
- Logs: the application logs and PostgreSQL logs already arrive.
- Smartscape: about 10 minutes after the install (observed), connections between the hosts appear, with no restart. OneAgent sees the network traffic between VMs.
- Services: with OTLP mode (the default) `claims-api`, `payment-worker` and `llm-gateway` are already there. `web` and `LegacyController` are not, and a trace stops at `web`. This is the gap the restart closes.

**11. Restart the services** (HOST)
```
/home/ubuntu/oneagent-vm-demo/scripts/31-oneagent-restart.sh
```
Restarts the services on all VMs so OneAgent attaches to the new processes: PostgreSQL first, then the other VMs at the same time. It waits up to 2 minutes for OneAgent to be active on every VM, so you can run it right after the install; if one is still not active it stops before restarting anything. Takes about a minute. `web` and `LegacyController` appear 2 to 3 minutes after the restart, Smartscape updates in 5 to 8 (observed). The tenant settings in step 7 must be on first.

**12. Demo: after the restart** (Dynatrace UI)

Same views, no code or config change in between:
- Services: `gov-demo:80` (nginx), `web`, `claims-api`, `payment-worker`, `llm-gateway` and `LegacyController` are now real services with response time, throughput and failure rate.
- Distributed traces: one request crosses web, claims-api, llm-gateway, LegacyController and payment-worker. Open a trace for code-level detail.
- Smartscape: in plain OneAgent mode it shows only `web` to `claims-api`, and `llm-gateway` and `LegacyController` appear unconnected. Do step 13 for the full graph.
- Logs: open a trace and jump to the logs of the same request.

**13. OTLP mode for the Python services, needed for the full Smartscape** (HOST)
```
/home/ubuntu/oneagent-vm-demo/scripts/35-otlp-mode.sh status
```
OTLP mode is the default: step 5 deploys the Python services in it, and a redeploy keeps the mode you chose, so this step only confirms it (`main.py` and `otlp.env: present` for all three services). Use `on` after an `off`. Without OTLP mode Smartscape shows one connection. In this mode the Python services send OpenTelemetry to OneAgent's local endpoint, as in the Kubernetes demo, which gives the full graph: nginx, web, claims-api, llm-gateway, LegacyController and the database. `status` shows the current mode, `off` goes back. Needs step 9 done first, then a minute or two. If this step warns that nothing listens on port 14499 for a VM, the controller is not active there yet: rerun `36-tenant-eec.sh`, wait, and run this step again. Allow about 8 minutes (observed) for Smartscape and services to settle.

**Repeat the demo**: `32-oneagent-uninstall.sh` removes OneAgent from every VM, restarts the services and verifies each VM is clean (add `PURGE=1` to also delete leftover directories). Estimate: 5 minutes. Then repeat steps 8 to 12 (step 9 only matters if the hosts are new).

**Start from nothing**: `99-teardown.sh` asks for confirmation, then deletes the VMs, KVM, nginx, the gov-demo clone and the demo folder, leaving the bare instance. Estimate: 3 to 5 minutes. Then repeat from step 1.

## 6. Access switch (LAPTOP)

Stops or starts external access to the demo without touching AWS. Over SSH it switches nginx between listening on all addresses (on) and listening only on 127.0.0.1 and the private VM network (off). nginx keeps running when off. The first use installs a small helper on the instance.
```
cp ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/config.env.example ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/config.env
# edit config.env: set SSH_HOST=ubuntu@<public-ip> and SSH_KEY_FILE=~/.ssh/your-key.pem
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh status
```
`access.sh off` closes port 80 to the outside (Locust's load and the tunnel still work), `on 2h` opens it for two hours, and `status` shows whether nginx is serving, whether an auto-off is pending, and whether the instance answers on port 80 from your machine.

Instead of `config.env` you can pass the target on the command line, before the command:
```
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh -i ~/.ssh/your-key.pem -H ubuntu@<public-ip> status
```

**SSH tunnel.** Use the demo yourself, whether access is on or off:
```
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh -i ~/.ssh/your-key.pem -H ubuntu@<public-ip> tunnel
```
Then open `http://localhost:8080`. Give a port to use another one (`tunnel 9090`). Leave the command running and stop it with Ctrl+C. It forwards your local port over SSH to nginx on the instance (127.0.0.1:80), so it needs only SSH. The traffic passes through nginx, so nginx and browser monitoring on the host see tunnel visits.
