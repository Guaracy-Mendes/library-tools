use iam_service::{models::AuthContext, security::require_role_assignment};
use uuid::Uuid;

fn actor(role: &str) -> AuthContext {
    AuthContext {
        user_id: Uuid::new_v4(),
        tenant_id: Uuid::new_v4(),
        email: "test@example.invalid".into(),
        roles: vec![role.into()],
    }
}
#[test]
fn tenant_admin_cannot_grant_global_privileges() {
    assert!(require_role_assignment(&actor("TENANTADMIN"), &["ADMIN".into()]).is_err());
    assert!(require_role_assignment(&actor("TENANTADMIN"), &["SYSTEM".into()]).is_err());
    assert!(require_role_assignment(&actor("TENANTADMIN"), &["CUSTOMER".into()]).is_ok());
}
#[test]
fn only_system_can_grant_system() {
    assert!(require_role_assignment(&actor("ADMIN"), &["SYSTEM".into()]).is_err());
    assert!(require_role_assignment(&actor("SYSTEM"), &["SYSTEM".into()]).is_ok());
}
