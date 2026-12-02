use clap::Parser;
use std::{path::PathBuf, time::Duration};

#[derive(Debug, Clone, Parser)]
pub struct Settings {
    #[arg(long, env = "SERVICE_HOST", default_value = "0.0.0.0")]
    pub host: String,
    #[arg(long, env = "SERVICE_PORT", default_value_t = 9595)]
    pub port: u16,
    #[arg(long, env = "ROUTES_CONFIG_PATH", default_value = "config/routes.yaml")]
    pub routes_config_path: PathBuf,
    #[arg(long, env = "REQUEST_TIMEOUT_SECONDS", default_value_t = 30)]
    pub request_timeout_seconds: u64,
    #[arg(long, env = "UPSTREAM_CONNECT_TIMEOUT_SECONDS", default_value_t = 3)]
    pub upstream_connect_timeout_seconds: u64,
    #[arg(long, env = "UPSTREAM_TIMEOUT_SECONDS", default_value_t = 20)]
    pub upstream_timeout_seconds: u64,
    #[arg(long, env = "UPSTREAM_MAX_RETRIES", default_value_t = 3)]
    pub upstream_max_retries: u32,
    #[arg(long, env = "UPSTREAM_RETRY_BASE_DELAY_MS", default_value_t = 150)]
    pub retry_base_delay_ms: u64,
    #[arg(long, env = "CIRCUIT_FAILURE_THRESHOLD", default_value_t = 5)]
    pub circuit_failure_threshold: u32,
    #[arg(long, env = "CIRCUIT_OPEN_SECONDS", default_value_t = 30)]
    pub circuit_open_seconds: u64,
    #[arg(long, env = "RATE_LIMIT_REQUESTS", default_value_t = 120)]
    pub rate_limit_requests: u64,
    #[arg(long, env = "RATE_LIMIT_WINDOW_SECONDS", default_value_t = 60)]
    pub rate_limit_window_seconds: u64,
    #[arg(long, env = "CACHE_MAX_ENTRIES", default_value_t = 10000)]
    pub cache_max_entries: u64,
    #[arg(long, env = "CACHE_TTL_SECONDS", default_value_t = 30)]
    pub cache_ttl_seconds: u64,
    #[arg(long, env = "MAX_REQUEST_BODY_BYTES", default_value_t = 10485760)]
    pub max_request_body_bytes: usize,
    #[arg(long, env = "TRUST_X_FORWARDED_FOR", default_value_t = false)]
    pub trust_x_forwarded_for: bool,
    /// Prefix for the gateway's own /health, /ready and /metrics (empty keeps them at the root), so they do not
    /// shadow an upstream's endpoints of the same name behind a catch-all route.
    #[arg(long, env = "OPERATIONAL_PATH_PREFIX", default_value = "")]
    pub operational_path_prefix: String,
    #[arg(long, env = "ADMIN_API_KEY")]
    pub admin_api_key: String,
    #[arg(
        long,
        env = "KEYCLOAK_INTERNAL_URL",
        default_value = "http://keycloak:8080"
    )]
    pub keycloak_internal_url: String,
    #[arg(
        long,
        env = "KEYCLOAK_ISSUER",
        default_value = "http://localhost:8080/realms/accountant"
    )]
    pub keycloak_issuer: String,
    #[arg(long, env = "KEYCLOAK_REALM", default_value = "accountant")]
    pub keycloak_realm: String,
    #[arg(long, env = "JWT_AUDIENCE", default_value = "accountant-api")]
    pub jwt_audience: String,
}

impl Settings {
    pub fn request_timeout(&self) -> Duration {
        Duration::from_secs(self.request_timeout_seconds)
    }
    pub fn upstream_timeout(&self) -> Duration {
        Duration::from_secs(self.upstream_timeout_seconds)
    }
    pub fn connect_timeout(&self) -> Duration {
        Duration::from_secs(self.upstream_connect_timeout_seconds)
    }
    pub fn retry_delay(&self) -> Duration {
        Duration::from_millis(self.retry_base_delay_ms)
    }
    pub fn circuit_open(&self) -> Duration {
        Duration::from_secs(self.circuit_open_seconds)
    }
    pub fn rate_window(&self) -> Duration {
        Duration::from_secs(self.rate_limit_window_seconds)
    }
    pub fn cache_ttl(&self) -> Duration {
        Duration::from_secs(self.cache_ttl_seconds)
    }
}
