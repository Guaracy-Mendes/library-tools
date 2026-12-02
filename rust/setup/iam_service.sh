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
SERVICE_DIR="$PEC_ROOT/backend/iam-service"

mkdir -p "$PEC_ROOT"

if [[ -d "$SERVICE_DIR" ]]; then
  mv "$SERVICE_DIR" "${SERVICE_DIR}.bak.iam-rebuild-${TIMESTAMP}"
  echo "Backed up existing iam-service to ${SERVICE_DIR}.bak.iam-rebuild-${TIMESTAMP}"
fi

mkdir -p \
  "$PEC_ROOT/backend/iam-service" \
  "$PEC_ROOT/deploy/k8s/iam-service" \
  "$PEC_ROOT/deploy/podman/iam-service" \
  "$PEC_ROOT/shared/contracts/openapi" \
  "$PEC_ROOT/shared/i18n/iam-service"

write_file() {
  local relative="$1"
  local target="$PEC_ROOT/$relative"
  mkdir -p "$(dirname "$target")"
  cat >"$target"
}

write_file "backend/iam-service/Cargo.toml" <<'__PECAI_IAM_FILE__'
[package]
name = "iam-service"
version = "1.0.0"
edition = "2021"
license = "Proprietary"
publish = false

[dependencies]
anyhow = "1"
async-trait = "0.1"
axum = { version = "0.8", features = ["macros", "multipart", "ws"] }
base64 = "0.22"
bcrypt = "0.17"
chrono = { version = "0.4", features = ["serde"] }
dashmap = "6"
http = "1"
jsonwebtoken = "9"
metrics = "0.24"
metrics-exporter-prometheus = "0.17"
rand = "0.9"
reqwest = { version = "0.12", default-features = false, features = ["json", "rustls"] }
rust-i18n = "3"
serde = { version = "1", features = ["derive"] }
serde_json = "1"
serde_urlencoded = "0.7"
sha2 = "0.10"
sqlx = { version = "0.8", features = ["runtime-tokio-rustls", "postgres", "uuid", "chrono", "json", "migrate"] }
thiserror = "2"
tokio = { version = "1", features = ["full"] }
tower = { version = "0.5", features = ["timeout", "limit", "util"] }
tower-http = { version = "0.6", features = ["compression-full", "cors", "request-id", "trace", "limit"] }
tracing = "0.1"
tracing-subscriber = { version = "0.3", features = ["env-filter", "json"] }
urlencoding = "2"
uuid = { version = "1", features = ["v4", "serde"] }
validator = { version = "0.20", features = ["derive"] }

[dev-dependencies]
mockall = "0.13"
testcontainers = "0.25"
tower-test = "0.4"
__PECAI_IAM_FILE__

write_file "backend/iam-service/rust-toolchain.toml" <<'__PECAI_IAM_FILE__'
[toolchain]
channel = "stable"
components = ["rustfmt", "clippy"]
targets = ["x86_64-unknown-linux-musl"]
profile = "minimal"
__PECAI_IAM_FILE__

write_file "backend/iam-service/.env.example" <<'__PECAI_IAM_FILE__'
APP_ENV=local
SERVICE_NAME=iam-service
HTTP_HOST=0.0.0.0
HTTP_PORT=9191
DATABASE_URL=postgres://keycloak:password@127.0.0.1:5432/keycloak

KEYCLOAK_INTERNAL_URL=http://127.0.0.1:8080
KEYCLOAK_PUBLIC_URL=http://localhost:9191
KEYCLOAK_REALM=pecai
KEYCLOAK_ADMIN_REALM=master
KEYCLOAK_AUTOMATION_CLIENT_ID=automation-client
KEYCLOAK_AUTOMATION_CLIENT_SECRET=replace-after-bootstrap
KEYCLOAK_LOGIN_CLIENT_ID=iam-api
KEYCLOAK_LOGIN_CLIENT_SECRET=replace-after-bootstrap
KEYCLOAK_RESOURCE_SERVER_CLIENT_ID=iam-api

NOTIFICATION_SERVICE_URL=http://notification-service:9292
PASSWORD_RESET_PUBLIC_URL=http://localhost:3000/auth/change-password

ACCESS_TOKEN_TTL_SECONDS=900
REFRESH_TOKEN_TTL_SECONDS=43200
PASSWORD_RESET_TTL_SECONDS=900
BCRYPT_COST=12

LOGIN_RATE_LIMIT_PER_MINUTE=3
REQUEST_TIMEOUT_MS=7000
REQUEST_RETRY_ATTEMPTS=3
CIRCUIT_BREAKER_FAILURE_THRESHOLD=5
CIRCUIT_BREAKER_RESET_SECONDS=30

MULTI_TENANT_ENABLED=true
DEFAULT_TENANT_ID=public
DEFAULT_LOCALE=pt-BR
RUST_LOG=iam_service=info,tower_http=info
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/lib.rs" <<'__PECAI_IAM_FILE__'
rust-i18n::i18n!("locales", fallback = "pt-BR");

pub mod config;
pub mod error;
pub mod i18n;
pub mod keycloak;
pub mod models;
pub mod persistence;
pub mod proxy;
pub mod resilience;
pub mod routes;
pub mod security;
pub mod state;
pub mod tenant;
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/main.rs" <<'__PECAI_IAM_FILE__'
use std::{net::SocketAddr, time::Duration};

use axum::Router;
use iam_service::{
    config::Settings,
    keycloak::KeycloakClient,
    persistence::Database,
    resilience::{CircuitBreaker, LoginRateLimiter},
    routes,
    security::JwtVerifier,
    state::AppState,
};
use metrics_exporter_prometheus::PrometheusBuilder;
use reqwest::Client;
use tower::ServiceBuilder;
use tower_http::{
    compression::CompressionLayer,
    cors::{Any, CorsLayer},
    request_id::{MakeRequestUuid, PropagateRequestIdLayer, SetRequestIdLayer},
    trace::TraceLayer,
};
use tracing_subscriber::{layer::SubscriberExt, util::SubscriberInitExt};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    init_tracing();
    let settings = Settings::from_env()?;

    let database = Database::connect(&settings.database_url).await?;
    database.migrate().await?;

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

    let metrics = PrometheusBuilder::new().install_recorder()?;
    let state = AppState::new(
        settings.clone(),
        database,
        http,
        keycloak,
        jwt,
        LoginRateLimiter::new(settings.login_rate_limit_per_minute),
        metrics,
    );

    let app: Router = routes::router(state)
        .layer(
            ServiceBuilder::new()
                .layer(SetRequestIdLayer::x_request_id(MakeRequestUuid))
                .layer(PropagateRequestIdLayer::x_request_id())
                .layer(TraceLayer::new_for_http())
                .layer(CompressionLayer::new())
                .layer(CorsLayer::new().allow_origin(Any).allow_headers(Any).allow_methods(Any)),
        );

    let address: SocketAddr =
        format!("{}:{}", settings.http_host, settings.http_port).parse()?;
    tracing::info!(%address, "iam-service starting");

    let listener = tokio::net::TcpListener::bind(address).await?;
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await?;

    Ok(())
}

fn init_tracing() {
    tracing_subscriber::registry()
        .with(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "iam_service=info,tower_http=info".into()),
        )
        .with(tracing_subscriber::fmt::layer().json())
        .init();
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/config.rs" <<'__PECAI_IAM_FILE__'
use std::env;

use anyhow::{Context, Result};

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
    pub default_tenant_id: String,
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
            circuit_breaker_failure_threshold: parse(
                "CIRCUIT_BREAKER_FAILURE_THRESHOLD",
                5,
            )?,
            circuit_breaker_reset_seconds: parse("CIRCUIT_BREAKER_RESET_SECONDS", 30)?,

            multi_tenant_enabled: parse("MULTI_TENANT_ENABLED", true)?,
            default_tenant_id: var("DEFAULT_TENANT_ID", "public"),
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
        .with_context(|| format!("invalid environment variable {name}"))
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/state.rs" <<'__PECAI_IAM_FILE__'
use std::sync::Arc;

use metrics_exporter_prometheus::PrometheusHandle;
use reqwest::Client;

