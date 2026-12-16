#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

TF_DIR="$ROOT/terraform"
SSH_CONFIG="$ROOT/ssh_config"
SECRET_FILE="$ROOT/.secrets/db_password"

echo "== Voting App deployment =="

for tool in terraform ssh scp tar curl; do
    command -v "$tool" >/dev/null || {
        echo "ERROR: Missing tool: $tool"
        exit 1
    }
done

[[ -f "$SECRET_FILE" ]] || {
    echo "ERROR: Database password file missing."
    exit 1
}

[[ -f "$ROOT/votingapp.pem" ]] || {
    echo "ERROR: votingapp.pem missing."
    exit 1
}

DB_PASSWORD="$(< "$SECRET_FILE")"
[[ ${#DB_PASSWORD} -ge 32 ]] || {
    echo "ERROR: Database password is too short."
    exit 1
}

WEB_IP="$(terraform -chdir="$TF_DIR" output -raw web_public_ip)"
WORKER_IP="$(terraform -chdir="$TF_DIR" output -raw worker_private_ip)"
DATA_IP="$(terraform -chdir="$TF_DIR" output -raw data_private_ip)"

bash "$ROOT/scripts/make-ssh-config.sh"

for host in votingapp-data votingapp-worker votingapp-web; do
    echo "Checking $host..."
    ssh -F "$SSH_CONFIG" "$host" 'sudo -n true'
done

echo "== Stage 1: Configure data server =="

ssh -F "$SSH_CONFIG" votingapp-data \
    "sudo bash -s -- '$DATA_IP'" <<'REMOTE'
set -euo pipefail

DATA_IP="$1"
REDIS_CONF=/etc/redis/redis.conf
PG_CONF=/etc/postgresql/16/main/postgresql.conf
PG_HBA=/etc/postgresql/16/main/pg_hba.conf

# Redis: follow instructor configuration.
sed -i \
    -e 's/^bind .*/bind 0.0.0.0 ::1/' \
    -e 's/^protected-mode .*/protected-mode no/' \
    "$REDIS_CONF"

# PostgreSQL: follow instructor configuration.
sed -i "s/^#\?listen_addresses.*/listen_addresses = '*'/" "$PG_CONF"

# Ensure the VPC authentication rule exists exactly once.
sed -i '/10\.0\.0\.0\/16/d' "$PG_HBA"
echo 'host    all    all    10.0.0.0/16    scram-sha-256' >> "$PG_HBA"

systemctl restart redis-server
systemctl restart postgresql

systemctl is-active --quiet redis-server
systemctl is-active --quiet postgresql

echo "Data services restarted."
REMOTE

echo "== Set PostgreSQL password =="

printf "ALTER USER postgres WITH PASSWORD '%s';\n" "$DB_PASSWORD" |
    ssh -F "$SSH_CONFIG" votingapp-data \
    'sudo -u postgres psql -v ON_ERROR_STOP=1'

unset DB_PASSWORD

echo "== Data server health checks =="

REDIS_STATUS="$(ssh -F "$SSH_CONFIG" votingapp-data 'redis-cli ping')"
[[ "$REDIS_STATUS" == "PONG" ]] || {
    echo "ERROR: Redis health check failed."
    exit 1
}

ssh -F "$SSH_CONFIG" votingapp-data \
    'pg_isready -h 127.0.0.1 -p 5432 -U postgres -d postgres'

echo "Stage 1 successful: Redis and PostgreSQL are healthy."

echo "== Stage 2: Deploy worker =="

DB_PASSWORD="$(< "$SECRET_FILE")"

# Create deployment directories and service account.
ssh -F "$SSH_CONFIG" votingapp-worker 'sudo bash -s' <<'REMOTE'
set -euo pipefail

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

# Configure worker environment securely.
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

# Build worker application.
ssh -F "$SSH_CONFIG" votingapp-worker 'sudo bash -s' <<'REMOTE'
set -euo pipefail

dotnet publish /opt/votingapp/src/Worker.csproj \
    --configuration Release \
    --output /opt/votingapp/worker

chown -R worker:worker /opt/votingapp/worker
REMOTE

# Install systemd unit.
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
systemctl status worker --no-pager
REMOTE

echo "Stage 2 successful: Worker deployed."

echo "== Stage 3: Deploy Vote and Result =="

DB_PASSWORD="$(< "$SECRET_FILE")"

# Create service users and directories.
ssh -F "$SSH_CONFIG" votingapp-web 'sudo bash -s' <<'REMOTE'
set -euo pipefail

id vote >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin vote
id result >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin result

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

apt-get update
apt-get install -y python3-venv

python3 -m venv /opt/votingapp/vote/venv
/opt/votingapp/vote/venv/bin/pip install -r /opt/votingapp/vote/requirements.txt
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

install -o root -g root -m 644 /tmp/vote.service /etc/systemd/system/vote.service
install -o root -g root -m 644 /tmp/result.service /etc/systemd/system/result.service
rm -f /tmp/vote.service /tmp/result.service

systemctl daemon-reload
systemctl enable vote result
systemctl restart vote result

systemctl is-active --quiet vote
systemctl is-active --quiet result
REMOTE

echo "Stage 3 successful: Vote and Result deployed."
