#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"
require_command jq
curl -fsS "$(base_url)/admin/realms/$MY_REALM/users/profile" \
  -H "Authorization: Bearer $TOKEN" \
  | jq '.attributes = ([.attributes[] | select(.name != "tenantId")] + [{
      "name":"tenantId", "displayName":"Tenant ID",
      "permissions":{"view":["admin","user"],"edit":["admin"]},
      "validations":{"pattern":{"pattern":"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"}}
    }])' \
  | curl -fsS -o /dev/null -X PUT "$(base_url)/admin/realms/$MY_REALM/users/profile" \
      -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' --data-binary @-
echo 'Configured tenantId profile attribute with administrator-only editing'
