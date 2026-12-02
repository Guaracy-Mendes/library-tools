use crate::{
    config::Settings,
    domain::service_instance::{HeartbeatResult, ServiceLookup},
    error::AppError,
};
use chrono::Utc;
use dashmap::DashMap;
use reqwest::Client;
use std::{
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::time::sleep;
use tracing::{debug, warn};

#[derive(Debug, Clone)]
struct CircuitState {
    failures: u32,
    open_until: Option<Instant>,
}

#[derive(Clone)]
pub struct HeartbeatClient {
    client: Client,
    settings: Settings,
    circuits: Arc<DashMap<String, CircuitState>>,
}

impl HeartbeatClient {
    pub fn new(settings: Settings) -> Result<Self, AppError> {
        let client = Client::builder()
            .timeout(settings.heartbeat_timeout())
            .pool_idle_timeout(Duration::from_secs(30))
            .build()
            .map_err(|error| AppError::Internal(error.to_string()))?;

        Ok(Self {
            client,
            settings,
            circuits: Arc::new(DashMap::new()),
        })
    }

    pub async fn check(&self, lookup: &ServiceLookup) -> Result<HeartbeatResult, AppError> {
        self.ensure_circuit_closed(&lookup.service_name)?;

        let mut healthy_instances = 0usize;
        let mut failed_instances = Vec::new();

        for endpoint in lookup.endpoints.iter().filter(|endpoint| endpoint.ready) {
            match self.check_endpoint(&endpoint.health_url).await {
                Ok(()) => healthy_instances += 1,
                Err(error) => {
                    warn!(
                        service_name = %lookup.service_name,
                        instance_id = %endpoint.instance_id,
                        error = %error,
                        "service heartbeat failed"
                    );
                    failed_instances.push(endpoint.instance_id.clone());
                }
            }
        }

        let healthy = healthy_instances > 0;
        self.record_result(&lookup.service_name, healthy);

        Ok(HeartbeatResult {
            service_name: lookup.service_name.clone(),
            healthy,
            checked_instances: lookup.endpoints.len(),
            healthy_instances,
            failed_instances,
            checked_at: Utc::now(),
        })
    }

    fn ensure_circuit_closed(&self, service_name: &str) -> Result<(), AppError> {
        if let Some(state) = self.circuits.get(service_name) {
            if let Some(until) = state.open_until {
                if until > Instant::now() {
                    return Err(AppError::CircuitOpen);
                }
            }
        }
        Ok(())
    }

    fn record_result(&self, service_name: &str, success: bool) {
        let mut state = self
            .circuits
            .entry(service_name.to_string())
            .or_insert(CircuitState {
                failures: 0,
                open_until: None,
            });

        if success {
            state.failures = 0;
            state.open_until = None;
        } else {
            state.failures += 1;
            if state.failures >= self.settings.circuit_breaker_failure_threshold {
                state.open_until = Some(Instant::now() + self.settings.circuit_open_duration());
            }
        }
    }

    async fn check_endpoint(&self, health_url: &str) -> Result<(), AppError> {
        let mut last_error = None;

        for attempt in 1..=self.settings.heartbeat_max_retries {
            match self.client.get(health_url).send().await {
                Ok(response) if response.status().is_success() => {
                    debug!(health_url, attempt, "heartbeat succeeded");
                    return Ok(());
                }
                Ok(response) => {
                    last_error = Some(format!("HTTP {}", response.status()));
                }
                Err(error) => {
                    last_error = Some(error.to_string());
                }
            }

            if attempt < self.settings.heartbeat_max_retries {
                sleep(self.settings.heartbeat_retry_delay()).await;
            }
        }

        Err(AppError::Heartbeat(last_error.unwrap_or_else(|| {
            "heartbeat failed without response".to_string()
        })))
    }
}
