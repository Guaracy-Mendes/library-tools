#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${KEYCLOAK_STATE_DIR:-$SCRIPT_DIR/.state}"
mkdir -p "$STATE_DIR"

KEYCLOAK_HOST="${KEYCLOAK_HOST:-localhost:9191}"
KEYCLOAK_SCHEME="${KEYCLOAK_SCHEME:-http}"
MY_REALM="${MY_REALM:-pecai}"
ADMIN_USERNAME="${ADMIN_USERNAME:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-admin}"
AUTOMATION_CLIENT_ID="${AUTOMATION_CLIENT_ID:-automation-client}"
LOGIN_CLIENT_ID="${LOGIN_CLIENT_ID:-iam-api}"

ADMIN_TOKEN_FILE="$STATE_DIR/admin-token"
CLIENT_UUID_FILE="$STATE_DIR/automation-client-uuid"
CLIENT_SECRET_FILE="$STATE_DIR/automation-client-secret"
SERVICE_ACCOUNT_USER_ID_FILE="$STATE_DIR/service-account-user-id"
CLIENT_TOKEN_FILE="$STATE_DIR/client-token"
ROLE_IDS_FILE="$STATE_DIR/realm-management-role-ids.env"
ADMIN_ROLES_JSON="$STATE_DIR/admin-roles.json"
IAM_CLIENT_UUID_FILE="$STATE_DIR/iam-api-client-uuid"
IAM_CLIENT_SECRET_FILE="$STATE_DIR/iam-api-client-secret"

base_url() {
  printf '%s://%s' "$KEYCLOAK_SCHEME" "$KEYCLOAK_HOST"
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Required command not found: $1" >&2
    exit 1
  }
}

require_state() {
  local file="$1"
  [[ -s "$file" ]] || {
    echo "Required state file missing: $file" >&2
    exit 1
  }
}

admin_token() {
  require_state "$ADMIN_TOKEN_FILE"
  cat "$ADMIN_TOKEN_FILE"
}
