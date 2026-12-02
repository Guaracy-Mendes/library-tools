#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

if curl -fsS "$(base_url)/admin/realms/$MY_REALM" \
  -H "Authorization: Bearer $TOKEN" >/dev/null 2>&1; then
  echo "Realm already exists: $MY_REALM"
  exit 0
fi

curl -fsS -D "$STATE_DIR/create-realm.headers" -o /dev/null \
  -X POST "$(base_url)/admin/realms" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  --data-binary @- <<JSON
{
  "realm": "$MY_REALM",
  "enabled": true,
  "displayName": "Peç.ai (Peças + AI) Autoparts E-Commerce System",
  "registrationAllowed": true,
  "resetPasswordAllowed": true,
  "loginWithEmailAllowed": true,
  "duplicateEmailsAllowed": false,
  "verifyEmail": true,
  "sslRequired": "external",
  "passwordPolicy": "hashAlgorithm(bcrypt) and hashIterations(12) and length(12)"
}
JSON

echo "Realm created: $MY_REALM"
