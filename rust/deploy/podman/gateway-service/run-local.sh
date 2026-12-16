#!/usr/bin/env bash
set -Eeuo pipefail
POD_NAME="gateway-service"
NETWORK_NAME="pecai"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PEC_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
ROUTES="$PEC_ROOT/backend/gateway-service/config/routes.yaml"
podman network exists "$NETWORK_NAME" || podman network create "$NETWORK_NAME"
podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" --network "$NETWORK_NAME" -p 127.0.0.1:9595:9595
podman run -d --pod "$POD_NAME" --name gateway-service \
  -e SERVICE_PORT=9595 \
  -e ROUTES_CONFIG_PATH=/etc/pecai/gateway/routes.yaml \
  -e ADMIN_API_KEY="${ADMIN_API_KEY:?set ADMIN_API_KEY to a long random value}" \
  -e RUST_LOG=gateway_service=info,tower_http=info \
  -v "$ROUTES:/etc/pecai/gateway/routes.yaml:ro,Z" \
  localhost/pecai/gateway-service:latest
