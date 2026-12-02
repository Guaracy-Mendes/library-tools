#!/usr/bin/env bash
set -euo pipefail

API="${RABBITMQ_MANAGEMENT_URL:-http://localhost:15672/api}"
USER="${RABBITMQ_USER:-admin}"
PASSWORD="${RABBITMQ_PASSWORD:-admin}"
TENANT_ID="${TENANT_ID:-00000000-0000-0000-0000-000000000001}"
MESSAGE_ID="${MESSAGE_ID:-$(cat /proc/sys/kernel/random/uuid)}"

payload="$(cat <<JSON
{
  "properties": {},
  "routing_key": "notification.send.test",
  "payload": "{\"id\":\"$MESSAGE_ID\",\"tenantId\":\"$TENANT_ID\",\"channel\":\"EMAIL\",\"recipient\":\"test@example.com\",\"templateKey\":\"test.notification\",\"locale\":\"pt-BR\",\"subject\":\"Peç.ai test\",\"body\":\"Notification-service test message\",\"metadata\":{},\"createdAt\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}",
  "payload_encoding": "string"
}
JSON
)"

curl --fail --silent --show-error \
  -u "$USER:$PASSWORD" \
  -H 'content-type: application/json' \
  -X POST "$API/exchanges/%2F/message_topic/publish" \
  -d "$payload"

echo
