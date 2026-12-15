#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY="$ROOT/votingapp.pem"
CONFIG="$ROOT/ssh_config"

if [[ ! -f "$KEY" ]]; then
    echo "ERROR: votingapp.pem not found. Run Terraform apply first."
    exit 1
fi

chmod 600 "$KEY"

WEB_IP=$(terraform -chdir="$ROOT/terraform" output -raw web_public_ip)
WORKER_IP=$(terraform -chdir="$ROOT/terraform" output -raw worker_private_ip)
DATA_IP=$(terraform -chdir="$ROOT/terraform" output -raw data_private_ip)

cat > "$CONFIG" <<CONFIG
Host votingapp-web
    HostName $WEB_IP
    User ec2-user
    IdentityFile $KEY
    IdentitiesOnly yes

Host votingapp-worker
    HostName $WORKER_IP
    User ec2-user
    IdentityFile $KEY
    IdentitiesOnly yes
    ProxyJump votingapp-web

Host votingapp-data
    HostName $DATA_IP
    User ec2-user
    IdentityFile $KEY
    IdentitiesOnly yes
    ProxyJump votingapp-web
CONFIG

chmod 600 "$CONFIG"
echo "SSH configuration created: $CONFIG"
