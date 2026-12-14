#!/usr/bin/env bash
# Add GitLab CE to the lab: Keycloak SSO, a 'mlops/dags' repository seeded with dags/,
# and Airflow reading its DAGs from that repository (GitDagBundle).
#   sudo ./scripts/gitlab-up.sh               # first time (or to repair): ~5-10 min
#   sudo ./scripts/gitlab-up.sh --no-airflow  # used by up.sh: GitLab only, Airflow untouched
# Safe to re-run: existing container, repo, users and tokens are kept.
. "$(dirname "$0")/lib.sh"
need_root
load_env
cd "$REPO_DIR"
NO_AIRFLOW=false
[ "${1:-}" = --no-airflow ] && NO_AIRFLOW=true

rnd() { openssl rand -hex "$1"; }
# tiny JSON readers (no jq/python needed on the VM)
jstr() { grep -o "\"$1\":\"[^\"]*\"" | head -1 | cut -d'"' -f4; }
jnum() { grep -o "\"$1\":[0-9]*" | head -1 | cut -d: -f2; }
urlenc() { printf '%s' "$1" | sed 's|/|%2F|g'; }

# ---------------------------------------------------------------- .env
for kv in GITLAB_ROOT_PASSWORD:12 GITLAB_CLIENT_SECRET:24; do
  k=${kv%%:*}
  if [ -z "${!k:-}" ] || [ "${!k}" = change-me ]; then set_env "$k" "$(rnd "${kv#*:}")"; ok "$k generated in .env"; fi
done
for k in GITLAB_VERSION GITLAB_PORT GITLAB_DAGS_PROJECT GITLAB_DAGS_BRANCH; do
  grep -q "^$k=" "$ENV_FILE" || set_env "$k" "${!k}"
done
GROUP="${GITLAB_DAGS_PROJECT%%/*}"; PROJ="${GITLAB_DAGS_PROJECT#*/}"
API="http://${LAB_IP}:${GITLAB_PORT}/api/v4"

# ---------------------------------------------------------------- keycloak client
podman container exists keycloak || die "Keycloak is not running: run ./scripts/up.sh first"
if ! $NO_AIRFLOW; then
  podman start keycloak >/dev/null
  wait_http "http://${LAB_IP}:${KEYCLOAK_PORT}/realms/master" Keycloak
  log "Keycloak: OIDC client 'gitlab'"
  "$REPO_DIR/scripts/keycloak-setup.sh"
fi

# ---------------------------------------------------------------- gitlab container
# Ruby config read by the image at each start (no file to edit in the volume).
# Memory savers: no Puma cluster, smaller Sidekiq, no Prometheus stack.
# OIDC: Keycloak is plain HTTP in the lab, and OIDC discovery would force HTTPS,
# so the endpoints are listed by hand (with HTTPS in prod, discovery: true is enough).
GITLAB_OMNIBUS_CONFIG=$(cat <<RUBY
external_url '${GITLAB_URL}'
gitlab_rails['initial_root_password'] = '${GITLAB_ROOT_PASSWORD}'
gitlab_rails['usage_ping_enabled'] = false
gitlab_rails['gitlab_signup_enabled'] = false
puma['worker_processes'] = 0
sidekiq['concurrency'] = 10
prometheus_monitoring['enable'] = false
gitlab_kas['enable'] = false
gitlab_rails['omniauth_allow_single_sign_on'] = ['openid_connect']
gitlab_rails['omniauth_block_auto_created_users'] = false
gitlab_rails['omniauth_auto_link_user'] = ['openid_connect']
gitlab_rails['omniauth_providers'] = [{
  name: 'openid_connect', label: 'Keycloak',
  args: {
    name: 'openid_connect', scope: ['openid', 'profile', 'email'],
    response_type: 'code', issuer: '${KC_URL}/realms/mlops', discovery: false,
    client_auth_method: 'basic', uid_field: 'preferred_username', pkce: true,
    client_options: {
      identifier: 'gitlab', secret: '${GITLAB_CLIENT_SECRET}',
      scheme: 'http', host: '${LAB_HOST}', port: ${KEYCLOAK_PORT},
      authorization_endpoint: '/realms/mlops/protocol/openid-connect/auth',
      token_endpoint: '/realms/mlops/protocol/openid-connect/token',
      userinfo_endpoint: '/realms/mlops/protocol/openid-connect/userinfo',
      jwks_uri: '${KC_URL}/realms/mlops/protocol/openid-connect/certs',
      end_session_endpoint: '/realms/mlops/protocol/openid-connect/logout',
      redirect_uri: '${GITLAB_URL}/users/auth/openid_connect/callback'
    }
  }
}]
RUBY
)

# Same trick as up.sh: in tunnel/DNS mode LAB_HOST is Keycloak's alias on the podman network.
if ! podman container exists gitlab; then
  log "Starting GitLab CE ${GITLAB_VERSION} (first start: 3-6 min, ~4 GB RAM)"
  podman run -d --name gitlab --hostname gitlab --network "$NET" \
    -p "${LAB_IP}:${GITLAB_PORT}:${GITLAB_PORT}" \
    --shm-size 256m \
    -v gitlab-config:/etc/gitlab:Z \
    -v gitlab-logs:/var/log/gitlab:Z \
    -v gitlab-data:/var/opt/gitlab:Z \
    -e GITLAB_OMNIBUS_CONFIG="$GITLAB_OMNIBUS_CONFIG" \
    --restart unless-stopped \
    "docker.io/gitlab/gitlab-ce:${GITLAB_VERSION}" >/dev/null
else
  podman start gitlab >/dev/null
fi
wait_http "http://${LAB_IP}:${GITLAB_PORT}/users/sign_in" GitLab 144

# Gitlab answers before its API is fully usable: wait for /api/v4/version (401 = API up).
for _ in $(seq 60); do
  c=$(curl -s -o /dev/null -w '%{http_code}' "$API/version" || true)
  [ "$c" = 401 ] || [ "$c" = 200 ] && break; sleep 5
done

# ---------------------------------------------------------------- admin token
api() { curl -sS -f -H "PRIVATE-TOKEN: ${GITLAB_ADMIN_TOKEN}" "$API/$1" "${@:2}"; }
if [ -z "${GITLAB_ADMIN_TOKEN:-}" ] || ! api user >/dev/null 2>&1; then
  log "Creating the root API token (gitlab-rails runner, ~1 min)"
  T="glpat-$(rnd 16)"
  podman exec gitlab gitlab-rails runner "
    u = User.find_by_username('root')
    t = u.personal_access_tokens.create!(name: 'lab-admin-' + Time.now.to_i.to_s,
          scopes: [:api, :read_repository, :write_repository], expires_at: 364.days.from_now)
    t.set_token('${T}'); t.save!" || die "Could not create the root token (podman logs gitlab)"
  set_env GITLAB_ADMIN_TOKEN "$T"
  api user >/dev/null || die "The new root token is rejected by the API"
  ok "Root API token saved in .env (GITLAB_ADMIN_TOKEN)"
fi

# ---------------------------------------------------------------- group + project
GID=$(api "groups/$(urlenc "$GROUP")" 2>/dev/null | jnum id || true)
if [ -z "$GID" ]; then
  GID=$(api groups -X POST -d name="$GROUP" -d path="$GROUP" -d visibility=private | jnum id)
  ok "Group $GROUP created"
fi
PID=$(api "projects/$(urlenc "$GITLAB_DAGS_PROJECT")" 2>/dev/null | jnum id || true)
if [ -z "$PID" ]; then
  PID=$(api projects -X POST -d name="$PROJ" -d path="$PROJ" -d namespace_id="$GID" \
          -d visibility=private -d default_branch="$GITLAB_DAGS_BRANCH" | jnum id)
  ok "Project $GITLAB_DAGS_PROJECT created"
fi

# Seed the repository with dags/ + gitlab/dags-repo/ (only if it is still empty).
if [ "$(api "projects/$PID/repository/branches" | tr -d '[:space:]')" = "[]" ]; then
  log "Pushing dags/ to ${GITLAB_URL}/${GITLAB_DAGS_PROJECT}"
  W=$(mktemp -d)
  cp -r "$REPO_DIR/gitlab/dags-repo/." "$W/"
  mkdir -p "$W/dags"; cp "$REPO_DIR"/dags/*.py "$W/dags/"
  git -C "$W" init -q -b "$GITLAB_DAGS_BRANCH"
  git -C "$W" add -A
  git -C "$W" -c user.name=lab-setup -c user.email=root@lab.local commit -q -m "Initial DAGs from the MLOps lab"
  git -C "$W" push -q "http://root:${GITLAB_ADMIN_TOKEN}@${LAB_IP}:${GITLAB_PORT}/${GITLAB_DAGS_PROJECT}.git" "$GITLAB_DAGS_BRANCH" \
    || die "git push to GitLab failed"
  rm -rf "$W"
  ok "Repository seeded"
fi

# ---------------------------------------------------------------- labadmin (SSO, admin)
# Pre-created with its Keycloak identity: the first SSO login lands on this admin account.
UIDL=$(api "users?username=labadmin" | jnum id || true)
if [ -z "$UIDL" ]; then
  UIDL=$(api users -X POST -d username=labadmin -d name=labadmin -d email=labadmin@lab.local \
           -d admin=true -d skip_confirmation=true -d force_random_password=true \
           -d provider=openid_connect -d extern_uid=labadmin | jnum id)
  ok "GitLab user labadmin created (admin, linked to Keycloak)"
fi
api "groups/$GID/members/$UIDL" >/dev/null 2>&1 \
  || api "groups/$GID/members" -X POST -d user_id="$UIDL" -d access_level=50 >/dev/null

# ---------------------------------------------------------------- airflow read token
REPO_INTERNAL="http://gitlab:${GITLAB_PORT}/${GITLAB_DAGS_PROJECT}.git"
token_ok() { [ -n "${GITLAB_DAGS_TOKEN:-}" ] && \
  GIT_TERMINAL_PROMPT=0 git ls-remote -q "http://airflow:${GITLAB_DAGS_TOKEN}@${LAB_IP}:${GITLAB_PORT}/${GITLAB_DAGS_PROJECT}.git" >/dev/null 2>&1; }
if ! token_ok; then
  log "Creating the project access token for Airflow (read_repository)"
  T=$(api "projects/$PID/access_tokens" -X POST -d name=airflow-dags -d 'scopes[]=read_repository' \
        -d access_level=20 -d expires_at="$(date -d '+364 days' +%F)" | jstr token)
  [ -n "$T" ] || die "Could not create the project access token"
  set_env GITLAB_DAGS_TOKEN "$T"
  token_ok || die "Airflow's GitLab token cannot read the repository"
  ok "Airflow token saved in .env (GITLAB_DAGS_TOKEN)"
fi

$NO_AIRFLOW && exit 0

# ---------------------------------------------------------------- airflow
if podman container exists airflow && \
   ! podman inspect airflow --format '{{range .Config.Env}}{{println .}}{{end}}' | grep -q '^AIRFLOW_CONN_GITLAB_DAGS='; then
  log "Recreating Airflow so it reads its DAGs from GitLab (data kept)"
  podman rm -f airflow >/dev/null
fi

cat <<MSG

──────────────────────────────────────────────────────────────────────
 GitLab is up:  ${GITLAB_URL}
   SSO    : "Keycloak" button -> labadmin / LAB_USER_PASSWORD (GitLab admin)
   root   : root / ${GITLAB_ROOT_PASSWORD}
   DAGs   : ${GITLAB_URL}/${GITLAB_DAGS_PROJECT}  (branch ${GITLAB_DAGS_BRANCH}, folder dags/)
 Airflow (internal URL ${REPO_INTERNAL}) is (re)started by up.sh now.
──────────────────────────────────────────────────────────────────────
MSG
exec "$REPO_DIR/scripts/up.sh"
