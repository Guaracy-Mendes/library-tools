#!/usr/bin/env bash
set -euo pipefail

API="${RABBITMQ_MANAGEMENT_URL:-http://localhost:15672/api}"
USER="${RABBITMQ_USER:-admin}"
PASSWORD="${RABBITMQ_PASSWORD:-admin}"
VHOST="%2F"

put() {
  local path="$1"
  local payload="$2"
  curl --fail --silent --show-error \
    -u "$USER:$PASSWORD" \
    -H 'content-type: application/json' \
    -X PUT "$API/$path" \
    -d "$payload"
}

for exchange in message_topic logging_topic chat_topic event_topic message_topic.dlx; do
  put "exchanges/$VHOST/$exchange" \
    '{"type":"topic","durable":true,"auto_delete":false,"internal":false,"arguments":{}}'
done

put "exchanges/$VHOST/message_topic.retry" \
  '{"type":"direct","durable":true,"auto_delete":false,"internal":false,"arguments":{}}'

put "queues/$VHOST/notification.message.v1" \
  '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"quorum","x-dead-letter-exchange":"message_topic.dlx"}}'

put "queues/$VHOST/notification.logging.v1" \
  '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"quorum"}}'

put "queues/$VHOST/notification.message.retry.120s" \
  '{"durable":true,"auto_delete":false,"arguments":{"x-message-ttl":120000,"x-dead-letter-exchange":"message_topic","x-dead-letter-routing-key":"notification.send.retry"}}'

put "queues/$VHOST/notification.message.dead.v1" \
  '{"durable":true,"auto_delete":false,"arguments":{}}'

put "bindings/$VHOST/e/message_topic/q/notification.message.v1" \
  '{"routing_key":"notification.send.#","arguments":{}}'

put "bindings/$VHOST/e/logging_topic/q/notification.logging.v1" \
  '{"routing_key":"#","arguments":{}}'

put "bindings/$VHOST/e/message_topic.retry/q/notification.message.retry.120s" \
  '{"routing_key":"retry","arguments":{}}'

put "bindings/$VHOST/e/message_topic.dlx/q/notification.message.dead.v1" \
  '{"routing_key":"#","arguments":{}}'

echo "Notification RabbitMQ topology declared."
