use crate::{
    config::Settings,
    keycloak::KeycloakClient,
    persistence::Database,
    resilience::{CircuitBreaker, LoginRateLimiter},
    security::JwtVerifier,
    state::AppState,
};
use metrics_exporter_prometheus::PrometheusHandle;
use reqwest::Client;
use std::time::Duration;

/// Construct the Keycloak adapter around a supplied pool and recorder.
/// The caller owns migrations, logging, listeners, and global metrics installation.
pub fn build_state(
    settings: Settings,
    database: Database,
    metrics: PrometheusHandle,
) -> anyhow::Result<AppState> {
    let http = Client::builder()
        .timeout(Duration::from_millis(settings.request_timeout_ms))
        .user_agent(format!("{}/1.0", settings.service_name))
        .build()?;

    let circuit_breaker = CircuitBreaker::new(
        settings.circuit_breaker_failure_threshold,
        Duration::from_secs(settings.circuit_breaker_reset_seconds),
    );

    let keycloak = KeycloakClient::new(settings.clone(), http.clone(), circuit_breaker);
    let jwt = JwtVerifier::new(settings.clone(), http.clone());

    Ok(AppState::new(
        settings.clone(),
        database,
        http,
        keycloak,
        jwt,
        LoginRateLimiter::new(settings.login_rate_limit_per_minute),
        metrics,
    ))
}
