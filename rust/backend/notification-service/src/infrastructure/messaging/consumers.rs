use crate::{
    application::dispatcher::{DispatchOutcome, MessageDispatcher},
    domain::notification::{LoggingMessage, NotificationMessage},
    error::{AppError, AppResult},
    infrastructure::messaging::rabbitmq::{delivery_payload, header_u32, RabbitMq},
    state::SharedState,
};
use futures_util::StreamExt;
use lapin::options::{BasicConsumeOptions, BasicRejectOptions};
use lapin::types::FieldTable;
use tokio::task::JoinHandle;
use tracing::{error, info, warn};
use uuid::Uuid;

pub async fn spawn_consumers(state: SharedState) -> AppResult<Vec<JoinHandle<()>>> {
    let message_state = state.clone();
    let logging_state = state.clone();

    let message_handle = tokio::spawn(async move {
        if let Err(error) = run_message_consumer(message_state).await {
            error!(%error, "messageConsumer stopped unexpectedly");
        }
    });

    let logging_handle = tokio::spawn(async move {
        if let Err(error) = run_logging_consumer(logging_state).await {
            error!(%error, "LogConsumer stopped unexpectedly");
        }
    });

    Ok(vec![message_handle, logging_handle])
}

async fn run_message_consumer(state: SharedState) -> AppResult<()> {
    let channel = state.rabbitmq.consumer_channel().await?;
    let mut consumer = channel
        .basic_consume(
            state.settings.rabbitmq_message_queue.clone().into(),
            "notification-service.messageConsumer".into(),
            BasicConsumeOptions::default(),
            FieldTable::default(),
        )
        .await?;

    info!("messageConsumer started");

    while let Some(delivery) = consumer.next().await {
        let delivery = delivery?;
        let payload = match delivery_payload(&delivery) {
            Ok(payload) => payload,
            Err(error) => {
                warn!(%error, "invalid message_topic payload moved to dead-letter queue");
                delivery
                    .reject(BasicRejectOptions { requeue: false })
                    .await?;
                continue;
            }
        };

        let message: NotificationMessage = match serde_json::from_value(payload.clone()) {
            Ok(message) => message,
            Err(error) => {
                state
                    .repository
                    .persist_log(
                        None,
                        "messageConsumer",
                        "ERROR",
                        None,
                        serde_json::json!({
                            "invalidPayload": payload,
                            "error": error.to_string(),
                        }),
                    )
                    .await?;
                delivery
                    .reject(BasicRejectOptions { requeue: false })
                    .await?;
                continue;
            }
        };

        let attempt = header_u32(delivery.properties.headers().as_ref(), "x-retry-count", 1);
        let claimed = state
            .repository
            .claim_inbox(
                message.id,
                "notification-service.messageConsumer",
                attempt as i32,
                &crate::domain::notification::storable_payload(&payload),
            )
            .await?;

        if !claimed {
            RabbitMq::ack(&delivery).await?;
            continue;
        }

        let dispatcher = MessageDispatcher::new(state.clone());

        match dispatcher.dispatch(message.clone(), attempt).await? {
            DispatchOutcome::Delivered | DispatchOutcome::Failed => {
                RabbitMq::ack(&delivery).await?;
            }
            DispatchOutcome::Retry {
                next_attempt,
                error,
            } => {
                state
                    .rabbitmq
                    .publish_retry(&state.settings, &message, next_attempt, &error)
                    .await?;
                RabbitMq::ack(&delivery).await?;
            }
        }
    }

    Err(AppError::Internal(
        "messageConsumer stream ended".to_owned(),
    ))
}

async fn run_logging_consumer(state: SharedState) -> AppResult<()> {
    let channel = state.rabbitmq.consumer_channel().await?;
    let mut consumer = channel
        .basic_consume(
            state.settings.rabbitmq_logging_queue.clone().into(),
            "notification-service.LogConsumer".into(),
            BasicConsumeOptions::default(),
            FieldTable::default(),
        )
        .await?;

    info!("LogConsumer started");

    while let Some(delivery) = consumer.next().await {
        let delivery = delivery?;
        let payload = delivery_payload(&delivery)?;

        let parsed = serde_json::from_value::<LoggingMessage>(payload.clone()).ok();
        let tenant_id = parsed.as_ref().and_then(|message| message.tenant_id);
        let correlation_id = parsed.as_ref().and_then(|message| message.correlation_id);
        let source = parsed
            .as_ref()
            .map(|message| message.source.as_str())
            .unwrap_or("logging_topic");
        let level = parsed
            .as_ref()
            .and_then(|message| message.level.as_deref())
            .unwrap_or("INFO");

        let message_id = parsed
            .as_ref()
            .map(|message| message.id)
            .unwrap_or_else(Uuid::new_v4);

        let claimed = state
            .repository
            .claim_inbox(message_id, "notification-service.LogConsumer", 1, &payload)
            .await?;

        if claimed {
            state
                .repository
                .persist_log(tenant_id, source, level, correlation_id, payload)
                .await?;
        }

        RabbitMq::ack(&delivery).await?;
    }

    Err(AppError::Internal("LogConsumer stream ended".to_owned()))
}
