#!/usr/bin/env bash
set -Eeuo pipefail

INPUT_ROOT="${1:-$(pwd)}"
resolve_pecai_root() {
  local candidate="$1"
  candidate="$(cd "$candidate" 2>/dev/null && pwd || printf '%s' "$candidate")"
  if [[ "$(basename "$candidate")" == "pecai" ]]; then
    printf '%s\n' "$candidate"
  elif [[ -d "$candidate/pecai" ]]; then
    printf '%s\n' "$candidate/pecai"
  else
    printf '%s\n' "$candidate/pecai"
  fi
}

PEC_ROOT="$(resolve_pecai_root "$INPUT_ROOT")"
SERVICE_DIR="$PEC_ROOT/backend/gateway-service"
DEPLOY_DIR="$PEC_ROOT/deploy/k8s/gateway-service"
PODMAN_DIR="$PEC_ROOT/deploy/podman/gateway-service"
OPENAPI_DIR="$PEC_ROOT/shared/contracts/openapi"
I18N_DIR="$PEC_ROOT/shared/i18n/gateway-service"
STAMP="$(date +%Y%m%d%H%M%S)"

backup() { [[ ! -e "$1" ]] || mv "$1" "$1.bak.gateway-$STAMP"; }

mkdir -p \
  "$SERVICE_DIR/src/domain" \
  "$SERVICE_DIR/src/application" \
  "$SERVICE_DIR/src/infrastructure" \
  "$SERVICE_DIR/src/middleware" \
  "$SERVICE_DIR/src/presentation" \
  "$SERVICE_DIR/config" \
  "$SERVICE_DIR/i18n" \
  "$SERVICE_DIR/openapi" \
  "$SERVICE_DIR/tests" \
  "$DEPLOY_DIR" "$PODMAN_DIR" "$OPENAPI_DIR" "$I18N_DIR"

for path in \
  "$SERVICE_DIR/Cargo.toml" \
  "$SERVICE_DIR/src/main.rs" \
  "$SERVICE_DIR/src/lib.rs" \
  "$SERVICE_DIR/src/config.rs" \
  "$SERVICE_DIR/src/error.rs" \
  "$SERVICE_DIR/src/state.rs" \
  "$SERVICE_DIR/src/domain/route.rs" \
  "$SERVICE_DIR/src/application/proxy.rs" \
  "$SERVICE_DIR/src/infrastructure/upstream.rs" \
  "$SERVICE_DIR/src/middleware/rate_limit.rs" \
  "$SERVICE_DIR/src/presentation/routes.rs" \
  "$SERVICE_DIR/config/routes.yaml" \
  "$SERVICE_DIR/openapi/openapi.yaml" \
  "$SERVICE_DIR/Containerfile" \
  "$DEPLOY_DIR/deployment.yaml" \
  "$DEPLOY_DIR/service.yaml" \
  "$DEPLOY_DIR/configmap.yaml" \
  "$DEPLOY_DIR/secret.yaml" \
  "$DEPLOY_DIR/kustomization.yaml" \
  "$PODMAN_DIR/run-local.sh"
do backup "$path"; done

cat <<'EOF' > "$SERVICE_DIR/Cargo.toml"
[package]
name = "gateway-service"
version = "0.1.0"
edition = "2021"

[lib]
name = "gateway_service"
path = "src/lib.rs"

[[bin]]
name = "gateway-service"
path = "src/main.rs"

[dependencies]
anyhow = "1"
axum = { version = "0.8", features = ["macros", "http1", "http2"] }
bytes = "1"
clap = { version = "4", features = ["derive", "env"] }
dashmap = "6"
futures = "0.3"
http = "1"
moka = { version = "0.12", features = ["future"] }
reqwest = { version = "0.12", default-features = false, features = ["json", "rustls", "http2", "gzip", "brotli", "deflate"] }
rust-i18n = "3"
serde = { version = "1", features = ["derive"] }
serde_json = "1"
serde_yaml = "0.9"
thiserror = "2"
tokio = { version = "1", features = ["full"] }
tower = { version = "0.5", features = ["buffer", "limit", "timeout", "util"] }
tower-http = { version = "0.6", features = ["catch-panic", "compression-gzip", "cors", "request-id", "trace"] }
tracing = "0.1"
tracing-subscriber = { version = "0.3", features = ["env-filter", "json"] }
url = "2"
uuid = { version = "1", features = ["v4", "serde"] }

[dev-dependencies]
mockall = "0.13"
tower = { version = "0.5", features = ["util"] }
EOF

cat <<'EOF' > "$SERVICE_DIR/src/lib.rs"
pub mod application;
pub mod config;
pub mod domain;
pub mod error;
pub mod infrastructure;
pub mod middleware;
pub mod presentation;
pub mod state;
rust-i18n::i18n!("i18n", fallback = "pt-BR");
EOF

cat <<'EOF' > "$SERVICE_DIR/src/application/mod.rs"
pub mod proxy;
EOF
cat <<'EOF' > "$SERVICE_DIR/src/domain/mod.rs"
pub mod route;
EOF
cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/mod.rs"
pub mod upstream;
EOF
cat <<'EOF' > "$SERVICE_DIR/src/middleware/mod.rs"
pub mod rate_limit;
EOF
cat <<'EOF' > "$SERVICE_DIR/src/presentation/mod.rs"
pub mod routes;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/config.rs"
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
    #[arg(long, env = "ADMIN_API_KEY")]
    pub admin_api_key: String,
}

