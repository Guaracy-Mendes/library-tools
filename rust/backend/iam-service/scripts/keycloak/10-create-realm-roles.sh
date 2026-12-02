#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

ROLES=("$@")
if [[ ${#ROLES[@]} -eq 0 ]]; then
  ROLES=(ADMIN SYSTEM TENANTADMIN MANAGER SALES CUSTOMER)
fi

for role in "${ROLES[@]}"; do
  role="${role^^}"
  if curl -fsS "$(base_url)/admin/realms/$MY_REALM/roles/$role" \
      -H "Authorization: Bearer $TOKEN" >/dev/null 2>&1; then
    echo "Role already exists: $role"
    continue
  fi

  curl -fsS -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/roles" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary "{\"name\":\"$role\",\"description\":\"Peç.ai $role role\"}"
  echo "Created role: $role"
done
