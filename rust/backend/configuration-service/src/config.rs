use clap::Parser;
use std::time::Duration;

#[derive(Debug, Clone, Parser)]
pub struct Settings {
    #[arg(long, env = "SERVICE_HOST", default_value = "0.0.0.0")]
    pub host: String,

    #[arg(long, env = "SERVICE_PORT", default_value_t = 9393)]
    pub port: u16,

    #[arg(long, env = "DATABASE_URL")]
    pub database_url: String,

    #[arg(long, env = "JWT_ISSUER")]
    pub jwt_issuer: String,

    #[arg(long, env = "JWT_AUDIENCE", default_value = "configuration-service")]
    pub jwt_audience: String,

    #[arg(long, env = "JWT_PUBLIC_KEY_PEM")]
    pub jwt_public_key_pem: String,

    #[arg(long, env = "MULTI_TENANT_ENABLED", default_value_t = true)]
    pub multi_tenant_enabled: bool,

    #[arg(long, env = "KUBERNETES_NAMESPACE", default_value = "pecai")]
    pub kubernetes_namespace: String,

    #[arg(long, env = "CONFIG_CACHE_TTL_SECONDS", default_value_t = 60)]
    pub cache_ttl_seconds: u64,

    #[arg(long, env = "REQUEST_TIMEOUT_SECONDS", default_value_t = 10)]
    pub request_timeout_seconds: u64,

    #[arg(long, env = "RATE_LIMIT_PER_SECOND", default_value_t = 100)]
    pub rate_limit_per_second: u64,

    #[arg(long, env = "K8S_SYNC_MAX_RETRIES", default_value_t = 3)]
    pub k8s_sync_max_retries: u32,

    #[arg(long, env = "K8S_SYNC_RETRY_DELAY_MS", default_value_t = 500)]
    pub k8s_sync_retry_delay_ms: u64,
}

impl Settings {
    pub fn request_timeout(&self) -> Duration {
        Duration::from_secs(self.request_timeout_seconds)
    }

    pub fn retry_delay(&self) -> Duration {
        Duration::from_millis(self.k8s_sync_retry_delay_ms)
    }
}