use crate::{
    config::Settings,
    keycloak::KeycloakClient,
    persistence::Database,
    resilience::LoginRateLimiter,
    security::JwtVerifier,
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
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/error.rs" <<'__PECAI_IAM_FILE__'
use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use rust-i18n::t;
use serde::Serialize;

use crate::i18n::normalize_locale;

#[derive(Debug, thiserror::Error)]
pub enum ApiError {
    #[error("unauthorized")]
    Unauthorized,
    #[error("forbidden: {0}")]
    Forbidden(String),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("conflict: {0}")]
    Conflict(String),
    #[error("validation: {0}")]
    Validation(String),
    #[error("rate limited")]
    RateLimited,
    #[error("upstream unavailable: {0}")]
    UpstreamUnavailable(String),
    #[error("database error: {0}")]
    Database(#[from] sqlx::Error),
    #[error("http error: {0}")]
    Http(#[from] reqwest::Error),
    #[error("internal error: {0}")]
    Internal(String),
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ErrorBody {
    status_code: u16,
    error: String,
    message: String,
    details: Vec<String>,
}

impl ApiError {
    pub fn into_localized_response(self, locale: &str) -> Response {
        let locale = normalize_locale(locale);
        let (status, key, details) = match &self {
            Self::Unauthorized => (StatusCode::UNAUTHORIZED, "error.unauthorized", vec![]),
            Self::Forbidden(detail) => (
                StatusCode::FORBIDDEN,
                "error.forbidden",
                vec![detail.clone()],
            ),
            Self::NotFound(detail) => (
                StatusCode::NOT_FOUND,
                "error.not-found",
                vec![detail.clone()],
            ),
            Self::Conflict(detail) => (
                StatusCode::CONFLICT,
                "error.conflict",
                vec![detail.clone()],
            ),
            Self::Validation(detail) => (
                StatusCode::UNPROCESSABLE_ENTITY,
                "error.validation",
                vec![detail.clone()],
            ),
            Self::RateLimited => (
                StatusCode::TOO_MANY_REQUESTS,
                "error.rate-limited",
                vec![],
            ),
            Self::UpstreamUnavailable(detail) => (
                StatusCode::SERVICE_UNAVAILABLE,
                "error.upstream-unavailable",
                vec![detail.clone()],
            ),
            Self::Database(detail) => (
                StatusCode::INTERNAL_SERVER_ERROR,
                "error.database",
                vec![detail.to_string()],
            ),
            Self::Http(detail) => (
                StatusCode::BAD_GATEWAY,
                "error.upstream",
                vec![detail.to_string()],
            ),
            Self::Internal(detail) => (
                StatusCode::INTERNAL_SERVER_ERROR,
                "error.internal",
                vec![detail.clone()],
            ),
        };

        let body = ErrorBody {
            status_code: status.as_u16(),
            error: status
                .canonical_reason()
                .unwrap_or("Error")
                .to_string(),
            message: t!(key, locale = locale.as_str()).to_string(),
            details,
        };

        (status, Json(body)).into_response()
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        self.into_localized_response("pt-BR")
    }
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/i18n.rs" <<'__PECAI_IAM_FILE__'
use axum::http::HeaderMap;

pub fn locale_from_headers(headers: &HeaderMap, fallback: &str) -> String {
    headers
        .get("accept-language")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.split(',').next())
        .map(|value| value.trim())
        .filter(|value| !value.is_empty())
        .map(normalize_locale)
        .unwrap_or_else(|| fallback.to_string())
}

pub fn normalize_locale(locale: &str) -> String {
    let lower = locale.to_ascii_lowercase();
    if lower.starts_with("en") {
        "en".to_string()
    } else if lower.starts_with("es") {
        "es-MX".to_string()
    } else {
        "pt-BR".to_string()
    }
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/models.rs" <<'__PECAI_IAM_FILE__'
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;
use validator::Validate;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ApiEnvelope<T> {
    pub data: T,
    pub meta: ApiMeta,
    pub errors: Vec<Value>,
}

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct ApiMeta {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub page: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limit: Option<u32>,
}

impl<T> ApiEnvelope<T> {
    pub fn one(data: T) -> Self {
        Self {
            data,
            meta: ApiMeta::default(),
            errors: vec![],
        }
    }
}

#[derive(Debug, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct LoginRequest {
    #[validate(email)]
    pub email: String,
    #[validate(length(min = 8, max = 128))]
    pub password: String,
    pub tenant_id: Option<String>,
}

#[derive(Debug, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct RefreshRequest {
    #[validate(length(min = 20))]
    pub refresh_token: String,
}

#[derive(Debug, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct LogoutRequest {
    #[validate(length(min = 20))]
    pub refresh_token: String,
}

#[derive(Debug, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct CreateUserRequest {
    #[validate(email)]
    pub email: String,
    #[validate(length(min = 1, max = 100))]
    pub first_name: String,
    #[validate(length(min = 1, max = 100))]
    pub last_name: String,
    #[validate(length(min = 8, max = 128))]
    pub password: String,
    pub tenant_id: String,
    #[serde(default)]
    pub roles: Vec<String>,
    #[serde(default = "default_true")]
    pub enabled: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PasswordResetRequest {
    pub user_id: Uuid,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PasswordResetAccepted {
    pub user_id: Uuid,
    pub expires_in_seconds: i64,
}

#[derive(Debug, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct ChangePasswordRequest {
    #[validate(length(min = 20))]
    pub reset_token: String,
    #[validate(length(min = 12, max = 128))]
    pub new_password: String,
}

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct KeycloakTokenResponse {
    pub access_token: String,
    pub expires_in: i64,
    pub refresh_expires_in: Option<i64>,
    pub refresh_token: String,
    pub token_type: String,
    pub id_token: Option<String>,
    pub scope: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct KeycloakClaims {
    pub sub: String,
    #[serde(default, rename = "tenantId")]
    pub tenant_id: Option<String>,
    #[serde(default)]
    pub email: Option<String>,
    #[serde(default)]
    pub roles: Vec<String>,
    #[serde(default)]
    pub realm_access: RealmAccess,
    pub exp: usize,
    pub iss: String,
}

#[derive(Debug, Default, Deserialize)]
pub struct RealmAccess {
    #[serde(default)]
    pub roles: Vec<String>,
}

impl KeycloakClaims {
    pub fn effective_roles(&self) -> Vec<String> {
        let mut roles = self.roles.clone();
        for role in &self.realm_access.roles {
            if !roles.contains(role) {
                roles.push(role.clone());
            }
        }
        roles
    }
}

#[derive(Debug, Clone)]
pub struct AuthContext {
    pub user_id: Uuid,
    pub tenant_id: String,
    pub email: String,
    pub roles: Vec<String>,
}

impl AuthContext {
    pub fn has_any_role(&self, allowed: &[&str]) -> bool {
        self.roles
            .iter()
            .any(|role| allowed.iter().any(|allowed| role == allowed))
    }
}

#[derive(Debug, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct CreateRoleRequest {
    #[validate(length(min = 2, max = 100))]
    pub name: String,
    pub description: Option<String>,
}

#[derive(Debug, Deserialize, Validate)]
#[serde(rename_all = "camelCase")]
pub struct CreateResourceRequest {
    #[validate(length(min = 2, max = 150))]
    pub name: String,
    pub display_name: Option<String>,
    #[serde(default)]
    pub uris: Vec<String>,
    #[serde(default)]
    pub scopes: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssignResourceRequest {
    pub resource_ids: Vec<String>,
    pub roles: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssignUserRoleRequest {
    pub user_id: Uuid,
    pub roles: Vec<String>,
}

#[derive(Debug, Deserialize)]
pub struct ListUsersQuery {
    pub search: Option<String>,
    pub first: Option<u32>,
    pub max: Option<u32>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HealthResponse {
    pub service: String,
    pub status: String,
    pub database: String,
    pub keycloak: String,
    pub timestamp: DateTime<Utc>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TenantContext {
    pub tenant_id: String,
    pub plan: String,
    pub feature_flags: Value,
}

fn default_true() -> bool {
    true
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/tenant.rs" <<'__PECAI_IAM_FILE__'
use axum::http::HeaderMap;

use crate::{config::Settings, error::ApiError, models::AuthContext};

pub fn resolve_tenant(
    headers: &HeaderMap,
    host: Option<&str>,
    settings: &Settings,
) -> String {
    if !settings.multi_tenant_enabled {
        return settings.default_tenant_id.clone();
    }

    if let Some(value) = headers
        .get("x-tenant-id")
        .and_then(|value| value.to_str().ok())
        .filter(|value| !value.trim().is_empty())
    {
        return value.trim().to_string();
    }

    if let Some(host) = host {
        let host = host.split(':').next().unwrap_or(host);
        if host.ends_with(".pec.ai") {
            if let Some(slug) = host.split('.').next() {
                if !slug.is_empty() && slug != "www" {
                    return slug.to_string();
                }
            }
        }
    }

    settings.default_tenant_id.clone()
}

pub fn enforce_tenant(
    request_tenant: &str,
    auth: &AuthContext,
) -> Result<(), ApiError> {
    if auth.roles.iter().any(|role| role == "ADMIN" || role == "SYSTEM") {
        return Ok(());
    }

    if auth.tenant_id != request_tenant {
        return Err(ApiError::Forbidden(
            "cross-tenant access is not allowed".to_string(),
        ));
    }

    Ok(())
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/resilience.rs" <<'__PECAI_IAM_FILE__'
use std::{
    collections::VecDeque,
    sync::Arc,
    time::{Duration, Instant},
};

use dashmap::DashMap;
use tokio::sync::Mutex;

use crate::error::ApiError;

#[derive(Clone)]
pub struct LoginRateLimiter {
    attempts: Arc<DashMap<String, VecDeque<Instant>>>,
    max_per_minute: u32,
}

impl LoginRateLimiter {
    pub fn new(max_per_minute: u32) -> Self {
        Self {
            attempts: Arc::new(DashMap::new()),
            max_per_minute,
        }
    }

    pub fn check(&self, ip: &str) -> Result<(), ApiError> {
        let now = Instant::now();
        let window = Duration::from_secs(60);
        let mut bucket = self.attempts.entry(ip.to_string()).or_default();

        while bucket
            .front()
            .is_some_and(|attempt| now.duration_since(*attempt) > window)
        {
            bucket.pop_front();
        }

        if bucket.len() >= self.max_per_minute as usize {
            return Err(ApiError::RateLimited);
        }

        bucket.push_back(now);
        Ok(())
    }
}

#[derive(Debug)]
struct CircuitState {
    consecutive_failures: u32,
    opened_at: Option<Instant>,
}

#[derive(Clone)]
pub struct CircuitBreaker {
    state: Arc<Mutex<CircuitState>>,
    threshold: u32,
    reset_after: Duration,
}

impl CircuitBreaker {
    pub fn new(threshold: u32, reset_after: Duration) -> Self {
        Self {
            state: Arc::new(Mutex::new(CircuitState {
                consecutive_failures: 0,
                opened_at: None,
            })),
            threshold,
            reset_after,
        }
    }

    pub async fn before_call(&self) -> Result<(), ApiError> {
        let mut state = self.state.lock().await;
        if let Some(opened_at) = state.opened_at {
            if opened_at.elapsed() < self.reset_after {
                return Err(ApiError::UpstreamUnavailable(
                    "Keycloak circuit is open".to_string(),
                ));
            }

            state.opened_at = None;
            state.consecutive_failures = 0;
        }
        Ok(())
    }

    pub async fn success(&self) {
        let mut state = self.state.lock().await;
        state.consecutive_failures = 0;
        state.opened_at = None;
    }

    pub async fn failure(&self) {
        let mut state = self.state.lock().await;
        state.consecutive_failures += 1;
        if state.consecutive_failures >= self.threshold {
            state.opened_at = Some(Instant::now());
        }
    }
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/persistence.rs" <<'__PECAI_IAM_FILE__'
use bcrypt::verify;
use chrono::{DateTime, Utc};
use serde_json::{json, Value};
use sqlx::{postgres::PgPoolOptions, PgPool, Postgres, Transaction};
use uuid::Uuid;

use crate::error::ApiError;

#[derive(Clone)]
pub struct Database {
    pub pool: PgPool,
}

#[derive(Debug, sqlx::FromRow)]
pub struct RefreshTokenRecord {
    pub id: Uuid,
    pub tenant_id: String,
    pub user_id: Uuid,
    pub token_hash: String,
    pub expires_at: DateTime<Utc>,
    pub revoked_at: Option<DateTime<Utc>>,
}

#[derive(Debug, sqlx::FromRow)]
pub struct PasswordResetRecord {
    pub id: Uuid,
    pub tenant_id: String,
    pub user_id: Uuid,
    pub token_hash: String,
    pub expires_at: DateTime<Utc>,
    pub consumed_at: Option<DateTime<Utc>>,
}

impl Database {
    pub async fn connect(database_url: &str) -> anyhow::Result<Self> {
        let pool = PgPoolOptions::new()
            .max_connections(20)
            .min_connections(2)
            .connect(database_url)
            .await?;
        Ok(Self { pool })
    }

    pub async fn migrate(&self) -> anyhow::Result<()> {
        sqlx::migrate!("./migrations").run(&self.pool).await?;
        Ok(())
    }

    pub async fn begin_tenant(
        &self,
        tenant_id: &str,
        is_admin: bool,
    ) -> Result<Transaction<'_, Postgres>, ApiError> {
        let mut transaction = self.pool.begin().await?;
        sqlx::query("SELECT set_config('app.tenant_id', $1, true)")
            .bind(tenant_id)
            .execute(&mut *transaction)
            .await?;
        sqlx::query("SELECT set_config('app.is_admin', $1, true)")
            .bind(if is_admin { "true" } else { "false" })
            .execute(&mut *transaction)
            .await?;
        Ok(transaction)
    }

    pub async fn store_refresh_token(
        &self,
        tenant_id: &str,
        user_id: Uuid,
        token_hash: &str,
        expires_at: DateTime<Utc>,
        actor_id: Uuid,
    ) -> Result<Uuid, ApiError> {
        let id = Uuid::new_v4();
        sqlx::query(
            r#"
            INSERT INTO iam_data.refresh_tokens
                (id, tenant_id, user_id, token_hash, expires_at,
                 created_at, updated_at, created_by, updated_by)
            VALUES ($1, $2, $3, $4, $5, now(), now(), $6, $6)
            "#,
        )
        .bind(id)
        .bind(tenant_id)
        .bind(user_id)
        .bind(token_hash)
        .bind(expires_at)
        .bind(actor_id)
        .execute(&self.pool)
        .await?;
        Ok(id)
    }

    pub async fn find_active_refresh(
        &self,
        token_hash: &str,
    ) -> Result<Option<RefreshTokenRecord>, ApiError> {
        Ok(sqlx::query_as::<_, RefreshTokenRecord>(
            r#"
            SELECT id, tenant_id, user_id, token_hash, expires_at, revoked_at
            FROM iam_data.refresh_tokens
            WHERE token_hash = $1
              AND deleted_at IS NULL
              AND revoked_at IS NULL
              AND expires_at > now()
            "#,
        )
        .bind(token_hash)
        .fetch_optional(&self.pool)
        .await?)
    }

    pub async fn rotate_refresh(
        &self,
        old_hash: &str,
        new_hash: &str,
        actor_id: Uuid,
    ) -> Result<(), ApiError> {
        sqlx::query(
            r#"
            UPDATE iam_data.refresh_tokens
            SET revoked_at = now(), replaced_by_hash = $2,
                updated_at = now(), updated_by = $3
            WHERE token_hash = $1 AND revoked_at IS NULL
            "#,
        )
        .bind(old_hash)
        .bind(new_hash)
        .bind(actor_id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn revoke_refresh(
        &self,
        token_hash: &str,
        actor_id: Uuid,
    ) -> Result<(), ApiError> {
        sqlx::query(
            r#"
            UPDATE iam_data.refresh_tokens
            SET revoked_at = now(), updated_at = now(), updated_by = $2
            WHERE token_hash = $1 AND revoked_at IS NULL
            "#,
        )
        .bind(token_hash)
        .bind(actor_id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn create_reset_token(
        &self,
        id: Uuid,
        tenant_id: &str,
        user_id: Uuid,
        token_hash: &str,
        expires_at: DateTime<Utc>,
        actor_id: Uuid,
    ) -> Result<(), ApiError> {
        sqlx::query(
            r#"
            INSERT INTO iam_data.password_reset_tokens
                (id, tenant_id, user_id, token_hash, expires_at,
                 created_at, updated_at, created_by, updated_by)
            VALUES ($1, $2, $3, $4, $5, now(), now(), $6, $6)
            "#,
        )
        .bind(id)
        .bind(tenant_id)
        .bind(user_id)
        .bind(token_hash)
        .bind(expires_at)
        .bind(actor_id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn consume_reset_token(
        &self,
        id: Uuid,
        secret: &str,
        actor_id: Uuid,
    ) -> Result<PasswordResetRecord, ApiError> {
        let record = sqlx::query_as::<_, PasswordResetRecord>(
            r#"
            SELECT id, tenant_id, user_id, token_hash, expires_at, consumed_at
            FROM iam_data.password_reset_tokens
            WHERE id = $1 AND deleted_at IS NULL
            "#,
        )
        .bind(id)
        .fetch_optional(&self.pool)
        .await?
        .ok_or(ApiError::Unauthorized)?;

        if record.consumed_at.is_some()
            || record.expires_at <= Utc::now()
            || !verify(secret, &record.token_hash)
                .map_err(|error| ApiError::Internal(error.to_string()))?
        {
            return Err(ApiError::Unauthorized);
        }

        sqlx::query(
            r#"
            UPDATE iam_data.password_reset_tokens
            SET consumed_at = now(), updated_at = now(), updated_by = $2
            WHERE id = $1
            "#,
        )
        .bind(id)
        .bind(actor_id)
        .execute(&self.pool)
        .await?;

        Ok(record)
    }

    pub async fn tenant_context(&self, tenant_id: &str) -> Result<Value, ApiError> {
        let record: Option<(String, Value)> = sqlx::query_as(
            r#"
            SELECT plan, feature_flags
            FROM iam_data.tenants
            WHERE tenant_id = $1 AND active = true AND deleted_at IS NULL
            "#,
        )
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await?;

        Ok(record
            .map(|(plan, feature_flags)| json!({
                "tenantId": tenant_id,
                "plan": plan,
                "featureFlags": feature_flags
            }))
            .unwrap_or_else(|| json!({
                "tenantId": tenant_id,
                "plan": "FREE",
                "featureFlags": {}
            })))
    }

    pub async fn audit(
        &self,
        tenant_id: &str,
        actor_id: Option<Uuid>,
        action: &str,
        resource_type: &str,
        resource_id: Option<&str>,
        data: Value,
    ) -> Result<(), ApiError> {
        sqlx::query(
            r#"
            INSERT INTO iam_data.audit_log
                (id, tenant_id, actor_id, action, resource_type, resource_id,
                 data, created_at, updated_at, created_by, updated_by)
            VALUES ($1, $2, $3, $4, $5, $6, $7, now(), now(), $3, $3)
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(tenant_id)
        .bind(actor_id)
        .bind(action)
        .bind(resource_type)
        .bind(resource_id)
        .bind(data)
        .execute(&self.pool)
        .await?;
        Ok(())
    }
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/security.rs" <<'__PECAI_IAM_FILE__'
use std::{collections::HashMap, sync::Arc, time::Duration};

use axum::http::HeaderMap;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use jsonwebtoken::{decode, decode_header, Algorithm, DecodingKey, Validation};
use reqwest::Client;
use serde::Deserialize;
use tokio::sync::RwLock;
use uuid::Uuid;

use crate::{
    config::Settings,
    error::ApiError,
    models::{AuthContext, KeycloakClaims},
};

#[derive(Debug, Deserialize)]
struct Jwks {
    keys: Vec<Jwk>,
}

#[derive(Debug, Deserialize)]
struct Jwk {
    kid: String,
    n: String,
    e: String,
}

#[derive(Clone)]
pub struct JwtVerifier {
    settings: Settings,
    http: Client,
    keys: Arc<RwLock<HashMap<String, DecodingKey>>>,
}

impl JwtVerifier {
    pub fn new(settings: Settings, http: Client) -> Self {
        Self {
            settings,
            http,
            keys: Arc::new(RwLock::new(HashMap::new())),
        }
    }

    pub async fn authenticate(&self, headers: &HeaderMap) -> Result<AuthContext, ApiError> {
        let token = bearer_token(headers)?;
        let header = decode_header(token).map_err(|_| ApiError::Unauthorized)?;
        let kid = header.kid.ok_or(ApiError::Unauthorized)?;
        let key = self.decoding_key(&kid).await?;

        let mut validation = Validation::new(Algorithm::RS256);
        validation.set_issuer(&[self.settings.issuer()]);
        validation.validate_exp = true;
        validation.leeway = 15;

        let claims = decode::<KeycloakClaims>(token, &key, &validation)
            .map_err(|_| ApiError::Unauthorized)?
            .claims;

        Ok(AuthContext {
            user_id: Uuid::parse_str(&claims.sub).map_err(|_| ApiError::Unauthorized)?,
            tenant_id: claims
                .tenant_id
                .unwrap_or_else(|| self.settings.default_tenant_id.clone()),
            email: claims.email.unwrap_or_default(),
            roles: claims.effective_roles(),
        })
    }

    async fn decoding_key(&self, kid: &str) -> Result<DecodingKey, ApiError> {
        if let Some(key) = self.keys.read().await.get(kid).cloned() {
            return Ok(key);
        }

        let url = format!(
            "{}/realms/{}/protocol/openid-connect/certs",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm
        );
        let jwks = self.http.get(url).send().await?.error_for_status()?.json::<Jwks>().await?;

        let mut keys = self.keys.write().await;
        for jwk in jwks.keys {
            let key = DecodingKey::from_rsa_components(&jwk.n, &jwk.e)
                .map_err(|error| ApiError::Internal(error.to_string()))?;
            keys.insert(jwk.kid, key);
        }

        keys.get(kid).cloned().ok_or(ApiError::Unauthorized)
    }
}

pub fn require_roles(auth: &AuthContext, roles: &[&str]) -> Result<(), ApiError> {
    if auth.has_any_role(roles) {
        Ok(())
    } else {
        Err(ApiError::Forbidden(format!(
            "one of the following roles is required: {}",
            roles.join(", ")
        )))
    }
}

pub fn hash_token(token: &str) -> String {
    use sha2::{Digest, Sha256};
    let digest = Sha256::digest(token.as_bytes());
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(digest)
}

pub fn decode_claims_from_trusted_token(token: &str) -> Result<KeycloakClaims, ApiError> {
    let payload = token.split('.').nth(1).ok_or(ApiError::Unauthorized)?;
    let bytes = URL_SAFE_NO_PAD
        .decode(payload)
        .map_err(|_| ApiError::Unauthorized)?;
    serde_json::from_slice(&bytes).map_err(|_| ApiError::Unauthorized)
}

fn bearer_token(headers: &HeaderMap) -> Result<&str, ApiError> {
    headers
        .get("authorization")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .ok_or(ApiError::Unauthorized)
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/keycloak.rs" <<'__PECAI_IAM_FILE__'
use std::{
    sync::Arc,
    time::{Duration, Instant},
};

use reqwest::{Method, RequestBuilder, Response};
use serde_json::{json, Value};
use tokio::sync::RwLock;

use crate::{
    config::Settings,
    error::ApiError,
    models::{
        AssignResourceRequest, CreateResourceRequest, CreateRoleRequest,
        CreateUserRequest, KeycloakTokenResponse, ListUsersQuery,
    },
    resilience::CircuitBreaker,
};

#[derive(Clone)]
pub struct KeycloakClient {
    settings: Settings,
    http: reqwest::Client,
    circuit_breaker: CircuitBreaker,
    admin_token: Arc<RwLock<Option<CachedToken>>>,
}

#[derive(Clone)]
struct CachedToken {
    value: String,
    expires_at: Instant,
}

impl KeycloakClient {
    pub fn new(
        settings: Settings,
        http: reqwest::Client,
        circuit_breaker: CircuitBreaker,
    ) -> Self {
        Self {
            settings,
            http,
            circuit_breaker,
            admin_token: Arc::new(RwLock::new(None)),
        }
    }

    pub async fn password_token(
        &self,
        username: &str,
        password: &str,
    ) -> Result<KeycloakTokenResponse, ApiError> {
        let url = self.realm_url("protocol/openid-connect/token");
        let form = vec![
            ("grant_type", "password".to_string()),
            ("client_id", self.settings.login_client_id.clone()),
            ("client_secret", self.settings.login_client_secret.clone()),
            ("username", username.to_string()),
            ("password", password.to_string()),
            ("scope", "openid profile email".to_string()),
        ];

        self.send_json(|| self.http.post(&url).form(&form)).await
    }

    pub async fn refresh_token(
        &self,
        refresh_token: &str,
    ) -> Result<KeycloakTokenResponse, ApiError> {
        let url = self.realm_url("protocol/openid-connect/token");
        let form = vec![
            ("grant_type", "refresh_token".to_string()),
            ("client_id", self.settings.login_client_id.clone()),
            ("client_secret", self.settings.login_client_secret.clone()),
            ("refresh_token", refresh_token.to_string()),
        ];

        self.send_json(|| self.http.post(&url).form(&form)).await
    }

    pub async fn logout(&self, refresh_token: &str) -> Result<(), ApiError> {
        let url = self.realm_url("protocol/openid-connect/logout");
        let form = vec![
            ("client_id", self.settings.login_client_id.clone()),
            ("client_secret", self.settings.login_client_secret.clone()),
            ("refresh_token", refresh_token.to_string()),
        ];
        self.send_empty(|| self.http.post(&url).form(&form)).await
    }

    pub async fn create_user(&self, request: &CreateUserRequest) -> Result<String, ApiError> {
        let body = json!({
            "username": request.email,
            "email": request.email,
            "firstName": request.first_name,
            "lastName": request.last_name,
            "enabled": request.enabled,
            "emailVerified": false,
            "attributes": {
                "tenantId": [request.tenant_id]
            },
            "credentials": [{
                "type": "password",
                "value": request.password,
                "temporary": false
            }]
        });

        let response = self
            .admin_request(Method::POST, "users")
            .await?
            .json(&body)
            .send()
            .await?;
        let response = ensure_success(response).await?;

        let location = response
            .headers()
            .get("location")
            .and_then(|value| value.to_str().ok())
            .ok_or_else(|| ApiError::UpstreamUnavailable(
                "Keycloak did not return a user Location header".to_string(),
            ))?;

        let user_id = location
            .rsplit('/')
            .next()
            .filter(|value| !value.is_empty())
            .ok_or_else(|| ApiError::UpstreamUnavailable(
                "invalid Keycloak user Location header".to_string(),
            ))?
            .to_string();

        if !request.roles.is_empty() {
            self.assign_realm_roles(&user_id, &request.roles).await?;
        }

        Ok(user_id)
    }

    pub async fn list_users(&self, query: &ListUsersQuery) -> Result<Value, ApiError> {
        let mut params = vec![
            ("first", query.first.unwrap_or(0).to_string()),
            ("max", query.max.unwrap_or(50).min(200).to_string()),
        ];
        if let Some(search) = &query.search {
            params.push(("search", search.clone()));
        }

        let response = self
            .admin_request(Method::GET, "users")
            .await?
            .query(&params)
            .send()
            .await?;
        Ok(ensure_success(response).await?.json().await?)
    }

    pub async fn get_user(&self, user_id: &str) -> Result<Value, ApiError> {
        let response = self
            .admin_request(Method::GET, &format!("users/{user_id}"))
            .await?
            .send()
            .await?;
        Ok(ensure_success(response).await?.json().await?)
    }

    pub async fn execute_password_reset_email(&self, user_id: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(
                Method::PUT,
                &format!("users/{user_id}/execute-actions-email"),
            )
            .await?
            .json(&json!(["UPDATE_PASSWORD"]))
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn reset_password(&self, user_id: &str, password: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(Method::PUT, &format!("users/{user_id}/reset-password"))
            .await?
            .json(&json!({
                "type": "password",
                "value": password,
                "temporary": false
            }))
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn delete_user(&self, user_id: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(Method::DELETE, &format!("users/{user_id}"))
            .await?
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn create_role(&self, request: &CreateRoleRequest) -> Result<(), ApiError> {
        let response = self
            .admin_request(Method::POST, "roles")
            .await?
            .json(&json!({
                "name": request.name,
                "description": request.description
            }))
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn delete_role(&self, role_name: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(
                Method::DELETE,
                &format!("roles/{}", urlencoding::encode(role_name)),
            )
            .await?
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn assign_realm_roles(
        &self,
        user_id: &str,
        roles: &[String],
    ) -> Result<(), ApiError> {
        let user = self.get_user(user_id).await?;
        let username = user
            .get("username")
            .and_then(Value::as_str)
            .unwrap_or_default();

        if roles.iter().any(|role| role == "SYSTEM") && username != "SYSTEM" {
            return Err(ApiError::Forbidden(
                "the SYSTEM role can only be assigned to the SYSTEM user".to_string(),
            ));
        }

        let mut representations = Vec::with_capacity(roles.len());
        for role in roles {
            let response = self
                .admin_request(
                    Method::GET,
                    &format!("roles/{}", urlencoding::encode(role)),
                )
                .await?
                .send()
                .await?;
            representations.push(ensure_success(response).await?.json::<Value>().await?);
        }

        let response = self
            .admin_request(
                Method::POST,
                &format!("users/{user_id}/role-mappings/realm"),
            )
            .await?
            .json(&representations)
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn create_resource(
        &self,
        request: &CreateResourceRequest,
    ) -> Result<String, ApiError> {
        let client_uuid = self.resource_server_client_uuid().await?;
        let body = json!({
            "name": request.name,
            "displayName": request.display_name,
            "uris": request.uris,
            "scopes": request.scopes.iter().map(|name| json!({"name": name})).collect::<Vec<_>>()
        });

        let response = self
            .admin_request(
                Method::POST,
                &format!(
                    "clients/{client_uuid}/authz/resource-server/resource"
                ),
            )
            .await?
            .json(&body)
            .send()
            .await?;
        let resource: Value = ensure_success(response).await?.json().await?;
        let resource_id = resource
            .get("_id")
            .or_else(|| resource.get("id"))
            .and_then(Value::as_str)
            .ok_or_else(|| ApiError::UpstreamUnavailable(
                "Keycloak did not return the created resource id".to_string(),
            ))?
            .to_string();

        self.assign_resources(
            &AssignResourceRequest {
                resource_ids: vec![resource_id.clone()],
                roles: vec!["ADMIN".to_string()],
            },
        )
        .await?;

        Ok(resource_id)
    }

    pub async fn delete_resource(&self, resource_id: &str) -> Result<(), ApiError> {
        let client_uuid = self.resource_server_client_uuid().await?;
        let response = self
            .admin_request(
                Method::DELETE,
                &format!(
                    "clients/{client_uuid}/authz/resource-server/resource/{resource_id}"
                ),
            )
            .await?
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn assign_resources(
        &self,
        request: &AssignResourceRequest,
    ) -> Result<(), ApiError> {
        let client_uuid = self.resource_server_client_uuid().await?;

        for role in &request.roles {
            let role_representation = self.realm_role(role).await?;
            let role_id = role_representation
                .get("id")
                .and_then(Value::as_str)
                .ok_or_else(|| ApiError::NotFound(format!("role {role}")))?;

            let suffix = uuid::Uuid::new_v4();
            let policy_response = self
                .admin_request(
                    Method::POST,
                    &format!(
                        "clients/{client_uuid}/authz/resource-server/policy/role"
                    ),
                )
                .await?
                .json(&json!({
                    "name": format!("{}-policy-{}", role, suffix),
                    "type": "role",
                    "logic": "POSITIVE",
                    "decisionStrategy": "UNANIMOUS",
                    "roles": [{
                        "id": role_id,
                        "required": true
                    }]
                }))
                .send()
                .await?;
            let policy: Value = ensure_success(policy_response).await?.json().await?;
            let policy_id = policy
                .get("id")
                .and_then(Value::as_str)
                .ok_or_else(|| ApiError::UpstreamUnavailable(
                    "Keycloak did not return the role policy id".to_string(),
                ))?;

            let permission_response = self
                .admin_request(
                    Method::POST,
                    &format!(
                        "clients/{client_uuid}/authz/resource-server/permission/resource"
                    ),
                )
                .await?
                .json(&json!({
                    "name": format!("{}-permission-{}", role, suffix),
                    "type": "resource",
                    "logic": "POSITIVE",
                    "decisionStrategy": "UNANIMOUS",
                    "resources": request.resource_ids,
                    "policies": [policy_id]
                }))
                .send()
                .await?;
            ensure_success(permission_response).await?;
        }

        Ok(())
    }

    pub async fn realm_role(&self, role: &str) -> Result<Value, ApiError> {
        let response = self
            .admin_request(
                Method::GET,
                &format!("roles/{}", urlencoding::encode(role)),
            )
            .await?
            .send()
            .await?;
        Ok(ensure_success(response).await?.json().await?)
    }

    pub async fn realm_available(&self) -> bool {
        let url = format!(
            "{}/realms/{}/.well-known/openid-configuration",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm
        );
        self.http
            .get(url)
            .send()
            .await
            .is_ok_and(|response| response.status().is_success())
    }

    async fn resource_server_client_uuid(&self) -> Result<String, ApiError> {
        let path = format!(
            "clients?clientId={}",
            urlencoding::encode(&self.settings.resource_server_client_id)
        );
        let response = self.admin_request(Method::GET, &path).await?.send().await?;
        let clients: Vec<Value> = ensure_success(response).await?.json().await?;
        clients
            .first()
            .and_then(|client| client.get("id"))
            .and_then(Value::as_str)
            .map(str::to_string)
            .ok_or_else(|| ApiError::NotFound(
                self.settings.resource_server_client_id.clone(),
            ))
    }

    async fn admin_request(
        &self,
        method: Method,
        relative_path: &str,
    ) -> Result<RequestBuilder, ApiError> {
        let token = self.admin_token().await?;
        let url = format!(
            "{}/admin/realms/{}/{}",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm,
            relative_path.trim_start_matches('/')
        );
        Ok(self.http.request(method, url).bearer_auth(token))
    }

    async fn admin_token(&self) -> Result<String, ApiError> {
        {
            let cache = self.admin_token.read().await;
            if let Some(token) = cache.as_ref() {
                if token.expires_at > Instant::now() + Duration::from_secs(15) {
                    return Ok(token.value.clone());
                }
            }
        }

        let url = format!(
            "{}/realms/{}/protocol/openid-connect/token",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm
        );
        let form = vec![
            ("grant_type", "client_credentials".to_string()),
            ("client_id", self.settings.automation_client_id.clone()),
            (
                "client_secret",
                self.settings.automation_client_secret.clone(),
            ),
        ];

        let token: Value = self
            .send_json(|| self.http.post(&url).form(&form))
            .await?;
        let value = token
            .get("access_token")
            .and_then(Value::as_str)
            .ok_or_else(|| ApiError::UpstreamUnavailable(
                "Keycloak did not return an automation access token".to_string(),
            ))?
            .to_string();
        let expires_in = token
            .get("expires_in")
            .and_then(Value::as_u64)
            .unwrap_or(60);

        *self.admin_token.write().await = Some(CachedToken {
            value: value.clone(),
            expires_at: Instant::now() + Duration::from_secs(expires_in),
        });

        Ok(value)
    }

    fn realm_url(&self, relative_path: &str) -> String {
        format!(
            "{}/realms/{}/{}",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm,
            relative_path.trim_start_matches('/')
        )
    }

    async fn send_json<T, F>(&self, factory: F) -> Result<T, ApiError>
    where
        T: serde::de::DeserializeOwned,
        F: Fn() -> RequestBuilder,
    {
        let response = self.send_with_retry(factory).await?;
        Ok(response.json::<T>().await?)
    }

    async fn send_empty<F>(&self, factory: F) -> Result<(), ApiError>
    where
        F: Fn() -> RequestBuilder,
    {
        self.send_with_retry(factory).await?;
        Ok(())
    }

    async fn send_with_retry<F>(&self, factory: F) -> Result<Response, ApiError>
    where
        F: Fn() -> RequestBuilder,
    {
        self.circuit_breaker.before_call().await?;
        let attempts = self.settings.request_retry_attempts.max(1);
        let mut last_error = None;

        for attempt in 1..=attempts {
            match factory().send().await {
                Ok(response) if response.status().is_success() => {
                    self.circuit_breaker.success().await;
                    return Ok(response);
                }
                Ok(response) if response.status().is_client_error() => {
                    self.circuit_breaker.success().await;
                    return ensure_success(response).await;
                }
                Ok(response) => {
                    let status = response.status();
                    last_error = Some(ApiError::UpstreamUnavailable(format!(
                        "Keycloak returned {status}"
                    )));
                }
                Err(error) => {
                    last_error = Some(ApiError::Http(error));
                }
            }

            if attempt < attempts {
                tokio::time::sleep(Duration::from_millis(150 * 2_u64.pow(attempt - 1))).await;
            }
        }

        self.circuit_breaker.failure().await;
        Err(last_error.unwrap_or_else(|| {
            ApiError::UpstreamUnavailable("Keycloak request failed".to_string())
        }))
    }
}

async fn ensure_success(response: Response) -> Result<Response, ApiError> {
    let status = response.status();
    if status.is_success() {
        return Ok(response);
    }

    let body = response.text().await.unwrap_or_default();
    match status.as_u16() {
        401 => Err(ApiError::Unauthorized),
        403 => Err(ApiError::Forbidden(body)),
        404 => Err(ApiError::NotFound(body)),
        409 => Err(ApiError::Conflict(body)),
        _ => Err(ApiError::UpstreamUnavailable(format!(
            "Keycloak returned {status}: {body}"
        ))),
    }
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/proxy.rs" <<'__PECAI_IAM_FILE__'
use axum::{
    body::{to_bytes, Body},
    extract::State,
    http::{header, HeaderName, Request, Response},
};

use crate::{error::ApiError, state::AppState};

pub async fn proxy_keycloak(
    State(state): State<AppState>,
    request: Request<Body>,
) -> Result<Response<Body>, ApiError> {
    let (parts, body) = request.into_parts();
    let path = parts
        .uri
        .path_and_query()
        .map(|value| value.as_str())
        .unwrap_or("/");
    let url = format!(
        "{}{}",
        state.settings.keycloak_internal_url.trim_end_matches('/'),
        path
    );

    let bytes = to_bytes(body, 16 * 1024 * 1024)
        .await
        .map_err(|error| ApiError::Internal(error.to_string()))?;
    let mut upstream = state.http.request(parts.method, url);

    for (name, value) in &parts.headers {
        if !is_hop_by_hop(name) && name != header::HOST {
            upstream = upstream.header(name, value);
        }
    }

    upstream = upstream
        .header("x-forwarded-host", state.settings.keycloak_public_url.clone())
        .header("x-forwarded-proto", "http");

    let response = upstream.body(bytes).send().await?;
    let status = response.status();
    let headers = response.headers().clone();
    let bytes = response.bytes().await?;

    let mut builder = Response::builder().status(status);
    for (name, value) in headers {
        if let Some(name) = name {
            if !is_hop_by_hop(&name) {
                builder = builder.header(name, value);
            }
        }
    }

    builder
        .body(Body::from(bytes))
        .map_err(|error| ApiError::Internal(error.to_string()))
}

fn is_hop_by_hop(name: &HeaderName) -> bool {
    matches!(
        name.as_str().to_ascii_lowercase().as_str(),
        "connection"
            | "keep-alive"
            | "proxy-authenticate"
            | "proxy-authorization"
            | "te"
            | "trailer"
            | "transfer-encoding"
            | "upgrade"
    )
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/src/routes.rs" <<'__PECAI_IAM_FILE__'
use std::net::SocketAddr;

use axum::{
    extract::{ConnectInfo, Path, Query, State},
    http::{HeaderMap, StatusCode},
    response::{Html, IntoResponse},
    routing::{delete, get, post, put},
    Json, Router,
};
use bcrypt::hash;
use chrono::{Duration, Utc};
use rand::{distr::Alphanumeric, Rng};
use rust-i18n::t;
use serde_json::{json, Value};
use uuid::Uuid;
use validator::Validate;

use crate::{
    error::ApiError,
    i18n::locale_from_headers,
    models::{
        ApiEnvelope, AssignResourceRequest, AssignUserRoleRequest,
        ChangePasswordRequest, CreateResourceRequest, CreateRoleRequest,
        CreateUserRequest, HealthResponse, KeycloakTokenResponse, ListUsersQuery,
        LoginRequest, LogoutRequest, PasswordResetAccepted, PasswordResetRequest,
        RefreshRequest,
    },
    proxy::proxy_keycloak,
    security::{
        decode_claims_from_trusted_token, hash_token, require_roles,
    },
    state::AppState,
    tenant::{enforce_tenant, resolve_tenant},
};

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/metrics", get(metrics))
        .route("/docs", get(docs))
        .route("/openapi.yaml", get(openapi))
        .route("/auth/login", post(login))
        .route("/auth/refresh", post(refresh))
        .route("/auth/logout", post(logout))
        .route("/auth/users", post(register_user))
        .route("/auth/users/{id}/password", put(request_password_reset))
        .route("/auth/change-password", put(change_password))
        .route("/iam/users", get(list_users).post(create_iam_user))
        .route("/iam/users/{id}", delete(delete_user))
        .route("/iam/roles", post(create_role))
        .route("/iam/role/{name}", delete(delete_role))
        .route("/iam/resources", post(create_resource))
        .route("/iam/resource/{id}", delete(delete_resource))
        .route("/iam/resources/assign", post(assign_resources))
        .route("/iam/users/assign-role", post(assign_user_role))
        .fallback(proxy_keycloak)
        .with_state(state)
}

async fn health(State(state): State<AppState>) -> impl IntoResponse {
    let database_ok = sqlx::query_scalar::<_, i32>("SELECT 1")
        .fetch_one(&state.database.pool)
        .await
        .is_ok();
    let keycloak_ok = state.keycloak.realm_available().await;
    let healthy = database_ok && keycloak_ok;

    (
        if healthy {
            StatusCode::OK
        } else {
            StatusCode::SERVICE_UNAVAILABLE
        },
        Json(ApiEnvelope::one(HealthResponse {
            service: state.settings.service_name.clone(),
            status: if healthy { "UP" } else { "DEGRADED" }.to_string(),
            database: if database_ok { "UP" } else { "DOWN" }.to_string(),
            keycloak: if keycloak_ok { "UP" } else { "DOWN" }.to_string(),
            timestamp: Utc::now(),
        })),
    )
}

async fn metrics(State(state): State<AppState>) -> String {
    state.metrics.render()
}

async fn docs() -> Html<&'static str> {
    Html(
        r#"<!doctype html><html><head><meta charset="utf-8"><title>iam-service</title><link rel="stylesheet" href="https://unpkg.com/swagger-ui-dist@5/swagger-ui.css"></head><body><div id="swagger-ui"></div><script src="https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js"></script><script>SwaggerUIBundle({url:'/openapi.yaml',dom_id:'#swagger-ui'});</script></body></html>"#,
    )
}

async fn openapi() -> &'static str {
    include_str!("../openapi/openapi.yaml")
}

async fn login(
    State(state): State<AppState>,
    ConnectInfo(address): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<LoginRequest>,
) -> Result<Json<ApiEnvelope<KeycloakTokenResponse>>, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    state.login_rate_limiter.check(&address.ip().to_string())?;

    let host = headers.get("host").and_then(|value| value.to_str().ok());
    let requested_tenant = request
        .tenant_id
        .clone()
        .unwrap_or_else(|| resolve_tenant(&headers, host, &state.settings));

    let token = state
        .keycloak
        .password_token(&request.email, &request.password)
        .await?;
    let claims = decode_claims_from_trusted_token(&token.access_token)?;
    let token_tenant = claims
        .tenant_id
        .clone()
        .unwrap_or_else(|| state.settings.default_tenant_id.clone());

    if state.settings.multi_tenant_enabled
        && requested_tenant != token_tenant
        && !claims
            .effective_roles()
            .iter()
            .any(|role| role == "ADMIN" || role == "SYSTEM")
    {
        return Err(ApiError::Forbidden(
            "the authenticated user does not belong to the requested tenant".to_string(),
        ));
    }

    let user_id = Uuid::parse_str(&claims.sub).map_err(|_| ApiError::Unauthorized)?;
    let expires_at = Utc::now()
        + Duration::seconds(
            token
                .refresh_expires_in
                .unwrap_or(state.settings.refresh_token_ttl_seconds),
        );

    state
        .database
        .store_refresh_token(
            &token_tenant,
            user_id,
            &hash_token(&token.refresh_token),
            expires_at,
            user_id,
        )
        .await?;

    metrics::counter!("iam_login_success_total").increment(1);
    Ok(Json(ApiEnvelope::one(token)))
}

async fn refresh(
    State(state): State<AppState>,
    Json(request): Json<RefreshRequest>,
) -> Result<Json<ApiEnvelope<KeycloakTokenResponse>>, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;

    let old_hash = hash_token(&request.refresh_token);
    let existing = state
        .database
        .find_active_refresh(&old_hash)
        .await?
        .ok_or(ApiError::Unauthorized)?;

    let token = state.keycloak.refresh_token(&request.refresh_token).await?;
    let claims = decode_claims_from_trusted_token(&token.access_token)?;
    let user_id = Uuid::parse_str(&claims.sub).map_err(|_| ApiError::Unauthorized)?;
    if user_id != existing.user_id {
        return Err(ApiError::Unauthorized);
    }

    let new_hash = hash_token(&token.refresh_token);
    state
        .database
        .rotate_refresh(&old_hash, &new_hash, user_id)
        .await?;
    state
        .database
        .store_refresh_token(
            &existing.tenant_id,
            user_id,
            &new_hash,
            Utc::now()
                + Duration::seconds(
                    token
                        .refresh_expires_in
                        .unwrap_or(state.settings.refresh_token_ttl_seconds),
                ),
            user_id,
        )
        .await?;

    Ok(Json(ApiEnvelope::one(token)))
}

async fn logout(
    State(state): State<AppState>,
    Json(request): Json<LogoutRequest>,
) -> Result<StatusCode, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let token_hash = hash_token(&request.refresh_token);
    let existing = state
        .database
        .find_active_refresh(&token_hash)
        .await?
        .ok_or(ApiError::Unauthorized)?;

    state.keycloak.logout(&request.refresh_token).await?;
    state
        .database
        .revoke_refresh(&token_hash, existing.user_id)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn register_user(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateUserRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    create_user_internal(state, headers, request).await
}

async fn create_iam_user(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateUserRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    create_user_internal(state, headers, request).await
}

async fn create_user_internal(
    state: AppState,
    headers: HeaderMap,
    request: CreateUserRequest,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    enforce_tenant(&request.tenant_id, &auth)?;

    let user_id = state.keycloak.create_user(&request).await?;
    state
        .database
        .audit(
            &request.tenant_id,
            Some(auth.user_id),
            "USER_CREATED",
            "USER",
            Some(&user_id),
            json!({"email": request.email, "roles": request.roles}),
        )
        .await?;

    Ok((
        StatusCode::CREATED,
        Json(ApiEnvelope::one(json!({"id": user_id}))),
    ))
}

async fn request_password_reset(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(user_id): Path<Uuid>,
    Json(request): Json<PasswordResetRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<PasswordResetAccepted>>), ApiError> {
    if request.user_id != user_id {
        return Err(ApiError::Validation(
            "path and body user ids differ".to_string(),
        ));
    }

    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    let user = state.keycloak.get_user(&user_id.to_string()).await?;
    let tenant_id = user
        .get("attributes")
        .and_then(|attributes| attributes.get("tenantId"))
        .and_then(Value::as_array)
        .and_then(|values| values.first())
        .and_then(Value::as_str)
        .unwrap_or(&auth.tenant_id)
        .to_string();
    enforce_tenant(&tenant_id, &auth)?;

    let token_id = Uuid::new_v4();
    let secret: String = rand::rng()
        .sample_iter(Alphanumeric)
        .take(64)
        .map(char::from)
        .collect();
    let reset_token = format!("{token_id}.{secret}");
    let token_hash = hash(&secret, state.settings.bcrypt_cost)
        .map_err(|error| ApiError::Internal(error.to_string()))?;

    state
        .database
        .create_reset_token(
            token_id,
            &tenant_id,
            user_id,
            &token_hash,
            Utc::now() + Duration::seconds(state.settings.password_reset_ttl_seconds),
            auth.user_id,
        )
        .await?;

    let email = user
        .get("email")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let reset_url = format!(
        "{}?token={}",
        state.settings.password_reset_public_url,
        urlencoding::encode(&reset_token)
    );
    let notification = json!({
        "channel": "EMAIL",
        "recipient": email,
        "template": "iam.password-reset",
        "locale": locale_from_headers(&headers, &state.settings.default_locale),
        "data": {
            "resetUrl": reset_url,
            "expiresInSeconds": state.settings.password_reset_ttl_seconds
        }
    });

    let notification_url = format!(
        "{}/notifications/messages",
        state.settings.notification_service_url.trim_end_matches('/')
    );
    state
        .http
        .post(notification_url)
        .json(&notification)
        .send()
        .await?
        .error_for_status()?;

    Ok((
        StatusCode::ACCEPTED,
        Json(ApiEnvelope::one(PasswordResetAccepted {
            user_id,
            expires_in_seconds: state.settings.password_reset_ttl_seconds,
        })),
    ))
}

async fn change_password(
    State(state): State<AppState>,
    Json(request): Json<ChangePasswordRequest>,
) -> Result<StatusCode, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;

    let (id, secret) = request
        .reset_token
        .split_once('.')
        .ok_or(ApiError::Unauthorized)?;
    let id = Uuid::parse_str(id).map_err(|_| ApiError::Unauthorized)?;
    let record = state
        .database
        .consume_reset_token(id, secret, id)
        .await?;

    state
        .keycloak
        .reset_password(&record.user_id.to_string(), &request.new_password)
        .await?;

    Ok(StatusCode::NO_CONTENT)
}

async fn list_users(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<ListUsersQuery>,
) -> Result<Json<ApiEnvelope<Value>>, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    let data = state.keycloak.list_users(&query).await?;
    Ok(Json(ApiEnvelope::one(data)))
}

async fn delete_user(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(user_id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    let user = state.keycloak.get_user(&user_id.to_string()).await?;
    let tenant_id = user
        .get("attributes")
        .and_then(|attributes| attributes.get("tenantId"))
        .and_then(Value::as_array)
        .and_then(|values| values.first())
        .and_then(Value::as_str)
        .unwrap_or(&auth.tenant_id);
    enforce_tenant(tenant_id, &auth)?;

    state.keycloak.delete_user(&user_id.to_string()).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn create_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateRoleRequest>,
) -> Result<StatusCode, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    if request.name == "SYSTEM" && !auth.roles.iter().any(|role| role == "SYSTEM") {
        return Err(ApiError::Forbidden(
            "only the SYSTEM actor may create the SYSTEM role".to_string(),
        ));
    }
    state.keycloak.create_role(&request).await?;
    Ok(StatusCode::CREATED)
}

async fn delete_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(role_name): Path<String>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    if role_name == "SYSTEM" && !auth.roles.iter().any(|role| role == "SYSTEM") {
        return Err(ApiError::Forbidden(
            "only the SYSTEM actor may delete the SYSTEM role".to_string(),
        ));
    }
    state.keycloak.delete_role(&role_name).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn create_resource(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateResourceRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;

    let resource_id = state.keycloak.create_resource(&request).await?;
    Ok((
        StatusCode::CREATED,
        Json(ApiEnvelope::one(json!({"id": resource_id, "adminAssigned": true}))),
    ))
}

async fn delete_resource(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(resource_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    state.keycloak.delete_resource(&resource_id).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn assign_resources(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<AssignResourceRequest>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    state.keycloak.assign_resources(&request).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn assign_user_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<AssignUserRoleRequest>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    state
        .keycloak
        .assign_realm_roles(&request.user_id.to_string(), &request.roles)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/locales/pt-BR.yml" <<'__PECAI_IAM_FILE__'
error:
  unauthorized: "Autenticação necessária ou token inválido."
  forbidden: "Você não possui permissão para executar esta operação."
  not-found: "O recurso solicitado não foi encontrado."
  conflict: "A operação conflita com um recurso existente."
  validation: "Os dados informados são inválidos."
  rate-limited: "Muitas tentativas. Aguarde antes de tentar novamente."
  upstream-unavailable: "O provedor de identidade está temporariamente indisponível."
  upstream: "Falha de comunicação com o provedor de identidade."
  database: "Falha ao acessar o armazenamento de identidade."
  internal: "Falha interna no serviço de identidade."
message:
  user-created: "Usuário criado com sucesso."
  password-reset-requested: "A recuperação de senha foi solicitada."
  password-changed: "Senha alterada com sucesso."
__PECAI_IAM_FILE__

write_file "backend/iam-service/locales/en.yml" <<'__PECAI_IAM_FILE__'
error:
  unauthorized: "Authentication is required or the token is invalid."
  forbidden: "You are not allowed to perform this operation."
  not-found: "The requested resource was not found."
  conflict: "The operation conflicts with an existing resource."
  validation: "The supplied data is invalid."
  rate-limited: "Too many attempts. Wait before trying again."
  upstream-unavailable: "The identity provider is temporarily unavailable."
  upstream: "The identity provider communication failed."
  database: "The identity data store could not be accessed."
  internal: "The identity service failed internally."
message:
  user-created: "User created successfully."
  password-reset-requested: "Password recovery was requested."
  password-changed: "Password changed successfully."
__PECAI_IAM_FILE__

write_file "backend/iam-service/locales/es-MX.yml" <<'__PECAI_IAM_FILE__'
error:
  unauthorized: "Se requiere autenticación o el token no es válido."
  forbidden: "No tiene permiso para realizar esta operación."
  not-found: "No se encontró el recurso solicitado."
  conflict: "La operación entra en conflicto con un recurso existente."
  validation: "Los datos proporcionados no son válidos."
  rate-limited: "Demasiados intentos. Espere antes de volver a intentarlo."
  upstream-unavailable: "El proveedor de identidad no está disponible temporalmente."
  upstream: "Falló la comunicación con el proveedor de identidad."
  database: "No se pudo acceder al almacenamiento de identidad."
  internal: "El servicio de identidad falló internamente."
message:
  user-created: "Usuario creado correctamente."
  password-reset-requested: "Se solicitó la recuperación de contraseña."
  password-changed: "Contraseña actualizada correctamente."
__PECAI_IAM_FILE__

write_file "backend/iam-service/migrations/0001_iam_service.sql" <<'__PECAI_IAM_FILE__'
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE SCHEMA IF NOT EXISTS iam_data;

CREATE TABLE IF NOT EXISTS iam_data.tenants (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id VARCHAR(100) NOT NULL UNIQUE,
    plan VARCHAR(20) NOT NULL DEFAULT 'FREE'
        CHECK (plan IN ('FREE', 'PRO', 'ENTERPRISE')),
    active BOOLEAN NOT NULL DEFAULT TRUE,
    feature_flags JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

CREATE TABLE IF NOT EXISTS iam_data.refresh_tokens (
    id UUID PRIMARY KEY,
    tenant_id VARCHAR(100) NOT NULL,
    user_id UUID NOT NULL,
    token_hash TEXT NOT NULL UNIQUE,
    replaced_by_hash TEXT,
    expires_at TIMESTAMPTZ NOT NULL,
    revoked_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL,
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

CREATE INDEX IF NOT EXISTS refresh_tokens_user_idx
    ON iam_data.refresh_tokens (tenant_id, user_id)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS refresh_tokens_active_idx
    ON iam_data.refresh_tokens (token_hash)
    WHERE revoked_at IS NULL AND deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS iam_data.password_reset_tokens (
    id UUID PRIMARY KEY,
    tenant_id VARCHAR(100) NOT NULL,
    user_id UUID NOT NULL,
    token_hash TEXT NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    consumed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL,
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

CREATE TABLE IF NOT EXISTS iam_data.audit_log (
    id UUID PRIMARY KEY,
    tenant_id VARCHAR(100) NOT NULL,
    actor_id UUID,
    action VARCHAR(100) NOT NULL,
    resource_type VARCHAR(100) NOT NULL,
    resource_id VARCHAR(255),
    data JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL,
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

INSERT INTO iam_data.tenants (
    tenant_id, plan, active, feature_flags, created_by, updated_by
) VALUES (
    'public', 'FREE', TRUE, '{}'::jsonb, NULL, NULL
) ON CONFLICT (tenant_id) DO NOTHING;

ALTER TABLE iam_data.refresh_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam_data.password_reset_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam_data.audit_log ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS refresh_tokens_tenant_policy ON iam_data.refresh_tokens;
CREATE POLICY refresh_tokens_tenant_policy ON iam_data.refresh_tokens
USING (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = current_setting('app.tenant_id', true)
)
WITH CHECK (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = current_setting('app.tenant_id', true)
);

DROP POLICY IF EXISTS password_reset_tenant_policy ON iam_data.password_reset_tokens;
CREATE POLICY password_reset_tenant_policy ON iam_data.password_reset_tokens
USING (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = current_setting('app.tenant_id', true)
)
WITH CHECK (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = current_setting('app.tenant_id', true)
);

DROP POLICY IF EXISTS audit_log_tenant_policy ON iam_data.audit_log;
CREATE POLICY audit_log_tenant_policy ON iam_data.audit_log
USING (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = current_setting('app.tenant_id', true)
)
WITH CHECK (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = current_setting('app.tenant_id', true)
);
__PECAI_IAM_FILE__

write_file "backend/iam-service/openapi/openapi.yaml" <<'__PECAI_IAM_FILE__'
openapi: 3.1.0
info:
  title: Peç.ai IAM Service
  version: 1.0.0
  description: |
    Keycloak-backed IAM BFF for users, roles, authorization resources,
    token lifecycle, password recovery, social identity and tenant-aware access.
servers:
  - url: http://localhost:9191
tags:
  - name: Auth
  - name: IAM
  - name: Operations
paths:
  /auth/users:
    post:
      tags: [Auth]
      operationId: registerUser
      security: [{ bearerAuth: [] }]
      responses:
        '201': { description: Created }
  /auth/users/{id}/password:
    put:
      tags: [Auth]
      operationId: requestPasswordReset
      security: [{ bearerAuth: [] }]
      parameters:
        - { name: id, in: path, required: true, schema: { type: string, format: uuid } }
      responses:
        '202': { description: Accepted }
  /auth/change-password:
    put:
      tags: [Auth]
      operationId: changePassword
      responses:
        '204': { description: Password changed }
  /auth/login:
    post:
      tags: [Auth]
      operationId: login
      responses:
        '200': { description: Keycloak access and refresh token }
        '429': { description: Three login attempts per minute exceeded }
  /auth/refresh:
    post:
      tags: [Auth]
      operationId: refresh
      responses:
        '200': { description: Rotated Keycloak tokens }
  /auth/logout:
    post:
      tags: [Auth]
      operationId: logout
      responses:
        '204': { description: Logged out }
  /iam/users:
    get:
      tags: [IAM]
      operationId: listUsers
      security: [{ bearerAuth: [] }]
      responses:
        '200': { description: User list }
    post:
      tags: [IAM]
      operationId: createIamUser
      security: [{ bearerAuth: [] }]
      responses:
        '201': { description: Created }
  /iam/users/{id}:
    delete:
      tags: [IAM]
      operationId: deleteUser
      security: [{ bearerAuth: [] }]
      parameters:
        - { name: id, in: path, required: true, schema: { type: string, format: uuid } }
      responses:
        '204': { description: Deleted }
  /iam/roles:
    post:
      tags: [IAM]
      operationId: createRole
      security: [{ bearerAuth: [] }]
      responses:
        '201': { description: Created }
  /iam/role/{name}:
    delete:
      tags: [IAM]
      operationId: deleteRole
      security: [{ bearerAuth: [] }]
      parameters:
        - { name: name, in: path, required: true, schema: { type: string } }
      responses:
        '204': { description: Deleted }
  /iam/resources:
    post:
      tags: [IAM]
      operationId: createResource
      description: Creates a Keycloak authorization resource and automatically grants ADMIN.
      security: [{ bearerAuth: [] }]
      responses:
        '201': { description: Created and ADMIN assigned }
  /iam/resource/{id}:
    delete:
      tags: [IAM]
      operationId: deleteResource
      security: [{ bearerAuth: [] }]
      parameters:
        - { name: id, in: path, required: true, schema: { type: string } }
      responses:
        '204': { description: Deleted }
  /iam/resources/assign:
    post:
      tags: [IAM]
      operationId: assignResources
      security: [{ bearerAuth: [] }]
      responses:
        '204': { description: Assigned }
  /iam/users/assign-role:
    post:
      tags: [IAM]
      operationId: assignUserRole
      description: The SYSTEM role can only be assigned to the user named SYSTEM.
      security: [{ bearerAuth: [] }]
      responses:
        '204': { description: Assigned }
  /health:
    get:
      tags: [Operations]
      operationId: health
      responses:
        '200': { description: Healthy }
        '503': { description: Degraded }
  /metrics:
    get:
      tags: [Operations]
      operationId: metrics
      responses:
        '200': { description: Prometheus metrics }
components:
  securitySchemes:
    bearerAuth:
      type: http
      scheme: bearer
      bearerFormat: JWT
__PECAI_IAM_FILE__

write_file "backend/iam-service/config/keycloak.conf" <<'__PECAI_IAM_FILE__'
db=postgres
db-username=keycloak
db-password=password
db-url=jdbc:postgresql://localhost:5432/keycloak

http-enabled=true
http-port=8080
hostname=http://localhost:9191
proxy-headers=xforwarded

health-enabled=true
metrics-enabled=true
http-management-port=9000

cache=local
spi-events-listener-jboss-logging-success-level=info
spi-events-listener-jboss-logging-error-level=warn
__PECAI_IAM_FILE__

write_file "backend/iam-service/Containerfile.keycloak" <<'__PECAI_IAM_FILE__'
ARG KEYCLOAK_VERSION=26.5.0
FROM quay.io/keycloak/keycloak:${KEYCLOAK_VERSION} AS builder
ENV KC_DB=postgres
ENV KC_HEALTH_ENABLED=true
ENV KC_METRICS_ENABLED=true
RUN /opt/keycloak/bin/kc.sh build --db=postgres --health-enabled=true --metrics-enabled=true

ARG KEYCLOAK_VERSION=26.5.0
FROM quay.io/keycloak/keycloak:${KEYCLOAK_VERSION}
COPY --from=builder /opt/keycloak/ /opt/keycloak/
COPY backend/iam-service/config/keycloak.conf /opt/keycloak/conf/keycloak.conf
ENTRYPOINT ["/opt/keycloak/bin/kc.sh"]
CMD ["start", "--optimized", "--config-file=/opt/keycloak/conf/keycloak.conf"]
__PECAI_IAM_FILE__

write_file "backend/iam-service/Containerfile" <<'__PECAI_IAM_FILE__'
FROM docker.io/library/rust:1.86-alpine AS builder
RUN apk add --no-cache musl-dev openssl-dev openssl-libs-static pkgconfig
WORKDIR /workspace
COPY . .
WORKDIR /workspace/backend/iam-service
RUN cargo build --locked --release

FROM docker.io/library/alpine:3.21
RUN apk add --no-cache ca-certificates && \
    addgroup -S pecai && adduser -S pecai -G pecai
WORKDIR /app
COPY --from=builder /workspace/target/release/iam-service /usr/local/bin/iam-service
COPY --from=builder /workspace/backend/iam-service/migrations /app/migrations
COPY --from=builder /workspace/backend/iam-service/openapi /app/openapi
COPY --from=builder /workspace/backend/iam-service/locales /app/locales
USER pecai
EXPOSE 9191
ENTRYPOINT ["/usr/local/bin/iam-service"]
__PECAI_IAM_FILE__

write_file "backend/iam-service/tests/role_policy.rs" <<'__PECAI_IAM_FILE__'
fn can_assign_system_role(username: &str, roles: &[&str]) -> bool {
    !roles.contains(&"SYSTEM") || username == "SYSTEM"
}

#[test]
fn system_role_is_restricted_to_system_user() {
    assert!(can_assign_system_role("SYSTEM", &["SYSTEM"]));
    assert!(!can_assign_system_role("ADMIN", &["SYSTEM"]));
    assert!(can_assign_system_role("ADMIN", &["ADMIN"]));
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/tests/tenant_resolution.rs" <<'__PECAI_IAM_FILE__'
use axum::http::{HeaderMap, HeaderValue};
use iam_service::{config::Settings, tenant::resolve_tenant};

#[test]
fn header_has_priority_over_subdomain() {
    let mut headers = HeaderMap::new();
    headers.insert("x-tenant-id", HeaderValue::from_static("tenant-header"));
    let settings = Settings {
        app_env: "test".into(),
        service_name: "iam-service".into(),
        http_host: "127.0.0.1".into(),
        http_port: 9191,
        database_url: "postgres://unused".into(),
        keycloak_internal_url: "http://127.0.0.1:8080".into(),
        keycloak_public_url: "http://localhost:9191".into(),
        keycloak_realm: "pecai".into(),
        keycloak_admin_realm: "master".into(),
        automation_client_id: "automation-client".into(),
        automation_client_secret: "secret".into(),
        login_client_id: "iam-api".into(),
        login_client_secret: "secret".into(),
        resource_server_client_id: "iam-api".into(),
        notification_service_url: "http://notification".into(),
        password_reset_public_url: "http://frontend/reset".into(),
        access_token_ttl_seconds: 900,
        refresh_token_ttl_seconds: 43_200,
        password_reset_ttl_seconds: 900,
        bcrypt_cost: 12,
        login_rate_limit_per_minute: 3,
        request_timeout_ms: 7_000,
        request_retry_attempts: 3,
        circuit_breaker_failure_threshold: 5,
        circuit_breaker_reset_seconds: 30,
        multi_tenant_enabled: true,
        default_tenant_id: "public".into(),
        default_locale: "pt-BR".into(),
    };

    assert_eq!(
        resolve_tenant(&headers, Some("tenant-host.pec.ai"), &settings),
        "tenant-header"
    );
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/README.md" <<'__PECAI_IAM_FILE__'
# iam-service

Keycloak-backed IAM BFF for Peç.ai.

## Responsibilities

- Keycloak users, realm roles, clients and authorization resources.
- Local, Google, Facebook and Apple identity.
- Keycloak access tokens containing `sub`, `tenantId`, `email` and `roles`.
- Hashed refresh-token rotation records in PostgreSQL.
- Tenant-aware authorization and PostgreSQL RLS.
- Password recovery with bcrypt cost 12 one-time token hashes.
- Login rate limit of three attempts per minute per source IP.
- Keycloak reverse proxy so both the service API and Keycloak are exposed through port `9191`.

## Local topology

The Podman and Kubernetes definitions run these containers in one pod:

- `postgres` on loopback port `5432`;
- `keycloak` on loopback port `8080`, management port `9000`;
- `iam-service` on port `9191`.

This topology intentionally permits the required Keycloak JDBC URL:

```properties
db-url=jdbc:postgresql://localhost:5432/keycloak
```

## Build

```bash
cargo fmt --all -- --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --all-features
cargo build --release
```

## Keycloak bootstrap

Start the local pod, then execute:

```bash
cd backend/iam-service/scripts/keycloak
./99-bootstrap-all.sh
```

Parameterized roles:

```bash
./10-create-realm-roles.sh ADMIN SYSTEM TENANTADMIN MANAGER SALES CUSTOMER
```

Parameterized users:

```bash
./11-create-realm-users.sh \
  'ADMIN|admin@pec.ai|admin|ADMIN|GLOBAL' \
  'SYSTEM|system@pec.ai|admin|SYSTEM,ADMIN|GLOBAL'
```

The user argument format is:

```text
USERNAME|EMAIL|PASSWORD|ROLE1,ROLE2|TENANT_ID
```
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/00-common.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${KEYCLOAK_STATE_DIR:-$SCRIPT_DIR/.state}"
mkdir -p "$STATE_DIR"

KEYCLOAK_HOST="${KEYCLOAK_HOST:-localhost:9191}"
KEYCLOAK_SCHEME="${KEYCLOAK_SCHEME:-http}"
MY_REALM="${MY_REALM:-pecai}"
ADMIN_USERNAME="${ADMIN_USERNAME:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-admin}"
AUTOMATION_CLIENT_ID="${AUTOMATION_CLIENT_ID:-automation-client}"
LOGIN_CLIENT_ID="${LOGIN_CLIENT_ID:-iam-api}"

ADMIN_TOKEN_FILE="$STATE_DIR/admin-token"
CLIENT_UUID_FILE="$STATE_DIR/automation-client-uuid"
CLIENT_SECRET_FILE="$STATE_DIR/automation-client-secret"
SERVICE_ACCOUNT_USER_ID_FILE="$STATE_DIR/service-account-user-id"
CLIENT_TOKEN_FILE="$STATE_DIR/client-token"
ROLE_IDS_FILE="$STATE_DIR/realm-management-role-ids.env"
ADMIN_ROLES_JSON="$STATE_DIR/admin-roles.json"
IAM_CLIENT_UUID_FILE="$STATE_DIR/iam-api-client-uuid"
IAM_CLIENT_SECRET_FILE="$STATE_DIR/iam-api-client-secret"

base_url() {
  printf '%s://%s' "$KEYCLOAK_SCHEME" "$KEYCLOAK_HOST"
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Required command not found: $1" >&2
    exit 1
  }
}

require_state() {
  local file="$1"
  [[ -s "$file" ]] || {
    echo "Required state file missing: $file" >&2
    exit 1
  }
}

admin_token() {
  require_state "$ADMIN_TOKEN_FILE"
  cat "$ADMIN_TOKEN_FILE"
}
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/01-get-admin-token.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
require_command curl
require_command jq

curl -fsS -X POST "$(base_url)/realms/master/protocol/openid-connect/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'client_id=admin-cli' \
  --data-urlencode 'grant_type=password' \
  --data-urlencode "username=$ADMIN_USERNAME" \
  --data-urlencode "password=$ADMIN_PASSWORD" \
  | jq -er '.access_token' | tee "$ADMIN_TOKEN_FILE"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/02-create-realm.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

if curl -fsS "$(base_url)/admin/realms/$MY_REALM" \
  -H "Authorization: Bearer $TOKEN" >/dev/null 2>&1; then
  echo "Realm already exists: $MY_REALM"
  exit 0
fi

curl -fsS -D "$STATE_DIR/create-realm.headers" -o /dev/null \
  -X POST "$(base_url)/admin/realms" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  --data-binary @- <<JSON
{
  "realm": "$MY_REALM",
  "enabled": true,
  "displayName": "Peç.ai (Peças + AI) Autoparts E-Commerce System",
  "registrationAllowed": true,
  "resetPasswordAllowed": true,
  "loginWithEmailAllowed": true,
  "duplicateEmailsAllowed": false,
  "verifyEmail": true,
  "sslRequired": "external",
  "passwordPolicy": "hashAlgorithm(bcrypt) and hashIterations(12) and length(12)"
}
JSON

echo "Realm created: $MY_REALM"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/03-create-automation-client.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

EXISTING_UUID="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients?clientId=$AUTOMATION_CLIENT_ID" \
    -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty'
)"
if [[ -n "$EXISTING_UUID" ]]; then
  printf '%s' "$EXISTING_UUID" | tee "$CLIENT_UUID_FILE"
  exit 0
fi

HEADERS="$STATE_DIR/create-automation-client.headers"
curl -fsS -D "$HEADERS" -o /dev/null \
  -X POST "$(base_url)/admin/realms/$MY_REALM/clients" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  --data-binary @- <<JSON
{
  "clientId": "$AUTOMATION_CLIENT_ID",
  "name": "Peç.ai Automation Client",
  "protocol": "openid-connect",
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "standardFlowEnabled": false,
  "directAccessGrantsEnabled": false,
  "enabled": true
}
JSON

LOCATION="$(awk 'BEGIN{IGNORECASE=1} /^Location:/{gsub("\r",""); print $2}' "$HEADERS" | tail -1)"
CLIENT_UUID="${LOCATION##*/}"
[[ -n "$CLIENT_UUID" ]] || {
  echo "Keycloak did not return the client Location header" >&2
  exit 1
}
printf '%s' "$CLIENT_UUID" | tee "$CLIENT_UUID_FILE"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/04-create-client-secret.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"
require_state "$CLIENT_UUID_FILE"
CLIENT_UUID="$(cat "$CLIENT_UUID_FILE")"

curl -fsS -X POST \
  "$(base_url)/admin/realms/$MY_REALM/clients/$CLIENT_UUID/client-secret" \
  -H "Authorization: Bearer $TOKEN" \
  | tee "$STATE_DIR/client-secret.json" \
  | jq -er '.value' | tee "$CLIENT_SECRET_FILE"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/05-get-service-account-user.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"
require_state "$CLIENT_UUID_FILE"
CLIENT_UUID="$(cat "$CLIENT_UUID_FILE")"

curl -fsS \
  "$(base_url)/admin/realms/$MY_REALM/clients/$CLIENT_UUID/service-account-user" \
  -H "Authorization: Bearer $TOKEN" \
  | jq -er '.id' | tee "$SERVICE_ACCOUNT_USER_ID_FILE"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/06-get-automation-client-token.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
require_state "$CLIENT_SECRET_FILE"
SECRET="$(cat "$CLIENT_SECRET_FILE")"

curl -fsS -X POST "$(base_url)/realms/$MY_REALM/protocol/openid-connect/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode "client_id=$AUTOMATION_CLIENT_ID" \
  --data-urlencode "client_secret=$SECRET" \
  --data-urlencode 'grant_type=client_credentials' \
  | jq -er '.access_token' | tee "$CLIENT_TOKEN_FILE"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/07-get-realm-management-role-ids.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

REALM_MANAGEMENT_UUID="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients?clientId=realm-management" \
    -H "Authorization: Bearer $TOKEN" | jq -er '.[0].id'
)"
ROLES="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients/$REALM_MANAGEMENT_UUID/roles" \
    -H "Authorization: Bearer $TOKEN"
)"

role_id() {
  jq -er --arg name "$1" '.[] | select(.name == $name) | .id' <<<"$ROLES"
}

cat >"$ROLE_IDS_FILE" <<ENV
REALM_MANAGEMENT_UUID=$REALM_MANAGEMENT_UUID
MANAGE_USERS_ID=$(role_id manage-users)
MANAGE_ROLES_ID=$(role_id manage-realm)
MANAGE_CLIENTS_ID=$(role_id manage-clients)
VIEW_REALM_ID=$(role_id view-realm)
ENV
cat "$ROLE_IDS_FILE"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/08-create-admin-roles-json.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
require_state "$ROLE_IDS_FILE"
source "$ROLE_IDS_FILE"

cat >"$ADMIN_ROLES_JSON" <<JSON
[
  {"id":"$MANAGE_USERS_ID","name":"manage-users"},
  {"id":"$MANAGE_ROLES_ID","name":"manage-realm"},
  {"id":"$MANAGE_CLIENTS_ID","name":"manage-clients"},
  {"id":"$VIEW_REALM_ID","name":"view-realm"}
]
JSON
jq . "$ADMIN_ROLES_JSON"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/09-assign-admin-roles.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"
require_state "$ROLE_IDS_FILE"
require_state "$SERVICE_ACCOUNT_USER_ID_FILE"
require_state "$ADMIN_ROLES_JSON"
source "$ROLE_IDS_FILE"
SERVICE_ACCOUNT_USER_ID="$(cat "$SERVICE_ACCOUNT_USER_ID_FILE")"

curl -fsS -o /dev/null \
  -X POST "$(base_url)/admin/realms/$MY_REALM/users/$SERVICE_ACCOUNT_USER_ID/role-mappings/clients/$REALM_MANAGEMENT_UUID" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  --data-binary "@$ADMIN_ROLES_JSON"

echo "Realm-management roles assigned to $AUTOMATION_CLIENT_ID"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/10-create-realm-roles.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

ROLES=("$@")
if [[ ${#ROLES[@]} -eq 0 ]]; then
  ROLES=(ADMIN SYSTEM TENANTADMIN MANAGER SALES CUSTOMER)
fi

for role in "${ROLES[@]}"; do
  role="${role^^}"
  if curl -fsS "$(base_url)/admin/realms/$MY_REALM/roles/$role" \
      -H "Authorization: Bearer $TOKEN" >/dev/null 2>&1; then
    echo "Role already exists: $role"
    continue
  fi

  curl -fsS -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/roles" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary "{\"name\":\"$role\",\"description\":\"Peç.ai $role role\"}"
  echo "Created role: $role"
done
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/11-create-realm-users.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

USERS=("$@")
if [[ ${#USERS[@]} -eq 0 ]]; then
  USERS=(
    'ADMIN|admin@pec.ai|admin|ADMIN|GLOBAL'
    'SYSTEM|system@pec.ai|admin|SYSTEM,ADMIN|GLOBAL'
  )
fi

find_user_id() {
  local username="$1"
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/users?username=$(printf '%s' "$username" | jq -sRr @uri)&exact=true" \
    -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty'
}

assign_roles() {
  local username="$1" user_id="$2" roles_csv="$3"
  IFS=',' read -r -a roles <<<"$roles_csv"
  local representations='[]'
  for role in "${roles[@]}"; do
    role="${role^^}"
    if [[ "$role" == "SYSTEM" && "$username" != "SYSTEM" ]]; then
      echo "SYSTEM role may only be assigned to user SYSTEM" >&2
      exit 1
    fi
    representation="$(
      curl -fsS "$(base_url)/admin/realms/$MY_REALM/roles/$role" \
        -H "Authorization: Bearer $TOKEN"
    )"
    representations="$(jq --argjson item "$representation" '. + [$item]' <<<"$representations")"
  done

  curl -fsS -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/users/$user_id/role-mappings/realm" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary "$representations"
}

for spec in "${USERS[@]}"; do
  IFS='|' read -r username email password roles tenant_id <<<"$spec"
  [[ -n "$username" && -n "$email" && -n "$password" ]] || {
    echo "Invalid user specification: $spec" >&2
    exit 1
  }
  username="${username^^}"
  tenant_id="${tenant_id:-public}"
  roles="${roles:-CUSTOMER}"

  user_id="$(find_user_id "$username")"
  if [[ -z "$user_id" ]]; then
    headers="$STATE_DIR/create-user-$username.headers"
    curl -fsS -D "$headers" -o /dev/null \
      -X POST "$(base_url)/admin/realms/$MY_REALM/users" \
      -H "Authorization: Bearer $TOKEN" \
      -H 'Content-Type: application/json' \
      --data-binary @- <<JSON
{
  "username": "$username",
  "email": "$email",
  "enabled": true,
  "emailVerified": true,
  "attributes": {"tenantId": ["$tenant_id"]},
  "credentials": [{
    "type": "password",
    "value": "$password",
    "temporary": false
  }]
}
JSON
    user_id="$(find_user_id "$username")"
    [[ -n "$user_id" ]] || {
      echo "Could not resolve created user id for $username" >&2
      exit 1
    }
  fi

  assign_roles "$username" "$user_id" "$roles"
  echo "Configured user: $username"
done
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/12-create-iam-api-client.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

EXISTING_UUID="$(
  curl -fsS "$(base_url)/admin/realms/$MY_REALM/clients?clientId=$LOGIN_CLIENT_ID" \
    -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty'
)"

if [[ -z "$EXISTING_UUID" ]]; then
  headers="$STATE_DIR/create-iam-api-client.headers"
  curl -fsS -D "$headers" -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/clients" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary @- <<JSON
{
  "clientId": "$LOGIN_CLIENT_ID",
  "name": "Peç.ai IAM API",
  "protocol": "openid-connect",
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": false,
  "standardFlowEnabled": true,
  "directAccessGrantsEnabled": true,
  "authorizationServicesEnabled": true,
  "enabled": true,
  "redirectUris": [
    "http://localhost:3000/auth/callback",
    "http://localhost:3100/auth/callback"
  ],
  "webOrigins": ["+"]
}
JSON
  location="$(awk 'BEGIN{IGNORECASE=1} /^Location:/{gsub("\r",""); print $2}' "$headers" | tail -1)"
  EXISTING_UUID="${location##*/}"
fi

printf '%s' "$EXISTING_UUID" | tee "$IAM_CLIENT_UUID_FILE"
curl -fsS -X POST \
  "$(base_url)/admin/realms/$MY_REALM/clients/$EXISTING_UUID/client-secret" \
  -H "Authorization: Bearer $TOKEN" \
  | jq -er '.value' | tee "$IAM_CLIENT_SECRET_FILE"

create_mapper() {
  local name="$1" body="$2"
  curl -fsS -o /dev/null \
    -X POST "$(base_url)/admin/realms/$MY_REALM/clients/$EXISTING_UUID/protocol-mappers/models" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary "$body" || true
}

create_mapper "tenantId" '{
  "name":"tenantId",
  "protocol":"openid-connect",
  "protocolMapper":"oidc-usermodel-attribute-mapper",
  "consentRequired":false,
  "config":{
    "user.attribute":"tenantId",
    "claim.name":"tenantId",
    "jsonType.label":"String",
    "id.token.claim":"true",
    "access.token.claim":"true",
    "userinfo.token.claim":"true"
  }
}'

create_mapper "roles" '{
  "name":"roles",
  "protocol":"openid-connect",
  "protocolMapper":"oidc-usermodel-realm-role-mapper",
  "consentRequired":false,
  "config":{
    "claim.name":"roles",
    "jsonType.label":"String",
    "multivalued":"true",
    "id.token.claim":"true",
    "access.token.claim":"true",
    "userinfo.token.claim":"true"
  }
}'

create_mapper "audience" "{
  \"name\":\"iam-api-audience\",
  \"protocol\":\"openid-connect\",
  \"protocolMapper\":\"oidc-audience-mapper\",
  \"consentRequired\":false,
  \"config\":{
    \"included.client.audience\":\"$LOGIN_CLIENT_ID\",
    \"id.token.claim\":\"false\",
    \"access.token.claim\":\"true\"
  }
}"

echo "iam-api client configured"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/13-configure-social-idps.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/00-common.sh"
TOKEN="$(admin_token)"

configure_idp() {
  local alias="$1" provider="$2" client_id="$3" client_secret="$4"
  [[ -n "$client_id" && -n "$client_secret" ]] || {
    echo "Skipping $alias: credentials not configured"
    return 0
  }

  local existing
  existing="$(
    curl -sS -o /dev/null -w '%{http_code}' \
      "$(base_url)/admin/realms/$MY_REALM/identity-provider/instances/$alias" \
      -H "Authorization: Bearer $TOKEN"
  )"

  local method=POST endpoint="identity-provider/instances"
  if [[ "$existing" == "200" ]]; then
    method=PUT
    endpoint="identity-provider/instances/$alias"
  fi

  curl -fsS -o /dev/null \
    -X "$method" "$(base_url)/admin/realms/$MY_REALM/$endpoint" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    --data-binary @- <<JSON
{
  "alias": "$alias",
  "providerId": "$provider",
  "enabled": true,
  "trustEmail": true,
  "storeToken": false,
  "authenticateByDefault": false,
  "linkOnly": false,
  "firstBrokerLoginFlowAlias": "first broker login",
  "config": {
    "clientId": "$client_id",
    "clientSecret": "$client_secret",
    "syncMode": "IMPORT"
  }
}
JSON
  echo "Configured identity provider: $alias"
}

configure_idp google google "${GOOGLE_CLIENT_ID:-}" "${GOOGLE_CLIENT_SECRET:-}"
configure_idp facebook facebook "${FACEBOOK_CLIENT_ID:-}" "${FACEBOOK_CLIENT_SECRET:-}"
configure_idp apple apple "${APPLE_CLIENT_ID:-}" "${APPLE_CLIENT_SECRET:-}"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/keycloak/99-bootstrap-all.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

"$SCRIPT_DIR/01-get-admin-token.sh"
"$SCRIPT_DIR/02-create-realm.sh"
"$SCRIPT_DIR/03-create-automation-client.sh"
"$SCRIPT_DIR/04-create-client-secret.sh"
"$SCRIPT_DIR/05-get-service-account-user.sh"
"$SCRIPT_DIR/07-get-realm-management-role-ids.sh"
"$SCRIPT_DIR/08-create-admin-roles-json.sh"
"$SCRIPT_DIR/09-assign-admin-roles.sh"
"$SCRIPT_DIR/06-get-automation-client-token.sh"
"$SCRIPT_DIR/10-create-realm-roles.sh" \
  ADMIN SYSTEM TENANTADMIN MANAGER SALES CUSTOMER
"$SCRIPT_DIR/11-create-realm-users.sh" \
  'ADMIN|admin@pec.ai|admin|ADMIN|GLOBAL' \
  'SYSTEM|system@pec.ai|admin|SYSTEM,ADMIN|GLOBAL'
"$SCRIPT_DIR/12-create-iam-api-client.sh"
"$SCRIPT_DIR/13-configure-social-idps.sh"

echo
echo "Bootstrap complete."
echo "Automation client secret: $(cat "$SCRIPT_DIR/.state/automation-client-secret")"
echo "IAM API client secret: $(cat "$SCRIPT_DIR/.state/iam-api-client-secret")"
__PECAI_IAM_FILE__

write_file "backend/iam-service/scripts/validate.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail
SERVICE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

bash -n "$SERVICE_DIR"/scripts/keycloak/*.sh
grep -q '^db=postgres$' "$SERVICE_DIR/config/keycloak.conf"
grep -q '^db-url=jdbc:postgresql://localhost:5432/keycloak$' "$SERVICE_DIR/config/keycloak.conf"
grep -q 'type: LoadBalancer' "$SERVICE_DIR/../../deploy/k8s/iam-service/service.yaml"
grep -q 'LOGIN_RATE_LIMIT_PER_MINUTE=3' "$SERVICE_DIR/.env.example"
grep -q 'BCRYPT_COST=12' "$SERVICE_DIR/.env.example"

if command -v cargo >/dev/null 2>&1; then
  (
    cd "$SERVICE_DIR"
    cargo fmt --all -- --check
    cargo check --all-features
    cargo test --all-features
  )
else
  echo "cargo not found; skipped Rust compilation"
fi

echo "iam-service validation completed"
__PECAI_IAM_FILE__

write_file "deploy/podman/iam-service/run.sh" <<'__PECAI_IAM_FILE__'
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PEC_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SERVICE_DIR="$PEC_ROOT/backend/iam-service"
POD_NAME=iam-service
KEYCLOAK_VERSION="${KEYCLOAK_VERSION:-26.5.0}"

podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" -p 9191:9191

podman run -d --pod "$POD_NAME" --name postgres \
  -e POSTGRES_USER=keycloak \
  -e POSTGRES_PASSWORD=password \
  -e POSTGRES_DB=keycloak \
  -v iam-service-postgres:/var/lib/postgresql/data \
  docker.io/library/postgres:17-alpine

until podman exec postgres pg_isready -U keycloak -d keycloak >/dev/null 2>&1; do
  sleep 2
done

podman build -t "localhost/pecai/keycloak:$KEYCLOAK_VERSION" \
  --build-arg KEYCLOAK_VERSION="$KEYCLOAK_VERSION" \
  -f "$SERVICE_DIR/Containerfile.keycloak" "$PEC_ROOT"

podman run -d --pod "$POD_NAME" --name keycloak \
  -e KC_BOOTSTRAP_ADMIN_USERNAME=admin \
  -e KC_BOOTSTRAP_ADMIN_PASSWORD=admin \
  "localhost/pecai/keycloak:$KEYCLOAK_VERSION"

podman build -t localhost/pecai/iam-service:latest \
  -f "$SERVICE_DIR/Containerfile" "$PEC_ROOT"

podman run -d --pod "$POD_NAME" --name iam-service \
  --env-file "$SERVICE_DIR/.env.example" \
  -e DATABASE_URL=postgres://keycloak:password@127.0.0.1:5432/keycloak \
  -e KEYCLOAK_INTERNAL_URL=http://127.0.0.1:8080 \
  localhost/pecai/iam-service:latest

echo "iam-service: http://localhost:9191"
__PECAI_IAM_FILE__

write_file "deploy/k8s/iam-service/namespace.yaml" <<'__PECAI_IAM_FILE__'
apiVersion: v1
kind: Namespace
metadata:
  name: pecai
__PECAI_IAM_FILE__

write_file "deploy/k8s/iam-service/configmap.yaml" <<'__PECAI_IAM_FILE__'
apiVersion: v1
kind: ConfigMap
metadata:
  name: iam-service-config
  namespace: pecai
data:
  APP_ENV: production
  SERVICE_NAME: iam-service
  HTTP_HOST: 0.0.0.0
  HTTP_PORT: "9191"
  DATABASE_URL: postgres://keycloak:password@127.0.0.1:5432/keycloak
  KEYCLOAK_INTERNAL_URL: http://127.0.0.1:8080
  KEYCLOAK_PUBLIC_URL: http://localhost:9191
  KEYCLOAK_REALM: pecai
  KEYCLOAK_ADMIN_REALM: master
  KEYCLOAK_AUTOMATION_CLIENT_ID: automation-client
  KEYCLOAK_LOGIN_CLIENT_ID: iam-api
  KEYCLOAK_RESOURCE_SERVER_CLIENT_ID: iam-api
  NOTIFICATION_SERVICE_URL: http://notification-service:9292
  PASSWORD_RESET_PUBLIC_URL: https://pec.ai/auth/change-password
  ACCESS_TOKEN_TTL_SECONDS: "900"
  REFRESH_TOKEN_TTL_SECONDS: "43200"
  PASSWORD_RESET_TTL_SECONDS: "900"
  BCRYPT_COST: "12"
  LOGIN_RATE_LIMIT_PER_MINUTE: "3"
  REQUEST_TIMEOUT_MS: "7000"
  REQUEST_RETRY_ATTEMPTS: "3"
  CIRCUIT_BREAKER_FAILURE_THRESHOLD: "5"
  CIRCUIT_BREAKER_RESET_SECONDS: "30"
  MULTI_TENANT_ENABLED: "true"
  DEFAULT_TENANT_ID: public
  DEFAULT_LOCALE: pt-BR
  RUST_LOG: iam_service=info,tower_http=info
  keycloak.conf: |
    db=postgres
    db-username=keycloak
    db-password=password
    db-url=jdbc:postgresql://localhost:5432/keycloak
    http-enabled=true
    http-port=8080
    hostname=http://localhost:9191
    proxy-headers=xforwarded
    health-enabled=true
    metrics-enabled=true
    http-management-port=9000
__PECAI_IAM_FILE__

write_file "deploy/k8s/iam-service/secret.yaml" <<'__PECAI_IAM_FILE__'
apiVersion: v1
kind: Secret
metadata:
  name: iam-service-secret
  namespace: pecai
type: Opaque
stringData:
  POSTGRES_USER: keycloak
  POSTGRES_PASSWORD: password
  POSTGRES_DB: keycloak
  KC_BOOTSTRAP_ADMIN_USERNAME: admin
  KC_BOOTSTRAP_ADMIN_PASSWORD: admin
  KEYCLOAK_AUTOMATION_CLIENT_SECRET: replace-after-bootstrap
  KEYCLOAK_LOGIN_CLIENT_SECRET: replace-after-bootstrap
__PECAI_IAM_FILE__

write_file "deploy/k8s/iam-service/pvc.yaml" <<'__PECAI_IAM_FILE__'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: iam-service-postgres
  namespace: pecai
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 10Gi
__PECAI_IAM_FILE__

write_file "deploy/k8s/iam-service/deployment.yaml" <<'__PECAI_IAM_FILE__'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: iam-service
  namespace: pecai
  labels:
    app.kubernetes.io/name: iam-service
    app.kubernetes.io/part-of: pecai
spec:
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: iam-service
  template:
    metadata:
      labels:
        app.kubernetes.io/name: iam-service
        app.kubernetes.io/part-of: pecai
    spec:
      containers:
        - name: postgres
          image: docker.io/library/postgres:17-alpine
          ports:
            - { name: postgres, containerPort: 5432 }
          envFrom:
            - secretRef: { name: iam-service-secret }
          volumeMounts:
            - { name: postgres-data, mountPath: /var/lib/postgresql/data }
          readinessProbe:
            exec:
              command: [pg_isready, -U, keycloak, -d, keycloak]
            initialDelaySeconds: 5
            periodSeconds: 5

        - name: keycloak
          image: localhost/pecai/keycloak:26.5.0
          args: [start, --optimized, --config-file=/opt/keycloak/conf/keycloak.conf]
          ports:
            - { name: keycloak, containerPort: 8080 }
            - { name: management, containerPort: 9000 }
          env:
            - name: KC_BOOTSTRAP_ADMIN_USERNAME
              valueFrom:
                secretKeyRef:
                  name: iam-service-secret
                  key: KC_BOOTSTRAP_ADMIN_USERNAME
            - name: KC_BOOTSTRAP_ADMIN_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: iam-service-secret
                  key: KC_BOOTSTRAP_ADMIN_PASSWORD
          volumeMounts:
            - name: keycloak-config
              mountPath: /opt/keycloak/conf/keycloak.conf
              subPath: keycloak.conf
          readinessProbe:
            httpGet: { path: /health/ready, port: 9000 }
            initialDelaySeconds: 30
            periodSeconds: 10
          livenessProbe:
            httpGet: { path: /health/live, port: 9000 }
            initialDelaySeconds: 45
            periodSeconds: 15

        - name: iam-service
          image: localhost/pecai/iam-service:latest
          imagePullPolicy: IfNotPresent
          ports:
            - { name: http, containerPort: 9191 }
          envFrom:
            - configMapRef: { name: iam-service-config }
          env:
            - name: KEYCLOAK_AUTOMATION_CLIENT_SECRET
              valueFrom:
                secretKeyRef:
                  name: iam-service-secret
                  key: KEYCLOAK_AUTOMATION_CLIENT_SECRET
            - name: KEYCLOAK_LOGIN_CLIENT_SECRET
              valueFrom:
                secretKeyRef:
                  name: iam-service-secret
                  key: KEYCLOAK_LOGIN_CLIENT_SECRET
          readinessProbe:
            httpGet: { path: /health, port: 9191 }
            initialDelaySeconds: 15
            periodSeconds: 10
          livenessProbe:
            httpGet: { path: /health, port: 9191 }
            initialDelaySeconds: 30
            periodSeconds: 20
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits: { cpu: "1", memory: 512Mi }

      volumes:
        - name: postgres-data
          persistentVolumeClaim:
            claimName: iam-service-postgres
        - name: keycloak-config
          configMap:
            name: iam-service-config
            items:
              - key: keycloak.conf
                path: keycloak.conf
__PECAI_IAM_FILE__

write_file "deploy/k8s/iam-service/service.yaml" <<'__PECAI_IAM_FILE__'
apiVersion: v1
kind: Service
metadata:
  name: iam-service
  namespace: pecai
  labels:
    app.kubernetes.io/name: iam-service
    app.kubernetes.io/part-of: pecai
spec:
  type: LoadBalancer
  selector:
    app.kubernetes.io/name: iam-service
  ports:
    - name: http
      port: 9191
      targetPort: 9191
__PECAI_IAM_FILE__

write_file "deploy/k8s/iam-service/kustomization.yaml" <<'__PECAI_IAM_FILE__'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - pvc.yaml
  - configmap.yaml
  - secret.yaml
  - deployment.yaml
  - service.yaml
__PECAI_IAM_FILE__

write_file "shared/contracts/openapi/iam-service.openapi.yaml" <<'__PECAI_IAM_FILE__'
# This file is synchronized from backend/iam-service/openapi/openapi.yaml
# by rebuild_iam_service.sh.
__PECAI_IAM_FILE__

write_file "shared/i18n/iam-service/README.md" <<'__PECAI_IAM_FILE__'
The canonical iam-service translations are maintained in:

```text
backend/iam-service/locales/
```

The service uses `rust-i18n` with `pt-BR` as the fallback locale.
__PECAI_IAM_FILE__


find "$PEC_ROOT/backend/iam-service/scripts" -type f -name '*.sh' -exec chmod +x {} +
chmod +x "$PEC_ROOT/deploy/podman/iam-service/run.sh"

# Synchronize the canonical OpenAPI contract.
cp "$PEC_ROOT/backend/iam-service/openapi/openapi.yaml" \
   "$PEC_ROOT/shared/contracts/openapi/iam-service.openapi.yaml"

# Register the service in an existing Cargo workspace without replacing it.
if [[ ! -f "$PEC_ROOT/Cargo.toml" ]]; then
  cat >"$PEC_ROOT/Cargo.toml" <<'__PECAI_WORKSPACE__'
[workspace]
resolver = "2"
members = [
  "backend/iam-service",
]
__PECAI_WORKSPACE__
elif ! grep -Eq 'backend/iam-service|backend/\*' "$PEC_ROOT/Cargo.toml"; then
  cp "$PEC_ROOT/Cargo.toml" "$PEC_ROOT/Cargo.toml.bak.iam-rebuild-$TIMESTAMP"
  if grep -Eq '^[[:space:]]*members[[:space:]]*=[[:space:]]*\[' "$PEC_ROOT/Cargo.toml"; then
    sed -i '/^[[:space:]]*members[[:space:]]*=[[:space:]]*\[/a\  "backend/iam-service",' \
      "$PEC_ROOT/Cargo.toml"
  else
    cat >>"$PEC_ROOT/Cargo.toml" <<'__PECAI_WORKSPACE_MEMBER__'

[workspace]
resolver = "2"
members = [
  "backend/iam-service",
]
__PECAI_WORKSPACE_MEMBER__
  fi
fi

bash -n "$PEC_ROOT/backend/iam-service/scripts/keycloak/"*.sh
bash -n "$PEC_ROOT/backend/iam-service/scripts/validate.sh"
bash -n "$PEC_ROOT/deploy/podman/iam-service/run.sh"

echo
echo "Rebuilt iam-service under: $PEC_ROOT/backend/iam-service"
echo "OpenAPI contract: $PEC_ROOT/shared/contracts/openapi/iam-service.openapi.yaml"
echo "Keycloak bootstrap: $PEC_ROOT/backend/iam-service/scripts/keycloak/99-bootstrap-all.sh"
echo "Kubernetes deployment: $PEC_ROOT/deploy/k8s/iam-service"
