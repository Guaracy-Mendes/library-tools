#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

"$SCRIPT_DIR/01-get-admin-token.sh"
"$SCRIPT_DIR/02-create-realm.sh"
"$SCRIPT_DIR/02a-configure-user-profile.sh"
"$SCRIPT_DIR/03-create-automation-client.sh"
"$SCRIPT_DIR/04-create-client-secret.sh"
"$SCRIPT_DIR/05-get-service-account-user.sh"
"$SCRIPT_DIR/07-get-realm-management-role-ids.sh"
"$SCRIPT_DIR/08-create-admin-roles-json.sh"
"$SCRIPT_DIR/09-assign-admin-roles.sh"
"$SCRIPT_DIR/06-get-automation-client-token.sh"
"$SCRIPT_DIR/10-create-realm-roles.sh" \
  ADMIN SYSTEM TENANTADMIN MANAGER SALES CUSTOMER
"$SCRIPT_DIR/11-create-realm-users.sh" \
  'ADMIN|admin@pec.ai|admin|ADMIN|00000000-0000-0000-0000-000000000000' \
  'SYSTEM|system@pec.ai|admin|SYSTEM,ADMIN|00000000-0000-0000-0000-000000000000'
"$SCRIPT_DIR/12-create-iam-api-client.sh"
"$SCRIPT_DIR/13-configure-social-idps.sh"

echo
echo "Bootstrap complete."
echo "Automation client secret: $(cat "$SCRIPT_DIR/.state/automation-client-secret")"
echo "IAM API client secret: $(cat "$SCRIPT_DIR/.state/iam-api-client-secret")"
