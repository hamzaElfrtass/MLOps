#!/usr/bin/env bash
# Start (or finish starting) the whole lab. Safe to re-run: existing
# containers are kept, Keycloak config is re-applied.
#   sudo ./scripts/up.sh
. "$(dirname "$0")/lib.sh"
need_root
load_env
cd "$REPO_DIR"

# ---------------------------------------------------------------- network
podman network exists "$NET" || { log "Creating network $NET"; podman network create "$NET" >/dev/null; }

# ---------------------------------------------------------------- firewall
if [ "${OPEN_FIREWALL:-false}" = true ]; then
  "$REPO_DIR/scripts/open-firewall.sh"
fi

# ---------------------------------------------------------------- keycloak
# In tunnel/DNS mode LAB_HOST is a name: give Keycloak that name on the
# podman network, so MLflow/Airflow reach http://LAB_HOST:KEYCLOAK_PORT
# directly (same URL the browser uses).
KC_ALIAS=()
is_ip "$LAB_HOST" || KC_ALIAS=(--network-alias "$LAB_HOST")

if ! podman container exists keycloak; then
  log "Starting Keycloak ${KEYCLOAK_VERSION} (first start: 30-90 s)"
  podman run -d --name keycloak --network "$NET" "${KC_ALIAS[@]}" \
    -p "${LAB_IP}:${KEYCLOAK_PORT}:${KEYCLOAK_PORT}" \
    -v keycloak-data:/opt/keycloak/data:Z,U \
    -e KC_HTTP_PORT="${KEYCLOAK_PORT}" \
    -e KC_BOOTSTRAP_ADMIN_USERNAME=admin \
    -e KC_BOOTSTRAP_ADMIN_PASSWORD="${KC_ADMIN_PASSWORD}" \
    -e KC_HOSTNAME="${KC_URL}" \
    -e KC_HOSTNAME_BACKCHANNEL_DYNAMIC=true \
    --restart unless-stopped \
    "quay.io/keycloak/keycloak:${KEYCLOAK_VERSION}" start-dev >/dev/null
else
  podman start keycloak >/dev/null
fi
wait_http "http://${LAB_IP}:${KEYCLOAK_PORT}/realms/master" Keycloak

# ---------------------------------------------------------------- realm
log "Configuring realm 'mlops' (groups, clients, users)"
"$REPO_DIR/scripts/keycloak-setup.sh"

# ---------------------------------------------------------------- mlflow
log "Building MLflow image"
podman build --network host -q \
  --build-arg MLFLOW_VERSION="${MLFLOW_VERSION}" \
  -t "localhost/mlflow-oidc:${MLFLOW_VERSION}" containers/mlflow >/dev/null

if ! podman container exists mlflow; then
  log "Starting MLflow ${MLFLOW_VERSION}"
  podman run -d --name mlflow --network "$NET" \
    -p "${LAB_IP}:${MLFLOW_PORT}:5000" \
    -v mlflow-data:/mlflow:Z \
    -e OIDC_DISCOVERY_URL="${KC_URL}/realms/mlops/.well-known/openid-configuration" \
    -e OIDC_CLIENT_ID=mlflow -e OIDC_CLIENT_SECRET="${MLFLOW_CLIENT_SECRET}" \
    -e OIDC_REDIRECT_URI="${MLFLOW_URL}/callback" \
    -e OIDC_SCOPE="openid profile email" -e OIDC_GROUPS_ATTRIBUTE=groups \
    -e OIDC_GROUP_NAME=mlflow -e OIDC_ADMIN_GROUP_NAME=mlflow-admin \
    -e OIDC_PROVIDER_DISPLAY_NAME="Login with Keycloak" \
    -e OIDC_USERS_DB_URI=sqlite:////mlflow/auth.db \
    -e SECRET_KEY="${MLFLOW_SECRET_KEY}" \
    --restart unless-stopped \
    "localhost/mlflow-oidc:${MLFLOW_VERSION}" \
    mlflow server --app-name oidc-auth --host 0.0.0.0 --port 5000 \
      --backend-store-uri sqlite:////mlflow/mlflow.db \
      --artifacts-destination /mlflow/artifacts \
      --allowed-hosts "localhost:*,127.0.0.1:*,mlflow:*,mlflow,${LAB_HOST}:*,${LAB_IP}:*" \
      --cors-allowed-origins "${MLFLOW_URL},http://${LAB_IP}:${MLFLOW_PORT}" >/dev/null
else
  podman start mlflow >/dev/null
fi
wait_http "http://${LAB_IP}:${MLFLOW_PORT}/" MLflow

# ---------------------------------------------------------------- bot token
if [ -z "${MLFLOW_BOT_TOKEN:-}" ]; then
  cat <<MSG

──────────────────────────────────────────────────────────────────────
 Keycloak and MLflow are up. One manual step before Airflow:

 1. In a PRIVATE browser window open:
      ${MLFLOW_URL}/oidc/ui/users/mlflow-bot@lab.local/tokens
    and log in as  mlflow-bot  /  ${LAB_USER_PASSWORD}
 2. Click "Create token" and copy it.
 3. On the VM:   sudo ./scripts/set-bot-token.sh '<token>'
    (it saves the token in .env and runs up.sh again)
──────────────────────────────────────────────────────────────────────
MSG
  exit 0
fi

code=$(curl -s -o /dev/null -w '%{http_code}' -u "mlflow-bot@lab.local:${MLFLOW_BOT_TOKEN}" \
  "http://${LAB_IP}:${MLFLOW_PORT}/api/2.0/mlflow/experiments/search?max_results=1")
