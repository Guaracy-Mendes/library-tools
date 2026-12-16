#!/usr/bin/env bash
set -Eeuo pipefail

POD_NAME="configuration-service"
NETWORK_NAME="pecai"

podman network exists "$NETWORK_NAME" || podman network create "$NETWORK_NAME"
podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" --network "$NETWORK_NAME" -p 127.0.0.1:9393:9393

podman run -d --pod "$POD_NAME" --name postgres \
  -e POSTGRES_DB=configuration \
  -e POSTGRES_USER=configuration \
  -e POSTGRES_PASSWORD="${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD}" \
  docker.io/library/postgres:17-alpine

podman run -d --pod "$POD_NAME" --name configuration-service \
  -e SERVICE_PORT=9393 \
  -e DATABASE_URL=postgresql://configuration:${POSTGRES_PASSWORD}@localhost:5432/configuration \
  -e KUBERNETES_NAMESPACE=pecai \
  -e MULTI_TENANT_ENABLED=true \
  -e JWT_ISSUER=http://host.containers.internal:9191/realms/pecai \
  -e JWT_AUDIENCE=configuration-service \
  -e JWT_PUBLIC_KEY_PEM="${JWT_PUBLIC_KEY_PEM:?JWT_PUBLIC_KEY_PEM is required}" \
  localhost/pecai/configuration-service:latest
