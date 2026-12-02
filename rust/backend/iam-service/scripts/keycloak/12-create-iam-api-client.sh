#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

EXISTING_UUID="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients?clientId=$LOGIN_CLIENT_ID" \
    -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty'
)"

if [[ -z "$EXISTING_UUID" ]]; then
  headers="$STATE_DIR/create-iam-api-client.headers"
  curl -fsS -D "$headers" -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/clients" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary @- <<JSON
{
  "clientId": "$LOGIN_CLIENT_ID",
  "name": "Peç.ai IAM API",
  "protocol": "openid-connect",
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": false,
  "standardFlowEnabled": true,
  "directAccessGrantsEnabled": true,
  "authorizationServicesEnabled": true,
  "enabled": true,
  "redirectUris": [
    "http://localhost:3000/auth/callback",
    "http://localhost:3100/auth/callback"
  ],
  "webOrigins": ["+"]
}
JSON
  location="$(awk 'BEGIN{IGNORECASE=1} /^Location:/{gsub("\r",""); print $2}' "$headers" | tail -1)"
  EXISTING_UUID="${location##*/}"
fi

printf '%s' "$EXISTING_UUID" | tee "$IAM_CLIENT_UUID_FILE"
curl -fsS -X POST \
  "$(base_url)/admin/realms/$MY_REALM/clients/$EXISTING_UUID/client-secret" \
  -H "Authorization: Bearer $TOKEN" \
  | jq -er '.value' | tee "$IAM_CLIENT_SECRET_FILE"

create_mapper() {
  local name="$1" body="$2"
  curl -fsS -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/clients/$EXISTING_UUID/protocol-mappers/models" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary "$body" || true
}

create_mapper "tenantId" '{
  "name":"tenantId",
  "protocol":"openid-connect",
  "protocolMapper":"oidc-usermodel-attribute-mapper",
  "consentRequired":false,
  "config":{
    "user.attribute":"tenantId",
    "claim.name":"tenantId",
    "jsonType.label":"String",
    "id.token.claim":"true",
    "access.token.claim":"true",
    "userinfo.token.claim":"true"
  }
}'

create_mapper "roles" '{
  "name":"roles",
  "protocol":"openid-connect",
  "protocolMapper":"oidc-usermodel-realm-role-mapper",
  "consentRequired":false,
  "config":{
    "claim.name":"roles",
    "jsonType.label":"String",
    "multivalued":"true",
    "id.token.claim":"true",
    "access.token.claim":"true",
    "userinfo.token.claim":"true"
  }
}'

create_mapper "audience" "{
  \"name\":\"iam-api-audience\",
  \"protocol\":\"openid-connect\",
  \"protocolMapper\":\"oidc-audience-mapper\",
  \"consentRequired\":false,
  \"config\":{
    \"included.client.audience\":\"$LOGIN_CLIENT_ID\",
    \"id.token.claim\":\"false\",
    \"access.token.claim\":\"true\"
  }
}"

echo "iam-api client configured"
