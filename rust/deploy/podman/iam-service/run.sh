#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PEC_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SERVICE_DIR="$PEC_ROOT/backend/iam-service"
POD_NAME=iam-service
KEYCLOAK_VERSION="${KEYCLOAK_VERSION:-26.5.0}"

podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" -p 127.0.0.1:9191:9191

podman run -d --pod "$POD_NAME" --name postgres \
  -e POSTGRES_USER=keycloak \
  -e POSTGRES_PASSWORD="${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD}" \
  -e POSTGRES_DB=keycloak \
  -v iam-service-postgres:/var/lib/postgresql/data \
  docker.io/library/postgres:17-alpine

until podman exec postgres pg_isready -U keycloak -d keycloak >/dev/null 2>&1; do
  sleep 2
done

podman build -t "localhost/pecai/keycloak:$KEYCLOAK_VERSION" \
  --build-arg KEYCLOAK_VERSION="$KEYCLOAK_VERSION" \
  -f "$SERVICE_DIR/Containerfile.keycloak" "$PEC_ROOT"

podman run -d --pod "$POD_NAME" --name keycloak \
  -e KC_BOOTSTRAP_ADMIN_USERNAME="${KC_ADMIN_USER:-admin}" \
  -e KC_BOOTSTRAP_ADMIN_PASSWORD="${KC_ADMIN_PASSWORD:?set KC_ADMIN_PASSWORD}" \
  "localhost/pecai/keycloak:$KEYCLOAK_VERSION"

podman build -t localhost/pecai/iam-service:latest \
  -f "$SERVICE_DIR/Containerfile" "$PEC_ROOT"

podman run -d --pod "$POD_NAME" --name iam-service \
  --env-file "$SERVICE_DIR/.env.example" \
  -e DATABASE_URL=postgres://keycloak:${POSTGRES_PASSWORD}@127.0.0.1:5432/keycloak \
  -e KEYCLOAK_INTERNAL_URL=http://127.0.0.1:8080 \
  localhost/pecai/iam-service:latest

echo "iam-service: http://localhost:9191"
