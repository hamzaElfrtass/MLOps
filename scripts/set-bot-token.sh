#!/usr/bin/env bash
# Save the MLflow token of mlflow-bot in .env, then finish the lab start.
#   sudo ./scripts/set-bot-token.sh '<token>'
. "$(dirname "$0")/lib.sh"
need_root
[ -n "${1:-}" ] || die "Usage: $0 '<token copied from the MLflow UI>'"
[ -f "$ENV_FILE" ] || die "No .env"
TOKEN="$1"
if grep -q '^MLFLOW_BOT_TOKEN=' "$ENV_FILE"; then
  tmp=$(mktemp); grep -v '^MLFLOW_BOT_TOKEN=' "$ENV_FILE" > "$tmp"; cat "$tmp" > "$ENV_FILE"; rm -f "$tmp"
fi
echo "MLFLOW_BOT_TOKEN=${TOKEN}" >> "$ENV_FILE"
ok "Token saved in .env"
# a new token means Airflow (and iris-serve) must be recreated to pick it up
if podman container exists airflow; then podman rm -f airflow >/dev/null; fi
if podman container exists iris-serve; then
  podman rm -f iris-serve >/dev/null; warn "iris-serve removed: re-run ./scripts/serve.sh after this"
fi
exec "$REPO_DIR/scripts/up.sh"
