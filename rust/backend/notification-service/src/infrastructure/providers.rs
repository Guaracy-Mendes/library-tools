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

                let payload =
                    response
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
