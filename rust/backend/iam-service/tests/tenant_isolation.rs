use iam_service::{models::AuthContext, tenant::enforce_tenant};
use uuid::Uuid;

fn actor(tenant_id: Uuid, role: &str) -> AuthContext {
    AuthContext {
        user_id: Uuid::new_v4(),
        tenant_id,
        email: "teste@exemplo.invalid".to_string(),
        roles: vec![role.to_string()],
    }
}

#[test]
fn administrador_nao_recebe_acesso_implicito_a_outro_espaco() {
    let tenant_a = Uuid::new_v4();
    let tenant_b = Uuid::new_v4();

    assert!(enforce_tenant(tenant_b, &actor(tenant_a, "ADMIN")).is_err());
}

#[test]
fn identidade_tecnica_system_pode_executar_operacao_global_explicita() {
    let tenant_a = Uuid::new_v4();
    let tenant_b = Uuid::new_v4();

    assert!(enforce_tenant(tenant_b, &actor(tenant_a, "SYSTEM")).is_ok());
}
