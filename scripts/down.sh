#!/usr/bin/env bash
# Stop and remove the containers. Data (volumes) is KEPT: ./scripts/up.sh brings everything back.
. "$(dirname "$0")/lib.sh"
need_root
for c in gitlab-runner iris-serve airflow gitlab mlflow keycloak; do
  if podman container exists "$c"; then podman rm -f "$c" >/dev/null; fi
done
ok "Containers removed (volumes kept)"
