#!/usr/bin/env bash
set -Eeuo pipefail

POD_NAME="discovery-service"
NETWORK_NAME="pecai"

podman network exists "$NETWORK_NAME" || podman network create "$NETWORK_NAME"
podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" --network "$NETWORK_NAME" -p 127.0.0.1:9494:9494

cat >&2 <<'NOTICE'
The local Podman container can expose /health and validate HTTP behavior, but
Kubernetes registration requires an accessible Kubernetes API and mounted
service-account credentials or KUBECONFIG.
NOTICE

podman run -d --pod "$POD_NAME" --name discovery-service \
  -e SERVICE_PORT=9494 \
  -e KUBERNETES_NAMESPACE=pecai \
  -e CLUSTER_DOMAIN=cluster.local \
  -e MULTI_TENANT_ENABLED=true \
  -e JWT_ISSUER=http://host.containers.internal:9191/realms/pecai \
  -e JWT_AUDIENCE=discovery-service \
  -e JWT_PUBLIC_KEY_PEM="${JWT_PUBLIC_KEY_PEM:?JWT_PUBLIC_KEY_PEM is required}" \
  -v "${KUBECONFIG:-$HOME/.kube/config}:/home/pecai/.kube/config:ro,Z" \
  -e KUBECONFIG=/home/pecai/.kube/config \
  localhost/pecai/discovery-service:latest
