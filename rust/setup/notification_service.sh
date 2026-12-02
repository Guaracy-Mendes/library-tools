#!/usr/bin/env bash
set -euo pipefail

resolve_pecai_root() {
  local input="${1:-${PECAI_ROOT:-$(pwd)}}"
  input="$(cd "$input" 2>/dev/null && pwd || printf '%s' "$input")"

  if [[ "$(basename "$input")" == "pecai" ]]; then
    printf '%s' "$input"
  elif [[ -d "$input/pecai" ]]; then
    printf '%s' "$input/pecai"
  else
    printf '%s' "$input/pecai"
  fi
}

PEC_ROOT="$(resolve_pecai_root "${1:-}")"
TIMESTAMP="$(date +%Y%m%d%H%M%S)"
SERVICE_DIR="$PEC_ROOT/backend/notification-service"

mkdir -p "$PEC_ROOT"

backup_path() {
  local path="$1"
  local label="$2"
  if [[ -e "$path" ]]; then
    mv "$path" "${path}.bak.${label}-${TIMESTAMP}"
    printf 'Backed up %s to %s\n' "$path" "${path}.bak.${label}-${TIMESTAMP}"
  fi
}

backup_path "$SERVICE_DIR" "notification-rebuild"
backup_path "$PEC_ROOT/deploy/k8s/notification-service" "notification-rebuild"
backup_path "$PEC_ROOT/deploy/podman/notification-service" "notification-rebuild"

mkdir -p \
  "$SERVICE_DIR" \
  "$PEC_ROOT/deploy/k8s/notification-service" \
  "$PEC_ROOT/deploy/podman/notification-service" \
  "$PEC_ROOT/shared/contracts/openapi" \
  "$PEC_ROOT/shared/contracts/events/notification" \
  "$PEC_ROOT/shared/i18n/notification-service" \
  "$PEC_ROOT/scripts/rabbitmq"

write_file() {
  local relative="$1"
  local target="$PEC_ROOT/$relative"
  mkdir -p "$(dirname "$target")"
  cat >"$target"
}

if [[ ! -f "$PEC_ROOT/Cargo.toml" ]]; then
write_file "Cargo.toml" <<'__PECAI_NOTIFICATION_FILE__'
[workspace]
members = ["backend/*-service", "shared/rust/*", "tools/*"]
resolver = "2"

[workspace.package]
edition = "2021"
license = "Proprietary"
version = "1.0.0"
__PECAI_NOTIFICATION_FILE__
fi

write_file "backend/notification-service/Cargo.toml" <<'__PECAI_NOTIFICATION_FILE__'
[package]
name = "notification-service"
version = "1.0.0"
edition = "2021"
license = "Proprietary"
publish = false

[dependencies]
anyhow = "1"
async-trait = "0.1"
axum = { version = "0.8", features = ["macros", "json"] }
chrono = { version = "0.4", features = ["serde"] }
dashmap = "6"
futures-util = "0.3"
http = "1"
lapin = { version = "2.5", default-features = false, features = ["rustls"] }
metrics = "0.24"
metrics-exporter-prometheus = "0.17"
opentelemetry = "0.32"
opentelemetry_sdk = "0.32"
reqwest = { version = "0.12", default-features = false, features = ["json", "rustls"] }
rust-i18n = "3"
secrecy = { version = "0.10", features = ["serde"] }
serde = { version = "1", features = ["derive"] }
serde_json = "1"
sqlx = { version = "0.8", features = ["runtime-tokio-rustls", "postgres", "uuid", "chrono", "json", "migrate"] }
thiserror = "2"
tokio = { version = "1", features = ["full"] }
tokio-amqp = "2"
tower = { version = "0.5", features = ["timeout", "limit", "util"] }
tower-http = { version = "0.6", features = ["compression-full", "cors", "request-id", "trace", "limit"] }
tracing = "0.1"
tracing-subscriber = { version = "0.3", features = ["env-filter", "json"] }
uuid = { version = "1", features = ["v4", "serde"] }
validator = { version = "0.20", features = ["derive"] }

[dev-dependencies]
mockall = "0.13"
testcontainers = "0.25"
tower-test = "0.4"
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/rust-toolchain.toml" <<'__PECAI_NOTIFICATION_FILE__'
[toolchain]
channel = "stable"
components = ["rustfmt", "clippy"]
targets = ["x86_64-unknown-linux-musl"]
profile = "minimal"
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/.env.example" <<'__PECAI_NOTIFICATION_FILE__'
APP_ENV=local
SERVICE_NAME=notification-service
HTTP_HOST=0.0.0.0
HTTP_PORT=9292
DATABASE_URL=postgres://notification:password@127.0.0.1:5432/notification
RABBITMQ_URL=amqp://admin:admin@127.0.0.1:5672/%2f

RABBITMQ_MESSAGE_EXCHANGE=message_topic
RABBITMQ_LOGGING_EXCHANGE=logging_topic
RABBITMQ_CHAT_EXCHANGE=chat_topic
RABBITMQ_EVENT_EXCHANGE=event_topic
RABBITMQ_RETRY_EXCHANGE=message_topic.retry
RABBITMQ_DEAD_LETTER_EXCHANGE=message_topic.dlx
RABBITMQ_MESSAGE_QUEUE=notification.message.v1
RABBITMQ_LOGGING_QUEUE=notification.logging.v1
RABBITMQ_RETRY_QUEUE=notification.message.retry.120s
RABBITMQ_DEAD_LETTER_QUEUE=notification.message.dead.v1
RABBITMQ_PREFETCH=32

MESSAGE_MAX_ATTEMPTS=3
MESSAGE_RETRY_DELAY_MS=120000
OUTBOUND_TIMEOUT_MS=15000
CIRCUIT_BREAKER_FAILURE_THRESHOLD=5
CIRCUIT_BREAKER_OPEN_MS=60000
HTTP_RATE_LIMIT_PER_MINUTE=120
HTTP_INTERNAL_TOKEN=replace-me

EMAIL_PROVIDER_URL=http://email-provider.local/send
EMAIL_PROVIDER_TOKEN=replace-me
SMS_PROVIDER_URL=http://sms-provider.local/send
SMS_PROVIDER_TOKEN=replace-me
WHATSAPP_PROVIDER_URL=http://whatsapp-provider.local/send
WHATSAPP_PROVIDER_TOKEN=replace-me

RUST_LOG=notification_service=info,tower_http=info,lapin=warn
OTEL_SERVICE_NAME=notification-service
OTEL_EXPORTER_OTLP_ENDPOINT=
DEFAULT_LOCALE=pt-BR
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/lib.rs" <<'__PECAI_NOTIFICATION_FILE__'
rust-i18n::i18n!("locales", fallback = "pt-BR");

pub mod application;
pub mod config;
pub mod domain;
pub mod error;
pub mod infrastructure;
pub mod presentation;
pub mod state;

pub use state::AppState;
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/main.rs" <<'__PECAI_NOTIFICATION_FILE__'
use anyhow::Context;
use notification_service::{
    config::Settings,
    infrastructure::{
        messaging::{consumers::spawn_consumers, outbox::spawn_outbox_worker, rabbitmq::RabbitMq},
        persistence::NotificationRepository,
        telemetry,
    },
    presentation::router,
    AppState,
};
use sqlx::postgres::PgPoolOptions;
use std::{net::SocketAddr, sync::Arc};
use tokio::signal;
use tracing::{error, info};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let settings = Settings::from_env().context("invalid notification-service configuration")?;
    let metrics = telemetry::init(&settings)?;

    let database = PgPoolOptions::new()
        .max_connections(settings.database_max_connections)
        .acquire_timeout(settings.database_connect_timeout)
        .connect(&settings.database_url)
        .await
        .context("failed to connect to PostgreSQL")?;

    sqlx::migrate!("./migrations")
        .run(&database)
        .await
        .context("failed to run notification-service migrations")?;

    let repository = NotificationRepository::new(database);
    let rabbitmq = RabbitMq::connect(&settings).await?;
    rabbitmq.declare_topology(&settings).await?;

    let state = Arc::new(AppState::new(
        settings.clone(),
        repository,
        rabbitmq,
        metrics,
    ));

    let consumer_handles = spawn_consumers(state.clone()).await?;
    let outbox_handle = spawn_outbox_worker(state.clone());

    let address: SocketAddr = format!("{}:{}", settings.http_host, settings.http_port)
        .parse()
        .context("invalid HTTP listen address")?;

    let listener = tokio::net::TcpListener::bind(address)
        .await
        .context("failed to bind HTTP listener")?;

    info!(%address, "notification-service started");

    let server = axum::serve(
        listener,
        router(state.clone()).into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(shutdown_signal());

    if let Err(error) = server.await {
        error!(%error, "HTTP server terminated unexpectedly");
    }

    outbox_handle.abort();
    for handle in consumer_handles {
        handle.abort();
    }

    Ok(())
}

async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = signal::ctrl_c().await;
    };

    #[cfg(unix)]
    let terminate = async {
        let mut signal = signal::unix::signal(signal::unix::SignalKind::terminate())
            .expect("failed to register SIGTERM handler");
        signal.recv().await;
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }

    tracing::info!("shutdown signal received");
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/config.rs" <<'__PECAI_NOTIFICATION_FILE__'
use anyhow::{Context, Result};
use secrecy::SecretString;
use std::{env, time::Duration};

#[derive(Clone)]
pub struct ProviderSettings {
    pub url: String,
    pub token: SecretString,
}

#[derive(Clone)]
pub struct Settings {
    pub app_env: String,
    pub service_name: String,
    pub http_host: String,
    pub http_port: u16,
    pub database_url: String,
    pub database_max_connections: u32,
    pub database_connect_timeout: Duration,
    pub rabbitmq_url: String,
    pub rabbitmq_message_exchange: String,
    pub rabbitmq_logging_exchange: String,
    pub rabbitmq_chat_exchange: String,
    pub rabbitmq_event_exchange: String,
    pub rabbitmq_retry_exchange: String,
    pub rabbitmq_dead_letter_exchange: String,
    pub rabbitmq_message_queue: String,
    pub rabbitmq_logging_queue: String,
    pub rabbitmq_retry_queue: String,
    pub rabbitmq_dead_letter_queue: String,
    pub rabbitmq_prefetch: u16,
    pub message_max_attempts: u32,
    pub message_retry_delay_ms: i32,
    pub outbound_timeout: Duration,
    pub circuit_breaker_failure_threshold: u32,
    pub circuit_breaker_open_duration: Duration,
    pub http_rate_limit_per_minute: u32,
    pub http_internal_token: SecretString,
    pub email_provider: ProviderSettings,
    pub sms_provider: ProviderSettings,
    pub whatsapp_provider: ProviderSettings,
    pub default_locale: String,
    pub otel_service_name: String,
    pub otel_exporter_otlp_endpoint: Option<String>,
}

