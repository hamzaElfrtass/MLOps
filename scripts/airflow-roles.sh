#!/usr/bin/env bash
# Create Airflow's roles/permissions in Keycloak and give 'Admin' to labadmin.
# Run it alone if the Airflow UI shows "403 Forbidden":  ./scripts/airflow-roles.sh
# Then LOG OUT of Airflow and log in again (roles are read at login).
. "$(dirname "$0")/lib.sh"
need_root
load_env
podman container exists airflow || die "Airflow is not running (./scripts/up.sh)"

kc config credentials --server "http://localhost:${KEYCLOAK_PORT}" --realm master \
  --user admin --password "${KC_ADMIN_PASSWORD}" >/dev/null 2>&1 || die "Keycloak admin login failed"

has_role() { kc get-roles -r mlops --cclientid airflow --fields name --format csv --noquotes 2>/dev/null | grep -qx "$1"; }

if has_role Admin; then
  ok "Airflow roles already exist in Keycloak"
else
  log "Creating Airflow roles/permissions in Keycloak (airflow keycloak-auth-manager create-all)"
  out=""
  for _ in $(seq 12); do
    if out=$(podman exec airflow airflow keycloak-auth-manager create-all \
               --username admin --password "${KC_ADMIN_PASSWORD}" 2>&1) && has_role Admin; then break; fi
    sleep 10
  done
  if ! has_role Admin; then
    printf '%s\n' "$out" | tail -n 25 | sed 's/^/    | /'
    die "create-all failed (output above). Airflow must reach ${KC_URL} from inside its container."
  fi
  ok "Airflow roles created"
fi

kc add-roles -r mlops --uusername labadmin --cclientid airflow --rolename Admin >/dev/null 2>&1 || true
if kc get-roles -r mlops --uusername labadmin --cclientid airflow --effective --fields name --format csv --noquotes \
     | grep -qx Admin; then
  ok "labadmin has the Airflow 'Admin' role"
else
  die "Could not give 'Admin' to labadmin"
fi
warn "If you were already logged in to Airflow: User menu -> Logout, then log in again as labadmin."
