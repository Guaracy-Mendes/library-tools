#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
require_state "$ROLE_IDS_FILE"
source "$ROLE_IDS_FILE"

cat >"$ADMIN_ROLES_JSON" <<JSON
[
  {"id":"$MANAGE_USERS_ID","name":"manage-users"},
  {"id":"$MANAGE_ROLES_ID","name":"manage-realm"},
  {"id":"$MANAGE_CLIENTS_ID","name":"manage-clients"},
  {"id":"$VIEW_REALM_ID","name":"view-realm"}
]
JSON
jq . "$ADMIN_ROLES_JSON"
