#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

TF_DIR="$ROOT/terraform"
SSH_CONFIG="$ROOT/ssh_config"
SECRET_FILE="$ROOT/.secrets/db_password"

trap 'echo "ERROR: Deployment failed near line $LINENO." >&2' ERR

echo "== Voting App deployment =="

# Required local tools
for tool in terraform ssh scp tar curl openssl; do
    command -v "$tool" >/dev/null || {
        echo "ERROR: Missing tool: $tool"
        exit 1
    }
done

# Create and protect the database password.
mkdir -p "$ROOT/.secrets"
chmod 700 "$ROOT/.secrets"

if [[ ! -f "$SECRET_FILE" ]]; then
    echo "Generating database password..."
    openssl rand -hex 32 > "$SECRET_FILE"
fi

chmod 600 "$SECRET_FILE"

DB_PASSWORD="$(< "$SECRET_FILE")"

[[ "$DB_PASSWORD" =~ ^[a-fA-F0-9]{64}$ ]] || {
    echo "ERROR: Database password must be a 64-character hexadecimal value."
    exit 1
}

[[ -f "$ROOT/votingapp.pem" ]] || {
    echo "ERROR: votingapp.pem missing."
    exit 1
}

# Get addresses from Terraform.
WEB_IP="$(terraform -chdir="$TF_DIR" output -raw web_public_ip)"
WORKER_IP="$(terraform -chdir="$TF_DIR" output -raw worker_private_ip)"
DATA_IP="$(terraform -chdir="$TF_DIR" output -raw data_private_ip)"

# Generate the project's SSH configuration.
bash "$ROOT/scripts/make-ssh-config.sh"

# Wait for SSH and first boot to finish.
for host in votingapp-data votingapp-worker votingapp-web; do
    echo "Checking $host..."
    ssh -F "$SSH_CONFIG" "$host" 'sudo -n true'
    ssh -F "$SSH_CONFIG" "$host" \
        'sudo cloud-init status --wait >/dev/null 2>&1 || true'
done

# ==================== STAGE 1: DATA ====================

echo "== Stage 1: Configure data server =="

ssh -F "$SSH_CONFIG" votingapp-data \
    "sudo bash -s -- '$DATA_IP'" <<'REMOTE'
set -euo pipefail

DATA_IP="$1"

# Install Redis and PostgreSQL.
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    redis-server postgresql

# Configure Redis to accept connections from the VPC.
sed -i \
    -e "s/^bind .*/bind 127.0.0.1 $DATA_IP/" \
    -e 's/^protected-mode .*/protected-mode no/' \
    /etc/redis/redis.conf

# Configure PostgreSQL.
PG_DIR=/etc/postgresql/16/main

sed -i \
    "s/^#\?listen_addresses.*/listen_addresses = 'localhost,$DATA_IP'/" \
    "$PG_DIR/postgresql.conf"

# Allow connections from the project VPC.
sed -i '/10\.0\.0\.0\/16/d' "$PG_DIR/pg_hba.conf"
echo 'host all all 10.0.0.0/16 scram-sha-256' \
    >> "$PG_DIR/pg_hba.conf"

systemctl restart redis-server
systemctl restart postgresql

systemctl is-active --quiet redis-server
systemctl is-active --quiet postgresql

echo "Redis and PostgreSQL configured."
REMOTE

# Set PostgreSQL password through stdin.
printf "ALTER USER postgres WITH PASSWORD '%s';\n" "$DB_PASSWORD" |
    ssh -F "$SSH_CONFIG" votingapp-data \
    'sudo -u postgres psql -v ON_ERROR_STOP=1'

# Check data services.
ssh -F "$SSH_CONFIG" votingapp-data \
    'redis-cli ping | grep -q PONG'

ssh -F "$SSH_CONFIG" votingapp-data \
    'pg_isready -h 127.0.0.1 -p 5432 -U postgres -d postgres'

echo "Stage 1 successful: Data server healthy."

# ==================== STAGE 2: WORKER ====================

echo "== Stage 2: Deploy worker =="

DB_PASSWORD="$(< "$SECRET_FILE")"

ssh -F "$SSH_CONFIG" votingapp-worker 'sudo bash -s' <<'REMOTE'
set -euo pipefail

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dotnet-sdk-10.0

id worker >/dev/null 2>&1 || \
    useradd --system --no-create-home --shell /usr/sbin/nologin worker

install -d -o root -g root -m 755 /opt/votingapp
install -d -o root -g root -m 755 /opt/votingapp/src
install -d -o worker -g worker -m 755 /opt/votingapp/worker
install -d -o root -g root -m 755 /etc/votingapp
REMOTE

# Transfer worker source.
tar -C "$ROOT/worker" -czf - . |
    ssh -F "$SSH_CONFIG" votingapp-worker \
    'sudo tar -xzf - -C /opt/votingapp/src'

# Configure worker environment.
printf '%s\n' \
    "DB_HOST=$DATA_IP" \
    "DB_USERNAME=postgres" \
    "DB_PASSWORD=$DB_PASSWORD" \
    "DB_NAME=postgres" \
    "REDIS_HOST=$DATA_IP" \
    "VOTING_MODE=every-click" |
    ssh -F "$SSH_CONFIG" votingapp-worker \
    'sudo install -o root -g root -m 600 /dev/stdin /etc/votingapp/worker.env'

unset DB_PASSWORD

