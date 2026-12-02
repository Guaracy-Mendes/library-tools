#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

EXISTING_UUID="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients?clientId=$AUTOMATION_CLIENT_ID" \
    -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty'
)"
if [[ -n "$EXISTING_UUID" ]]; then
  printf '%s' "$EXISTING_UUID" | tee "$CLIENT_UUID_FILE"
  exit 0
fi

HEADERS="$STATE_DIR/create-automation-client.headers"
curl -fsS -D "$HEADERS" -o /dev/null \
  -X POST "$(base_url)/admin/realms/$MY_REALM/clients" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  --data-binary @- <<JSON
{
  "clientId": "$AUTOMATION_CLIENT_ID",
  "name": "Peç.ai Automation Client",
  "protocol": "openid-connect",
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "standardFlowEnabled": false,
  "directAccessGrantsEnabled": false,
  "enabled": true
}
JSON

LOCATION="$(awk 'BEGIN{IGNORECASE=1} /^Location:/{gsub("\r",""); print $2}' "$HEADERS" | tail -1)"
CLIENT_UUID="${LOCATION##*/}"
[[ -n "$CLIENT_UUID" ]] || {
  echo "Keycloak did not return the client Location header" >&2
  exit 1
}
printf '%s' "$CLIENT_UUID" | tee "$CLIENT_UUID_FILE"
