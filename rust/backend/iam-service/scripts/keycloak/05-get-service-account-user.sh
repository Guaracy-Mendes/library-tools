#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"
require_state "$CLIENT_UUID_FILE"
CLIENT_UUID="$(cat "$CLIENT_UUID_FILE")"

curl -fsS \
  "$(base_url)/admin/realms/$MY_REALM/clients/$CLIENT_UUID/service-account-user" \
  -H "Authorization: Bearer $TOKEN" \
  | jq -er '.id' | tee "$SERVICE_ACCOUNT_USER_ID_FILE"
