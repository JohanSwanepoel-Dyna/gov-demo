#!/usr/bin/env bash
# Run on the EC2 host. Creates the nested VMs from the Ubuntu 24.04 cloud image. Safe to re-run.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/vms.sh"

IMG_DIR=/var/lib/libvirt/images
BASE="$IMG_DIR/noble-base.img"
[ -f "$SSH_KEY.pub" ] || die "run 00-host-setup.sh first"
netinfo=$(sudo virsh net-info "$NET_NAME")
grep -qE '^Active:[[:space:]]+yes' <<<"$netinfo" || die "network $NET_NAME is not active: run sudo virsh net-start $NET_NAME and fix the error it prints"
PUB=$(cat "$SSH_KEY.pub")

if [ ! -f "$BASE" ]; then
  log "downloading Ubuntu 24.04 cloud image"
  sudo curl -fsSL -o "$BASE" https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
fi

hosts_lines=""
for n in $VMS; do hosts_lines="$hosts_lines  - echo '${VM_IP[$n]} vm-$n' >> /etc/hosts
"; done

for n in $VMS; do
  if sudo virsh dominfo "vm-$n" >/dev/null 2>&1; then log "vm-$n exists, skipping"; continue; fi
  netxml=$(sudo virsh net-dumpxml "$NET_NAME")
  grep -q "vm-$n" <<<"$netxml" || sudo virsh net-update "$NET_NAME" add ip-dhcp-host \
    "<host mac='${VM_MAC[$n]}' name='vm-$n' ip='${VM_IP[$n]}'/>" --live --config >/dev/null
  log "creating vm-$n (${VM_CPU[$n]} vCPU, ${VM_RAM[$n]} MiB, ${VM_IP[$n]})"
  d="$STATE/cloudinit-$n"; mkdir -p "$d"
  cat >"$d/user-data" <<UD
#cloud-config
hostname: vm-$n
manage_etc_hosts: false
users:
  - name: demo
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $PUB
runcmd:
$hosts_lines
UD
  printf 'instance-id: vm-%s\nlocal-hostname: vm-%s\n' "$n" "$n" >"$d/meta-data"
  sudo cloud-localds "$IMG_DIR/vm-$n-seed.iso" "$d/user-data" "$d/meta-data"
  sudo qemu-img create -q -f qcow2 -F qcow2 -b "$BASE" "$IMG_DIR/vm-$n.qcow2" 20G
  sudo virt-install --name "vm-$n" --memory "${VM_RAM[$n]}" --vcpus "${VM_CPU[$n]}" --cpu host-passthrough \
    --import --os-variant ubuntu24.04 --noautoconsole \
    --disk "path=$IMG_DIR/vm-$n.qcow2,format=qcow2" \
    --disk "path=$IMG_DIR/vm-$n-seed.iso,device=cdrom" \
    --network "network=$NET_NAME,mac=${VM_MAC[$n]}" >/dev/null
  sudo virsh autostart "vm-$n" >/dev/null
done

for n in $VMS; do
  log "waiting for vm-$n ssh"
  for _ in $(seq 1 60); do vm_ssh "$n" true 2>/dev/null && break; sleep 5; done
  vm_ssh "$n" true || die "vm-$n not reachable"
  vm_ssh "$n" 'cloud-init status --wait >/dev/null 2>&1 || true'
done
log "all VMs up. Next: 20-deploy-app.sh"
