#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
require_state "$CLIENT_SECRET_FILE"
SECRET="$(cat "$CLIENT_SECRET_FILE")"

curl -fsS -X POST "$(base_url)/realms/$MY_REALM/protocol/openid-connect/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode "client_id=$AUTOMATION_CLIENT_ID" \
  --data-urlencode "client_secret=$SECRET" \
  --data-urlencode 'grant_type=client_credentials' \
  | jq -er '.access_token' | tee "$CLIENT_TOKEN_FILE"
