#!/usr/bin/env bash
# Create .env from .env.example with random secrets and the VM's IP.
#
#   ./scripts/gen-env.sh                     # direct access on the VM's main IP
#   ./scripts/gen-env.sh --ip 10.0.0.5       # direct access on a given IP
#   ./scripts/gen-env.sh --tunnel            # SSH tunnel only (127.0.0.1 + mlops.lab)
#   ./scripts/gen-env.sh --tunnel my.host    # SSH tunnel with another hostname
#   ./scripts/gen-env.sh --force             # overwrite an existing .env (NEW secrets:
#                                            #   if the lab already ran, do ./scripts/reset.sh first)
#
# To switch an existing lab between tunnel and direct mode WITHOUT new secrets,
# edit LAB_IP / LAB_HOST in .env, then: ./scripts/down.sh && ./scripts/up.sh
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${REPO_DIR}/.env"

MODE=direct IP="" HOST="" FORCE=false
while [ $# -gt 0 ]; do
  case "$1" in
    --ip)     IP="$2"; shift 2 ;;
    --host)   HOST="$2"; shift 2 ;;
    --tunnel) MODE=tunnel; if [ -n "${2:-}" ] && [ "${2#--}" = "$2" ]; then HOST="$2"; shift; fi; shift ;;
    --force)  FORCE=true; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ -f "$ENV_FILE" ] && ! $FORCE; then
  echo ".env already exists (use --force to overwrite). Nothing changed."; exit 0
fi
command -v openssl >/dev/null || { echo "openssl is required (run scripts/bootstrap-vm.sh)"; exit 1; }

if [ "$MODE" = tunnel ]; then
  IP=127.0.0.1; HOST="${HOST:-mlops.lab}"
else
  if [ -z "$IP" ]; then
    IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
    [ -n "$IP" ] || IP=$(hostname -I | awk '{print $1}')
  fi
  HOST="${HOST:-$IP}"
fi

rnd() { openssl rand -hex "$1"; }
sed -e "s|^LAB_IP=.*|LAB_IP=${IP}|" \
    -e "s|^LAB_HOST=.*|LAB_HOST=${HOST}|" \
    -e "s|^KC_ADMIN_PASSWORD=.*|KC_ADMIN_PASSWORD=$(rnd 12)|" \
    -e "s|^LAB_USER_PASSWORD=.*|LAB_USER_PASSWORD=$(rnd 8)|" \
    -e "s|^MLFLOW_CLIENT_SECRET=.*|MLFLOW_CLIENT_SECRET=$(rnd 24)|" \
    -e "s|^AIRFLOW_CLIENT_SECRET=.*|AIRFLOW_CLIENT_SECRET=$(rnd 24)|" \
    -e "s|^MLFLOW_SECRET_KEY=.*|MLFLOW_SECRET_KEY=$(rnd 32)|" \
    -e "s|^AIRFLOW_JWT_SECRET=.*|AIRFLOW_JWT_SECRET=$(rnd 32)|" \
    -e "s|^GITLAB_ROOT_PASSWORD=.*|GITLAB_ROOT_PASSWORD=$(rnd 12)|" \
    -e "s|^GITLAB_CLIENT_SECRET=.*|GITLAB_CLIENT_SECRET=$(rnd 24)|" \
    "${REPO_DIR}/.env.example" > "$ENV_FILE"
chmod 600 "$ENV_FILE"

echo "Wrote $ENV_FILE  (mode=$MODE  LAB_IP=$IP  LAB_HOST=$HOST)"
grep -E '^(KC_ADMIN_PASSWORD|LAB_USER_PASSWORD)=' "$ENV_FILE"
echo "Keep these passwords: Keycloak 'admin' / users 'labadmin' and 'mlflow-bot'."
