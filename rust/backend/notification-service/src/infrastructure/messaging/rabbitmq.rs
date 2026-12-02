use crate::{
    config::Settings,
    error::{AppError, AppResult},
};
use lapin::{
    options::{
        BasicAckOptions, BasicPublishOptions, BasicQosOptions, ConfirmSelectOptions,
        ExchangeDeclareOptions, QueueBindOptions, QueueDeclareOptions,
    },
    types::{AMQPValue, FieldTable, LongString, ShortString},
    BasicProperties, Channel, Confirmation, Connection, ConnectionProperties, ExchangeKind,
};
use serde::Serialize;
use serde_json::Value;
use std::sync::Arc;

#[derive(Clone)]
pub struct RabbitMq {
    connection: Arc<Connection>,
    channel: Channel,
}

impl RabbitMq {
    pub async fn connect(settings: &Settings) -> AppResult<Self> {
        let connection =
            Connection::connect(&settings.rabbitmq_url, ConnectionProperties::default()).await?;

        let channel = connection.create_channel().await?;
        channel
            .basic_qos(settings.rabbitmq_prefetch, BasicQosOptions::default())
            .await?;
        channel
            .confirm_select(ConfirmSelectOptions::default())
            .await?;

        Ok(Self {
            connection: Arc::new(connection),
            channel,
        })
    }

    pub async fn declare_topology(&self, settings: &Settings) -> AppResult<()> {
        for exchange in [
            &settings.rabbitmq_message_exchange,
            &settings.rabbitmq_logging_exchange,
            &settings.rabbitmq_chat_exchange,
            &settings.rabbitmq_event_exchange,
            &settings.rabbitmq_dead_letter_exchange,
        ] {
            self.channel
                .exchange_declare(
                    exchange.clone().into(),
                    ExchangeKind::Topic,
                    ExchangeDeclareOptions {
                        durable: true,
                        ..Default::default()
                    },
                    FieldTable::default(),
                )
                .await?;
        }

        self.channel
            .exchange_declare(
                settings.rabbitmq_retry_exchange.clone().into(),
                ExchangeKind::Direct,
                ExchangeDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                FieldTable::default(),
            )
            .await?;

        let mut message_arguments = FieldTable::default();
        message_arguments.insert(
            ShortString::from("x-queue-type"),
            AMQPValue::LongString(LongString::from("quorum")),
        );
        message_arguments.insert(
            ShortString::from("x-dead-letter-exchange"),
            AMQPValue::LongString(LongString::from(
                settings.rabbitmq_dead_letter_exchange.clone(),
            )),
        );

        self.channel
            .queue_declare(
                settings.rabbitmq_message_queue.clone().into(),
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                message_arguments,
            )
            .await?;

        self.channel
            .queue_bind(
                settings.rabbitmq_message_queue.clone().into(),
                settings.rabbitmq_message_exchange.clone().into(),
                "notification.send.#".into(),
                QueueBindOptions::default(),
                FieldTable::default(),
            )
            .await?;

        let mut logging_arguments = FieldTable::default();
        logging_arguments.insert(
            ShortString::from("x-queue-type"),
            AMQPValue::LongString(LongString::from("quorum")),
        );

        self.channel
            .queue_declare(
                settings.rabbitmq_logging_queue.clone().into(),
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                logging_arguments,
            )
            .await?;

        self.channel
            .queue_bind(
                settings.rabbitmq_logging_queue.clone().into(),
                settings.rabbitmq_logging_exchange.clone().into(),
                "#".into(),
                QueueBindOptions::default(),
                FieldTable::default(),
            )
            .await?;

        let mut retry_arguments = FieldTable::default();
        retry_arguments.insert(
            ShortString::from("x-message-ttl"),
            AMQPValue::LongInt(settings.message_retry_delay_ms),
        );
        retry_arguments.insert(
            ShortString::from("x-dead-letter-exchange"),
            AMQPValue::LongString(LongString::from(settings.rabbitmq_message_exchange.clone())),
        );
        retry_arguments.insert(
            ShortString::from("x-dead-letter-routing-key"),
            AMQPValue::LongString(LongString::from("notification.send.retry")),
        );

        self.channel
            .queue_declare(
                settings.rabbitmq_retry_queue.clone().into(),
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                retry_arguments,
            )
            .await?;

        self.channel
            .queue_bind(
                settings.rabbitmq_retry_queue.clone().into(),
                settings.rabbitmq_retry_exchange.clone().into(),
                "retry".into(),
                QueueBindOptions::default(),
                FieldTable::default(),
            )
            .await?;

        self.channel
            .queue_declare(
                settings.rabbitmq_dead_letter_queue.clone().into(),
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                FieldTable::default(),
            )
            .await?;

        self.channel
            .queue_bind(
                settings.rabbitmq_dead_letter_queue.clone().into(),
                settings.rabbitmq_dead_letter_exchange.clone().into(),
                "#".into(),
                QueueBindOptions::default(),
                FieldTable::default(),
            )
            .await?;

        Ok(())
    }

    pub async fn consumer_channel(&self) -> AppResult<Channel> {
        let channel = self.connection.create_channel().await?;
        Ok(channel)
    }

    pub async fn publish_json<T: Serialize>(
        &self,
        exchange: &str,
        routing_key: &str,
        payload: &T,
        headers: FieldTable,
    ) -> AppResult<()> {
        let body = serde_json::to_vec(payload)?;
        let confirmation = self
            .channel
            .basic_publish(
                exchange.into(),
                routing_key.into(),
                BasicPublishOptions::default(),
                &body,
                BasicProperties::default()
                    .with_content_type(ShortString::from("application/json"))
                    .with_delivery_mode(2)
                    .with_headers(headers),
            )
            .await?
            .await?;

        match confirmation {
            Confirmation::Ack(_) | Confirmation::NotRequested => Ok(()),
            Confirmation::Nack(_) => Err(AppError::Internal(
                "RabbitMQ negatively acknowledged publication".to_owned(),
            )),
        }
    }

    pub async fn publish_retry<T: Serialize>(
        &self,
        settings: &Settings,
        payload: &T,
        next_attempt: u32,
        last_error: &str,
    ) -> AppResult<()> {
        let mut headers = FieldTable::default();
        headers.insert(
            ShortString::from("x-retry-count"),
            AMQPValue::LongUInt(next_attempt),
        );
        headers.insert(
            ShortString::from("x-last-error"),
            AMQPValue::LongString(LongString::from(last_error.to_owned())),
        );

        self.publish_json(&settings.rabbitmq_retry_exchange, "retry", payload, headers)
            .await
    }

    pub async fn ack(delivery: &lapin::message::Delivery) -> AppResult<()> {
        delivery.ack(BasicAckOptions::default()).await?;
        Ok(())
    }
}

pub fn header_u32(headers: Option<&FieldTable>, key: &str, default: u32) -> u32 {
    let Some(headers) = headers else {
        return default;
    };

    match headers.inner().get(&ShortString::from(key)) {
        Some(AMQPValue::LongUInt(value)) => *value,
        Some(AMQPValue::LongInt(value)) if *value >= 0 => *value as u32,
        Some(AMQPValue::ShortUInt(value)) => *value as u32,
        _ => default,
    }
}

pub fn delivery_payload(delivery: &lapin::message::Delivery) -> AppResult<Value> {
    Ok(serde_json::from_slice(&delivery.data)?)
}
