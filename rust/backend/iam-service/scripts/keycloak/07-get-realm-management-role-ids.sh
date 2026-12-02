#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

REALM_MANAGEMENT_UUID="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients?clientId=realm-management" \
    -H "Authorization: Bearer $TOKEN" | jq -er '.[0].id'
)"
ROLES="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients/$REALM_MANAGEMENT_UUID/roles" \
    -H "Authorization: Bearer $TOKEN"
)"

role_id() {
  jq -er --arg name "$1" '.[] | select(.name == $name) | .id' <<<"$ROLES"
}

cat >"$ROLE_IDS_FILE" <<ENV
REALM_MANAGEMENT_UUID=$REALM_MANAGEMENT_UUID
MANAGE_USERS_ID=$(role_id manage-users)
MANAGE_ROLES_ID=$(role_id manage-realm)
MANAGE_CLIENTS_ID=$(role_id manage-clients)
VIEW_REALM_ID=$(role_id view-realm)
ENV
cat "$ROLE_IDS_FILE"