[ "$code" = 200 ] || die "MLFLOW_BOT_TOKEN rejected by MLflow (HTTP $code). Create a new one (README step 4)."
ok "MLflow bot token works"

# ---------------------------------------------------------------- gitlab (optional)
# Enabled by ./scripts/gitlab-up.sh (it saves GITLAB_DAGS_TOKEN in .env).
AF_GIT=()
if gitlab_enabled; then
  "$REPO_DIR/scripts/gitlab-up.sh" --no-airflow
  load_env
  # Airflow reads dags/ from the GitLab repo (a new commit = a new bundle version)
  AF_GIT=(
    -e AIRFLOW__DAG_PROCESSOR__DAG_BUNDLE_CONFIG_LIST="[{\"name\":\"gitlab\",\"classpath\":\"airflow.providers.git.bundles.git.GitDagBundle\",\"kwargs\":{\"git_conn_id\":\"gitlab_dags\",\"tracking_ref\":\"${GITLAB_DAGS_BRANCH}\",\"subdir\":\"dags\",\"refresh_interval\":30}}]"
    -e AIRFLOW_CONN_GITLAB_DAGS="{\"conn_type\":\"git\",\"host\":\"http://gitlab:${GITLAB_PORT}/${GITLAB_DAGS_PROJECT}.git\",\"login\":\"airflow\",\"password\":\"${GITLAB_DAGS_TOKEN}\"}"
    -e GITLAB_DAGS_WEB_URL="${GITLAB_URL}/${GITLAB_DAGS_PROJECT}"
  )
fi

# ---------------------------------------------------------------- airflow
log "Building Airflow image"
podman build --network host -q \
  --build-arg AIRFLOW_VERSION="${AIRFLOW_VERSION}" \
  --build-arg AIRFLOW_PYTHON="${AIRFLOW_PYTHON}" \
  --build-arg MLFLOW_VERSION="${MLFLOW_VERSION}" \
  -t "localhost/airflow-mlflow:${AIRFLOW_VERSION}" containers/airflow >/dev/null
chmod 755 "$REPO_DIR/dags"; chmod 644 "$REPO_DIR"/dags/*.py

if ! podman container exists airflow; then
  log "Starting Airflow ${AIRFLOW_VERSION}"
  # 'airflow standalone' forces the built-in login, so each component is started by hand.
  podman run -d --name airflow --network "$NET" \
    -p "${LAB_IP}:${AIRFLOW_PORT}:8080" \
    -v airflow-home:/opt/airflow:Z \
    -v "$REPO_DIR/dags":/opt/airflow/dags:Z \
    -e AIRFLOW__CORE__LOAD_EXAMPLES=False \
    -e AIRFLOW__CORE__EXECUTOR=LocalExecutor \
    -e AIRFLOW__DAG_PROCESSOR__REFRESH_INTERVAL=30 \
    -e AIRFLOW__API__BASE_URL="${AIRFLOW_URL}" \
    -e AIRFLOW__API_AUTH__JWT_SECRET="${AIRFLOW_JWT_SECRET}" \
    -e AIRFLOW__CORE__EXECUTION_API_SERVER_URL="http://localhost:8080/execution/" \
    -e AIRFLOW__CORE__AUTH_MANAGER=airflow.providers.keycloak.auth_manager.keycloak_auth_manager.KeycloakAuthManager \
    -e AIRFLOW__KEYCLOAK_AUTH_MANAGER__CLIENT_ID=airflow \
    -e AIRFLOW__KEYCLOAK_AUTH_MANAGER__CLIENT_SECRET="${AIRFLOW_CLIENT_SECRET}" \
    -e AIRFLOW__KEYCLOAK_AUTH_MANAGER__REALM=mlops \
    -e AIRFLOW__KEYCLOAK_AUTH_MANAGER__SERVER_URL="${KC_URL}" \
    -e MLFLOW_TRACKING_URI=http://mlflow:5000 \
    -e MLFLOW_TRACKING_USERNAME=mlflow-bot@lab.local \
    -e MLFLOW_TRACKING_PASSWORD="${MLFLOW_BOT_TOKEN}" \
    "${AF_GIT[@]}" \
    --restart unless-stopped \
    "localhost/airflow-mlflow:${AIRFLOW_VERSION}" \
    bash -c 'airflow db migrate && { airflow scheduler & airflow dag-processor & airflow triggerer & exec airflow api-server --port 8080; }' >/dev/null
else
  podman start airflow >/dev/null
fi
wait_http "http://${LAB_IP}:${AIRFLOW_PORT}/api/v2/monitor/health" Airflow 72

"$REPO_DIR/scripts/airflow-roles.sh"

# GitLab Runner: restarted if it was set up once (./scripts/gitlab-runner.sh)
if gitlab_enabled && podman volume exists gitlab-runner-config; then
  "$REPO_DIR/scripts/gitlab-runner.sh"
fi

cat <<MSG

──────────────────────────────────────────────────────────────────────
 Lab is up.
   MLflow          ${MLFLOW_URL}
   Airflow         ${AIRFLOW_URL}
   Keycloak admin  ${KC_URL}/admin      (admin / KC_ADMIN_PASSWORD in .env)
$(gitlab_enabled && echo "   GitLab          ${GITLAB_URL}   (DAGs: ${GITLAB_URL}/${GITLAB_DAGS_PROJECT})")
   SSO user        labadmin / ${LAB_USER_PASSWORD}
 Check: sudo ./scripts/status.sh
──────────────────────────────────────────────────────────────────────
MSG
