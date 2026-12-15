#!/usr/bin/env bash
# Run on the EC2 host. DESTRUCTIVE: deletes all five demo VMs and their disks, the VM network, the Locust service, the
# nginx demo config, the .state folder (VM login key, generated secrets, seeded logins), and uninstalls KVM, QEMU and
# libvirt together with the cached Ubuntu image, then removes nginx, the cloned gov-demo repo and this demo folder itself,
# leaving the bare instance. Start again by copying the folder over from your laptop and running 00-host-setup.sh.
# OneAgent on this host (30-oneagent-install.sh) is uninstalled too. A downloaded OneAgent installer in your home folder is left alone. Dynatrace hosts already created in the tenant stay
# listed there as stale entries until they age out.
set -uo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

echo "This will delete: VMs ($VMS), their disks, network $NET_NAME, service demo-locust, /etc/nginx/conf.d/demo.conf, $STATE,"
echo "UNINSTALL OneAgent from this host, qemu, libvirt, virtinst and nginx, delete /var/lib/libvirt (incl. the cached Ubuntu image),"
echo "the gov-demo clone (${GOV_DEMO_DIR:-$HOME/gov-demo}) and THIS FOLDER ($ROOT). OneAgent installer files in your home folder stay."
read -r -p "Type 'delete' to continue: " ans
[ "$ans" = delete ] || die "aborted, nothing changed"

if sudo test -x /opt/dynatrace/oneagent/agent/uninstall.sh; then
  log "uninstalling OneAgent from this host"
  sudo /opt/dynatrace/oneagent/agent/uninstall.sh >/dev/null 2>&1; sudo rm -rf /opt/dynatrace /var/lib/dynatrace /var/log/dynatrace /etc/dynatrace
fi
sudo systemctl disable --now demo-locust 2>/dev/null; sudo rm -f /etc/systemd/system/demo-locust.service; sudo systemctl daemon-reload
for n in $VMS; do
  log "removing vm-$n"
  sudo virsh destroy "vm-$n" >/dev/null 2>&1
  sudo virsh undefine "vm-$n" --remove-all-storage >/dev/null 2>&1
  sudo rm -f "/var/lib/libvirt/images/vm-$n.qcow2" "/var/lib/libvirt/images/vm-$n-seed.iso"
done
log "removing network $NET_NAME"
sudo virsh net-destroy "$NET_NAME" >/dev/null 2>&1
sudo virsh net-undefine "$NET_NAME" >/dev/null 2>&1
sudo rm -f /etc/nginx/conf.d/demo.conf && sudo systemctl reload nginx 2>/dev/null
rm -rf "$STATE"
log "uninstalling KVM, QEMU and libvirt"
sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get purge -y -qq qemu-system-x86 qemu-system-common qemu-utils libvirt-daemon-system libvirt-clients libvirt-daemon virtinst cloud-image-utils >/dev/null 2>&1
sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get autoremove -y -qq >/dev/null 2>&1
sudo rm -rf /var/lib/libvirt /etc/libvirt
sudo gpasswd -d "$USER" libvirt >/dev/null 2>&1; sudo gpasswd -d "$USER" kvm >/dev/null 2>&1
log "uninstalling nginx"
sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get purge -y -qq nginx nginx-common nginx-core >/dev/null 2>&1
sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get autoremove -y -qq >/dev/null 2>&1
rm -rf "${GOV_DEMO_DIR:-$HOME/gov-demo}"
log "left: virsh $(command -v virsh >/dev/null && echo YES || echo no), nginx $(command -v nginx >/dev/null && echo YES || echo no). Removing this folder in 2 seconds."
log "Log out and in. To start again: copy oneagent-vm-demo from your laptop (see docs/ec2-guide.md) and run 00-host-setup.sh."
cd / && nohup sh -c "sleep 2; rm -rf '$ROOT'" >/dev/null 2>&1 &
exit 0
