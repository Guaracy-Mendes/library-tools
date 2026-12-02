use std::sync::Arc;

use metrics_exporter_prometheus::PrometheusHandle;
use reqwest::Client;

use crate::{
    config::Settings, keycloak::KeycloakClient, persistence::Database,
    resilience::LoginRateLimiter, security::JwtVerifier,
};

#[derive(Clone)]
pub struct AppState {
    pub settings: Arc<Settings>,
    pub database: Database,
    pub http: Client,
    pub keycloak: KeycloakClient,
    pub jwt: JwtVerifier,
    pub login_rate_limiter: LoginRateLimiter,
    pub metrics: PrometheusHandle,
}

impl AppState {
    pub fn new(
        settings: Settings,
        database: Database,
        http: Client,
        keycloak: KeycloakClient,
        jwt: JwtVerifier,
        login_rate_limiter: LoginRateLimiter,
        metrics: PrometheusHandle,
    ) -> Self {
        Self {
            settings: Arc::new(settings),
            database,
            http,
            keycloak,
            jwt,
            login_rate_limiter,
            metrics,
        }
    }
}
