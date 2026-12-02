use std::env;

use anyhow::{anyhow, Context, Result};
use uuid::Uuid;

#[derive(Clone, Debug)]
pub struct Settings {
    pub app_env: String,
    pub service_name: String,
    pub http_host: String,
    pub http_port: u16,
    pub database_url: String,

    pub keycloak_internal_url: String,
    pub keycloak_public_url: String,
    pub keycloak_realm: String,
    pub keycloak_admin_realm: String,
    pub automation_client_id: String,
    pub automation_client_secret: String,
    pub login_client_id: String,
    pub login_client_secret: String,
    pub resource_server_client_id: String,

    pub notification_service_url: String,
    pub notification_internal_token: String,
    pub password_reset_public_url: String,

    pub access_token_ttl_seconds: i64,
    pub refresh_token_ttl_seconds: i64,
    pub password_reset_ttl_seconds: i64,
    pub bcrypt_cost: u32,

    pub login_rate_limit_per_minute: u32,
    pub request_timeout_ms: u64,
    pub request_retry_attempts: u32,
    pub circuit_breaker_failure_threshold: u32,
    pub circuit_breaker_reset_seconds: u64,

    pub multi_tenant_enabled: bool,
    pub default_tenant_id: Uuid,
    pub default_locale: String,
}

impl Settings {
    pub fn from_env() -> Result<Self> {
        Ok(Self {
            app_env: var("APP_ENV", "local"),
            service_name: var("SERVICE_NAME", "iam-service"),
            http_host: var("HTTP_HOST", "0.0.0.0"),
            http_port: parse("HTTP_PORT", 9191)?,
            database_url: required("DATABASE_URL")?,

            keycloak_internal_url: var("KEYCLOAK_INTERNAL_URL", "http://127.0.0.1:8080"),
            keycloak_public_url: var("KEYCLOAK_PUBLIC_URL", "http://localhost:9191"),
            keycloak_realm: var("KEYCLOAK_REALM", "pecai"),
            keycloak_admin_realm: var("KEYCLOAK_ADMIN_REALM", "master"),
            automation_client_id: var("KEYCLOAK_AUTOMATION_CLIENT_ID", "automation-client"),
            automation_client_secret: required("KEYCLOAK_AUTOMATION_CLIENT_SECRET")?,
            login_client_id: var("KEYCLOAK_LOGIN_CLIENT_ID", "iam-api"),
            login_client_secret: required("KEYCLOAK_LOGIN_CLIENT_SECRET")?,
            resource_server_client_id: var("KEYCLOAK_RESOURCE_SERVER_CLIENT_ID", "iam-api"),

            notification_service_url: var(
                "NOTIFICATION_SERVICE_URL",
                "http://notification-service:9292",
            ),
            notification_internal_token: required("NOTIFICATION_INTERNAL_TOKEN")?,
            password_reset_public_url: var(
                "PASSWORD_RESET_PUBLIC_URL",
                "http://localhost:3000/auth/change-password",
            ),

            access_token_ttl_seconds: parse("ACCESS_TOKEN_TTL_SECONDS", 900)?,
            refresh_token_ttl_seconds: parse("REFRESH_TOKEN_TTL_SECONDS", 43_200)?,
            password_reset_ttl_seconds: parse("PASSWORD_RESET_TTL_SECONDS", 900)?,
            bcrypt_cost: parse("BCRYPT_COST", 12)?,

            login_rate_limit_per_minute: parse("LOGIN_RATE_LIMIT_PER_MINUTE", 3)?,
            request_timeout_ms: parse("REQUEST_TIMEOUT_MS", 7_000)?,
            request_retry_attempts: parse("REQUEST_RETRY_ATTEMPTS", 3)?,
            circuit_breaker_failure_threshold: parse("CIRCUIT_BREAKER_FAILURE_THRESHOLD", 5)?,
            circuit_breaker_reset_seconds: parse("CIRCUIT_BREAKER_RESET_SECONDS", 30)?,

            multi_tenant_enabled: parse("MULTI_TENANT_ENABLED", true)?,
            default_tenant_id: parse("DEFAULT_TENANT_ID", Uuid::nil())?,
            default_locale: var("DEFAULT_LOCALE", "pt-BR"),
        })
    }

    pub fn issuer(&self) -> String {
        format!(
            "{}/realms/{}",
            self.keycloak_public_url.trim_end_matches('/'),
            self.keycloak_realm
        )
    }
}

fn var(name: &str, default: &str) -> String {
    env::var(name).unwrap_or_else(|_| default.to_string())
}

fn required(name: &str) -> Result<String> {
    env::var(name).with_context(|| format!("missing required environment variable {name}"))
}

fn parse<T>(name: &str, default: T) -> Result<T>
where
    T: std::str::FromStr + ToString + Copy,
    T::Err: std::fmt::Display,
{
    env::var(name)
        .unwrap_or_else(|_| default.to_string())
        .parse::<T>()
        .map_err(|error| anyhow!("invalid environment variable {name}: {error}"))
}