impl Settings {
    pub fn from_env() -> Result<Self> {
        Ok(Self {
            app_env: get("APP_ENV", "local"),
            service_name: get("SERVICE_NAME", "notification-service"),
            http_host: get("HTTP_HOST", "0.0.0.0"),
            http_port: parse("HTTP_PORT", 9292)?,
            database_url: required("DATABASE_URL")?,
            database_max_connections: parse("DATABASE_MAX_CONNECTIONS", 20)?,
            database_connect_timeout: Duration::from_millis(parse(
                "DATABASE_CONNECT_TIMEOUT_MS",
                5000_u64,
            )?),
            rabbitmq_url: required("RABBITMQ_URL")?,
            rabbitmq_message_exchange: get("RABBITMQ_MESSAGE_EXCHANGE", "message_topic"),
            rabbitmq_logging_exchange: get("RABBITMQ_LOGGING_EXCHANGE", "logging_topic"),
            rabbitmq_chat_exchange: get("RABBITMQ_CHAT_EXCHANGE", "chat_topic"),
            rabbitmq_event_exchange: get("RABBITMQ_EVENT_EXCHANGE", "event_topic"),
            rabbitmq_retry_exchange: get("RABBITMQ_RETRY_EXCHANGE", "message_topic.retry"),
            rabbitmq_dead_letter_exchange: get(
                "RABBITMQ_DEAD_LETTER_EXCHANGE",
                "message_topic.dlx",
            ),
            rabbitmq_message_queue: get("RABBITMQ_MESSAGE_QUEUE", "notification.message.v1"),
            rabbitmq_logging_queue: get("RABBITMQ_LOGGING_QUEUE", "notification.logging.v1"),
            rabbitmq_retry_queue: get(
                "RABBITMQ_RETRY_QUEUE",
                "notification.message.retry.120s",
            ),
            rabbitmq_dead_letter_queue: get(
                "RABBITMQ_DEAD_LETTER_QUEUE",
                "notification.message.dead.v1",
            ),
            rabbitmq_prefetch: parse("RABBITMQ_PREFETCH", 32)?,
            message_max_attempts: parse("MESSAGE_MAX_ATTEMPTS", 3)?,
            message_retry_delay_ms: parse("MESSAGE_RETRY_DELAY_MS", 120_000)?,
            outbound_timeout: Duration::from_millis(parse("OUTBOUND_TIMEOUT_MS", 15_000_u64)?),
            circuit_breaker_failure_threshold: parse(
                "CIRCUIT_BREAKER_FAILURE_THRESHOLD",
                5,
            )?,
            circuit_breaker_open_duration: Duration::from_millis(parse(
                "CIRCUIT_BREAKER_OPEN_MS",
                60_000_u64,
            )?),
            http_rate_limit_per_minute: parse("HTTP_RATE_LIMIT_PER_MINUTE", 120)?,
            http_internal_token: SecretString::from(required("HTTP_INTERNAL_TOKEN")?),
            email_provider: ProviderSettings {
                url: required("EMAIL_PROVIDER_URL")?,
                token: SecretString::from(required("EMAIL_PROVIDER_TOKEN")?),
            },
            sms_provider: ProviderSettings {
                url: required("SMS_PROVIDER_URL")?,
                token: SecretString::from(required("SMS_PROVIDER_TOKEN")?),
            },
            whatsapp_provider: ProviderSettings {
                url: required("WHATSAPP_PROVIDER_URL")?,
                token: SecretString::from(required("WHATSAPP_PROVIDER_TOKEN")?),
            },
            default_locale: get("DEFAULT_LOCALE", "pt-BR"),
            otel_service_name: get("OTEL_SERVICE_NAME", "notification-service"),
            otel_exporter_otlp_endpoint: env::var("OTEL_EXPORTER_OTLP_ENDPOINT")
                .ok()
                .filter(|value| !value.trim().is_empty()),
        })
    }

    pub fn internal_token_matches(&self, candidate: &str) -> bool {
        self.http_internal_token.expose_secret() == candidate
    }
}

fn get(key: &str, default: &str) -> String {
    env::var(key).unwrap_or_else(|_| default.to_owned())
}

fn required(key: &str) -> Result<String> {
    env::var(key).with_context(|| format!("missing required environment variable {key}"))
}

