use crate::domain::notification::NotificationMessage;
use chrono::{DateTime, Utc};
use serde::Serialize;
use serde_json::Value;
use uuid::Uuid;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DomainEventEnvelope {
    pub event_id: Uuid,
    pub event_name: String,
    pub event_version: u16,
    pub aggregate_id: Uuid,
    pub aggregate_type: String,
    pub tenant_id: Uuid,
    pub correlation_id: Option<Uuid>,
    pub causation_id: Option<Uuid>,
    pub occurred_at: DateTime<Utc>,
    pub producer: String,
    pub payload: Value,
}

impl DomainEventEnvelope {
    pub fn delivered(message: &NotificationMessage, provider_reference: &str) -> Self {
        Self {
            event_id: Uuid::new_v4(),
            event_name: "NotificationDelivered".to_owned(),
            event_version: 1,
            aggregate_id: message.id,
            aggregate_type: "Notification".to_owned(),
            tenant_id: message.tenant_id,
            correlation_id: message.correlation_id,
            causation_id: message.causation_id,
            occurred_at: Utc::now(),
            producer: "notification-service".to_owned(),
            payload: serde_json::json!({
                "messageId": message.id,
                "channel": message.channel.as_str(),
                "providerReference": provider_reference,
            }),
        }
    }

    pub fn failed(message: &NotificationMessage, error: &str) -> Self {
        Self {
            event_id: Uuid::new_v4(),
            event_name: "NotificationFailed".to_owned(),
            event_version: 1,
            aggregate_id: message.id,
            aggregate_type: "Notification".to_owned(),
            tenant_id: message.tenant_id,
            correlation_id: message.correlation_id,
            causation_id: message.causation_id,
            occurred_at: Utc::now(),
            producer: "notification-service".to_owned(),
            payload: serde_json::json!({
                "messageId": message.id,
                "channel": message.channel.as_str(),
                "error": error,
            }),
        }
    }
}
