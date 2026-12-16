#!/usr/bin/env bash
set -euo pipefail

POD_NAME=notification-service
IMAGE="${NOTIFICATION_IMAGE:-localhost/notification-service:latest}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

podman pod rm -f "$POD_NAME" >/dev/null 2>&1 || true
podman pod create --name "$POD_NAME" \
  -p 127.0.0.1:9292:9292 \
  -p 127.0.0.1:15672:15672

podman run -d --pod "$POD_NAME" --name postgres \
  -e POSTGRES_DB=notification \
  -e POSTGRES_USER=notification \
  -e POSTGRES_PASSWORD="${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD}" \
  -v notification-postgres-data:/var/lib/postgresql/data \
  docker.io/library/postgres:17-alpine

podman run -d --pod "$POD_NAME" --name rabittmq \
  -e RABBITMQ_DEFAULT_USER="${RABBITMQ_USER:-piggy}" \
  -e RABBITMQ_DEFAULT_PASS="${RABBITMQ_PASSWORD:?set RABBITMQ_PASSWORD}" \
  -v notification-rabbitmq-data:/var/lib/rabbitmq \
  -v "$ROOT/deploy/k8s/notification-service/rabbitmq.conf:/etc/rabbitmq/rabbitmq.conf:ro,Z" \
  -v "$ROOT/deploy/k8s/notification-service/definitions.json:/etc/rabbitmq/definitions.json:ro,Z" \
  docker.io/library/rabbitmq:4.1-management-alpine

podman build -t "$IMAGE" "$ROOT/backend/notification-service"

podman run -d --pod "$POD_NAME" --name notification-service \
  --env-file "$ROOT/backend/notification-service/.env.example" \
  -e DATABASE_URL=postgres://notification:${POSTGRES_PASSWORD}@127.0.0.1:5432/notification \
  -e RABBITMQ_URL=amqp://${RABBITMQ_USER:-piggy}:${RABBITMQ_PASSWORD}@127.0.0.1:5672/%2f \
  -e HTTP_INTERNAL_TOKEN="${HTTP_INTERNAL_TOKEN:?set HTTP_INTERNAL_TOKEN to a long random value}" \
  "$IMAGE"

printf 'notification-service: http://localhost:9292\n'
printf 'RabbitMQ management: http://localhost:15672\n'
