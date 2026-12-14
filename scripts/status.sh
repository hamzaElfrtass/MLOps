#!/usr/bin/env bash
# Show containers and check that each UI answers.
. "$(dirname "$0")/lib.sh"
load_env
podman ps -a --filter network="$NET" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
echo
chk() { printf '%-10s %-55s ' "$1" "$2"; curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 "$2" || echo DOWN; }
chk Keycloak "http://${LAB_IP}:${KEYCLOAK_PORT}/realms/mlops"
chk MLflow   "http://${LAB_IP}:${MLFLOW_PORT}/health"
chk Airflow  "http://${LAB_IP}:${AIRFLOW_PORT}/api/v2/monitor/health"
gitlab_enabled && chk GitLab "http://${LAB_IP}:${GITLAB_PORT}/users/sign_in"
podman container exists iris-serve && chk Serve "http://${LAB_IP}:${SERVE_PORT}/ping"
echo
echo "Browser URLs:  ${MLFLOW_URL}   ${AIRFLOW_URL}   ${KC_URL}/admin$(gitlab_enabled && echo "   ${GITLAB_URL}")"