impl Settings {
    pub fn request_timeout(&self) -> Duration { Duration::from_secs(self.request_timeout_seconds) }
    pub fn upstream_timeout(&self) -> Duration { Duration::from_secs(self.upstream_timeout_seconds) }
    pub fn connect_timeout(&self) -> Duration { Duration::from_secs(self.upstream_connect_timeout_seconds) }
    pub fn retry_delay(&self) -> Duration { Duration::from_millis(self.retry_base_delay_ms) }
    pub fn circuit_open(&self) -> Duration { Duration::from_secs(self.circuit_open_seconds) }
    pub fn rate_window(&self) -> Duration { Duration::from_secs(self.rate_limit_window_seconds) }
    pub fn cache_ttl(&self) -> Duration { Duration::from_secs(self.cache_ttl_seconds) }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/error.rs"
use axum::{body::Body, http::{header::CONTENT_TYPE, Response, StatusCode}};
use rust-i18n::t;
use serde::Serialize;

#[derive(Debug, thiserror::Error)]
pub enum GatewayError {
    #[error("route not found")] RouteNotFound,
    #[error("method not allowed")] MethodNotAllowed,
    #[error("authentication required")] AuthenticationRequired,
    #[error("tenant required")] TenantRequired,
    #[error("payload too large")] PayloadTooLarge,
    #[error("circuit open")] CircuitOpen,
    #[error("upstream timeout")] UpstreamTimeout,
    #[error("upstream unavailable: {0}")] UpstreamUnavailable(String),
    #[error("invalid configuration: {0}")] InvalidConfiguration(String),
    #[error("internal error: {0}")] Internal(String),
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ErrorBody { status_code: u16, error: String, message: String, details: Vec<String> }

impl GatewayError {
    pub fn response(&self, locale: &str) -> Response<Body> {
        let (status, code, key) = match self {
            Self::RouteNotFound => (StatusCode::NOT_FOUND, "ROUTE_NOT_FOUND", "errors.route_not_found"),
            Self::MethodNotAllowed => (StatusCode::METHOD_NOT_ALLOWED, "METHOD_NOT_ALLOWED", "errors.method_not_allowed"),
            Self::AuthenticationRequired => (StatusCode::UNAUTHORIZED, "AUTHENTICATION_REQUIRED", "errors.authentication_required"),
            Self::TenantRequired => (StatusCode::BAD_REQUEST, "TENANT_REQUIRED", "errors.tenant_required"),
            Self::PayloadTooLarge => (StatusCode::PAYLOAD_TOO_LARGE, "PAYLOAD_TOO_LARGE", "errors.payload_too_large"),
            Self::CircuitOpen => (StatusCode::SERVICE_UNAVAILABLE, "CIRCUIT_OPEN", "errors.circuit_open"),
            Self::UpstreamTimeout => (StatusCode::GATEWAY_TIMEOUT, "UPSTREAM_TIMEOUT", "errors.upstream_timeout"),
            Self::UpstreamUnavailable(_) => (StatusCode::BAD_GATEWAY, "UPSTREAM_UNAVAILABLE", "errors.upstream_unavailable"),
            Self::InvalidConfiguration(_) | Self::Internal(_) => (StatusCode::INTERNAL_SERVER_ERROR, "INTERNAL_ERROR", "errors.internal"),
        };
        let details = match self {
            Self::UpstreamUnavailable(v) | Self::InvalidConfiguration(v) | Self::Internal(v) => vec![v.clone()],
            _ => vec![],
        };
        let payload = ErrorBody {
            status_code: status.as_u16(), error: code.into(),
            message: t!(key, locale = locale).into_owned(), details,
        };
        let body = serde_json::to_vec(&payload).unwrap_or_default();
        Response::builder().status(status).header(CONTENT_TYPE, "application/json")
            .body(Body::from(body)).unwrap_or_else(|_| Response::new(Body::empty()))
    }
}

pub fn locale(headers: &http::HeaderMap) -> &'static str {
    let value = headers.get(http::header::ACCEPT_LANGUAGE)
        .and_then(|v| v.to_str().ok()).unwrap_or("pt-BR").to_ascii_lowercase();
    if value.starts_with("en") { "en" } else if value.starts_with("es") { "es-MX" } else { "pt-BR" }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/domain/route.rs"
use http::Method;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RouteTable { pub routes: Vec<GatewayRoute> }

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GatewayRoute {
    pub id: String,
    pub path_prefix: String,
    pub upstream: String,
    #[serde(default)] pub strip_prefix: bool,
    #[serde(default)] pub upstream_path_prefix: String,
    #[serde(default)] pub allowed_methods: Vec<String>,
    #[serde(default = "default_authentication")] pub authentication: AuthenticationMode,
    #[serde(default)] pub require_tenant: bool,
    #[serde(default)] pub cache: CachePolicy,
    #[serde(default)] pub retry: RetryPolicy,
    #[serde(default)] pub request_headers: BTreeMap<String, String>,
    #[serde(default)] pub response_headers: BTreeMap<String, String>,
    #[serde(default)] pub remove_request_headers: Vec<String>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum AuthenticationMode { None, Optional, #[default] Required }

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CachePolicy {
    #[serde(default)] pub enabled: bool,
    #[serde(default = "cache_methods")] pub methods: Vec<String>,
    pub ttl_seconds: Option<u64>,
    #[serde(default = "vary_headers")] pub vary_headers: Vec<String>,
}
impl Default for CachePolicy {
    fn default() -> Self { Self { enabled: false, methods: cache_methods(), ttl_seconds: None, vary_headers: vary_headers() } }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RetryPolicy {
    #[serde(default = "retry_methods")] pub methods: Vec<String>,
    pub max_attempts: Option<u32>,
}
impl Default for RetryPolicy {
    fn default() -> Self { Self { methods: retry_methods(), max_attempts: None } }
}

fn default_authentication() -> AuthenticationMode { AuthenticationMode::Required }
fn cache_methods() -> Vec<String> { vec!["GET".into(), "HEAD".into()] }
fn vary_headers() -> Vec<String> { vec!["accept".into(), "accept-language".into(), "x-tenant-id".into()] }
fn retry_methods() -> Vec<String> { vec!["GET".into(), "HEAD".into(), "OPTIONS".into(), "PUT".into(), "DELETE".into()] }

impl RouteTable {
    pub fn validate(&mut self) -> Result<(), String> {
        if self.routes.is_empty() { return Err("at least one route is required".into()); }
        self.routes.sort_by(|a, b| b.path_prefix.len().cmp(&a.path_prefix.len()));
        for route in &self.routes { route.validate()?; }
        Ok(())
    }
    pub fn find(&self, path: &str, method: &Method) -> Option<&GatewayRoute> {
        self.routes.iter().find(|r| matches_prefix(path, &r.path_prefix) && r.allows(method))
    }
}

impl GatewayRoute {
    pub fn validate(&self) -> Result<(), String> {
        if self.id.trim().is_empty() { return Err("route id is required".into()); }
        if !self.path_prefix.starts_with('/') { return Err(format!("{} pathPrefix must start with /", self.id)); }
        let url = url::Url::parse(&self.upstream).map_err(|e| format!("{} upstream: {e}", self.id))?;
        if !matches!(url.scheme(), "http" | "https") { return Err(format!("{} upstream must use HTTP(S)", self.id)); }
        Ok(())
    }
    pub fn allows(&self, method: &Method) -> bool {
        self.allowed_methods.is_empty() || self.allowed_methods.iter().any(|v| v.eq_ignore_ascii_case(method.as_str()))
    }
    pub fn cacheable(&self, method: &Method) -> bool {
        self.cache.enabled && self.cache.methods.iter().any(|v| v.eq_ignore_ascii_case(method.as_str()))
    }
    pub fn retryable(&self, method: &Method) -> bool {
        self.retry.methods.iter().any(|v| v.eq_ignore_ascii_case(method.as_str()))
    }
    pub fn rewrite(&self, path_and_query: &str) -> String {
        let (path, query) = path_and_query.split_once('?').map(|v| (v.0, Some(v.1))).unwrap_or((path_and_query, None));
        let stripped = if self.strip_prefix { path.strip_prefix(&self.path_prefix).unwrap_or(path) } else { path };
        let suffix = if stripped.is_empty() { "/".to_string() } else if stripped.starts_with('/') { stripped.to_string() } else { format!("/{stripped}") };
        let result = format!("{}{}", self.upstream_path_prefix.trim_end_matches('/'), suffix);
        query.map(|q| format!("{result}?{q}")).unwrap_or(result)
    }
}

fn matches_prefix(path: &str, prefix: &str) -> bool {
    path == prefix || (path.starts_with(prefix) && path.as_bytes().get(prefix.len()) == Some(&b'/'))
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/state.rs"
use crate::{config::Settings, domain::route::RouteTable, infrastructure::upstream::UpstreamClient};
use moka::future::Cache;
use serde::Serialize;
use std::sync::Arc;
use tokio::sync::RwLock;

#[derive(Debug, Clone, Serialize)]
pub struct CachedResponse { pub status: u16, pub headers: Vec<(String, String)>, pub body: Vec<u8> }

#[derive(Clone)]
pub struct AppState {
    pub settings: Settings,
    pub routes: Arc<RwLock<RouteTable>>,
    pub upstream: UpstreamClient,
    pub cache: Cache<String, CachedResponse>,
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/middleware/rate_limit.rs"
use axum::{body::Body, http::{Request, Response, StatusCode}};
use dashmap::DashMap;
use futures::future::BoxFuture;
use std::{convert::Infallible, net::SocketAddr, sync::Arc, task::{Context, Poll}, time::{Duration, Instant}};
use tower::{Layer, Service};

#[derive(Clone)]
pub struct ClientRateLimitLayer {
    buckets: Arc<DashMap<String, (Instant, u64)>>,
    limit: u64,
    window: Duration,
    trust_forwarded: bool,
}
impl ClientRateLimitLayer {
    pub fn new(limit: u64, window: Duration, trust_forwarded: bool) -> Self {
        Self { buckets: Arc::new(DashMap::new()), limit, window, trust_forwarded }
    }
}
impl<S> Layer<S> for ClientRateLimitLayer {
    type Service = ClientRateLimitService<S>;
    fn layer(&self, inner: S) -> Self::Service {
        ClientRateLimitService { inner, buckets: self.buckets.clone(), limit: self.limit, window: self.window, trust_forwarded: self.trust_forwarded }
    }
}

#[derive(Clone)]
pub struct ClientRateLimitService<S> {
    inner: S,
    buckets: Arc<DashMap<String, (Instant, u64)>>,
    limit: u64,
    window: Duration,
    trust_forwarded: bool,
}
impl<S> Service<Request<Body>> for ClientRateLimitService<S>
where
    S: Service<Request<Body>, Response = Response<Body>, Error = Infallible> + Clone + Send + 'static,
    S::Future: Send + 'static,
{
    type Response = Response<Body>;
    type Error = Infallible;
    type Future = BoxFuture<'static, Result<Self::Response, Self::Error>>;
    fn poll_ready(&mut self, cx: &mut Context<'_>) -> Poll<Result<(), Self::Error>> { self.inner.poll_ready(cx) }
    fn call(&mut self, request: Request<Body>) -> Self::Future {
        let key = client_key(&request, self.trust_forwarded);
        let now = Instant::now();
        let mut bucket = self.buckets.entry(key).or_insert((now, 0));
        if now.duration_since(bucket.0) >= self.window { *bucket = (now, 0); }
        bucket.1 += 1;
        if bucket.1 > self.limit {
            let retry_after = self.window.saturating_sub(now.duration_since(bucket.0)).as_secs().max(1);
            let response = Response::builder().status(StatusCode::TOO_MANY_REQUESTS)
                .header("content-type", "application/json").header("retry-after", retry_after.to_string())
                .body(Body::from(r#"{"statusCode":429,"error":"RATE_LIMIT_EXCEEDED","message":"Rate limit exceeded","details":[]}"#))
                .unwrap_or_else(|_| Response::new(Body::empty()));
            return Box::pin(async move { Ok(response) });
        }
        drop(bucket);
        let mut inner = self.inner.clone();
        Box::pin(async move { inner.call(request).await })
    }
}

fn client_key(request: &Request<Body>, trust_forwarded: bool) -> String {
    if trust_forwarded {
        if let Some(value) = request.headers().get("x-forwarded-for").and_then(|v| v.to_str().ok()).and_then(|v| v.split(',').next()) {
            return value.trim().to_string();
        }
    }
    request.extensions().get::<axum::extract::ConnectInfo<SocketAddr>>()
        .map(|v| v.0.ip().to_string()).unwrap_or_else(|| "unknown".into())
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/upstream.rs"
use crate::{config::Settings, domain::route::GatewayRoute, error::GatewayError};
use dashmap::DashMap;
use http::{HeaderMap, HeaderName, HeaderValue, Method, StatusCode};
use reqwest::Client;
use std::{sync::Arc, time::Instant};
use tokio::time::sleep;
use tracing::warn;

#[derive(Debug, Clone)]
struct Circuit { failures: u32, open_until: Option<Instant> }

#[derive(Debug, Clone)]
pub struct UpstreamResponse {
    pub status: StatusCode,
    pub headers: Vec<(HeaderName, HeaderValue)>,
    pub body: Vec<u8>,
}

#[derive(Clone)]
pub struct UpstreamClient {
    client: Client,
    settings: Settings,
    circuits: Arc<DashMap<String, Circuit>>,
}

impl UpstreamClient {
    pub fn new(settings: Settings) -> Result<Self, GatewayError> {
        let client = Client::builder()
            .connect_timeout(settings.connect_timeout())
            .timeout(settings.upstream_timeout())
            .http2_adaptive_window(true)
            .build().map_err(|e| GatewayError::Internal(e.to_string()))?;
        Ok(Self { client, settings, circuits: Arc::new(DashMap::new()) })
    }

    pub async fn execute(
        &self,
        route: &GatewayRoute,
        method: Method,
        url: &str,
        headers: &HeaderMap,
        body: Vec<u8>,
        request_id: &str,
        client_ip: Option<&str>,
    ) -> Result<UpstreamResponse, GatewayError> {
        self.ensure_closed(&route.id)?;
        let attempts = if route.retryable(&method) {
            route.retry.max_attempts.unwrap_or(self.settings.upstream_max_retries).max(1)
        } else { 1 };
        let mut last = None;

        for attempt in 1..=attempts {
            let mut request = self.client.request(method.clone(), url)
                .header("x-request-id", request_id)
                .header("x-gateway-service", "gateway-service");
            if let Some(ip) = client_ip { request = request.header("x-forwarded-for", ip); }
            for (name, value) in headers {
                if forward_header(name.as_str(), route) { request = request.header(name, value); }
            }
            for (name, value) in &route.request_headers { request = request.header(name, value); }
            if !body.is_empty() { request = request.body(body.clone()); }

            match request.send().await {
                Ok(response) => {
                    let status = response.status();
                    if status.is_server_error() && attempt < attempts {
                        last = Some(format!("HTTP {status}"));
                        self.delay(attempt).await;
                        continue;
                    }
                    let headers = response.headers().iter()
                        .filter(|(n, _)| !hop_header(n.as_str()))
                        .map(|(n, v)| (n.clone(), v.clone())).collect();
                    let body = response.bytes().await
                        .map_err(|e| GatewayError::UpstreamUnavailable(e.to_string()))?.to_vec();
                    if status.is_server_error() { self.failure(&route.id); } else { self.success(&route.id); }
                    return Ok(UpstreamResponse { status, headers, body });
                }
                Err(error) => {
                    last = Some(error.to_string());
                    warn!(route = %route.id, attempt, error = %error, "upstream request failed");
                    if attempt < attempts { self.delay(attempt).await; }
                }
            }
        }
        self.failure(&route.id);
        let detail = last.unwrap_or_else(|| "unknown upstream failure".into());
        if detail.to_ascii_lowercase().contains("timed out") { Err(GatewayError::UpstreamTimeout) }
        else { Err(GatewayError::UpstreamUnavailable(detail)) }
    }

    fn ensure_closed(&self, route: &str) -> Result<(), GatewayError> {
        if let Some(state) = self.circuits.get(route) {
            if state.open_until.is_some_and(|until| until > Instant::now()) { return Err(GatewayError::CircuitOpen); }
        }
        Ok(())
    }
    fn success(&self, route: &str) {
        self.circuits.insert(route.into(), Circuit { failures: 0, open_until: None });
    }
    fn failure(&self, route: &str) {
        let mut state = self.circuits.entry(route.into()).or_insert(Circuit { failures: 0, open_until: None });
        state.failures += 1;
        if state.failures >= self.settings.circuit_failure_threshold {
            state.open_until = Some(Instant::now() + self.settings.circuit_open());
        }
    }
    async fn delay(&self, attempt: u32) {
        sleep(self.settings.retry_delay() * 2u32.saturating_pow(attempt.saturating_sub(1))).await;
    }
}

fn forward_header(name: &str, route: &GatewayRoute) -> bool {
    !hop_header(name) && !name.eq_ignore_ascii_case("host") && !name.eq_ignore_ascii_case("content-length")
        && !route.remove_request_headers.iter().any(|v| v.eq_ignore_ascii_case(name))
}
fn hop_header(name: &str) -> bool {
    matches!(name.to_ascii_lowercase().as_str(),
        "connection" | "keep-alive" | "proxy-authenticate" | "proxy-authorization" |
        "te" | "trailer" | "transfer-encoding" | "upgrade")
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/application/proxy.rs"
use crate::{
    domain::route::{AuthenticationMode, GatewayRoute}, error::{locale, GatewayError},
    state::{AppState, CachedResponse},
};
use axum::{body::{to_bytes, Body}, extract::{ConnectInfo, State}, http::{HeaderMap, HeaderName, HeaderValue, Request, Response, StatusCode}};
use std::net::SocketAddr;
use uuid::Uuid;

pub async fn proxy(
    State(state): State<AppState>,
    connect: Option<ConnectInfo<SocketAddr>>,
    request: Request<Body>,
) -> Response<Body> {
    let language = locale(request.headers());
    match proxy_inner(state, connect, request).await {
        Ok(response) => response,
        Err(error) => error.response(language),
    }
}

async fn proxy_inner(
    state: AppState,
    connect: Option<ConnectInfo<SocketAddr>>,
    request: Request<Body>,
) -> Result<Response<Body>, GatewayError> {
    let (parts, body) = request.into_parts();
    let path = parts.uri.path();
    let route = {
        let table = state.routes.read().await;
        table.find(path, &parts.method).cloned().ok_or(GatewayError::RouteNotFound)?
    };
    validate(&route, &parts.headers)?;

    if parts.headers.get(http::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok()).and_then(|v| v.parse::<usize>().ok())
        .is_some_and(|v| v > state.settings.max_request_body_bytes) {
        return Err(GatewayError::PayloadTooLarge);
    }
    let body = to_bytes(body, state.settings.max_request_body_bytes).await
        .map_err(|_| GatewayError::PayloadTooLarge)?.to_vec();
    let path_and_query = parts.uri.path_and_query().map(|v| v.as_str()).unwrap_or(path);
    let rewritten = route.rewrite(path_and_query);
    let url = format!("{}{}", route.upstream.trim_end_matches('/'), rewritten);
    let cache_key = cache_key(&route, &parts.method, &url, &parts.headers);

    if route.cacheable(&parts.method) {
        if let Some(value) = state.cache.get(&cache_key).await {
            metrics::counter!("gateway_cache_hits_total", "route" => route.id.clone()).increment(1);
            return Ok(build_response(value, true));
        }
        metrics::counter!("gateway_cache_misses_total", "route" => route.id.clone()).increment(1);
    }

    let request_id = parts.headers.get("x-request-id").and_then(|v| v.to_str().ok())
        .map(ToOwned::to_owned).unwrap_or_else(|| Uuid::new_v4().to_string());
    let ip = connect.map(|v| v.0.ip().to_string());
    let upstream = state.upstream.execute(
        &route, parts.method.clone(), &url, &parts.headers, body, &request_id, ip.as_deref()
    ).await?;

    let mut headers = upstream.headers;
    for (name, value) in &route.response_headers {
        if let (Ok(name), Ok(value)) = (HeaderName::try_from(name), HeaderValue::try_from(value)) {
            headers.retain(|(existing, _)| existing != &name);
            headers.push((name, value));
        }
    }
    let cached = CachedResponse {
        status: upstream.status.as_u16(),
        headers: headers.iter().filter_map(|(n, v)| v.to_str().ok().map(|v| (n.to_string(), v.to_string()))).collect(),
        body: upstream.body,
    };
    if route.cacheable(&parts.method) && cache_status(upstream.status) && cache_allowed(&cached.headers) {
        state.cache.insert(cache_key, cached.clone()).await;
    }
    metrics::counter!("gateway_requests_total", "route" => route.id.clone()).increment(1);
    Ok(build_response(cached, false))
}

fn validate(route: &GatewayRoute, headers: &HeaderMap) -> Result<(), GatewayError> {
    if matches!(route.authentication, AuthenticationMode::Required) && !headers.contains_key(http::header::AUTHORIZATION) {
        return Err(GatewayError::AuthenticationRequired);
    }
    if route.require_tenant && !headers.contains_key("x-tenant-id") { return Err(GatewayError::TenantRequired); }
    Ok(())
}
fn cache_key(route: &GatewayRoute, method: &http::Method, url: &str, headers: &HeaderMap) -> String {
    let mut key = format!("{}|{}|{}", route.id, method, url);
    for header in &route.cache.vary_headers {
        key.push_str(&format!("|{}={}", header.to_ascii_lowercase(), headers.get(header).and_then(|v| v.to_str().ok()).unwrap_or_default()));
    }
    key
}
fn build_response(value: CachedResponse, hit: bool) -> Response<Body> {
    let mut builder = Response::builder().status(StatusCode::from_u16(value.status).unwrap_or(StatusCode::BAD_GATEWAY))
        .header("x-gateway-cache", if hit { "HIT" } else { "MISS" });
    for (name, value) in value.headers {
        if let (Ok(name), Ok(value)) = (HeaderName::try_from(name), HeaderValue::try_from(value)) { builder = builder.header(name, value); }
    }
    builder.body(Body::from(value.body)).unwrap_or_else(|_| Response::new(Body::empty()))
}
fn cache_status(status: StatusCode) -> bool { status.is_success() || matches!(status, StatusCode::NOT_FOUND | StatusCode::GONE) }
fn cache_allowed(headers: &[(String, String)]) -> bool {
    !headers.iter().any(|(n, v)| n.eq_ignore_ascii_case("cache-control") && {
        let v = v.to_ascii_lowercase(); v.contains("private") || v.contains("no-store")
    })
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/presentation/routes.rs"
use crate::{application::proxy::proxy, domain::route::RouteTable, error::{locale, GatewayError}, state::AppState};
use axum::{body::Body, extract::State, http::{HeaderMap, Response, StatusCode}, response::IntoResponse, routing::{delete, get, post}, Json, Router};
use std::path::Path;
use tower::ServiceBuilder;
use tower_http::{catch_panic::CatchPanicLayer, compression::CompressionLayer, request_id::{MakeRequestUuid, PropagateRequestIdLayer, SetRequestIdLayer}, trace::TraceLayer};

pub fn router(state: AppState) -> Router {
    let request_id = http::header::HeaderName::from_static("x-request-id");
    Router::new()
        .route("/health", get(health))
        .route("/ready", get(ready))
        .route("/metrics", get(metrics))
        .route("/gateway/routes", get(list_routes).post(reload_routes))
        .route("/gateway/cache", delete(clear_cache))
        .fallback(proxy)
        .layer(ServiceBuilder::new()
            .layer(SetRequestIdLayer::new(request_id.clone(), MakeRequestUuid))
            .layer(PropagateRequestIdLayer::new(request_id))
            .layer(TraceLayer::new_for_http())
            .layer(CompressionLayer::new())
            .layer(CatchPanicLayer::new()))
        .with_state(state)
}

async fn health() -> impl IntoResponse { Json(serde_json::json!({"status":"UP","service":"gateway-service","port":9595})) }
async fn ready(State(state): State<AppState>) -> impl IntoResponse {
    Json(serde_json::json!({"status":"READY","routeCount":state.routes.read().await.routes.len()}))
}
async fn metrics() -> impl IntoResponse { "# Prometheus recorder installed\n" }

async fn list_routes(State(state): State<AppState>, headers: HeaderMap) -> Response<Body> {
    let lang = locale(&headers);
    if let Err(error) = admin(&state, &headers) { return error.response(lang); }
    let table = state.routes.read().await;
    Json(serde_json::json!({"data":table.routes,"meta":{"total":table.routes.len(),"page":1,"limit":table.routes.len()},"errors":[]})).into_response()
}
async fn reload_routes(State(state): State<AppState>, headers: HeaderMap) -> Response<Body> {
    let lang = locale(&headers);
    if let Err(error) = admin(&state, &headers) { return error.response(lang); }
    match load_route_table(&state.settings.routes_config_path).await {
        Ok(table) => {
            let count = table.routes.len();
            *state.routes.write().await = table;
            state.cache.invalidate_all();
            Json(serde_json::json!({"data":{"reloaded":true,"routeCount":count},"meta":{"total":1,"page":1,"limit":1},"errors":[]})).into_response()
        }
        Err(error) => error.response(lang),
    }
}
async fn clear_cache(State(state): State<AppState>, headers: HeaderMap) -> Response<Body> {
    let lang = locale(&headers);
    if let Err(error) = admin(&state, &headers) { return error.response(lang); }
    state.cache.invalidate_all();
    StatusCode::NO_CONTENT.into_response()
}
fn admin(state: &AppState, headers: &HeaderMap) -> Result<(), GatewayError> {
    if headers.get("x-gateway-admin-key").and_then(|v| v.to_str().ok()) == Some(state.settings.admin_api_key.as_str()) { Ok(()) }
    else { Err(GatewayError::AuthenticationRequired) }
}
pub async fn load_route_table(path: &Path) -> Result<RouteTable, GatewayError> {
    let source = tokio::fs::read_to_string(path).await.map_err(|e| GatewayError::InvalidConfiguration(e.to_string()))?;
    let mut table: RouteTable = serde_yaml::from_str(&source).map_err(|e| GatewayError::InvalidConfiguration(e.to_string()))?;
    table.validate().map_err(GatewayError::InvalidConfiguration)?;
    Ok(table)
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/main.rs"
use axum::Router;
use clap::Parser;
use gateway_service::{
    config::Settings, infrastructure::upstream::UpstreamClient,
    middleware::rate_limit::ClientRateLimitLayer,
    presentation::routes::{load_route_table, router}, state::AppState,
};
use metrics_exporter_prometheus::PrometheusBuilder;
use moka::future::Cache;
use std::{net::{SocketAddr}, sync::Arc};
use tokio::sync::RwLock;
use tower::timeout::TimeoutLayer;
use tracing::info;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt().json().with_env_filter(EnvFilter::from_default_env()).init();
    let settings = Settings::parse();
    let _recorder = PrometheusBuilder::new().install_recorder()?;
    let state = AppState {
        settings: settings.clone(),
        routes: Arc::new(RwLock::new(load_route_table(&settings.routes_config_path).await?)),
        upstream: UpstreamClient::new(settings.clone())?,
        cache: Cache::builder().max_capacity(settings.cache_max_entries).time_to_live(settings.cache_ttl()).build(),
    };
    let app: Router = router(state)
        .layer(TimeoutLayer::new(settings.request_timeout()))
        .layer(ClientRateLimitLayer::new(settings.rate_limit_requests, settings.rate_window(), settings.trust_x_forwarded_for));
    let address: SocketAddr = format!("{}:{}", settings.host, settings.port).parse()?;
    let listener = tokio::net::TcpListener::bind(address).await?;
    info!(%address, "gateway-service listening");
    axum::serve(listener, app.into_make_service_with_connect_info::<SocketAddr>()).await?;
    Ok(())
}
EOF

cat <<'EOF' > "$SERVICE_DIR/config/routes.yaml"
routes:
  - id: iam
    pathPrefix: /auth
    upstream: http://iam-service:9191
    stripPrefix: false
    upstreamPathPrefix: ""
    allowedMethods: [GET, POST, PUT, DELETE, OPTIONS]
    authentication: OPTIONAL
    requireTenant: false
    cache: { enabled: false }
    retry: { methods: [GET, HEAD, OPTIONS], maxAttempts: 3 }
    requestHeaders: { x-pecai-gateway: gateway-service }
    responseHeaders: { x-content-type-options: nosniff }
    removeRequestHeaders: []

  - id: catalog
    pathPrefix: /api/catalog
    upstream: http://catalog-service:10050
    stripPrefix: true
    upstreamPathPrefix: /catalog
    allowedMethods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
    authentication: OPTIONAL
    requireTenant: true
    cache:
      enabled: true
      methods: [GET, HEAD]
      ttlSeconds: 60
      varyHeaders: [accept, accept-language, x-tenant-id, authorization]
    retry: { methods: [GET, HEAD, OPTIONS, PUT, DELETE], maxAttempts: 3 }
    requestHeaders: { x-pecai-gateway: gateway-service }
    responseHeaders: { x-content-type-options: nosniff }
    removeRequestHeaders: []

  - id: pricing
    pathPrefix: /api/pricing
    upstream: http://pricing-promotion-service:10070
    stripPrefix: true
    upstreamPathPrefix: /pricing
    allowedMethods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
    authentication: OPTIONAL
    requireTenant: true
    cache:
      enabled: true
      methods: [GET, HEAD]
      ttlSeconds: 30
      varyHeaders: [accept-language, x-tenant-id, authorization]
    retry: { methods: [GET, HEAD, OPTIONS], maxAttempts: 3 }
    requestHeaders: { x-pecai-gateway: gateway-service }
    responseHeaders: { x-content-type-options: nosniff }
    removeRequestHeaders: []

  - id: warehouse
    pathPrefix: /api/warehouse
    upstream: http://warehouse-service:10060
    stripPrefix: true
    upstreamPathPrefix: /warehouse
    allowedMethods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
    authentication: REQUIRED
    requireTenant: true
    cache: { enabled: false }
    retry: { methods: [GET, HEAD, OPTIONS], maxAttempts: 3 }
    requestHeaders: { x-pecai-gateway: gateway-service }
    responseHeaders: { x-content-type-options: nosniff }
    removeRequestHeaders: []

  - id: orders
    pathPrefix: /api/orders
    upstream: http://order-service:10010
    stripPrefix: true
    upstreamPathPrefix: /orders
    allowedMethods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
    authentication: REQUIRED
    requireTenant: true
    cache: { enabled: false }
    retry: { methods: [GET, HEAD, OPTIONS], maxAttempts: 3 }
    requestHeaders: { x-pecai-gateway: gateway-service }
    responseHeaders: { x-content-type-options: nosniff }
    removeRequestHeaders: []
EOF

cat <<'EOF' > "$SERVICE_DIR/i18n/pt-BR.yml"
errors:
  route_not_found: "Nenhuma rota foi encontrada para a requisição"
  method_not_allowed: "O método HTTP não é permitido para esta rota"
  authentication_required: "Autenticação obrigatória"
  tenant_required: "O cabeçalho X-Tenant-ID é obrigatório"
  payload_too_large: "O corpo da requisição excede o limite permitido"
  circuit_open: "O serviço de destino está temporariamente indisponível"
  upstream_timeout: "O serviço de destino excedeu o tempo limite"
  upstream_unavailable: "Não foi possível acessar o serviço de destino"
  internal: "Erro interno do gateway"
EOF
cat <<'EOF' > "$SERVICE_DIR/i18n/en.yml"
errors:
  route_not_found: "No route was found for the request"
  method_not_allowed: "The HTTP method is not allowed for this route"
  authentication_required: "Authentication is required"
  tenant_required: "The X-Tenant-ID header is required"
  payload_too_large: "The request body exceeds the allowed limit"
  circuit_open: "The destination service is temporarily unavailable"
  upstream_timeout: "The destination service exceeded its timeout"
  upstream_unavailable: "The destination service could not be reached"
  internal: "Internal gateway error"
EOF
cat <<'EOF' > "$SERVICE_DIR/i18n/es-MX.yml"
errors:
  route_not_found: "No se encontró una ruta para la solicitud"
  method_not_allowed: "El método HTTP no está permitido para esta ruta"
  authentication_required: "La autenticación es obligatoria"
  tenant_required: "El encabezado X-Tenant-ID es obligatorio"
  payload_too_large: "El cuerpo de la solicitud supera el límite permitido"
  circuit_open: "El servicio de destino no está disponible temporalmente"
  upstream_timeout: "El servicio de destino excedió el tiempo de espera"
  upstream_unavailable: "No se pudo acceder al servicio de destino"
  internal: "Error interno del gateway"
EOF
cp "$SERVICE_DIR/i18n/pt-BR.yml" "$I18N_DIR/pt-BR.yml"
cp "$SERVICE_DIR/i18n/en.yml" "$I18N_DIR/en.yml"
cp "$SERVICE_DIR/i18n/es-MX.yml" "$I18N_DIR/es-MX.yml"

cat <<'EOF' > "$SERVICE_DIR/openapi/openapi.yaml"
openapi: 3.1.0
info:
  title: Peç.ai Gateway Service API
  version: 1.0.0
  description: HTTP entry point, reverse proxy, filtering, transformation, rate limiting and Moka caching.
servers:
  - url: http://localhost:9595
paths:
  /health:
    get:
      operationId: gatewayHealth
      responses:
        '200': { description: Gateway liveness }
  /ready:
    get:
      operationId: gatewayReadiness
      responses:
        '200': { description: Gateway readiness }
  /metrics:
    get:
      operationId: gatewayMetrics
      responses:
        '200': { description: Prometheus metrics }
  /gateway/routes:
    get:
      operationId: listGatewayRoutes
      parameters: [ { $ref: '#/components/parameters/AdminKey' } ]
      responses:
        '200': { description: Configured gateway routes }
    post:
      operationId: reloadGatewayRoutes
      parameters: [ { $ref: '#/components/parameters/AdminKey' } ]
      responses:
        '200': { description: Route table reloaded }
  /gateway/cache:
    delete:
      operationId: clearGatewayCache
      parameters: [ { $ref: '#/components/parameters/AdminKey' } ]
      responses:
        '204': { description: Cache cleared }
  /{proxyPath}:
    parameters:
      - name: proxyPath
        in: path
        required: true
        schema: { type: string }
    get:
      operationId: proxyGet
      responses:
        '200': { description: Proxied response }
        '502': { description: Upstream unavailable }
        '504': { description: Upstream timeout }
    post:
      operationId: proxyPost
      responses:
        '200': { description: Proxied response }
    put:
      operationId: proxyPut
      responses:
        '200': { description: Proxied response }
    patch:
      operationId: proxyPatch
      responses:
        '200': { description: Proxied response }
    delete:
      operationId: proxyDelete
      responses:
        '200': { description: Proxied response }
components:
  parameters:
    AdminKey:
      name: X-Gateway-Admin-Key
      in: header
      required: true
      schema: { type: string }
EOF
cp "$SERVICE_DIR/openapi/openapi.yaml" "$OPENAPI_DIR/gateway-service.openapi.yaml"

cat <<'EOF' > "$SERVICE_DIR/tests/route_table.rs"
use gateway_service::domain::route::{AuthenticationMode, CachePolicy, GatewayRoute, RetryPolicy, RouteTable};
use http::Method;
use std::collections::BTreeMap;

fn route(id: &str, prefix: &str) -> GatewayRoute {
    GatewayRoute {
        id: id.into(), path_prefix: prefix.into(), upstream: "http://service:8080".into(),
        strip_prefix: true, upstream_path_prefix: "/api".into(), allowed_methods: vec!["GET".into()],
        authentication: AuthenticationMode::Required, require_tenant: true,
        cache: CachePolicy::default(), retry: RetryPolicy::default(),
        request_headers: BTreeMap::new(), response_headers: BTreeMap::new(), remove_request_headers: vec![],
    }
}

#[test]
fn selects_longest_prefix() {
    let mut table = RouteTable { routes: vec![route("api", "/api"), route("catalog", "/api/catalog")] };
    table.validate().unwrap();
    assert_eq!(table.find("/api/catalog/products", &Method::GET).unwrap().id, "catalog");
    assert!(table.find("/apix", &Method::GET).is_none());
}

#[test]
fn rewrites_path_and_query() {
    assert_eq!(route("catalog", "/api/catalog").rewrite("/api/catalog/products?page=2"), "/api/products?page=2");
}
EOF

cat <<'EOF' > "$SERVICE_DIR/Containerfile"
FROM docker.io/library/rust:1.86-bookworm AS builder
WORKDIR /build
RUN apt-get update \
 && apt-get install -y --no-install-recommends musl-tools pkg-config libssl-dev \
 && rustup target add x86_64-unknown-linux-musl \
 && rm -rf /var/lib/apt/lists/*
COPY . .
RUN cargo build --release --target x86_64-unknown-linux-musl

FROM docker.io/library/alpine:3.21
RUN apk add --no-cache ca-certificates \
 && addgroup -S pecai \
 && adduser -S -G pecai pecai
COPY --from=builder /build/target/x86_64-unknown-linux-musl/release/gateway-service /usr/local/bin/gateway-service
COPY config /etc/pecai/gateway
USER pecai
EXPOSE 9595
ENTRYPOINT ["/usr/local/bin/gateway-service"]
EOF

cat <<'EOF' > "$SERVICE_DIR/README.md"
# gateway-service

Rust/Axum entry point for Peç.ai on port `9595`.

## Responsibilities

- Route matching from `config/routes.yaml`
- Reqwest reverse proxy
- Prefix rewriting and header transformations
- Authentication/tenant-presence filters
- Client-keyed Tower rate limiting
- Timeouts, idempotent retries and per-route circuit breakers
- Moka response caching without Redis
- `pt-BR`, `en` and `es-MX` messages
- Runtime route reload and cache invalidation

## Administrative endpoints

- `GET /gateway/routes`
- `POST /gateway/routes`
- `DELETE /gateway/cache`

They require `X-Gateway-Admin-Key`.

## Rate-limit dependency decision

The package named `tower-rate-limit` is an empty reserved crate. The service uses
Tower's maintained `Layer`/`Service` interfaces and a client-keyed rate-limit
layer implemented in `src/middleware/rate_limit.rs`.
EOF

cat <<'EOF' > "$DEPLOY_DIR/configmap.yaml"
apiVersion: v1
kind: ConfigMap
metadata:
  name: gateway-service
  namespace: pecai
data:
  SERVICE_HOST: "0.0.0.0"
  SERVICE_PORT: "9595"
  ROUTES_CONFIG_PATH: "/etc/pecai/gateway/routes.yaml"
  REQUEST_TIMEOUT_SECONDS: "30"
  UPSTREAM_CONNECT_TIMEOUT_SECONDS: "3"
  UPSTREAM_TIMEOUT_SECONDS: "20"
  UPSTREAM_MAX_RETRIES: "3"
  UPSTREAM_RETRY_BASE_DELAY_MS: "150"
  CIRCUIT_FAILURE_THRESHOLD: "5"
  CIRCUIT_OPEN_SECONDS: "30"
  RATE_LIMIT_REQUESTS: "120"
  RATE_LIMIT_WINDOW_SECONDS: "60"
  CACHE_MAX_ENTRIES: "10000"
  CACHE_TTL_SECONDS: "30"
  MAX_REQUEST_BODY_BYTES: "10485760"
  TRUST_X_FORWARDED_FOR: "false"
  RUST_LOG: "gateway_service=info,tower_http=info"
  routes.yaml: |
    routes:
      - id: iam
        pathPrefix: /auth
        upstream: http://iam-service:9191
        stripPrefix: false
        upstreamPathPrefix: ""
        allowedMethods: [GET, POST, PUT, DELETE, OPTIONS]
        authentication: OPTIONAL
        requireTenant: false
        cache: { enabled: false }
        retry: { methods: [GET, HEAD, OPTIONS], maxAttempts: 3 }
        requestHeaders: { x-pecai-gateway: gateway-service }
        responseHeaders: { x-content-type-options: nosniff }
        removeRequestHeaders: []
      - id: catalog
        pathPrefix: /api/catalog
        upstream: http://catalog-service:10050
        stripPrefix: true
        upstreamPathPrefix: /catalog
        allowedMethods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
        authentication: OPTIONAL
        requireTenant: true
        cache:
          enabled: true
          methods: [GET, HEAD]
          ttlSeconds: 60
          varyHeaders: [accept, accept-language, x-tenant-id, authorization]
        retry: { methods: [GET, HEAD, OPTIONS, PUT, DELETE], maxAttempts: 3 }
        requestHeaders: { x-pecai-gateway: gateway-service }
        responseHeaders: { x-content-type-options: nosniff }
        removeRequestHeaders: []
      - id: pricing
        pathPrefix: /api/pricing
        upstream: http://pricing-promotion-service:10070
        stripPrefix: true
        upstreamPathPrefix: /pricing
        allowedMethods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
        authentication: OPTIONAL
        requireTenant: true
        cache: { enabled: true, methods: [GET, HEAD], ttlSeconds: 30, varyHeaders: [accept-language, x-tenant-id, authorization] }
        retry: { methods: [GET, HEAD, OPTIONS], maxAttempts: 3 }
        requestHeaders: { x-pecai-gateway: gateway-service }
        responseHeaders: { x-content-type-options: nosniff }
        removeRequestHeaders: []
      - id: warehouse
        pathPrefix: /api/warehouse
        upstream: http://warehouse-service:10060
        stripPrefix: true
        upstreamPathPrefix: /warehouse
        allowedMethods: [GET, POST, PUT, PATCH, DELETE, OPTIONS]
        authentication: REQUIRED
        requireTenant: true
        cache: { enabled: false }
        retry: { methods: [GET, HEAD, OPTIONS], maxAttempts: 3 }
        requestHeaders: { x-pecai-gateway: gateway-service }
        responseHeaders: { x-content-type-options: nosniff }
        removeRequestHeaders: []
EOF

cat <<'EOF' > "$DEPLOY_DIR/secret.yaml"
apiVersion: v1
kind: Secret
metadata:
  name: gateway-service
  namespace: pecai
type: Opaque
stringData:
  ADMIN_API_KEY: REPLACE_WITH_A_LONG_RANDOM_VALUE
EOF

cat <<'EOF' > "$DEPLOY_DIR/service.yaml"
apiVersion: v1
kind: Service
metadata:
  name: gateway-service
  namespace: pecai
spec:
  selector:
    app.kubernetes.io/name: gateway-service
  ports:
    - name: http
      port: 9595
      targetPort: 9595
EOF

cat <<'EOF' > "$DEPLOY_DIR/deployment.yaml"
apiVersion: apps/v1
kind: Deployment
metadata:
  name: gateway-service
  namespace: pecai
  labels:
    app.kubernetes.io/name: gateway-service
    app.kubernetes.io/part-of: pecai
spec:
  replicas: 2
  selector:
    matchLabels:
      app.kubernetes.io/name: gateway-service
  template:
    metadata:
      labels:
        app.kubernetes.io/name: gateway-service
        app.kubernetes.io/part-of: pecai
    spec:
      enableServiceLinks: false
      containers:
        - name: gateway-service
          image: localhost/pecai/gateway-service:latest
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 9595
          envFrom:
            - configMapRef: { name: gateway-service }
            - secretRef: { name: gateway-service }
          volumeMounts:
            - name: routes
              mountPath: /etc/pecai/gateway/routes.yaml
              subPath: routes.yaml
              readOnly: true
          readinessProbe:
            httpGet: { path: /ready, port: http }
            initialDelaySeconds: 3
            periodSeconds: 10
          livenessProbe:
            httpGet: { path: /health, port: http }
            initialDelaySeconds: 10
            periodSeconds: 20
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits: { cpu: "1", memory: 512Mi }
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            runAsNonRoot: true
      volumes:
        - name: routes
          configMap:
            name: gateway-service
            items:
              - key: routes.yaml
                path: routes.yaml
EOF

cat <<'EOF' > "$DEPLOY_DIR/kustomization.yaml"
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: pecai
resources:
  - configmap.yaml
  - secret.yaml
  - deployment.yaml
  - service.yaml
EOF

cat <<'EOF' > "$PODMAN_DIR/run-local.sh"
#!/usr/bin/env bash
set -Eeuo pipefail
POD_NAME="gateway-service"
NETWORK_NAME="pecai"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PEC_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
ROUTES="$PEC_ROOT/backend/gateway-service/config/routes.yaml"
podman network exists "$NETWORK_NAME" || podman network create "$NETWORK_NAME"
podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" --network "$NETWORK_NAME" -p 9595:9595
podman run -d --pod "$POD_NAME" --name gateway-service \
  -e SERVICE_PORT=9595 \
  -e ROUTES_CONFIG_PATH=/etc/pecai/gateway/routes.yaml \
  -e ADMIN_API_KEY="${ADMIN_API_KEY:-admin}" \
  -e RUST_LOG=gateway_service=info,tower_http=info \
  -v "$ROUTES:/etc/pecai/gateway/routes.yaml:ro,Z" \
  localhost/pecai/gateway-service:latest
EOF
chmod +x "$PODMAN_DIR/run-local.sh"

cat <<EOF > "$PEC_ROOT/README.gateway-service-rebuild.md"
# gateway-service rebuild

Generated at: $(date -Iseconds)

Canonical location: \
\
\`pecai/backend/gateway-service\`
EOF

echo "Generated gateway-service under: $SERVICE_DIR"
echo "OpenAPI: $OPENAPI_DIR/gateway-service.openapi.yaml"
echo "Kubernetes manifests: $DEPLOY_DIR"
