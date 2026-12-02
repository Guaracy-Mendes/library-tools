#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"
require_state "$CLIENT_UUID_FILE"
CLIENT_UUID="$(cat "$CLIENT_UUID_FILE")"

curl -fsS -X POST \
  "$(base_url)/admin/realms/$MY_REALM/clients/$CLIENT_UUID/client-secret" \
  -H "Authorization: Bearer $TOKEN" \
  | tee "$STATE_DIR/client-secret.json" \
  | jq -er '.value' | tee "$CLIENT_SECRET_FILE"
