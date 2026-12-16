use anyhow::{Context, Result};
use secrecy::{ExposeSecret, SecretString};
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
            rabbitmq_retry_queue: get("RABBITMQ_RETRY_QUEUE", "notification.message.retry.120s"),
            rabbitmq_dead_letter_queue: get(
                "RABBITMQ_DEAD_LETTER_QUEUE",
                "notification.message.dead.v1",
            ),
            rabbitmq_prefetch: parse("RABBITMQ_PREFETCH", 32)?,
            message_max_attempts: parse("MESSAGE_MAX_ATTEMPTS", 3)?,
            message_retry_delay_ms: parse("MESSAGE_RETRY_DELAY_MS", 120_000)?,
            outbound_timeout: Duration::from_millis(parse("OUTBOUND_TIMEOUT_MS", 15_000_u64)?),
            circuit_breaker_failure_threshold: parse("CIRCUIT_BREAKER_FAILURE_THRESHOLD", 5)?,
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
        // Constant-time, so the token cannot be recovered by timing the comparison.
        let expected = self.http_internal_token.expose_secret().as_bytes();
        !expected.is_empty()
            && bool::from(subtle::ConstantTimeEq::ct_eq(
                candidate.as_bytes(),
                expected,
            ))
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