fn parse<T>(key: &str, default: T) -> Result<T>
where
    T: std::str::FromStr + ToString,
    T::Err: std::error::Error + Send + Sync + 'static,
{
    env::var(key)
        .unwrap_or_else(|_| default.to_string())
        .parse()
        .with_context(|| format!("invalid value for {key}"))
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/error.rs" <<'__PECAI_NOTIFICATION_FILE__'
use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use serde::Serialize;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum AppError {
    #[error("validation error: {0}")]
    Validation(String),
    #[error("unauthorized")]
    Unauthorized,
    #[error("resource not found")]
    NotFound,
    #[error("rate limit exceeded")]
    RateLimited,
    #[error("provider circuit is open")]
    CircuitOpen,
    #[error("provider timeout")]
    Timeout,
    #[error("provider error: {0}")]
    Provider(String),
    #[error("database error: {0}")]
    Database(#[from] sqlx::Error),
    #[error("RabbitMQ error: {0}")]
    RabbitMq(#[from] lapin::Error),
    #[error("serialization error: {0}")]
    Serialization(#[from] serde_json::Error),
    #[error("internal error: {0}")]
    Internal(String),
}

pub type AppResult<T> = Result<T, AppError>;

#[derive(Serialize)]
struct ErrorEnvelope {
    data: Option<serde_json::Value>,
    meta: serde_json::Value,
    errors: Vec<ErrorItem>,
}

#[derive(Serialize)]
struct ErrorItem {
    status_code: u16,
    error: String,
    message: String,
    details: Vec<String>,
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let (status, code) = match &self {
            AppError::Validation(_) => (StatusCode::BAD_REQUEST, "VALIDATION_ERROR"),
            AppError::Unauthorized => (StatusCode::UNAUTHORIZED, "UNAUTHORIZED"),
            AppError::NotFound => (StatusCode::NOT_FOUND, "NOT_FOUND"),
            AppError::RateLimited => (StatusCode::TOO_MANY_REQUESTS, "RATE_LIMITED"),
            AppError::CircuitOpen => (StatusCode::SERVICE_UNAVAILABLE, "CIRCUIT_OPEN"),
            AppError::Timeout => (StatusCode::GATEWAY_TIMEOUT, "PROVIDER_TIMEOUT"),
            AppError::Provider(_) => (StatusCode::BAD_GATEWAY, "PROVIDER_ERROR"),
            AppError::Database(_) | AppError::RabbitMq(_) | AppError::Serialization(_) | AppError::Internal(_) => {
                (StatusCode::INTERNAL_SERVER_ERROR, "INTERNAL_ERROR")
            }
        };

        let payload = ErrorEnvelope {
            data: None,
            meta: serde_json::json!({}),
            errors: vec![ErrorItem {
                status_code: status.as_u16(),
                error: code.to_owned(),
                message: self.to_string(),
                details: Vec::new(),
            }],
        };

        (status, Json(payload)).into_response()
    }
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/state.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::{
    config::Settings,
    infrastructure::{
        messaging::rabbitmq::RabbitMq,
        persistence::NotificationRepository,
        providers::ProviderRegistry,
        telemetry::MetricsHandle,
    },
};
use std::sync::Arc;

pub struct AppState {
    pub settings: Settings,
    pub repository: NotificationRepository,
    pub rabbitmq: RabbitMq,
    pub providers: ProviderRegistry,
    pub metrics: MetricsHandle,
}

impl AppState {
    pub fn new(
        settings: Settings,
        repository: NotificationRepository,
        rabbitmq: RabbitMq,
        metrics: MetricsHandle,
    ) -> Self {
        let providers = ProviderRegistry::new(&settings);

        Self {
            settings,
            repository,
            rabbitmq,
            providers,
            metrics,
        }
    }
}

pub type SharedState = Arc<AppState>;
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/domain/mod.rs" <<'__PECAI_NOTIFICATION_FILE__'
pub mod events;
pub mod notification;
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/domain/notification.rs" <<'__PECAI_NOTIFICATION_FILE__'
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
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/domain/events.rs" <<'__PECAI_NOTIFICATION_FILE__'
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
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/application/mod.rs" <<'__PECAI_NOTIFICATION_FILE__'
pub mod dispatcher;
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/application/dispatcher.rs" <<'__PECAI_NOTIFICATION_FILE__'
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
        self.state
            .repository
            .ensure_delivery(&message)
            .await?;

        match self.state.providers.send(&message).await {
            Ok(receipt) => {
                let event = DomainEventEnvelope::delivered(
                    &message,
                    &receipt.provider_reference,
                );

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
                            "message": message,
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
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/mod.rs" <<'__PECAI_NOTIFICATION_FILE__'
pub mod i18n;
pub mod messaging;
pub mod persistence;
pub mod providers;
pub mod resilience;
pub mod telemetry;
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/i18n.rs" <<'__PECAI_NOTIFICATION_FILE__'
use std::borrow::Cow;

pub fn normalize_locale(locale: Option<&str>) -> &'static str {
    match locale.unwrap_or("pt-BR").to_ascii_lowercase().as_str() {
        "en" | "en-us" => "en",
        "es" | "es-mx" => "es-MX",
        _ => "pt-BR",
    }
}

pub fn translate(key: &str, locale: Option<&str>) -> Cow<'static, str> {
    let locale = normalize_locale(locale);
    rust-i18n::t!(key, locale = locale)
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/resilience.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::error::{AppError, AppResult};
use dashmap::DashMap;
use std::{
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::sync::Mutex;

#[derive(Clone)]
pub struct CircuitBreaker {
    inner: Arc<Mutex<CircuitState>>,
    failure_threshold: u32,
    open_duration: Duration,
}

#[derive(Debug)]
struct CircuitState {
    consecutive_failures: u32,
    open_until: Option<Instant>,
}

impl CircuitBreaker {
    pub fn new(failure_threshold: u32, open_duration: Duration) -> Self {
        Self {
            inner: Arc::new(Mutex::new(CircuitState {
                consecutive_failures: 0,
                open_until: None,
            })),
            failure_threshold,
            open_duration,
        }
    }

    pub async fn execute<F, Fut, T>(&self, operation: F) -> AppResult<T>
    where
        F: FnOnce() -> Fut,
        Fut: std::future::Future<Output = AppResult<T>>,
    {
        {
            let mut state = self.inner.lock().await;
            if let Some(open_until) = state.open_until {
                if Instant::now() < open_until {
                    return Err(AppError::CircuitOpen);
                }
                state.open_until = None;
                state.consecutive_failures = 0;
            }
        }

        match operation().await {
            Ok(value) => {
                let mut state = self.inner.lock().await;
                state.consecutive_failures = 0;
                state.open_until = None;
                Ok(value)
            }
            Err(error) => {
                let mut state = self.inner.lock().await;
                state.consecutive_failures += 1;
                if state.consecutive_failures >= self.failure_threshold {
                    state.open_until = Some(Instant::now() + self.open_duration);
                }
                Err(error)
            }
        }
    }
}

#[derive(Clone)]
pub struct FixedWindowRateLimiter {
    limit: u32,
    windows: Arc<DashMap<String, RateWindow>>,
}

#[derive(Clone, Copy)]
struct RateWindow {
    started_at: Instant,
    count: u32,
}

impl FixedWindowRateLimiter {
    pub fn new(limit: u32) -> Self {
        Self {
            limit,
            windows: Arc::new(DashMap::new()),
        }
    }

    pub fn check(&self, key: &str) -> bool {
        let now = Instant::now();
        let mut window = self.windows.entry(key.to_owned()).or_insert(RateWindow {
            started_at: now,
            count: 0,
        });

        if now.duration_since(window.started_at) >= Duration::from_secs(60) {
            window.started_at = now;
            window.count = 0;
        }

        if window.count >= self.limit {
            return false;
        }

        window.count += 1;
        true
    }
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/providers.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::{
    config::{ProviderSettings, Settings},
    domain::notification::{NotificationChannel, NotificationMessage, ProviderReceipt},
    error::{AppError, AppResult},
    infrastructure::resilience::CircuitBreaker,
};
use async_trait::async_trait;
use chrono::Utc;
use reqwest::Client;
use secrecy::ExposeSecret;
use serde::Serialize;
use std::{sync::Arc, time::Duration};
use tokio::time::timeout;
use uuid::Uuid;

#[async_trait]
pub trait NotificationProvider: Send + Sync {
    async fn send(&self, message: &NotificationMessage) -> AppResult<ProviderReceipt>;
}

#[derive(Clone)]
pub struct ProviderRegistry {
    email: Arc<HttpNotificationProvider>,
    sms: Arc<HttpNotificationProvider>,
    whatsapp: Arc<HttpNotificationProvider>,
}

impl ProviderRegistry {
    pub fn new(settings: &Settings) -> Self {
        Self {
            email: Arc::new(HttpNotificationProvider::new(
                "email",
                settings.email_provider.clone(),
                settings.outbound_timeout,
                settings.circuit_breaker_failure_threshold,
                settings.circuit_breaker_open_duration,
            )),
            sms: Arc::new(HttpNotificationProvider::new(
                "sms",
                settings.sms_provider.clone(),
                settings.outbound_timeout,
                settings.circuit_breaker_failure_threshold,
                settings.circuit_breaker_open_duration,
            )),
            whatsapp: Arc::new(HttpNotificationProvider::new(
                "whatsapp",
                settings.whatsapp_provider.clone(),
                settings.outbound_timeout,
                settings.circuit_breaker_failure_threshold,
                settings.circuit_breaker_open_duration,
            )),
        }
    }

    pub async fn send(&self, message: &NotificationMessage) -> AppResult<ProviderReceipt> {
        match message.channel {
            NotificationChannel::Email => self.email.send(message).await,
            NotificationChannel::Sms => self.sms.send(message).await,
            NotificationChannel::Whatsapp => self.whatsapp.send(message).await,
        }
    }
}

pub struct HttpNotificationProvider {
    provider_name: &'static str,
    settings: ProviderSettings,
    client: Client,
    timeout: Duration,
    circuit_breaker: CircuitBreaker,
}

impl HttpNotificationProvider {
    fn new(
        provider_name: &'static str,
        settings: ProviderSettings,
        timeout: Duration,
        failure_threshold: u32,
        open_duration: Duration,
    ) -> Self {
        Self {
            provider_name,
            settings,
            client: Client::builder()
                .connect_timeout(Duration::from_secs(5))
                .build()
                .expect("failed to build outbound provider client"),
            timeout,
            circuit_breaker: CircuitBreaker::new(failure_threshold, open_duration),
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ProviderRequest<'a> {
    message_id: Uuid,
    tenant_id: Uuid,
    recipient: &'a str,
    template_key: &'a str,
    locale: &'a str,
    subject: &'a Option<String>,
    body: &'a str,
    metadata: &'a serde_json::Value,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProviderResponse {
    provider_reference: Option<String>,
}

#[async_trait]
impl NotificationProvider for HttpNotificationProvider {
    async fn send(&self, message: &NotificationMessage) -> AppResult<ProviderReceipt> {
        let locale = message.locale.as_deref().unwrap_or("pt-BR");
        let request = ProviderRequest {
            message_id: message.id,
            tenant_id: message.tenant_id,
            recipient: &message.recipient,
            template_key: &message.template_key,
            locale,
            subject: &message.subject,
            body: &message.body,
            metadata: &message.metadata,
        };

        self.circuit_breaker
            .execute(|| async {
                let response = timeout(
                    self.timeout,
                    self.client
                        .post(&self.settings.url)
                        .bearer_auth(self.settings.token.expose_secret())
                        .header("X-Idempotency-Key", message.id.to_string())
                        .json(&request)
                        .send(),
                )
                .await
                .map_err(|_| AppError::Timeout)?
                .map_err(|error| AppError::Provider(error.to_string()))?;

                if !response.status().is_success() {
                    let status = response.status();
                    let body = response.text().await.unwrap_or_default();
                    return Err(AppError::Provider(format!(
                        "{} provider returned {}: {}",
                        self.provider_name, status, body
                    )));
                }

                let payload = response
                    .json::<ProviderResponse>()
                    .await
                    .unwrap_or(ProviderResponse {
                        provider_reference: None,
                    });

                Ok(ProviderReceipt {
                    provider_reference: payload
                        .provider_reference
                        .unwrap_or_else(|| format!("{}-{}", self.provider_name, Uuid::new_v4())),
                    accepted_at: Utc::now(),
                })
            })
            .await
    }
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/persistence.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::{
    domain::{
        events::DomainEventEnvelope,
        notification::{DeliveryView, NotificationMessage},
    },
    error::AppResult,
};
use chrono::Utc;
use serde_json::Value;
use sqlx::{PgPool, Postgres, Transaction};
use uuid::Uuid;

#[derive(Clone)]
pub struct NotificationRepository {
    pool: PgPool,
}

impl NotificationRepository {
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    pub async fn ready(&self) -> AppResult<()> {
        sqlx::query("SELECT 1").execute(&self.pool).await?;
        Ok(())
    }

    pub async fn claim_inbox(
        &self,
        message_id: Uuid,
        consumer_name: &str,
        attempt_number: i32,
        payload: &Value,
    ) -> AppResult<bool> {
        let result = sqlx::query_scalar::<_, Uuid>(
            r#"
            INSERT INTO logging_data.event_inbox
                (
                    id, message_id, consumer_name, attempt_number, payload,
                    processed_at, created_at, updated_at
                )
            VALUES
                ($1, $2, $3, $4, $5, now(), now(), now())
            ON CONFLICT (message_id, consumer_name, attempt_number) DO NOTHING
            RETURNING id
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(message_id)
        .bind(consumer_name)
        .bind(attempt_number)
        .bind(payload)
        .fetch_optional(&self.pool)
        .await?;

        Ok(result.is_some())
    }

    pub async fn ensure_delivery(&self, message: &NotificationMessage) -> AppResult<()> {
        sqlx::query(
            r#"
            INSERT INTO logging_data.notification_delivery
                (
                    id, message_id, tenant_id, channel, recipient_masked, template_key,
                    status, attempt_count, metadata, created_at, updated_at,
                    created_by, updated_by
                )
            VALUES
                ($1, $2, $3, $4, $5, $6, 'PENDING', 0, $7, now(), now(),
                 'messageConsumer', 'messageConsumer')
            ON CONFLICT (message_id) DO NOTHING
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(message.id)
        .bind(message.tenant_id)
        .bind(message.channel.as_str())
        .bind(mask_recipient(&message.recipient))
        .bind(&message.template_key)
        .bind(&message.metadata)
        .execute(&self.pool)
        .await?;

        Ok(())
    }

    pub async fn mark_retrying(
        &self,
        message: &NotificationMessage,
        attempt: u32,
        error: &str,
    ) -> AppResult<()> {
        let mut transaction = self.pool.begin().await?;
        update_delivery(
            &mut transaction,
            message.id,
            "RETRYING",
            attempt,
            None,
            Some(error),
        )
        .await?;
        insert_attempt(
            &mut transaction,
            message,
            attempt,
            "RETRYING",
            None,
            Some(error),
        )
        .await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn mark_delivered(
        &self,
        message: &NotificationMessage,
        attempt: u32,
        provider_reference: &str,
        event: &DomainEventEnvelope,
    ) -> AppResult<()> {
        let mut transaction = self.pool.begin().await?;
        update_delivery(
            &mut transaction,
            message.id,
            "DELIVERED",
            attempt,
            Some(provider_reference),
            None,
        )
        .await?;
        insert_attempt(
            &mut transaction,
            message,
            attempt,
            "DELIVERED",
            Some(provider_reference),
            None,
        )
        .await?;
        insert_outbox(&mut transaction, event).await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn mark_failed(
        &self,
        message: &NotificationMessage,
        attempt: u32,
        error: &str,
        event: &DomainEventEnvelope,
    ) -> AppResult<()> {
        let mut transaction = self.pool.begin().await?;
        update_delivery(
            &mut transaction,
            message.id,
            "FAILED",
            attempt,
            None,
            Some(error),
        )
        .await?;
        insert_attempt(
            &mut transaction,
            message,
            attempt,
            "FAILED",
            None,
            Some(error),
        )
        .await?;
        insert_outbox(&mut transaction, event).await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn persist_log(
        &self,
        tenant_id: Option<Uuid>,
        source: &str,
        level: &str,
        correlation_id: Option<Uuid>,
        data: Value,
    ) -> AppResult<Uuid> {
        let id = Uuid::new_v4();
        sqlx::query(
            r#"
            INSERT INTO logging_data.logging
                (
                    id, tenant_id, source, level, correlation_id, data,
                    created_at, updated_at, created_by, updated_by
                )
            VALUES
                ($1, $2, $3, $4, $5, $6, now(), now(), 'LogConsumer', 'LogConsumer')
            "#,
        )
        .bind(id)
        .bind(tenant_id)
        .bind(source)
        .bind(level)
        .bind(correlation_id)
        .bind(data)
        .execute(&self.pool)
        .await?;

        Ok(id)
    }

    pub async fn get_delivery(&self, id: Uuid) -> AppResult<Option<DeliveryView>> {
        let row = sqlx::query_as::<_, DeliveryRow>(
            r#"
            SELECT id, message_id, tenant_id, channel, recipient_masked, status,
                   attempt_count, provider_reference, last_error, created_at, updated_at
            FROM logging_data.notification_delivery
            WHERE id = $1 AND deleted_at IS NULL
            "#,
        )
        .bind(id)
        .fetch_optional(&self.pool)
        .await?;

        Ok(row.map(DeliveryView::from))
    }

    pub async fn fetch_outbox_batch(&self, limit: i64) -> AppResult<Vec<OutboxRow>> {
        let rows = sqlx::query_as::<_, OutboxRow>(
            r#"
            SELECT id, event_name, aggregate_id, tenant_id, payload, attempts
            FROM logging_data.event_outbox
            WHERE published_at IS NULL
              AND available_at <= now()
            ORDER BY created_at
            LIMIT $1
            "#,
        )
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;

        Ok(rows)
    }

    pub async fn mark_outbox_published(&self, id: Uuid) -> AppResult<()> {
        sqlx::query(
            r#"
            UPDATE logging_data.event_outbox
            SET published_at = now(), updated_at = now(), last_error = NULL
            WHERE id = $1
            "#,
        )
        .bind(id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn mark_outbox_failed(&self, id: Uuid, error: &str) -> AppResult<()> {
        sqlx::query(
            r#"
            UPDATE logging_data.event_outbox
            SET attempts = attempts + 1,
                last_error = $2,
                available_at = now() + make_interval(secs => LEAST(300, power(2, attempts + 1)::int)),
                updated_at = now()
            WHERE id = $1
            "#,
        )
        .bind(id)
        .bind(error)
        .execute(&self.pool)
        .await?;
        Ok(())
    }
}

async fn update_delivery(
    transaction: &mut Transaction<'_, Postgres>,
    message_id: Uuid,
    status: &str,
    attempt: u32,
    provider_reference: Option<&str>,
    error: Option<&str>,
) -> AppResult<()> {
    sqlx::query(
        r#"
        UPDATE logging_data.notification_delivery
        SET status = $2,
            attempt_count = $3,
            provider_reference = COALESCE($4, provider_reference),
            last_error = $5,
            delivered_at = CASE WHEN $2 = 'DELIVERED' THEN now() ELSE delivered_at END,
            failed_at = CASE WHEN $2 = 'FAILED' THEN now() ELSE failed_at END,
            updated_at = now(),
            updated_by = 'messageConsumer'
        WHERE message_id = $1
        "#,
    )
    .bind(message_id)
    .bind(status)
    .bind(attempt as i32)
    .bind(provider_reference)
    .bind(error)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

async fn insert_attempt(
    transaction: &mut Transaction<'_, Postgres>,
    message: &NotificationMessage,
    attempt: u32,
    status: &str,
    provider_reference: Option<&str>,
    error: Option<&str>,
) -> AppResult<()> {
    sqlx::query(
        r#"
        INSERT INTO logging_data.notification_attempt
            (
                id, message_id, tenant_id, channel, attempt_number, status,
                provider_reference, error_message, attempted_at,
                created_at, updated_at, created_by, updated_by
            )
        VALUES
            ($1, $2, $3, $4, $5, $6, $7, $8, now(), now(), now(),
             'messageConsumer', 'messageConsumer')
        "#,
    )
    .bind(Uuid::new_v4())
    .bind(message.id)
    .bind(message.tenant_id)
    .bind(message.channel.as_str())
    .bind(attempt as i32)
    .bind(status)
    .bind(provider_reference)
    .bind(error)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

async fn insert_outbox(
    transaction: &mut Transaction<'_, Postgres>,
    event: &DomainEventEnvelope,
) -> AppResult<()> {
    sqlx::query(
        r#"
        INSERT INTO logging_data.event_outbox
            (
                id, event_name, event_version, aggregate_id, aggregate_type,
                tenant_id, correlation_id, causation_id, payload, available_at,
                created_at, updated_at, created_by, updated_by
            )
        VALUES
            ($1, $2, $3, $4, $5, $6, $7, $8, $9, now(), now(), now(),
             'notification-service', 'notification-service')
        "#,
    )
    .bind(event.event_id)
    .bind(&event.event_name)
    .bind(event.event_version as i32)
    .bind(event.aggregate_id)
    .bind(&event.aggregate_type)
    .bind(event.tenant_id)
    .bind(event.correlation_id)
    .bind(event.causation_id)
    .bind(serde_json::to_value(event)?)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

fn mask_recipient(recipient: &str) -> String {
    let chars: Vec<char> = recipient.chars().collect();
    if chars.len() <= 4 {
        return "****".to_owned();
    }

    format!(
        "{}***{}",
        chars.iter().take(2).collect::<String>(),
        chars.iter().rev().take(2).rev().collect::<String>()
    )
}

#[derive(sqlx::FromRow)]
struct DeliveryRow {
    id: Uuid,
    message_id: Uuid,
    tenant_id: Uuid,
    channel: String,
    recipient_masked: String,
    status: String,
    attempt_count: i32,
    provider_reference: Option<String>,
    last_error: Option<String>,
    created_at: chrono::DateTime<Utc>,
    updated_at: chrono::DateTime<Utc>,
}

impl From<DeliveryRow> for DeliveryView {
    fn from(row: DeliveryRow) -> Self {
        Self {
            id: row.id,
            message_id: row.message_id,
            tenant_id: row.tenant_id,
            channel: row.channel,
            recipient_masked: row.recipient_masked,
            status: row.status,
            attempt_count: row.attempt_count,
            provider_reference: row.provider_reference,
            last_error: row.last_error,
            created_at: row.created_at,
            updated_at: row.updated_at,
        }
    }
}

#[derive(Debug, Clone, sqlx::FromRow)]
pub struct OutboxRow {
    pub id: Uuid,
    pub event_name: String,
    pub aggregate_id: Uuid,
    pub tenant_id: Uuid,
    pub payload: Value,
    pub attempts: i32,
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/messaging/mod.rs" <<'__PECAI_NOTIFICATION_FILE__'
pub mod consumers;
pub mod outbox;
pub mod rabbitmq;
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/messaging/rabbitmq.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::{
    config::Settings,
    error::{AppError, AppResult},
};
use lapin::{
    options::{
        BasicAckOptions, BasicPublishOptions, BasicQosOptions, ConfirmSelectOptions,
        ExchangeDeclareOptions, QueueBindOptions, QueueDeclareOptions,
    },
    publisher_confirm::Confirmation,
    types::{AMQPValue, FieldTable, LongString, ShortString},
    BasicProperties, Channel, Connection, ConnectionProperties, ExchangeKind,
};
use serde::Serialize;
use serde_json::Value;
use std::sync::Arc;
use tokio_amqp::LapinTokioExt;

#[derive(Clone)]
pub struct RabbitMq {
    connection: Arc<Connection>,
    channel: Channel,
}

impl RabbitMq {
    pub async fn connect(settings: &Settings) -> AppResult<Self> {
        let connection = Connection::connect(
            &settings.rabbitmq_url,
            ConnectionProperties::default().with_tokio(),
        )
        .await?;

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
                    exchange,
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
                &settings.rabbitmq_retry_exchange,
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
                &settings.rabbitmq_message_queue,
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                message_arguments,
            )
            .await?;

        self.channel
            .queue_bind(
                &settings.rabbitmq_message_queue,
                &settings.rabbitmq_message_exchange,
                "notification.send.#",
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
                &settings.rabbitmq_logging_queue,
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                logging_arguments,
            )
            .await?;

        self.channel
            .queue_bind(
                &settings.rabbitmq_logging_queue,
                &settings.rabbitmq_logging_exchange,
                "#",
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
            AMQPValue::LongString(LongString::from(
                settings.rabbitmq_message_exchange.clone(),
            )),
        );
        retry_arguments.insert(
            ShortString::from("x-dead-letter-routing-key"),
            AMQPValue::LongString(LongString::from("notification.send.retry")),
        );

        self.channel
            .queue_declare(
                &settings.rabbitmq_retry_queue,
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                retry_arguments,
            )
            .await?;

        self.channel
            .queue_bind(
                &settings.rabbitmq_retry_queue,
                &settings.rabbitmq_retry_exchange,
                "retry",
                QueueBindOptions::default(),
                FieldTable::default(),
            )
            .await?;

        self.channel
            .queue_declare(
                &settings.rabbitmq_dead_letter_queue,
                QueueDeclareOptions {
                    durable: true,
                    ..Default::default()
                },
                FieldTable::default(),
            )
            .await?;

        self.channel
            .queue_bind(
                &settings.rabbitmq_dead_letter_queue,
                &settings.rabbitmq_dead_letter_exchange,
                "#",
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
                exchange,
                routing_key,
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

        self.publish_json(
            &settings.rabbitmq_retry_exchange,
            "retry",
            payload,
            headers,
        )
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
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/messaging/consumers.rs" <<'__PECAI_NOTIFICATION_FILE__'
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
            &state.settings.rabbitmq_message_queue,
            "notification-service.messageConsumer",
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
                delivery.reject(BasicRejectOptions { requeue: false }).await?;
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
                delivery.reject(BasicRejectOptions { requeue: false }).await?;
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
                &payload,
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
                    .publish_retry(
                        &state.settings,
                        &message,
                        next_attempt,
                        &error,
                    )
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
            &state.settings.rabbitmq_logging_queue,
            "notification-service.LogConsumer",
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
            .claim_inbox(
                message_id,
                "notification-service.LogConsumer",
                1,
                &payload,
            )
            .await?;

        if claimed {
            state
                .repository
                .persist_log(
                    tenant_id,
                    source,
                    level,
                    correlation_id,
                    payload,
                )
                .await?;
        }

        RabbitMq::ack(&delivery).await?;
    }

    Err(AppError::Internal("LogConsumer stream ended".to_owned()))
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/messaging/outbox.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::state::SharedState;
use lapin::types::FieldTable;
use tokio::{
    task::JoinHandle,
    time::{sleep, Duration},
};
use tracing::{error, warn};

pub fn spawn_outbox_worker(state: SharedState) -> JoinHandle<()> {
    tokio::spawn(async move {
        loop {
            match state.repository.fetch_outbox_batch(100).await {
                Ok(rows) if rows.is_empty() => {
                    sleep(Duration::from_millis(500)).await;
                }
                Ok(rows) => {
                    for row in rows {
                        let result = state
                            .rabbitmq
                            .publish_json(
                                &state.settings.rabbitmq_event_exchange,
                                &format!("notification.{}", row.event_name),
                                &row.payload,
                                FieldTable::default(),
                            )
                            .await;

                        match result {
                            Ok(()) => {
                                if let Err(error) =
                                    state.repository.mark_outbox_published(row.id).await
                                {
                                    error!(outbox_id = %row.id, %error, "failed to mark outbox event published");
                                }
                            }
                            Err(error) => {
                                warn!(outbox_id = %row.id, %error, "failed to publish outbox event");
                                if let Err(repository_error) = state
                                    .repository
                                    .mark_outbox_failed(row.id, &error.to_string())
                                    .await
                                {
                                    error!(outbox_id = %row.id, %repository_error, "failed to record outbox failure");
                                }
                            }
                        }
                    }
                }
                Err(error) => {
                    error!(%error, "failed to fetch notification outbox batch");
                    sleep(Duration::from_secs(2)).await;
                }
            }
        }
    })
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/infrastructure/telemetry.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::config::Settings;
use anyhow::Result;
use metrics_exporter_prometheus::{PrometheusBuilder, PrometheusHandle};
use opentelemetry::global;
use opentelemetry_sdk::propagation::TraceContextPropagator;
use tracing_subscriber::{layer::SubscriberExt, util::SubscriberInitExt, EnvFilter};

pub type MetricsHandle = PrometheusHandle;

pub fn init(settings: &Settings) -> Result<MetricsHandle> {
    global::set_text_map_propagator(TraceContextPropagator::new());

    let metrics = PrometheusBuilder::new().install_recorder()?;

    let filter = EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| EnvFilter::new("notification_service=info,tower_http=info"));

    tracing_subscriber::registry()
        .with(filter)
        .with(tracing_subscriber::fmt::layer().json())
        .init();

    tracing::info!(
        service_name = %settings.otel_service_name,
        otlp_endpoint = ?settings.otel_exporter_otlp_endpoint,
        "OpenTelemetry trace-context propagation initialized"
    );

    Ok(metrics)
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/src/presentation/mod.rs" <<'__PECAI_NOTIFICATION_FILE__'
use crate::{
    domain::notification::NotificationMessage,
    error::{AppError, AppResult},
    infrastructure::resilience::FixedWindowRateLimiter,
    state::SharedState,
};
use axum::{
    extract::{ConnectInfo, Path, Request, State},
    http::{header, HeaderMap, StatusCode},
    middleware::{self, Next},
    response::{Html, IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};
use serde::Serialize;
use std::{net::SocketAddr, sync::Arc, time::Duration};
use tower::ServiceBuilder;
use tower_http::{
    compression::CompressionLayer,
    cors::CorsLayer,
    limit::RequestBodyLimitLayer,
    request_id::{MakeRequestUuid, PropagateRequestIdLayer, SetRequestIdLayer},
    trace::TraceLayer,
};
use uuid::Uuid;

pub fn router(state: SharedState) -> Router {
    let rate_limiter = Arc::new(FixedWindowRateLimiter::new(
        state.settings.http_rate_limit_per_minute,
    ));

    Router::new()
        .route("/health", get(health))
        .route("/health/live", get(live))
        .route("/health/ready", get(ready))
        .route("/metrics", get(metrics))
        .route("/openapi.yaml", get(openapi))
        .route("/docs", get(docs))
        .route("/notifications", post(queue_notification))
        .route("/notifications/{id}", get(get_notification))
        .route_layer(middleware::from_fn_with_state(
            rate_limiter,
            rate_limit_middleware,
        ))
        .layer(
            ServiceBuilder::new()
                .layer(SetRequestIdLayer::new(
                    header::HeaderName::from_static("x-request-id"),
                    MakeRequestUuid,
                ))
                .layer(PropagateRequestIdLayer::new(
                    header::HeaderName::from_static("x-request-id"),
                ))
                .layer(TraceLayer::new_for_http())
                .layer(CompressionLayer::new())
                .layer(RequestBodyLimitLayer::new(2 * 1024 * 1024))
                .layer(CorsLayer::permissive())
                .timeout(Duration::from_secs(10)),
        )
        .with_state(state)
}

#[derive(Serialize)]
struct Envelope<T: Serialize> {
    data: T,
    meta: serde_json::Value,
    errors: Vec<serde_json::Value>,
}

async fn live() -> impl IntoResponse {
    Json(Envelope {
        data: serde_json::json!({"status": "UP"}),
        meta: serde_json::json!({}),
        errors: Vec::new(),
    })
}

async fn ready(State(state): State<SharedState>) -> AppResult<impl IntoResponse> {
    state.repository.ready().await?;
    let _rabbitmq_channel = state.rabbitmq.consumer_channel().await?;
    Ok(Json(Envelope {
        data: serde_json::json!({"status": "UP", "database": "UP", "rabbitmq": "UP"}),
        meta: serde_json::json!({}),
        errors: Vec::new(),
    }))
}

async fn health(State(state): State<SharedState>) -> AppResult<impl IntoResponse> {
    ready(State(state)).await
}

async fn metrics(State(state): State<SharedState>) -> impl IntoResponse {
    (
        [(header::CONTENT_TYPE, "text/plain; version=0.0.4")],
        state.metrics.render(),
    )
}

async fn openapi() -> impl IntoResponse {
    (
        [(header::CONTENT_TYPE, "application/yaml")],
        include_str!("../../openapi/openapi.yaml"),
    )
}

async fn docs() -> Html<&'static str> {
    Html(
        r#"<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>notification-service API</title>
  <link rel="stylesheet" href="https://unpkg.com/swagger-ui-dist@5/swagger-ui.css">
</head>
<body>
<div id="swagger-ui"></div>
<script src="https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js"></script>
<script>SwaggerUIBundle({url:'/openapi.yaml',dom_id:'#swagger-ui'});</script>
</body>
</html>"#,
    )
}

async fn queue_notification(
    State(state): State<SharedState>,
    headers: HeaderMap,
    Json(mut message): Json<NotificationMessage>,
) -> AppResult<impl IntoResponse> {
    authorize_internal(&state, &headers)?;

    if message.id.is_nil() {
        message.id = Uuid::new_v4();
    }

    state
        .rabbitmq
        .publish_json(
            &state.settings.rabbitmq_message_exchange,
            "notification.send.api",
            &message,
            lapin::types::FieldTable::default(),
        )
        .await?;

    Ok((
        StatusCode::ACCEPTED,
        Json(Envelope {
            data: serde_json::json!({"messageId": message.id, "status": "QUEUED"}),
            meta: serde_json::json!({}),
            errors: Vec::new(),
        }),
    ))
}

async fn get_notification(
    State(state): State<SharedState>,
    headers: HeaderMap,
    Path(id): Path<Uuid>,
) -> AppResult<impl IntoResponse> {
    authorize_internal(&state, &headers)?;

    let delivery = state
        .repository
        .get_delivery(id)
        .await?
        .ok_or(AppError::NotFound)?;

    Ok(Json(Envelope {
        data: delivery,
        meta: serde_json::json!({}),
        errors: Vec::new(),
    }))
}

fn authorize_internal(state: &SharedState, headers: &HeaderMap) -> AppResult<()> {
    let candidate = headers
        .get("x-internal-token")
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default();

    if state.settings.internal_token_matches(candidate) {
        Ok(())
    } else {
        Err(AppError::Unauthorized)
    }
}

async fn rate_limit_middleware(
    State(limiter): State<Arc<FixedWindowRateLimiter>>,
    ConnectInfo(address): ConnectInfo<SocketAddr>,
    request: Request,
    next: Next,
) -> Result<Response, AppError> {
    let key = request
        .headers()
        .get("x-forwarded-for")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.split(',').next())
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
        .unwrap_or_else(|| address.ip().to_string());

    if !limiter.check(&key) {
        return Err(AppError::RateLimited);
    }

    Ok(next.run(request).await)
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/migrations/0001_logging_data.sql" <<'__PECAI_NOTIFICATION_FILE__'
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE SCHEMA IF NOT EXISTS logging_data;

CREATE TABLE IF NOT EXISTS logging_data.logging (
    id UUID PRIMARY KEY,
    tenant_id UUID NULL,
    source VARCHAR(120) NOT NULL,
    level VARCHAR(20) NOT NULL DEFAULT 'INFO',
    correlation_id UUID NULL,
    data JSONB NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL
);

CREATE INDEX IF NOT EXISTS idx_logging_tenant_created
    ON logging_data.logging (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_logging_source_created
    ON logging_data.logging (source, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_logging_data_gin
    ON logging_data.logging USING GIN (data);

CREATE TABLE IF NOT EXISTS logging_data.notification_delivery (
    id UUID PRIMARY KEY,
    message_id UUID NOT NULL UNIQUE,
    tenant_id UUID NOT NULL,
    channel VARCHAR(20) NOT NULL,
    recipient_masked VARCHAR(320) NOT NULL,
    template_key VARCHAR(200) NOT NULL,
    status VARCHAR(20) NOT NULL,
    attempt_count INTEGER NOT NULL DEFAULT 0,
    provider_reference VARCHAR(255) NULL,
    last_error TEXT NULL,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    delivered_at TIMESTAMPTZ NULL,
    failed_at TIMESTAMPTZ NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL,
    CONSTRAINT chk_notification_delivery_status
        CHECK (status IN ('PENDING', 'RETRYING', 'DELIVERED', 'FAILED')),
    CONSTRAINT chk_notification_delivery_channel
        CHECK (channel IN ('SMS', 'EMAIL', 'WHATSAPP'))
);

CREATE INDEX IF NOT EXISTS idx_notification_delivery_tenant_status
    ON logging_data.notification_delivery (tenant_id, status, created_at DESC);

CREATE TABLE IF NOT EXISTS logging_data.notification_attempt (
    id UUID PRIMARY KEY,
    message_id UUID NOT NULL,
    tenant_id UUID NOT NULL,
    channel VARCHAR(20) NOT NULL,
    attempt_number INTEGER NOT NULL,
    status VARCHAR(20) NOT NULL,
    provider_reference VARCHAR(255) NULL,
    error_message TEXT NULL,
    attempted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL,
    UNIQUE (message_id, attempt_number)
);

CREATE INDEX IF NOT EXISTS idx_notification_attempt_message
    ON logging_data.notification_attempt (message_id, attempt_number);
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/migrations/0002_event_outbox_inbox.sql" <<'__PECAI_NOTIFICATION_FILE__'
CREATE TABLE IF NOT EXISTS logging_data.event_inbox (
    id UUID PRIMARY KEY,
    message_id UUID NOT NULL,
    consumer_name VARCHAR(180) NOT NULL,
    attempt_number INTEGER NOT NULL DEFAULT 1,
    payload JSONB NOT NULL,
    processed_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL DEFAULT 'notification-service',
    updated_by VARCHAR(120) NOT NULL DEFAULT 'notification-service',
    deleted_by VARCHAR(120) NULL,
    UNIQUE (message_id, consumer_name, attempt_number)
);

CREATE TABLE IF NOT EXISTS logging_data.event_outbox (
    id UUID PRIMARY KEY,
    event_name VARCHAR(180) NOT NULL,
    event_version INTEGER NOT NULL,
    aggregate_id UUID NOT NULL,
    aggregate_type VARCHAR(120) NOT NULL,
    tenant_id UUID NOT NULL,
    correlation_id UUID NULL,
    causation_id UUID NULL,
    payload JSONB NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    available_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    published_at TIMESTAMPTZ NULL,
    last_error TEXT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL
);

CREATE INDEX IF NOT EXISTS idx_notification_outbox_pending
    ON logging_data.event_outbox (available_at, created_at)
    WHERE published_at IS NULL;
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/migrations/0003_rls.sql" <<'__PECAI_NOTIFICATION_FILE__'
ALTER TABLE logging_data.logging ENABLE ROW LEVEL SECURITY;
ALTER TABLE logging_data.notification_delivery ENABLE ROW LEVEL SECURITY;
ALTER TABLE logging_data.notification_attempt ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS logging_tenant_isolation ON logging_data.logging;
CREATE POLICY logging_tenant_isolation
ON logging_data.logging
USING (
    tenant_id IS NULL
    OR current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id::text = current_setting('app.tenant_id', true)
)
WITH CHECK (
    tenant_id IS NULL
    OR current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id::text = current_setting('app.tenant_id', true)
);

DROP POLICY IF EXISTS notification_delivery_tenant_isolation
ON logging_data.notification_delivery;
CREATE POLICY notification_delivery_tenant_isolation
ON logging_data.notification_delivery
USING (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id::text = current_setting('app.tenant_id', true)
)
WITH CHECK (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id::text = current_setting('app.tenant_id', true)
);

DROP POLICY IF EXISTS notification_attempt_tenant_isolation
ON logging_data.notification_attempt;
CREATE POLICY notification_attempt_tenant_isolation
ON logging_data.notification_attempt
USING (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id::text = current_setting('app.tenant_id', true)
)
WITH CHECK (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id::text = current_setting('app.tenant_id', true)
);
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/locales/pt-BR.yml" <<'__PECAI_NOTIFICATION_FILE__'
service:
  name: "Serviço de notificações"
health:
  up: "Serviço disponível."
notification:
  queued: "Notificação adicionada à fila."
  delivered: "Notificação entregue."
  retrying: "Falha temporária. Uma nova tentativa será realizada em dois minutos."
  failed: "A notificação não pôde ser entregue após três tentativas."
errors:
  unauthorized: "Acesso não autorizado."
  rate_limited: "Limite de requisições excedido."
  internal: "Erro interno do serviço."
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/locales/en.yml" <<'__PECAI_NOTIFICATION_FILE__'
service:
  name: "Notification service"
health:
  up: "Service is available."
notification:
  queued: "Notification queued."
  delivered: "Notification delivered."
  retrying: "Temporary failure. Delivery will be retried in two minutes."
  failed: "The notification could not be delivered after three attempts."
errors:
  unauthorized: "Unauthorized access."
  rate_limited: "Request rate limit exceeded."
  internal: "Internal service error."
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/locales/es-MX.yml" <<'__PECAI_NOTIFICATION_FILE__'
service:
  name: "Servicio de notificaciones"
health:
  up: "El servicio está disponible."
notification:
  queued: "Notificación agregada a la cola."
  delivered: "Notificación entregada."
  retrying: "Falla temporal. Se volverá a intentar en dos minutos."
  failed: "No se pudo entregar la notificación después de tres intentos."
errors:
  unauthorized: "Acceso no autorizado."
  rate_limited: "Se excedió el límite de solicitudes."
  internal: "Error interno del servicio."
__PECAI_NOTIFICATION_FILE__

cp "$SERVICE_DIR/locales/pt-BR.yml" "$PEC_ROOT/shared/i18n/notification-service/pt-BR.yml"
cp "$SERVICE_DIR/locales/en.yml" "$PEC_ROOT/shared/i18n/notification-service/en.yml"
cp "$SERVICE_DIR/locales/es-MX.yml" "$PEC_ROOT/shared/i18n/notification-service/es-MX.yml"

write_file "backend/notification-service/openapi/openapi.yaml" <<'__PECAI_NOTIFICATION_FILE__'
openapi: 3.1.0
info:
  title: Peç.ai Notification Service API
  version: 1.0.0
  description: RabbitMQ-backed notification delivery and logging service.
servers:
  - url: http://localhost:9292
paths:
  /health:
    get:
      operationId: getHealth
      summary: Fetch service health status
      responses:
        '200':
          description: Service is ready
  /health/live:
    get:
      operationId: getLiveness
      responses:
        '200':
          description: Process is alive
  /health/ready:
    get:
      operationId: getReadiness
      responses:
        '200':
          description: Dependencies are ready
  /metrics:
    get:
      operationId: getMetrics
      responses:
        '200':
          description: Prometheus metrics
  /notifications:
    post:
      operationId: queueNotification
      summary: Queue a notification for delivery
      security:
        - InternalToken: []
      parameters:
        - $ref: '#/components/parameters/TenantId'
        - $ref: '#/components/parameters/RequestId'
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/NotificationMessage'
      responses:
        '202':
          description: Notification queued
        '401':
          description: Invalid internal token
  /notifications/{id}:
    get:
      operationId: getNotificationDelivery
      security:
        - InternalToken: []
      parameters:
        - name: id
          in: path
          required: true
          schema:
            type: string
            format: uuid
      responses:
        '200':
          description: Notification delivery status
        '404':
          description: Notification not found
components:
  securitySchemes:
    InternalToken:
      type: apiKey
      in: header
      name: X-Internal-Token
  parameters:
    TenantId:
      name: X-Tenant-ID
      in: header
      required: false
      schema:
        type: string
        format: uuid
    RequestId:
      name: X-Request-ID
      in: header
      required: false
      schema:
        type: string
  schemas:
    NotificationMessage:
      type: object
      required:
        - id
        - tenantId
        - channel
        - recipient
        - templateKey
        - body
        - createdAt
      properties:
        id:
          type: string
          format: uuid
        tenantId:
          type: string
          format: uuid
        channel:
          type: string
          enum: [SMS, EMAIL, WHATSAPP]
        recipient:
          type: string
        templateKey:
          type: string
        locale:
          type: string
          enum: [pt-BR, en, es-MX]
        subject:
          type: [string, 'null']
        body:
          type: string
        metadata:
          type: object
          additionalProperties: true
        correlationId:
          type: [string, 'null']
          format: uuid
        causationId:
          type: [string, 'null']
          format: uuid
        createdAt:
          type: string
          format: date-time
__PECAI_NOTIFICATION_FILE__

cp "$SERVICE_DIR/openapi/openapi.yaml" \
  "$PEC_ROOT/shared/contracts/openapi/notification-service.openapi.yaml"

write_file "shared/contracts/events/notification/notification-events.v1.schema.json" <<'__PECAI_NOTIFICATION_FILE__'
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "https://pec.ai/schemas/notification/notification-events.v1.schema.json",
  "title": "Notification service domain events",
  "oneOf": [
    {
      "type": "object",
      "required": ["eventId", "eventName", "eventVersion", "aggregateId", "tenantId", "occurredAt", "producer", "payload"],
      "properties": {
        "eventId": { "type": "string", "format": "uuid" },
        "eventName": { "const": "NotificationDelivered" },
        "eventVersion": { "const": 1 },
        "aggregateId": { "type": "string", "format": "uuid" },
        "tenantId": { "type": "string", "format": "uuid" },
        "occurredAt": { "type": "string", "format": "date-time" },
        "producer": { "const": "notification-service" },
        "payload": {
          "type": "object",
          "required": ["messageId", "channel", "providerReference"],
          "properties": {
            "messageId": { "type": "string", "format": "uuid" },
            "channel": { "enum": ["SMS", "EMAIL", "WHATSAPP"] },
            "providerReference": { "type": "string" }
          }
        }
      }
    },
    {
      "type": "object",
      "required": ["eventId", "eventName", "eventVersion", "aggregateId", "tenantId", "occurredAt", "producer", "payload"],
      "properties": {
        "eventId": { "type": "string", "format": "uuid" },
        "eventName": { "const": "NotificationFailed" },
        "eventVersion": { "const": 1 },
        "aggregateId": { "type": "string", "format": "uuid" },
        "tenantId": { "type": "string", "format": "uuid" },
        "occurredAt": { "type": "string", "format": "date-time" },
        "producer": { "const": "notification-service" },
        "payload": {
          "type": "object",
          "required": ["messageId", "channel", "error"],
          "properties": {
            "messageId": { "type": "string", "format": "uuid" },
            "channel": { "enum": ["SMS", "EMAIL", "WHATSAPP"] },
            "error": { "type": "string" }
          }
        }
      }
    }
  ]
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/tests/unit.rs" <<'__PECAI_NOTIFICATION_FILE__'
use notification_service::{
    domain::notification::NotificationChannel,
    infrastructure::resilience::{CircuitBreaker, FixedWindowRateLimiter},
};
use std::time::Duration;

#[test]
fn channel_names_match_contract() {
    assert_eq!(NotificationChannel::Sms.as_str(), "SMS");
    assert_eq!(NotificationChannel::Email.as_str(), "EMAIL");
    assert_eq!(NotificationChannel::Whatsapp.as_str(), "WHATSAPP");
}

#[test]
fn rate_limiter_rejects_after_limit() {
    let limiter = FixedWindowRateLimiter::new(2);
    assert!(limiter.check("127.0.0.1"));
    assert!(limiter.check("127.0.0.1"));
    assert!(!limiter.check("127.0.0.1"));
}

#[tokio::test]
async fn circuit_breaker_opens_after_threshold() {
    let breaker = CircuitBreaker::new(1, Duration::from_secs(60));
    let first = breaker
        .execute(|| async {
            Err::<(), _>(notification_service::error::AppError::Provider(
                "failed".to_owned(),
            ))
        })
        .await;
    assert!(first.is_err());

    let second = breaker.execute(|| async { Ok::<_, notification_service::error::AppError>(()) }).await;
    assert!(matches!(
        second,
        Err(notification_service::error::AppError::CircuitOpen)
    ));
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/tests/integration.rs" <<'__PECAI_NOTIFICATION_FILE__'
#[test]
fn required_rabbitmq_topics_are_declared_in_configuration() {
    let env = include_str!("../.env.example");
    for topic in ["message_topic", "logging_topic", "chat_topic", "event_topic"] {
        assert!(env.contains(topic), "missing topic {topic}");
    }
}

#[test]
fn logging_schema_uses_jsonb_data() {
    let migration = include_str!("../migrations/0001_logging_data.sql");
    assert!(migration.contains("data JSONB NOT NULL"));
    assert!(migration.contains("CREATE SCHEMA IF NOT EXISTS logging_data"));
}
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/Containerfile" <<'__PECAI_NOTIFICATION_FILE__'
FROM rust:1.88-alpine AS builder

RUN apk add --no-cache build-base musl-dev pkgconf \
    && rustup target add x86_64-unknown-linux-musl

WORKDIR /build
COPY Cargo.toml rust-toolchain.toml ./
COPY src ./src
COPY migrations ./migrations
COPY locales ./locales
COPY openapi ./openapi

RUN cargo build --locked --release --target x86_64-unknown-linux-musl || \
    cargo build --release --target x86_64-unknown-linux-musl

FROM alpine:3.22

RUN addgroup -S pecai \
    && adduser -S -G pecai -u 10001 pecai \
    && apk add --no-cache ca-certificates tzdata

COPY --from=builder \
  /build/target/x86_64-unknown-linux-musl/release/notification-service \
  /usr/local/bin/notification-service

USER pecai
EXPOSE 9292

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD wget -q -O - http://127.0.0.1:9292/health/live || exit 1

ENTRYPOINT ["/usr/local/bin/notification-service"]
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/.dockerignore" <<'__PECAI_NOTIFICATION_FILE__'
target
.git
.env
*.log
tests
__PECAI_NOTIFICATION_FILE__

write_file "backend/notification-service/README.md" <<'__PECAI_NOTIFICATION_FILE__'
# notification-service

Rust/Axum notification delivery and logging service for Peç.ai.

## Responsibilities

- Consume `message_topic` through `messageConsumer`.
- Deliver SMS, email, and WhatsApp notifications.
- Retry failed delivery after two minutes, up to three attempts.
- Persist permanently failed delivery payloads.
- Consume `logging_topic` through `LogConsumer`.
- Persist logging, auditing, and tracing data into `logging_data.logging.data` as JSONB.
- Declare but do not consume `chat_topic` or general `event_topic` domain traffic.
- Publish `NotificationDelivered` and `NotificationFailed` through a transactional outbox.

## Local execution

```bash
cp .env.example .env
set -a
. ./.env
set +a
cargo run
```

## Endpoints

- `GET /health`
- `GET /health/live`
- `GET /health/ready`
- `GET /metrics`
- `GET /docs`
- `POST /notifications`
- `GET /notifications/{id}`
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/namespace.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: v1
kind: Namespace
metadata:
  name: pecai
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/configmap.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: v1
kind: ConfigMap
metadata:
  name: notification-service-config
  namespace: pecai
data:
  APP_ENV: production
  SERVICE_NAME: notification-service
  HTTP_HOST: 0.0.0.0
  HTTP_PORT: "9292"
  RABBITMQ_MESSAGE_EXCHANGE: message_topic
  RABBITMQ_LOGGING_EXCHANGE: logging_topic
  RABBITMQ_CHAT_EXCHANGE: chat_topic
  RABBITMQ_EVENT_EXCHANGE: event_topic
  RABBITMQ_RETRY_EXCHANGE: message_topic.retry
  RABBITMQ_DEAD_LETTER_EXCHANGE: message_topic.dlx
  RABBITMQ_MESSAGE_QUEUE: notification.message.v1
  RABBITMQ_LOGGING_QUEUE: notification.logging.v1
  RABBITMQ_RETRY_QUEUE: notification.message.retry.120s
  RABBITMQ_DEAD_LETTER_QUEUE: notification.message.dead.v1
  RABBITMQ_PREFETCH: "32"
  MESSAGE_MAX_ATTEMPTS: "3"
  MESSAGE_RETRY_DELAY_MS: "120000"
  OUTBOUND_TIMEOUT_MS: "15000"
  CIRCUIT_BREAKER_FAILURE_THRESHOLD: "5"
  CIRCUIT_BREAKER_OPEN_MS: "60000"
  HTTP_RATE_LIMIT_PER_MINUTE: "120"
  DEFAULT_LOCALE: pt-BR
  RUST_LOG: notification_service=info,tower_http=info,lapin=warn
  OTEL_SERVICE_NAME: notification-service
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/secret.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: v1
kind: Secret
metadata:
  name: notification-service-secret
  namespace: pecai
type: Opaque
stringData:
  POSTGRES_DB: notification
  POSTGRES_USER: notification
  POSTGRES_PASSWORD: password
  DATABASE_URL: postgres://notification:password@127.0.0.1:5432/notification
  RABBITMQ_URL: amqp://admin:admin@127.0.0.1:5672/%2f
  RABBITMQ_DEFAULT_USER: admin
  RABBITMQ_DEFAULT_PASS: admin
  HTTP_INTERNAL_TOKEN: replace-me
  EMAIL_PROVIDER_URL: http://email-provider.local/send
  EMAIL_PROVIDER_TOKEN: replace-me
  SMS_PROVIDER_URL: http://sms-provider.local/send
  SMS_PROVIDER_TOKEN: replace-me
  WHATSAPP_PROVIDER_URL: http://whatsapp-provider.local/send
  WHATSAPP_PROVIDER_TOKEN: replace-me
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/postgres-pvc.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: notification-postgres-data
  namespace: pecai
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 10Gi
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/rabbitmq-pvc.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: notification-rabbitmq-data
  namespace: pecai
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 10Gi
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/rabbitmq.conf" <<'__PECAI_NOTIFICATION_FILE__'
listeners.tcp.default = 5672
management.tcp.port = 15672
management.load_definitions = /etc/rabbitmq/definitions.json
default_queue_type = quorum
consumer_timeout = 1800000
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/definitions.json" <<'__PECAI_NOTIFICATION_FILE__'
{
  "vhosts": [{"name": "/"}],
  "exchanges": [
    {"name": "message_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
    {"name": "logging_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
    {"name": "chat_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
    {"name": "event_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
    {"name": "message_topic.retry", "vhost": "/", "type": "direct", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
    {"name": "message_topic.dlx", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}}
  ],
  "queues": [
    {
      "name": "notification.message.v1",
      "vhost": "/",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-queue-type": "quorum",
        "x-dead-letter-exchange": "message_topic.dlx"
      }
    },
    {
      "name": "notification.logging.v1",
      "vhost": "/",
      "durable": true,
      "auto_delete": false,
      "arguments": {"x-queue-type": "quorum"}
    },
    {
      "name": "notification.message.retry.120s",
      "vhost": "/",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-message-ttl": 120000,
        "x-dead-letter-exchange": "message_topic",
        "x-dead-letter-routing-key": "notification.send.retry"
      }
    },
    {
      "name": "notification.message.dead.v1",
      "vhost": "/",
      "durable": true,
      "auto_delete": false,
      "arguments": {}
    }
  ],
  "bindings": [
    {"source": "message_topic", "vhost": "/", "destination": "notification.message.v1", "destination_type": "queue", "routing_key": "notification.send.#", "arguments": {}},
    {"source": "logging_topic", "vhost": "/", "destination": "notification.logging.v1", "destination_type": "queue", "routing_key": "#", "arguments": {}},
    {"source": "message_topic.retry", "vhost": "/", "destination": "notification.message.retry.120s", "destination_type": "queue", "routing_key": "retry", "arguments": {}},
    {"source": "message_topic.dlx", "vhost": "/", "destination": "notification.message.dead.v1", "destination_type": "queue", "routing_key": "#", "arguments": {}}
  ]
}
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/rabbitmq-configmap.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: v1
kind: ConfigMap
metadata:
  name: notification-rabbitmq-config
  namespace: pecai
data:
  rabbitmq.conf: |
    listeners.tcp.default = 5672
    management.tcp.port = 15672
    management.load_definitions = /etc/rabbitmq/definitions.json
    default_queue_type = quorum
    consumer_timeout = 1800000
  definitions.json: |
    {
      "vhosts": [{"name": "/"}],
      "exchanges": [
        {"name": "message_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
        {"name": "logging_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
        {"name": "chat_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
        {"name": "event_topic", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
        {"name": "message_topic.retry", "vhost": "/", "type": "direct", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
        {"name": "message_topic.dlx", "vhost": "/", "type": "topic", "durable": true, "auto_delete": false, "internal": false, "arguments": {}}
      ],
      "queues": [
        {"name": "notification.message.v1", "vhost": "/", "durable": true, "auto_delete": false, "arguments": {"x-queue-type": "quorum", "x-dead-letter-exchange": "message_topic.dlx"}},
        {"name": "notification.logging.v1", "vhost": "/", "durable": true, "auto_delete": false, "arguments": {"x-queue-type": "quorum"}},
        {"name": "notification.message.retry.120s", "vhost": "/", "durable": true, "auto_delete": false, "arguments": {"x-message-ttl": 120000, "x-dead-letter-exchange": "message_topic", "x-dead-letter-routing-key": "notification.send.retry"}},
        {"name": "notification.message.dead.v1", "vhost": "/", "durable": true, "auto_delete": false, "arguments": {}}
      ],
      "bindings": [
        {"source": "message_topic", "vhost": "/", "destination": "notification.message.v1", "destination_type": "queue", "routing_key": "notification.send.#", "arguments": {}},
        {"source": "logging_topic", "vhost": "/", "destination": "notification.logging.v1", "destination_type": "queue", "routing_key": "#", "arguments": {}},
        {"source": "message_topic.retry", "vhost": "/", "destination": "notification.message.retry.120s", "destination_type": "queue", "routing_key": "retry", "arguments": {}},
        {"source": "message_topic.dlx", "vhost": "/", "destination": "notification.message.dead.v1", "destination_type": "queue", "routing_key": "#", "arguments": {}}
      ]
    }
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/deployment.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: notification-service
  namespace: pecai
  labels:
    app.kubernetes.io/name: notification-service
    app.kubernetes.io/part-of: pecai
spec:
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: notification-service
  template:
    metadata:
      labels:
        app.kubernetes.io/name: notification-service
        app.kubernetes.io/part-of: pecai
    spec:
      terminationGracePeriodSeconds: 45
      containers:
        - name: postgres
          image: postgres:17-alpine
          envFrom:
            - secretRef:
                name: notification-service-secret
          ports:
            - name: postgres
              containerPort: 5432
          readinessProbe:
            exec:
              command:
                - sh
                - -ec
                - pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"
            initialDelaySeconds: 5
            periodSeconds: 5
          resources:
            requests: {cpu: 100m, memory: 256Mi}
            limits: {cpu: "1", memory: 1Gi}
          volumeMounts:
            - name: postgres-data
              mountPath: /var/lib/postgresql/data

        - name: rabittmq
          image: rabbitmq:4.1-management-alpine
          envFrom:
            - secretRef:
                name: notification-service-secret
          ports:
            - name: amqp
              containerPort: 5672
            - name: management
              containerPort: 15672
          readinessProbe:
            exec:
              command: ["rabbitmq-diagnostics", "-q", "ping"]
            initialDelaySeconds: 15
            periodSeconds: 10
          resources:
            requests: {cpu: 100m, memory: 256Mi}
            limits: {cpu: "1", memory: 1Gi}
          volumeMounts:
            - name: rabbitmq-data
              mountPath: /var/lib/rabbitmq
            - name: rabbitmq-config
              mountPath: /etc/rabbitmq/rabbitmq.conf
              subPath: rabbitmq.conf
              readOnly: true
            - name: rabbitmq-config
              mountPath: /etc/rabbitmq/definitions.json
              subPath: definitions.json
              readOnly: true

        - name: notification-service
          image: ghcr.io/pecai/notification-service:latest
          imagePullPolicy: IfNotPresent
          envFrom:
            - configMapRef:
                name: notification-service-config
            - secretRef:
                name: notification-service-secret
          ports:
            - name: http
              containerPort: 9292
          startupProbe:
            httpGet:
              path: /health/live
              port: http
            failureThreshold: 30
            periodSeconds: 5
          readinessProbe:
            httpGet:
              path: /health/ready
              port: http
            periodSeconds: 10
          livenessProbe:
            httpGet:
              path: /health/live
              port: http
            periodSeconds: 20
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            runAsNonRoot: true
            runAsUser: 10001
            capabilities:
              drop: ["ALL"]
          resources:
            requests: {cpu: 100m, memory: 128Mi}
            limits: {cpu: "1", memory: 512Mi}

      volumes:
        - name: postgres-data
          persistentVolumeClaim:
            claimName: notification-postgres-data
        - name: rabbitmq-data
          persistentVolumeClaim:
            claimName: notification-rabbitmq-data
        - name: rabbitmq-config
          configMap:
            name: notification-rabbitmq-config
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/service.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: v1
kind: Service
metadata:
  name: notification-service
  namespace: pecai
  labels:
    app.kubernetes.io/name: notification-service
spec:
  type: ClusterIP
  selector:
    app.kubernetes.io/name: notification-service
  ports:
    - name: http
      port: 9292
      targetPort: http
    - name: postgres
      port: 5432
      targetPort: postgres
    - name: amqp
      port: 5672
      targetPort: amqp
    - name: rabbitmq-management
      port: 15672
      targetPort: management
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/network-policy.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: notification-service
  namespace: pecai
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: notification-service
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: pecai
      ports:
        - {protocol: TCP, port: 9292}
        - {protocol: TCP, port: 5672}
        - {protocol: TCP, port: 5432}
  egress:
    - {}
__PECAI_NOTIFICATION_FILE__

write_file "deploy/k8s/notification-service/kustomization.yaml" <<'__PECAI_NOTIFICATION_FILE__'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: pecai
resources:
  - namespace.yaml
  - configmap.yaml
  - secret.yaml
  - rabbitmq-configmap.yaml
  - postgres-pvc.yaml
  - rabbitmq-pvc.yaml
  - deployment.yaml
  - service.yaml
  - network-policy.yaml
__PECAI_NOTIFICATION_FILE__

write_file "deploy/podman/notification-service/run.sh" <<'__PECAI_NOTIFICATION_FILE__'
#!/usr/bin/env bash
set -euo pipefail

POD_NAME=notification-service
IMAGE="${NOTIFICATION_IMAGE:-localhost/notification-service:latest}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

podman pod rm -f "$POD_NAME" >/dev/null 2>&1 || true
podman pod create --name "$POD_NAME" \
  -p 9292:9292 \
  -p 15672:15672

podman run -d --pod "$POD_NAME" --name postgres \
  -e POSTGRES_DB=notification \
  -e POSTGRES_USER=notification \
  -e POSTGRES_PASSWORD=password \
  -v notification-postgres-data:/var/lib/postgresql/data \
  docker.io/library/postgres:17-alpine

podman run -d --pod "$POD_NAME" --name rabittmq \
  -e RABBITMQ_DEFAULT_USER=admin \
  -e RABBITMQ_DEFAULT_PASS=admin \
  -v notification-rabbitmq-data:/var/lib/rabbitmq \
  -v "$ROOT/deploy/k8s/notification-service/rabbitmq.conf:/etc/rabbitmq/rabbitmq.conf:ro,Z" \
  -v "$ROOT/deploy/k8s/notification-service/definitions.json:/etc/rabbitmq/definitions.json:ro,Z" \
  docker.io/library/rabbitmq:4.1-management-alpine

podman build -t "$IMAGE" "$ROOT/backend/notification-service"

podman run -d --pod "$POD_NAME" --name notification-service \
  --env-file "$ROOT/backend/notification-service/.env.example" \
  -e DATABASE_URL=postgres://notification:password@127.0.0.1:5432/notification \
  -e RABBITMQ_URL=amqp://admin:admin@127.0.0.1:5672/%2f \
  "$IMAGE"

printf 'notification-service: http://localhost:9292\n'
printf 'RabbitMQ management: http://localhost:15672\n'
__PECAI_NOTIFICATION_FILE__
chmod +x "$PEC_ROOT/deploy/podman/notification-service/run.sh"

write_file "scripts/rabbitmq/declare-notification-topology.sh" <<'__PECAI_NOTIFICATION_FILE__'
#!/usr/bin/env bash
set -euo pipefail

API="${RABBITMQ_MANAGEMENT_URL:-http://localhost:15672/api}"
USER="${RABBITMQ_USER:-admin}"
PASSWORD="${RABBITMQ_PASSWORD:-admin}"
VHOST="%2F"

put() {
  local path="$1"
  local payload="$2"
  curl --fail --silent --show-error \
    -u "$USER:$PASSWORD" \
    -H 'content-type: application/json' \
    -X PUT "$API/$path" \
    -d "$payload"
}

for exchange in message_topic logging_topic chat_topic event_topic message_topic.dlx; do
  put "exchanges/$VHOST/$exchange" \
    '{"type":"topic","durable":true,"auto_delete":false,"internal":false,"arguments":{}}'
done

put "exchanges/$VHOST/message_topic.retry" \
  '{"type":"direct","durable":true,"auto_delete":false,"internal":false,"arguments":{}}'

put "queues/$VHOST/notification.message.v1" \
  '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"quorum","x-dead-letter-exchange":"message_topic.dlx"}}'

put "queues/$VHOST/notification.logging.v1" \
  '{"durable":true,"auto_delete":false,"arguments":{"x-queue-type":"quorum"}}'

put "queues/$VHOST/notification.message.retry.120s" \
  '{"durable":true,"auto_delete":false,"arguments":{"x-message-ttl":120000,"x-dead-letter-exchange":"message_topic","x-dead-letter-routing-key":"notification.send.retry"}}'

put "queues/$VHOST/notification.message.dead.v1" \
  '{"durable":true,"auto_delete":false,"arguments":{}}'

put "bindings/$VHOST/e/message_topic/q/notification.message.v1" \
  '{"routing_key":"notification.send.#","arguments":{}}'

put "bindings/$VHOST/e/logging_topic/q/notification.logging.v1" \
  '{"routing_key":"#","arguments":{}}'

put "bindings/$VHOST/e/message_topic.retry/q/notification.message.retry.120s" \
  '{"routing_key":"retry","arguments":{}}'

put "bindings/$VHOST/e/message_topic.dlx/q/notification.message.dead.v1" \
  '{"routing_key":"#","arguments":{}}'

echo "Notification RabbitMQ topology declared."
__PECAI_NOTIFICATION_FILE__
chmod +x "$PEC_ROOT/scripts/rabbitmq/declare-notification-topology.sh"

write_file "backend/notification-service/scripts/publish-test-message.sh" <<'__PECAI_NOTIFICATION_FILE__'
#!/usr/bin/env bash
set -euo pipefail

API="${RABBITMQ_MANAGEMENT_URL:-http://localhost:15672/api}"
USER="${RABBITMQ_USER:-admin}"
PASSWORD="${RABBITMQ_PASSWORD:-admin}"
TENANT_ID="${TENANT_ID:-00000000-0000-0000-0000-000000000001}"
MESSAGE_ID="${MESSAGE_ID:-$(cat /proc/sys/kernel/random/uuid)}"

payload="$(cat <<JSON
{
  "properties": {},
  "routing_key": "notification.send.test",
  "payload": "{\"id\":\"$MESSAGE_ID\",\"tenantId\":\"$TENANT_ID\",\"channel\":\"EMAIL\",\"recipient\":\"test@example.com\",\"templateKey\":\"test.notification\",\"locale\":\"pt-BR\",\"subject\":\"Peç.ai test\",\"body\":\"Notification-service test message\",\"metadata\":{},\"createdAt\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}",
  "payload_encoding": "string"
}
JSON
)"

curl --fail --silent --show-error \
  -u "$USER:$PASSWORD" \
  -H 'content-type: application/json' \
  -X POST "$API/exchanges/%2F/message_topic/publish" \
  -d "$payload"

echo
__PECAI_NOTIFICATION_FILE__
chmod +x "$SERVICE_DIR/scripts/publish-test-message.sh"

write_file "backend/notification-service/scripts/validate.sh" <<'__PECAI_NOTIFICATION_FILE__'
#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 -m json.tool "$ROOT/../../deploy/k8s/notification-service/definitions.json" >/dev/null
python3 -m json.tool "$ROOT/../../shared/contracts/events/notification/notification-events.v1.schema.json" >/dev/null
grep -q 'CREATE SCHEMA IF NOT EXISTS logging_data' "$ROOT/migrations/0001_logging_data.sql"
grep -q 'data JSONB NOT NULL' "$ROOT/migrations/0001_logging_data.sql"
grep -q 'message_topic' "$ROOT/.env.example"
grep -q 'logging_topic' "$ROOT/.env.example"
grep -q 'chat_topic' "$ROOT/.env.example"
grep -q 'event_topic' "$ROOT/.env.example"
grep -q '120000' "$ROOT/../../deploy/k8s/notification-service/definitions.json"
grep -q 'MESSAGE_MAX_ATTEMPTS=3' "$ROOT/.env.example"

if command -v cargo >/dev/null 2>&1; then
  (
    cd "$ROOT"
    cargo fmt --all -- --check
    cargo check --all-targets
    cargo test
  )
else
  echo "cargo not installed; skipped Rust compilation."
fi

echo "notification-service validation passed."
__PECAI_NOTIFICATION_FILE__
chmod +x "$SERVICE_DIR/scripts/validate.sh"

write_file "backend/notification-service/docs/architecture.md" <<'__PECAI_NOTIFICATION_FILE__'
# Notification Service Architecture

## Message ownership

| Exchange | Consumer ownership |
|---|---|
| `message_topic` | notification-service `messageConsumer` |
| `logging_topic` | notification-service `LogConsumer` |
| `chat_topic` | zapChat front-end/realtime domain |
| `event_topic` | respective domain consumers |

The notification service declares all four exchanges but consumes only the message and logging queues.

## Retry model

A failed channel delivery is sent to `message_topic.retry`. The retry queue retains it for 120 seconds and dead-letters it back into `message_topic`. The retry count is carried in the `x-retry-count` message header. After the third attempt, the payload is persisted and a `NotificationFailed` event is written to the transactional outbox.

## Persistence

- `logging_data.logging`: document-style JSONB storage for logging, auditing, tracing, and terminal notification failures.
- `logging_data.notification_delivery`: current delivery status.
- `logging_data.notification_attempt`: immutable attempt history.
- `logging_data.event_inbox`: consumer deduplication.
- `logging_data.event_outbox`: reliable event publication.

## Security

Provider tokens and the internal HTTP token are secrets. Full provider credentials, recipient values, and message tokens must not be logged. Persistence stores only masked recipient values in the delivery projection.
__PECAI_NOTIFICATION_FILE__

echo "Rebuilt notification-service under: $SERVICE_DIR"
echo "Validation: $SERVICE_DIR/scripts/validate.sh"
