#!/usr/bin/env bash
set -euo pipefail

# --- Config ---
POSTGRES_VOLUME="pg_data"
GRAFANA_VOLUME="grafana_data"
N8N_VOLUME="n8n_data"
DOCKER_NETWORK="services-net"

POSTGRES_CONTAINER="hc_postgres"
GRAFANA_CONTAINER="hc_grafana"
N8N_CONTAINER="hc_n8n"

POSTGRES_IMAGE="postgres:15"
GRAFANA_IMAGE="grafana/grafana:latest"
N8N_IMAGE="n8nio/n8n:latest"

GRAFANA_PORT=3000
N8N_PORT=5678
POSTGRES_PORT=5432
# --------------

quiet_run() { "$@" >/dev/null 2>&1 || true; }

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "Please run as root (use sudo)." >&2
    exit 1
  fi
}

install_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
    sh /tmp/get-docker.sh >/dev/null
    rm -f /tmp/get-docker.sh
    systemctl enable --now docker >/dev/null 2>&1 || true
  fi
}

gen_pw() {
  openssl rand -base64 24 | tr -d '/+=' | cut -c1-24
}

purge_old() {
  for c in "$N8N_CONTAINER" "$GRAFANA_CONTAINER" "$POSTGRES_CONTAINER"; do
    if docker ps -a --format '{{.Names}}' | grep -qx "$c"; then
      quiet_run docker rm -f "$c"
    fi
  done
  for v in "$POSTGRES_VOLUME" "$GRAFANA_VOLUME" "$N8N_VOLUME"; do
    if docker volume ls --format '{{.Name}}' | grep -qx "$v"; then
      quiet_run docker volume rm "$v"
    fi
  done
  quiet_run docker volume create "$POSTGRES_VOLUME"
  quiet_run docker volume create "$GRAFANA_VOLUME"
  quiet_run docker volume create "$N8N_VOLUME"
  if ! docker network ls --format '{{.Name}}' | grep -qx "$DOCKER_NETWORK"; then
    quiet_run docker network create "$DOCKER_NETWORK"
  fi
}

get_ipv4() {
  local ip
  for svc in "https://ifconfig.me" "https://ipinfo.io/ip" "https://icanhazip.com"; do
    ip=$(curl -4fsS --max-time 3 "$svc" 2>/dev/null | tr -d ' \r\n' || true)
    if echo "$ip" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
      echo "$ip"; return 0
    fi
  done
  ip=$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -m1 -E '^[0-9]+\.[0-9]+\.[0-9]+$' || true)
  echo "${ip:-127.0.0.1}"
}

start_containers() {
  # Postgres
  docker run -d \
    --name "$POSTGRES_CONTAINER" \
    --restart unless-stopped \
    --network "$DOCKER_NETWORK" \
    -v "${POSTGRES_VOLUME}":/var/lib/postgresql/data \
    -e POSTGRES_USER="$PGUSER" \
    -e POSTGRES_PASSWORD="$PGPASS" \
    -e POSTGRES_DB="$PGDB" \
    -p 127.0.0.1:${POSTGRES_PORT}:5432 \
    "$POSTGRES_IMAGE" >/dev/null

  docker run -d \
    --name "$GRAFANA_CONTAINER" \
    --restart unless-stopped \
    --network "$DOCKER_NETWORK" \
    -v "${GRAFANA_VOLUME}":/var/lib/grafana \
    -e GF_SECURITY_ADMIN_USER="$GRAFANA_USER" \
    -e GF_SECURITY_ADMIN_PASSWORD="$GRAFANA_PASS" \
    -p ${GRAFANA_PORT}:3000 \
    "$GRAFANA_IMAGE" >/dev/null

  docker run -d \
    --name "$N8N_CONTAINER" \
    --restart unless-stopped \
    --network "$DOCKER_NETWORK" \
    -v "${N8N_VOLUME}":/home/node/.n8n \
    -e DB_TYPE=postgresdb \
    -e DB_POSTGRESDB_HOST="$POSTGRES_CONTAINER" \
    -e DB_POSTGRESDB_PORT="5432" \
    -e DB_POSTGRESDB_DATABASE="$PGDB" \
    -e DB_POSTGRESDB_USER="$PGUSER" \
    -e DB_POSTGRESDB_PASSWORD="$PGPASS" \
    -e N8N_BASIC_AUTH_ACTIVE=true \
    -e N8N_BASIC_AUTH_USER="$N8N_USER" \
    -e N8N_BASIC_AUTH_PASSWORD="$N8N_PASS" \
    -e N8N_SECURE_COOKIE=false \
    -e N8N_PROTOCOL=http \
    -e N8N_HOST=0.0.0.0 \
    -e N8N_PORT="${N8N_PORT}" \
    -e WEBHOOK_URL="http://${IPV4}:${N8N_PORT}" \
    -e N8N_EDITOR_BASE_URL="http://${IPV4}:${N8N_PORT}" \
    -p ${N8N_PORT}:5678 \
    "$N8N_IMAGE" >/dev/null
}

# ---------- Main ----------
require_root
install_docker
purge_old

PGUSER="n8n_user"
PGDB="n8n_db"
PGPASS="${POSTGRES_PASSWORD:-$(gen_pw)}"
GRAFANA_USER="admin"
GRAFANA_PASS="${GRAFANA_ADMIN_PASSWORD:-$(gen_pw)}"
N8N_USER="n8n"
N8N_PASS="${N8N_BASIC_PASSWORD:-$(gen_pw)}"

IPV4="$(get_ipv4)"

start_containers
sleep 6

cat <<EOF
Grafana:
  URL: http://${IPV4}:${GRAFANA_PORT}/
  Username: ${GRAFANA_USER}
  Password: ${GRAFANA_PASS}

n8n:
  URL: http://${IPV4}:${N8N_PORT}/

EOF
