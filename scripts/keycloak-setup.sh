#!/usr/bin/env bash
# Configure Keycloak realm 'mlops': groups, OIDC clients (mlflow, airflow), users.
# Idempotent: creates what is missing, re-applies URLs/secrets from .env.
. "$(dirname "$0")/lib.sh"
load_env

# Keycloak may still be finishing its start even if /realms/master answers: retry a bit.
for i in $(seq 6); do
  if kc config credentials --server "http://localhost:${KEYCLOAK_PORT}" --realm master \
       --user admin --password "${KC_ADMIN_PASSWORD}" >/dev/null 2>&1; then break; fi
  if [ "$i" -eq 6 ]; then
    die "Keycloak refused admin / KC_ADMIN_PASSWORD from .env.
    The admin password is stored in the 'keycloak-data' volume on Keycloak's FIRST start;
    changing KC_ADMIN_PASSWORD in .env later (or re-running gen-env.sh --force) does not change it.
    Fix: put the old password back in .env, or start fresh with: ./scripts/reset.sh && ./scripts/up.sh"
  fi
  sleep 5
done

kc get realms/mlops >/dev/null 2>&1 || kc create realms -s realm=mlops -s enabled=true
EXISTING_GROUPS=$(kc get groups -r mlops --fields name --format csv --noquotes)
for g in mlflow mlflow-admin; do
  grep -qx "$g" <<<"$EXISTING_GROUPS" || kc create groups -r mlops -s name="$g" >/dev/null
done

client_id() { kc get clients -r mlops -q clientId="$1" --fields id --format csv --noquotes; }

MLFLOW_CLIENT=$(cat <<JSON
{"clientId":"mlflow","enabled":true,"publicClient":false,"secret":"${MLFLOW_CLIENT_SECRET}",
 "standardFlowEnabled":true,"rootUrl":"${MLFLOW_URL}",
 "redirectUris":["${MLFLOW_URL}/*"],"webOrigins":["${MLFLOW_URL}"],
 "attributes":{"post.logout.redirect.uris":"${MLFLOW_URL}/*"}}
JSON
)
GROUPS_MAPPER='{"name":"groups","protocol":"openid-connect","protocolMapper":"oidc-group-membership-mapper",
 "config":{"claim.name":"groups","full.path":"false","id.token.claim":"true","access.token.claim":"true","userinfo.token.claim":"true"}}'

AIRFLOW_CLIENT=$(cat <<JSON
{"clientId":"airflow","enabled":true,"publicClient":false,"secret":"${AIRFLOW_CLIENT_SECRET}",
 "standardFlowEnabled":true,"directAccessGrantsEnabled":true,"serviceAccountsEnabled":true,
 "authorizationServicesEnabled":true,"frontchannelLogout":true,
 "rootUrl":"${AIRFLOW_URL}","baseUrl":"${AIRFLOW_URL}",
 "redirectUris":["${AIRFLOW_URL}/*"],"webOrigins":["${AIRFLOW_URL}"],
 "attributes":{"post.logout.redirect.uris":"${AIRFLOW_URL}/*"}}
JSON
)

ID=$(client_id mlflow)
if [ -z "$ID" ]; then
  # add the groups mapper on creation
  echo "${MLFLOW_CLIENT%\}}, \"protocolMappers\":[${GROUPS_MAPPER}]}" | kc create clients -r mlops -f - >/dev/null
else
  echo "$MLFLOW_CLIENT" | kc update "clients/$ID" -r mlops --merge -f -
fi

ID=$(client_id airflow)
if [ -z "$ID" ]; then
  echo "$AIRFLOW_CLIENT" | kc create clients -r mlops -f - >/dev/null
  ID=$(client_id airflow)
else
  echo "$AIRFLOW_CLIENT" | kc update "clients/$ID" -r mlops --merge -f -
fi
kc update "clients/${ID}/authz/resource-server" -r mlops -s decisionStrategy=AFFIRMATIVE

# GitLab client: only once gitlab-up.sh has generated its secret.
if [ -n "${GITLAB_CLIENT_SECRET:-}" ] && [ "${GITLAB_CLIENT_SECRET}" != change-me ]; then
  GITLAB_CLIENT=$(cat <<JSON
{"clientId":"gitlab","enabled":true,"publicClient":false,"secret":"${GITLAB_CLIENT_SECRET}",
 "standardFlowEnabled":true,"directAccessGrantsEnabled":false,"rootUrl":"${GITLAB_URL}",
 "redirectUris":["${GITLAB_URL}/users/auth/openid_connect/callback"],"webOrigins":["${GITLAB_URL}"],
 "attributes":{"post.logout.redirect.uris":"${GITLAB_URL}/*","pkce.code.challenge.method":"S256"}}
JSON
)
  ID=$(client_id gitlab)
  if [ -z "$ID" ]; then
    echo "$GITLAB_CLIENT" | kc create clients -r mlops -f - >/dev/null
  else
    echo "$GITLAB_CLIENT" | kc update "clients/$ID" -r mlops --merge -f -
  fi
fi

uid() { kc get users -r mlops -q username="$1" -q exact=true --fields id --format csv --noquotes; }
gid() { kc get groups -r mlops --fields id,name --format csv --noquotes | awk -F, -v n="$1" '$2==n{print $1}'; }
addgrp() { local U G; U=$(uid "$1"); G=$(gid "$2"); kc update "users/$U/groups/$G" -r mlops -s realm=mlops -s userId="$U" -s groupId="$G" -n; }

for u in labadmin mlflow-bot; do
  [ -n "$(uid "$u")" ] || kc create users -r mlops -s username="$u" -s enabled=true -s emailVerified=true \
      -s email="$u@lab.local" -s firstName="$u" -s lastName=lab >/dev/null
  kc set-password -r mlops --username "$u" --new-password "${LAB_USER_PASSWORD}"
  addgrp "$u" mlflow; addgrp "$u" mlflow-admin
done
ok "Realm mlops ready (users: labadmin, mlflow-bot)"
