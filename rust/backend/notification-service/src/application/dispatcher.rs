use crate::{
    domain::{
        events::DomainEventEnvelope,
        notification::{DeliveryStatus, NotificationMessage},
    },
    error::{AppError, AppResult},
    state::SharedState,
};
use std::time::Instant;
use tracing::{error, info, warn};
use validator::Validate;

pub struct MessageDispatcher {
    state: SharedState,
}

impl MessageDispatcher {
    pub fn new(state: SharedState) -> Self {
        Self { state }
    }

    pub async fn dispatch(
        &self,
        message: NotificationMessage,
        attempt: u32,
    ) -> AppResult<DispatchOutcome> {
        message
            .validate()
            .map_err(|error| AppError::Validation(error.to_string()))?;

        let started = Instant::now();
        self.state.repository.ensure_delivery(&message).await?;

        match self.state.providers.send(&message).await {
            Ok(receipt) => {
                let event = DomainEventEnvelope::delivered(&message, &receipt.provider_reference);

                self.state
                    .repository
                    .mark_delivered(&message, attempt, &receipt.provider_reference, &event)
                    .await?;

                metrics::counter!("notification_delivery_total", "channel" => message.channel.as_str(), "status" => "delivered")
                    .increment(1);
                metrics::histogram!("notification_delivery_duration_seconds", "channel" => message.channel.as_str())
                    .record(started.elapsed().as_secs_f64());

                info!(
                    message_id = %message.id,
                    tenant_id = %message.tenant_id,
                    channel = message.channel.as_str(),
                    attempt,
                    provider_reference = %receipt.provider_reference,
                    "notification delivered"
                );

                Ok(DispatchOutcome::Delivered)
            }
            Err(error) if attempt < self.state.settings.message_max_attempts => {
                let error_text = error.to_string();
                self.state
                    .repository
                    .mark_retrying(&message, attempt, &error_text)
                    .await?;

                metrics::counter!("notification_delivery_total", "channel" => message.channel.as_str(), "status" => "retrying")
                    .increment(1);

                warn!(
                    message_id = %message.id,
                    tenant_id = %message.tenant_id,
                    channel = message.channel.as_str(),
                    attempt,
                    error = %error_text,
                    "notification delivery scheduled for retry"
                );

                Ok(DispatchOutcome::Retry {
                    next_attempt: attempt + 1,
                    error: error_text,
                })
            }
            Err(error) => {
                let error_text = error.to_string();
                let event = DomainEventEnvelope::failed(&message, &error_text);

                self.state
                    .repository
                    .mark_failed(&message, attempt, &error_text, &event)
                    .await?;

                self.state
                    .repository
                    .persist_log(
                        Some(message.tenant_id),
                        "messageConsumer",
                        "ERROR",
                        message.correlation_id,
                        serde_json::json!({
                            "message": message.storable(),
                            "attempt": attempt,
                            "error": error_text,
                            "status": DeliveryStatus::Failed.as_str(),
                        }),
                    )
                    .await?;

                metrics::counter!("notification_delivery_total", "channel" => message.channel.as_str(), "status" => "failed")
                    .increment(1);

                error!(
                    message_id = %message.id,
                    tenant_id = %message.tenant_id,
                    channel = message.channel.as_str(),
                    attempt,
                    error = %error_text,
                    "notification delivery permanently failed"
                );

                Ok(DispatchOutcome::Failed)
            }
        }
    }
}

#[derive(Debug)]
pub enum DispatchOutcome {
    Delivered,
    Retry { next_attempt: u32, error: String },
    Failed,
}
