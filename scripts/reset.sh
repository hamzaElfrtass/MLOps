#!/usr/bin/env bash
# DELETE EVERYTHING: containers, volumes (MLflow runs/models, Airflow DB, Keycloak users), network.
. "$(dirname "$0")/lib.sh"
need_root
read -r -p "This deletes all lab data. Type 'yes' to continue: " a
[ "$a" = yes ] || { echo "Aborted."; exit 1; }
for c in iris-serve airflow mlflow keycloak; do
  if podman container exists "$c"; then podman rm -f "$c" >/dev/null; fi
done
podman volume rm -f airflow-home mlflow-data keycloak-data 2>/dev/null || true
podman network rm "$NET" 2>/dev/null || true
sed -i 's/^MLFLOW_BOT_TOKEN=.*/MLFLOW_BOT_TOKEN=/' "$ENV_FILE" 2>/dev/null || true
ok "Lab reset. The old MLflow token was cleared from .env (it no longer exists)."
