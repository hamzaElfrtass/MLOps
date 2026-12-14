#!/usr/bin/env bash
# Optional: a GitLab Runner (docker executor through the Podman socket) for the CI of mlops/dags.
#   sudo ./scripts/gitlab-runner.sh
# Needs GitLab up (./scripts/gitlab-up.sh). Jobs run as Podman containers on the 'mlops' network.
. "$(dirname "$0")/lib.sh"
need_root
load_env
gitlab_enabled || die "GitLab is not set up yet: run ./scripts/gitlab-up.sh first"
podman container exists gitlab || die "GitLab is not running: run ./scripts/up.sh"
RUNNER_VERSION="${GITLAB_RUNNER_VERSION:-v19.6.2}"
SOCK=/run/podman/podman.sock
API="http://${LAB_IP}:${GITLAB_PORT}/api/v4"

# Podman's Docker-compatible API (the runner talks to it like to Docker)
if [ ! -S "$SOCK" ]; then
  if command -v systemctl >/dev/null && systemctl enable --now podman.socket 2>/dev/null; then :; else
    mkdir -p /run/podman
    nohup podman system service --time 0 "unix://${SOCK}" >/var/log/podman-service.log 2>&1 &
  fi
  for _ in $(seq 10); do [ -S "$SOCK" ] && break; sleep 1; done
fi
[ -S "$SOCK" ] || die "No Podman socket at $SOCK (systemctl enable --now podman.socket)"
ok "Podman API socket: $SOCK"

if podman container exists gitlab-runner; then
  podman start gitlab-runner >/dev/null
  ok "gitlab-runner already registered and running"; exit 0
fi

podman volume exists gitlab-runner-config || podman volume create gitlab-runner-config >/dev/null
CONF="$(podman volume inspect gitlab-runner-config --format '{{.Mountpoint}}')/config.toml"
if [ -s "$CONF" ]; then
  ok "Runner already registered (config.toml kept in volume gitlab-runner-config)"
else
log "Creating an instance runner in GitLab"
RT=$(curl -sS -f -H "PRIVATE-TOKEN: ${GITLAB_ADMIN_TOKEN}" "$API/user/runners" -X POST \
       -d runner_type=instance_type -d description=lab-podman -d run_untagged=true \
     | grep -o '"token":"[^"]*"' | cut -d'"' -f4)
[ -n "$RT" ] || die "Could not create the runner (is GITLAB_ADMIN_TOKEN valid?)"

# 'register' writes config.toml in the volume; the helper image comes from Docker Hub.
podman run --rm --network "$NET" -v gitlab-runner-config:/etc/gitlab-runner:Z \
  "docker.io/gitlab/gitlab-runner:${RUNNER_VERSION}" register --non-interactive \
  --url "http://gitlab:${GITLAB_PORT}" --clone-url "http://gitlab:${GITLAB_PORT}" --token "$RT" \
  --executor docker --docker-image docker.io/library/python:3.12-slim \
  --docker-host unix:///var/run/docker.sock --docker-network-mode "$NET" \
  --docker-helper-image "docker.io/gitlab/gitlab-runner-helper:x86_64-${RUNNER_VERSION}" \
  --docker-pull-policy if-not-present >/dev/null || die "runner register failed"
fi

podman run -d --name gitlab-runner --network "$NET" \
  -v gitlab-runner-config:/etc/gitlab-runner:Z \
  -v "${SOCK}:/var/run/docker.sock" \
  --security-opt label=disable \
  --restart unless-stopped \
  "docker.io/gitlab/gitlab-runner:${RUNNER_VERSION}" >/dev/null
ok "gitlab-runner started. Pipelines: ${GITLAB_URL}/${GITLAB_DAGS_PROJECT}/-/pipelines"
