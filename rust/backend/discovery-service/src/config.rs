use clap::Parser;
use std::time::Duration;

#[derive(Debug, Clone, Parser)]
pub struct Settings {
    #[arg(long, env = "SERVICE_HOST", default_value = "0.0.0.0")]
    pub host: String,

    #[arg(long, env = "SERVICE_PORT", default_value_t = 9494)]
    pub port: u16,

    #[arg(long, env = "KUBERNETES_NAMESPACE", default_value = "pecai")]
    pub kubernetes_namespace: String,

    #[arg(long, env = "CLUSTER_DOMAIN", default_value = "cluster.local")]
    pub cluster_domain: String,

    #[arg(long, env = "JWT_ISSUER")]
    pub jwt_issuer: String,

    #[arg(long, env = "JWT_AUDIENCE", default_value = "discovery-service")]
    pub jwt_audience: String,

    #[arg(long, env = "JWT_PUBLIC_KEY_PEM")]
    pub jwt_public_key_pem: String,

    #[arg(long, env = "MULTI_TENANT_ENABLED", default_value_t = true)]
    pub multi_tenant_enabled: bool,

    #[arg(long, env = "REQUEST_TIMEOUT_SECONDS", default_value_t = 10)]
    pub request_timeout_seconds: u64,

    #[arg(long, env = "HEARTBEAT_TIMEOUT_SECONDS", default_value_t = 5)]
    pub heartbeat_timeout_seconds: u64,

    #[arg(long, env = "HEARTBEAT_MAX_RETRIES", default_value_t = 3)]
    pub heartbeat_max_retries: u32,

    #[arg(long, env = "HEARTBEAT_RETRY_DELAY_MS", default_value_t = 300)]
    pub heartbeat_retry_delay_ms: u64,

    #[arg(long, env = "RATE_LIMIT_PER_SECOND", default_value_t = 100)]
    pub rate_limit_per_second: u64,

    #[arg(long, env = "CIRCUIT_BREAKER_FAILURE_THRESHOLD", default_value_t = 5)]
    pub circuit_breaker_failure_threshold: u32,

    #[arg(long, env = "CIRCUIT_BREAKER_OPEN_SECONDS", default_value_t = 30)]
    pub circuit_breaker_open_seconds: u64,
}

impl Settings {
    pub fn request_timeout(&self) -> Duration {
        Duration::from_secs(self.request_timeout_seconds)
    }

    pub fn heartbeat_timeout(&self) -> Duration {
        Duration::from_secs(self.heartbeat_timeout_seconds)
    }

    pub fn heartbeat_retry_delay(&self) -> Duration {
        Duration::from_millis(self.heartbeat_retry_delay_ms)
    }

    pub fn circuit_open_duration(&self) -> Duration {
        Duration::from_secs(self.circuit_breaker_open_seconds)
    }
}
