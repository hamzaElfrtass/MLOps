#!/usr/bin/env bash
# Shared helpers, sourced by the other scripts.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${REPO_DIR}/.env"
NET=mlops

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m OK\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m !!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERR\033[0m %s\n' "$*" >&2; exit 1; }

load_env() {
  [ -f "$ENV_FILE" ] || die "No .env found. Run ./scripts/gen-env.sh first."
  set -a; . "$ENV_FILE"; set +a
  local v
  for v in LAB_IP LAB_HOST MLFLOW_PORT AIRFLOW_PORT KEYCLOAK_PORT \
           MLFLOW_VERSION AIRFLOW_VERSION AIRFLOW_PYTHON KEYCLOAK_VERSION \
           KC_ADMIN_PASSWORD LAB_USER_PASSWORD MLFLOW_CLIENT_SECRET \
           AIRFLOW_CLIENT_SECRET MLFLOW_SECRET_KEY AIRFLOW_JWT_SECRET; do
    [ -n "${!v:-}" ] || die "$v is empty in .env"
    [ "${!v}" != "change-me" ] || die "$v is still 'change-me' in .env (run ./scripts/gen-env.sh)"
  done
  SERVE_PORT="${SERVE_PORT:-5001}"
  KC_URL="http://${LAB_HOST}:${KEYCLOAK_PORT}"
  MLFLOW_URL="http://${LAB_HOST}:${MLFLOW_PORT}"
  AIRFLOW_URL="http://${LAB_HOST}:${AIRFLOW_PORT}"
  # GitLab (optional, see scripts/gitlab-up.sh)
  GITLAB_PORT="${GITLAB_PORT:-8929}"
  GITLAB_VERSION="${GITLAB_VERSION:-19.6.3-ce.0}"
  GITLAB_DAGS_PROJECT="${GITLAB_DAGS_PROJECT:-mlops/dags}"
  GITLAB_DAGS_BRANCH="${GITLAB_DAGS_BRANCH:-main}"
  GITLAB_URL="http://${LAB_HOST}:${GITLAB_PORT}"
}

# GitLab is part of the lab once gitlab-up.sh has saved Airflow's read token in .env.
gitlab_enabled() { [ -n "${GITLAB_DAGS_TOKEN:-}" ]; }

# Set KEY=VALUE in .env (replace the line, or append it).
set_env() {
  local key="$1" val="$2" tmp
  tmp=$(mktemp)
  grep -v "^${key}=" "$ENV_FILE" > "$tmp" || true
  printf '%s=%s\n' "$key" "$val" >> "$tmp"
  cat "$tmp" > "$ENV_FILE"; rm -f "$tmp"
  printf -v "$key" '%s' "$val"; export "${key?}"
}

need_root() {
  [ "$(id -u)" -eq 0 ] || die "Run as root (sudo $0). The lab uses rootful Podman."
}

is_ip() { [[ "$1" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; }

# kcadm inside the keycloak container
kc() { podman exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@"; }

# Wait until a URL answers (any HTTP code below 500), printing progress.
wait_http() {
  local url="$1" name="$2" tries="${3:-60}" code i
  printf '    waiting for %s at %s ' "$name" "$url"
  for i in $(seq "$tries"); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time 5 "$url" || true)
    if [ "$code" != "000" ] && [ "$code" -lt 500 ]; then echo; ok "$name answers ($code) after ~$((i*5))s"; return 0; fi
    printf '.'
    [ $((i % 12)) -eq 0 ] && printf ' %ss (last HTTP code: %s)\n    ' "$((i*5))" "$code"
    sleep 5
  done
  echo
  podman logs --tail 20 "${name,,}" 2>&1 | sed 's/^/    | /' || true
  die "$name did not answer at $url after $((tries*5))s. If its log above looks fine, run: podman network reload --all"
}
