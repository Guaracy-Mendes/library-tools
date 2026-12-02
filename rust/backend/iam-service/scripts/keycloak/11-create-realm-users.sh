#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

USERS=("$@")
if [[ ${#USERS[@]} -eq 0 ]]; then
  USERS=(
    'ADMIN|admin@pec.ai|admin|ADMIN|GLOBAL'
    'SYSTEM|system@pec.ai|admin|SYSTEM,ADMIN|GLOBAL'
  )
fi

find_user_id() {
  local username="$1"
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/users?username=$(printf '%s' "$username" | jq -sRr @uri)&exact=true" \
    -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty'
}

assign_roles() {
  local username="$1" user_id="$2" roles_csv="$3"
  IFS=',' read -r -a roles <<<"$roles_csv"
  local representations='[]'
  for role in "${roles[@]}"; do
    role="${role^^}"
    if [[ "$role" == "SYSTEM" && "$username" != "SYSTEM" ]]; then
      echo "SYSTEM role may only be assigned to user SYSTEM" >&2
      exit 1
    fi
    representation="$(
      curl -fsS "$(base_url)/admin/realms/$MY_REALM/roles/$role" \
        -H "Authorization: Bearer $TOKEN"
    )"
    representations="$(jq --argjson item "$representation" '. + [$item]' <<<"$representations")"
  done

  curl -fsS -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/users/$user_id/role-mappings/realm" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary "$representations"
}

for spec in "${USERS[@]}"; do
  IFS='|' read -r username email password roles tenant_id <<<"$spec"
  [[ -n "$username" && -n "$email" && -n "$password" ]] || {
    echo "Invalid user specification: $spec" >&2
    exit 1
  }
  username="${username^^}"
  tenant_id="${tenant_id:-public}"
  roles="${roles:-CUSTOMER}"

  user_id="$(find_user_id "$username")"
  if [[ -z "$user_id" ]]; then
    headers="$STATE_DIR/create-user-$username.headers"
    curl -fsS -D "$headers" -o /dev/null \
      -X POST "$(base_url)/admin/realms/$MY_REALM/users" \
      -H "Authorization: Bearer $TOKEN" \
      -H 'Content-Type: application/json' \
      --data-binary @- <<JSON
{
  "username": "$username",
  "email": "$email",
  "enabled": true,
  "emailVerified": true,
  "attributes": {"tenantId": ["$tenant_id"]},
  "credentials": [{
    "type": "password",
    "value": "$password",
    "temporary": false
  }]
}
JSON
    user_id="$(find_user_id "$username")"
    [[ -n "$user_id" ]] || {
      echo "Could not resolve created user id for $username" >&2
      exit 1
    }
  fi

  assign_roles "$username" "$user_id" "$roles"
  echo "Configured user: $username"
done
