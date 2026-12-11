#!/usr/bin/env bash
# Make a user MLflow administrator (sees every experiment/model, incl. those made by mlflow-bot).
# Fixes "You do not have permission to access this resource" in the MLflow UI.
# The user must have logged in to MLflow once before.
#   ./scripts/mlflow-admin.sh                       # labadmin@lab.local
#   ./scripts/mlflow-admin.sh someone@lab.local
# Then LOG OUT of MLflow and log in again.
. "$(dirname "$0")/lib.sh"
need_root
USER_NAME="${1:-labadmin@lab.local}"
podman container exists mlflow || die "MLflow is not running"

log "MLflow users before (username | admin):"
podman exec -i mlflow python - <<'PY'
import sqlite3
for u, a in sqlite3.connect("/mlflow/auth.db").execute("select username, is_admin from users order by id"):
    print(f"    {u} | {bool(a)}")
PY

podman exec mlflow python -c "
import sys
from mlflow_oidc_auth.db.cli import commands
commands(['restore-admin', '--url', 'sqlite:////mlflow/auth.db', '--username', sys.argv[1]], standalone_mode=True)
" "$USER_NAME" || die "Could not make $USER_NAME admin. Log in to MLflow once as that user, then re-run."

podman restart mlflow >/dev/null
load_env
wait_http "http://${LAB_IP}:${MLFLOW_PORT}/" MLflow 24
ok "$USER_NAME is MLflow admin. Log out of MLflow (bottom left) and log in again."
