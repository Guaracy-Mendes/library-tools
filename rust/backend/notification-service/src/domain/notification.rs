use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;
use validator::Validate;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "UPPERCASE")]
pub enum NotificationChannel {
    Sms,
    Email,
    Whatsapp,
}

impl NotificationChannel {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Sms => "SMS",
            Self::Email => "EMAIL",
            Self::Whatsapp => "WHATSAPP",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct NotificationMessage {
    pub id: Uuid,
    pub tenant_id: Uuid,
    pub channel: NotificationChannel,
    #[validate(length(min = 3, max = 320))]
    pub recipient: String,
    #[validate(length(min = 1, max = 200))]
    pub template_key: String,
    pub locale: Option<String>,
    pub subject: Option<String>,
    #[validate(length(min = 1, max = 100_000))]
    pub body: String,
    #[serde(default)]
    pub metadata: Value,
    pub correlation_id: Option<Uuid>,
    pub causation_id: Option<Uuid>,
    pub created_at: DateTime<Utc>,
}

/// A message whose `metadata.sensitive` is `true` (for example a one-time code) is delivered normally, but every copy
/// the service stores (inbox payload, failure log) has its `body` and `subject` replaced, so the secret exists only in
/// transit and at the provider.
pub const REDACTED: &str = "[redacted: sensitive]";

pub fn storable_payload(payload: &Value) -> Value {
    let sensitive = payload
        .get("metadata")
        .and_then(|m| m.get("sensitive"))
        .and_then(Value::as_bool)
        .unwrap_or(false);
    if !sensitive {
        return payload.clone();
    }
    let mut copy = payload.clone();
    if let Some(object) = copy.as_object_mut() {
        object.insert("body".to_owned(), Value::String(REDACTED.to_owned()));
        if object.get("subject").is_some_and(|s| !s.is_null()) {
            object.insert("subject".to_owned(), Value::String(REDACTED.to_owned()));
        }
    }
    copy
}

impl NotificationMessage {
    pub fn storable(&self) -> Value {
        storable_payload(&serde_json::to_value(self).unwrap_or(Value::Null))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LoggingMessage {
    pub id: Uuid,
    pub tenant_id: Option<Uuid>,
    pub source: String,
    pub level: Option<String>,
    pub correlation_id: Option<Uuid>,
    pub data: Value,
    pub timestamp: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatMessage {
    pub id: Uuid,
    pub tenant_id: Uuid,
    pub sender_id: Uuid,
    pub receiver_id: Uuid,
    pub timestamp: DateTime<Utc>,
    pub media_type: ChatMediaType,
    pub encrypted_message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ChatMediaType {
    Text,
    Audio,
}

#[derive(Debug, Clone)]
pub struct ProviderReceipt {
    pub provider_reference: String,
    pub accepted_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeliveryStatus {
    Pending,
    Retrying,
    Delivered,
    Failed,
}

impl DeliveryStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "PENDING",
            Self::Retrying => "RETRYING",
            Self::Delivered => "DELIVERED",
            Self::Failed => "FAILED",
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DeliveryView {
    pub id: Uuid,
    pub message_id: Uuid,
    pub tenant_id: Uuid,
    pub channel: String,
    pub recipient_masked: String,
    pub status: String,
    pub attempt_count: i32,
    pub provider_reference: Option<String>,
    pub last_error: Option<String>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn sensitive_messages_are_stored_without_body_or_subject() {
        let payload =
            json!({"body":"Code 123456","subject":"Your code","metadata":{"sensitive":true}});
        let stored = storable_payload(&payload);
        assert_eq!(stored["body"], REDACTED);
        assert_eq!(stored["subject"], REDACTED);
        assert_eq!(stored["metadata"]["sensitive"], true);
        let ordinary = json!({"body":"Hello","metadata":{}});
        assert_eq!(
            storable_payload(&ordinary),
            ordinary,
            "default behaviour is unchanged"
        );
        let no_subject = json!({"body":"x","subject":null,"metadata":{"sensitive":true}});
        assert!(storable_payload(&no_subject)["subject"].is_null());
    }
}
