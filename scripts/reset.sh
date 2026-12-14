#!/usr/bin/env bash
# DELETE EVERYTHING: containers, volumes (MLflow runs/models, Airflow DB, Keycloak users), network.
#   ./scripts/reset.sh          # asks for confirmation
#   ./scripts/reset.sh --yes    # no question
. "$(dirname "$0")/lib.sh"
need_root
if [ "${1:-}" != "--yes" ] && [ "${1:-}" != "-y" ]; then
  printf "This deletes all lab data. Type 'yes' to continue: "
  a=""
  if [ -r /dev/tty ]; then read -r a </dev/tty || true; else read -r a || true; fi
  a=$(printf '%s' "$a" | tr -d '\r[:space:]' | tr '[:upper:]' '[:lower:]')
  case "$a" in yes|y|oui|o) ;; *) echo "Aborted (got: '$a')."; exit 1 ;; esac
fi
for c in gitlab-runner iris-serve airflow gitlab mlflow keycloak; do
  if podman container exists "$c"; then podman rm -f "$c" >/dev/null; fi
done
for v in airflow-home mlflow-data keycloak-data gitlab-config gitlab-logs gitlab-data gitlab-runner-config; do
  if podman volume exists "$v"; then podman volume rm -f "$v" >/dev/null && ok "volume $v deleted"; fi
done
podman network exists "$NET" && podman network rm "$NET" >/dev/null
sed -i -e 's/^MLFLOW_BOT_TOKEN=.*/MLFLOW_BOT_TOKEN=/' -e 's/^GITLAB_ADMIN_TOKEN=.*/GITLAB_ADMIN_TOKEN=/' \
       -e 's/^GITLAB_DAGS_TOKEN=.*/GITLAB_DAGS_TOKEN=/' "$ENV_FILE" 2>/dev/null || true
ok "Lab reset. Old MLflow/GitLab tokens were cleared from .env (they no longer exist)."
grep -q '^GITLAB_' "$ENV_FILE" 2>/dev/null && warn "GitLab is off until you run ./scripts/gitlab-up.sh again (after up.sh + set-bot-token.sh)." || true
