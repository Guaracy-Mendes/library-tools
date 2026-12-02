#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

configure_idp() {
  local alias="$1" provider="$2" client_id="$3" client_secret="$4"
  [[ -n "$client_id" && -n "$client_secret" ]] || {
    echo "Skipping $alias: credentials not configured"
    return 0
  }

  local existing
  existing="$(
    curl -sS -o /dev/null -w '%{http_code}' \
      "$(base_url)/admin/realms/$MY_REALM/identity-provider/instances/$alias" \
      -H "Authorization: Bearer $TOKEN"
  )"

  local method=POST endpoint="identity-provider/instances"
  if [[ "$existing" == "200" ]]; then
    method=PUT
    endpoint="identity-provider/instances/$alias"
  fi

  curl -fsS -o /dev/null \
    -X "$method" "$(base_url)/admin/realms/$MY_REALM/$endpoint" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary @- <<JSON
{
  "alias": "$alias",
  "providerId": "$provider",
  "enabled": true,
  "trustEmail": true,
  "storeToken": false,
  "authenticateByDefault": false,
  "linkOnly": false,
  "firstBrokerLoginFlowAlias": "first broker login",
  "config": {
    "clientId": "$client_id",
    "clientSecret": "$client_secret",
    "syncMode": "IMPORT"
  }
}
JSON
  echo "Configured identity provider: $alias"
}

configure_idp google google "${GOOGLE_CLIENT_ID:-}" "${GOOGLE_CLIENT_SECRET:-}"
configure_idp facebook facebook "${FACEBOOK_CLIENT_ID:-}" "${FACEBOOK_CLIENT_SECRET:-}"
configure_idp apple apple "${APPLE_CLIENT_ID:-}" "${APPLE_CLIENT_SECRET:-}"
