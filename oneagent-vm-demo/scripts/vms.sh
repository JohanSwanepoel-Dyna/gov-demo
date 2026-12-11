# VM table, sourced by the scripts that run on the EC2 host. Needs bash 4+ (Ubuntu).
# shellcheck shell=bash
NET_NAME=demo-net
NET_CIDR=192.168.150
VMS="db legacy llm api web"            # start order
declare -A VM_IP=( [web]=$NET_CIDR.11 [api]=$NET_CIDR.12 [legacy]=$NET_CIDR.13 [db]=$NET_CIDR.14 [llm]=$NET_CIDR.15 )
declare -A VM_MAC=( [web]=52:54:00:00:00:11 [api]=52:54:00:00:00:12 [legacy]=52:54:00:00:00:13 [db]=52:54:00:00:00:14 [llm]=52:54:00:00:00:15 )
declare -A VM_RAM=( [web]=1024 [api]=2048 [legacy]=1536 [db]=1536 [llm]=1024 )     # MiB
declare -A VM_CPU=( [web]=1 [api]=2 [legacy]=1 [db]=1 [llm]=1 )
declare -A VM_UNITS=( [web]="web" [api]="claims-api payment-worker" [llm]="llm-gateway" [legacy]="legacy-stub" [db]="postgresql" )
SSH_KEY="$STATE/id_ed25519"
SSH_OPTS=(-i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
vm_ssh()  { local n=$1; shift; ssh "${SSH_OPTS[@]}" "demo@${VM_IP[$n]}" "$@"; }
vm_scp()  { local n=$1 src=$2 dst=$3; scp "${SSH_OPTS[@]}" -q "$src" "demo@${VM_IP[$n]}:$dst"; }