# Build worker.
ssh -F "$SSH_CONFIG" votingapp-worker 'sudo bash -s' <<'REMOTE'
set -euo pipefail

dotnet publish /opt/votingapp/src/Worker.csproj \
    --configuration Release \
    --output /opt/votingapp/worker

chown -R worker:worker /opt/votingapp/worker
REMOTE

# Install worker systemd unit.
scp -F "$SSH_CONFIG" "$ROOT/systemd/worker.service" \
    votingapp-worker:/tmp/worker.service

ssh -F "$SSH_CONFIG" votingapp-worker 'sudo bash -s' <<'REMOTE'
set -euo pipefail

install -o root -g root -m 644 \
    /tmp/worker.service /etc/systemd/system/worker.service

rm -f /tmp/worker.service

systemctl daemon-reload
systemctl enable worker
systemctl restart worker

systemctl is-active --quiet worker
REMOTE

echo "Stage 2 successful: Worker deployed."

# ==================== STAGE 3: WEB ====================

echo "== Stage 3: Deploy Vote and Result =="

DB_PASSWORD="$(< "$SECRET_FILE")"

# Install runtimes and create service users.
ssh -F "$SSH_CONFIG" votingapp-web 'sudo bash -s' <<'REMOTE'
set -euo pipefail

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    python3-venv python3-pip nodejs npm

id vote >/dev/null 2>&1 || \
    useradd --system --no-create-home --shell /usr/sbin/nologin vote

id result >/dev/null 2>&1 || \
    useradd --system --no-create-home --shell /usr/sbin/nologin result

install -d -o vote -g vote -m 755 /opt/votingapp/vote
install -d -o result -g result -m 755 /opt/votingapp/result
install -d -o root -g root -m 755 /etc/votingapp
REMOTE

# Transfer Vote source.
tar -C "$ROOT/vote" -czf - . |
    ssh -F "$SSH_CONFIG" votingapp-web \
    'sudo tar -xzf - -C /opt/votingapp/vote'

# Install Vote dependencies.
ssh -F "$SSH_CONFIG" votingapp-web 'sudo bash -s' <<'REMOTE'
set -euo pipefail

python3 -m venv /opt/votingapp/vote/venv

/opt/votingapp/vote/venv/bin/pip install \
    -r /opt/votingapp/vote/requirements.txt

chown -R vote:vote /opt/votingapp/vote
REMOTE

# Transfer Result source.
tar -C "$ROOT/result" -czf - . |
    ssh -F "$SSH_CONFIG" votingapp-web \
    'sudo tar -xzf - -C /opt/votingapp/result'

# Install Result dependencies.
ssh -F "$SSH_CONFIG" votingapp-web 'sudo bash -s' <<'REMOTE'
set -euo pipefail

cd /opt/votingapp/result
npm ci --omit=dev

chown -R result:result /opt/votingapp/result
REMOTE

# Configure Vote environment.
printf '%s\n' \
    "OPTION_A=Cats" \
    "OPTION_B=Dogs" \
    "VOTING_MODE=every-click" \
    "REDIS_HOST=$DATA_IP" \
    "REDIS_PORT=6379" |
    ssh -F "$SSH_CONFIG" votingapp-web \
    'sudo install -o root -g root -m 600 /dev/stdin /etc/votingapp/vote.env'

# Configure Result environment.
printf '%s\n' \
    "PORT=8080" \
    "PG_HOST=$DATA_IP" \
    "PG_PORT=5432" \
    "PG_USER=postgres" \
    "PG_PASSWORD=$DB_PASSWORD" \
    "PG_DATABASE=postgres" |
    ssh -F "$SSH_CONFIG" votingapp-web \
    'sudo install -o root -g root -m 600 /dev/stdin /etc/votingapp/result.env'

unset DB_PASSWORD

# Install and start services.
scp -F "$SSH_CONFIG" \
    "$ROOT/systemd/vote.service" \
    "$ROOT/systemd/result.service" \
    votingapp-web:/tmp/

ssh -F "$SSH_CONFIG" votingapp-web 'sudo bash -s' <<'REMOTE'
set -euo pipefail

install -o root -g root -m 644 \
    /tmp/vote.service /etc/systemd/system/vote.service

install -o root -g root -m 644 \
    /tmp/result.service /etc/systemd/system/result.service

rm -f /tmp/vote.service /tmp/result.service

systemctl daemon-reload
systemctl enable vote result
systemctl restart vote result

systemctl is-active --quiet vote
systemctl is-active --quiet result
REMOTE

echo "Stage 3 successful: Vote and Result deployed."

# ==================== FINAL HEALTH CHECKS ====================

echo "== Final health checks =="

ssh -F "$SSH_CONFIG" votingapp-worker \
    'sudo systemctl is-active worker'

ssh -F "$SSH_CONFIG" votingapp-web \
    'sudo systemctl is-active vote result'

ssh -F "$SSH_CONFIG" votingapp-web \
    'curl -fsS -o /dev/null http://localhost:80'

ssh -F "$SSH_CONFIG" votingapp-web \
    'curl -fsS -o /dev/null http://localhost:8080'

curl -fsS -o /dev/null --max-time 10 "http://$WEB_IP"
curl -fsS -o /dev/null --max-time 10 "http://$WEB_IP:8080"

echo
echo "======================================"
echo "DEPLOYMENT SUCCESSFUL"
echo "Vote:   http://$WEB_IP"
echo "Result: http://$WEB_IP:8080"
echo "======================================"
