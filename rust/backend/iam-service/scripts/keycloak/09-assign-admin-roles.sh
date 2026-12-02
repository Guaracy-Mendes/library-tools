#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"
require_state "$ROLE_IDS_FILE"
require_state "$SERVICE_ACCOUNT_USER_ID_FILE"
require_state "$ADMIN_ROLES_JSON"
source "$ROLE_IDS_FILE"
SERVICE_ACCOUNT_USER_ID="$(cat "$SERVICE_ACCOUNT_USER_ID_FILE")"

curl -fsS -o /dev/null \
  -X POST "$(base_url)/admin/realms/$MY_REALM/users/$SERVICE_ACCOUNT_USER_ID/role-mappings/clients/$REALM_MANAGEMENT_UUID" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  --data-binary "@$ADMIN_ROLES_JSON"

echo "Realm-management roles assigned to $AUTOMATION_CLIENT_ID"
