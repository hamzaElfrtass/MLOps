#!/usr/bin/env bash
# Prepare a fresh Linux VM for the lab: Podman (rootful), git, curl, openssl.
# Tested families: Ubuntu 24.04 / Debian 12 (apt), Rocky/Alma/RHEL 9, Fedora (dnf).
#   sudo ./scripts/bootstrap-vm.sh
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo $0" >&2; exit 1; }

. /etc/os-release
echo "==> OS: ${PRETTY_NAME:-unknown}"

if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y
  # netavark + aardvark-dns give DNS between containers (mlflow, keycloak, ...)
  apt-get install -y podman netavark aardvark-dns git curl openssl ca-certificates iproute2 uidmap
elif command -v dnf >/dev/null; then
  dnf install -y podman netavark aardvark-dns git curl openssl ca-certificates iproute container-selinux
else
  echo "Unsupported distro: install podman >= 4, git, curl, openssl yourself." >&2; exit 1
fi

# Use netavark (needed for container DNS on the 'mlops' network)
mkdir -p /etc/containers/containers.conf.d
cat > /etc/containers/containers.conf.d/50-mlops-lab.conf <<'CONF'
[network]
network_backend = "netavark"
CONF

# Short image names (fallback) -> docker.io
if ! grep -qs '^unqualified-search-registries' /etc/containers/registries.conf; then
  echo 'unqualified-search-registries = ["docker.io"]' >> /etc/containers/registries.conf
fi

# Restart containers with --restart unless-stopped after a reboot
systemctl enable --now podman-restart.service 2>/dev/null || \
  echo "!! podman-restart.service not found: containers will not auto-start after reboot"

PV=$(podman version --format '{{.Client.Version}}' 2>/dev/null || podman --version | awk '{print $3}')
echo "==> podman $PV"
case "$PV" in
  [0-3].*) echo "!! Podman $PV is too old (need >= 4). Use Ubuntu 24.04, Debian 12 or a RHEL 9 family VM." >&2; exit 1 ;;
esac

# If podman previously used CNI, the network backend only switches after a reset.
BACKEND=$(podman info --format '{{.Host.NetworkBackend}}' 2>/dev/null || echo unknown)
echo "==> network backend: $BACKEND"
if [ "$BACKEND" != "netavark" ]; then
  echo "!! Backend is '$BACKEND'. If this VM has no containers yet, run: podman system reset -f" >&2
fi

podman run --rm docker.io/library/alpine:3 echo "podman works" || \
  echo "!! test container failed: check network/proxy (podman needs to pull from docker.io, ghcr.io, quay.io)" >&2

echo
echo "Bootstrap done. Next:  ./scripts/gen-env.sh   then   sudo ./scripts/up.sh"
