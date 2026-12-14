#!/usr/bin/env bash
# Open the lab ports in firewalld or ufw (only for direct access, not for SSH tunnel).
. "$(dirname "$0")/lib.sh"
need_root
load_env
PORTS=("$MLFLOW_PORT" "$AIRFLOW_PORT" "$KEYCLOAK_PORT" "$SERVE_PORT" "$GITLAB_PORT")
if systemctl is-active -q firewalld 2>/dev/null; then
  for p in "${PORTS[@]}"; do firewall-cmd -q --permanent --add-port="${p}/tcp"; done
  firewall-cmd -q --reload; ok "firewalld: opened ${PORTS[*]}"
  # 'firewall-cmd --reload' wipes the rules netavark created for running containers
  # (port forwarding + container subnet in the trusted zone): put them back.
  podman network reload --all >/dev/null 2>&1 && ok "podman network rules restored" || true
elif command -v ufw >/dev/null && ufw status | grep -q 'Status: active'; then
  for p in "${PORTS[@]}"; do ufw allow "${p}/tcp" >/dev/null; done; ok "ufw: opened ${PORTS[*]}"
else
  ok "No active firewalld/ufw: nothing to open"
fi
warn "Podman publishes ports through its own NAT rules: binding to LAB_IP is what really limits exposure."
