#!/usr/bin/env bash
# Use-case lab 6: serve models:/iris-lab@champion over REST (container iris-serve).
# Needs a champion first (run DAGs lab1_sweep then lab2_promote).
#   sudo ./scripts/serve.sh            # build + start
#   sudo podman restart iris-serve     # roll out a newly promoted champion
. "$(dirname "$0")/lib.sh"
need_root
load_env
[ -n "${MLFLOW_BOT_TOKEN:-}" ] || die "MLFLOW_BOT_TOKEN empty: finish ./scripts/up.sh first"
podman container exists airflow || die "Airflow is not running"

SKV=$(podman exec airflow python -c "import sklearn; print(sklearn.__version__)")
SKOPSV=$(podman exec airflow python -c "import skops; print(skops.__version__)")
log "Building serve image (sklearn=$SKV skops=$SKOPSV)"
podman build --network host -q --build-arg MLFLOW_VERSION="$MLFLOW_VERSION" \
  --build-arg SKV="$SKV" --build-arg SKOPSV="$SKOPSV" \
  -t "localhost/mlflow-serve:${MLFLOW_VERSION}" "$REPO_DIR/containers/serve" >/dev/null

if podman container exists iris-serve; then podman rm -f iris-serve >/dev/null; fi
podman run -d --name iris-serve --network "$NET" \
  -p "${LAB_IP}:${SERVE_PORT}:5001" \
  -e MLFLOW_TRACKING_URI=http://mlflow:5000 \
  -e MLFLOW_TRACKING_USERNAME=mlflow-bot@lab.local \
  -e MLFLOW_TRACKING_PASSWORD="${MLFLOW_BOT_TOKEN}" \
  --restart unless-stopped \
  "localhost/mlflow-serve:${MLFLOW_VERSION}" \
  mlflow models serve -m "models:/iris-lab@champion" -h 0.0.0.0 -p 5001 --env-manager local >/dev/null
wait_http "http://${LAB_IP}:${SERVE_PORT}/ping" iris-serve 30
