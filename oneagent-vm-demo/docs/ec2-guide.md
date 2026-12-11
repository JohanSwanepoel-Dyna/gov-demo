# Launching the EC2 instance

Region: us-east-1.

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

## 4. Copy the scripts and run steps 1 to 3

LAPTOP lines run on your Mac, HOST lines on the instance. Replace `~/.ssh/your-key.pem` with your key file and `<public-ip>` with the instance IP.

```
# LAPTOP
scp -i ~/.ssh/your-key.pem -r ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo ubuntu@<public-ip>:/home/ubuntu/
ssh -i ~/.ssh/your-key.pem ubuntu@<public-ip>

# HOST
ls /dev/kvm
/home/ubuntu/oneagent-vm-demo/scripts/00-host-setup.sh
exit

# LAPTOP
ssh -i ~/.ssh/your-key.pem ubuntu@<public-ip>

# HOST
/home/ubuntu/oneagent-vm-demo/scripts/10-create-vms.sh
/home/ubuntu/oneagent-vm-demo/scripts/20-deploy-app.sh
curl -s localhost/healthz
```

The OneAgent steps are in the README.

## 5. Access switch (LAPTOP)

```
cp ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/config.env.example ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/config.env
# edit ~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/config.env: set SSH_HOST=ubuntu@<public-ip> and SSH_KEY_FILE=~/.ssh/your-key.pem
~/Development/MCP-Sprint/gov_app/oneagent-vm-demo/scripts/access.sh status
```
