#!/usr/bin/env bash
# Run on the EC2 host (Ubuntu 24.04). Installs KVM/libvirt and nginx, creates the VM network and the reverse proxy.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

[ "$(id -u)" -ne 0 ] || die "run as the normal user, the script uses sudo where needed"
[ -e /dev/kvm ] || die "/dev/kvm missing: nested virtualization is not enabled on this instance (see docs/ec2-guide.md)"

log "installing packages"
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq qemu-system-x86 libvirt-daemon-system libvirt-clients virtinst \
  cloud-image-utils nginx git rsync curl >/dev/null
sudo usermod -aG libvirt,kvm "$USER"

log "VM network $NET_NAME ($NET_CIDR.0/24, NAT)"
if ! sudo virsh net-info "$NET_NAME" >/dev/null 2>&1; then
  hosts=""
  for n in $VMS; do hosts="$hosts      <host mac='${VM_MAC[$n]}' name='vm-$n' ip='${VM_IP[$n]}'/>
"; done
  cat >"$STATE/net.xml" <<XML
<network>
  <name>$NET_NAME</name>
  <forward mode='nat'/>
  <bridge name='virbr-demo' stp='on' delay='0'/>
  <ip address='$NET_CIDR.1' netmask='255.255.255.0'>
    <dhcp>
      <range start='$NET_CIDR.100' end='$NET_CIDR.200'/>
$hosts    </dhcp>
  </ip>
</network>
XML
  sudo virsh net-define "$STATE/net.xml" >/dev/null
fi
sudo virsh net-autostart "$NET_NAME" >/dev/null
netinfo=$(sudo virsh net-info "$NET_NAME")
grep -qE '^Active:[[:space:]]+yes' <<<"$netinfo" || sudo virsh net-start "$NET_NAME"

log "nginx reverse proxy: host :80 -> vm-web :8080"
sudo rm -f /etc/nginx/sites-enabled/default
# The listen addresses live in their own file so access.sh can switch them (on: all addresses, off: local and VM network only).
[ -f /etc/nginx/demo-listen.inc ] || echo 'listen 80 default_server;' | sudo tee /etc/nginx/demo-listen.inc >/dev/null
sudo tee /etc/nginx/conf.d/demo.conf >/dev/null <<NGX
server {
    include /etc/nginx/demo-listen.inc;
    server_name gov-demo;
    location / {
        proxy_pass http://${VM_IP[web]}:8080;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 60s;
    }
}
NGX
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl reload nginx

if [ ! -f "$SSH_KEY" ]; then ssh-keygen -q -t ed25519 -N "" -f "$SSH_KEY" -C "oneagent-vm-demo"; fi
log "done. Log out and back in once so the libvirt group applies, then run 10-create-vms.sh"
