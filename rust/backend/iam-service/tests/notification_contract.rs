use chrono::Utc;
use iam_service::models::InternalNotificationMessage;
use notification_service::domain::notification::{NotificationChannel, NotificationMessage};
use serde_json::json;
use uuid::Uuid;

#[test]
fn recuperacao_de_senha_produz_contrato_aceito_pelo_notification_service() {
    let tenant_id = Uuid::new_v4();
    let message_id = Uuid::new_v4();
    let payload = InternalNotificationMessage {
        id: message_id,
        tenant_id,
        channel: "EMAIL",
        recipient: "usuario@exemplo.invalid".to_string(),
        template_key: "iam.password-reset",
        locale: "pt-BR".to_string(),
        subject: "Recuperação de senha".to_string(),
        body: "Conteúdo sintético de recuperação".to_string(),
        metadata: json!({"origem": "teste-integrado"}),
        correlation_id: Uuid::new_v4(),
        created_at: Utc::now(),
    };

    let recebido: NotificationMessage =
        serde_json::from_value(serde_json::to_value(payload).expect("serializa contrato IAM"))
            .expect("notification-service aceita contrato IAM");

    assert_eq!(recebido.id, message_id);
    assert_eq!(recebido.tenant_id, tenant_id);
    assert_eq!(recebido.channel, NotificationChannel::Email);
}
