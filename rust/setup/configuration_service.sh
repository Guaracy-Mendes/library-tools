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
SERVICE_NAME="configuration-service"
SERVICE_DIR="$PEC_ROOT/backend/$SERVICE_NAME"
DEPLOY_DIR="$PEC_ROOT/deploy/k8s/$SERVICE_NAME"
PODMAN_DIR="$PEC_ROOT/deploy/podman/$SERVICE_NAME"
SHARED_OPENAPI_DIR="$PEC_ROOT/shared/contracts/openapi"
SHARED_I18N_DIR="$PEC_ROOT/shared/i18n/$SERVICE_NAME"
TIMESTAMP="$(date +%Y%m%d%H%M%S)"

backup_if_exists() {
  local path="$1"
  if [[ -e "$path" ]]; then
    mv "$path" "${path}.bak.configuration-service-${TIMESTAMP}"
  fi
}

mkdir -p \
  "$SERVICE_DIR/src/domain" \
  "$SERVICE_DIR/src/application" \
  "$SERVICE_DIR/src/infrastructure/persistence" \
  "$SERVICE_DIR/src/infrastructure/kubernetes" \
  "$SERVICE_DIR/src/presentation" \
  "$SERVICE_DIR/migrations" \
  "$SERVICE_DIR/i18n" \
  "$SERVICE_DIR/openapi" \
  "$SERVICE_DIR/tests/unit" \
  "$SERVICE_DIR/tests/integration" \
  "$DEPLOY_DIR" \
  "$PODMAN_DIR" \
  "$SHARED_OPENAPI_DIR" \
  "$SHARED_I18N_DIR"

for path in \
  "$SERVICE_DIR/Cargo.toml" \
  "$SERVICE_DIR/src/main.rs" \
  "$SERVICE_DIR/src/lib.rs" \
  "$SERVICE_DIR/src/config.rs" \
  "$SERVICE_DIR/src/state.rs" \
  "$SERVICE_DIR/src/error.rs" \
  "$SERVICE_DIR/src/domain/configuration_property.rs" \
  "$SERVICE_DIR/src/application/service.rs" \
  "$SERVICE_DIR/src/infrastructure/persistence/repository.rs" \
  "$SERVICE_DIR/src/infrastructure/kubernetes/synchronizer.rs" \
  "$SERVICE_DIR/src/presentation/routes.rs" \
  "$SERVICE_DIR/migrations/0001_configuration_schema.sql" \
  "$SERVICE_DIR/openapi/openapi.yaml" \
  "$SERVICE_DIR/Containerfile" \
  "$DEPLOY_DIR/deployment.yaml" \
  "$DEPLOY_DIR/service.yaml" \
  "$DEPLOY_DIR/configmap.yaml" \
  "$DEPLOY_DIR/secret.yaml" \
  "$DEPLOY_DIR/serviceaccount.yaml" \
  "$DEPLOY_DIR/rbac.yaml" \
  "$DEPLOY_DIR/kustomization.yaml" \
  "$PODMAN_DIR/run-local.sh"
do
  backup_if_exists "$path"
done

cat <<'EOF' > "$SERVICE_DIR/Cargo.toml"
[package]
name = "configuration-service"
version = "0.1.0"
edition = "2021"

[lib]
name = "configuration_service"
path = "src/lib.rs"

[[bin]]
name = "configuration-service"
path = "src/main.rs"

[dependencies]
aes-gcm = "0.10"
anyhow = "1"
async-trait = "0.1"
axum = { version = "0.8", features = ["macros"] }
base64 = "0.22"
chrono = { version = "0.4", features = ["serde"] }
clap = { version = "4", features = ["derive", "env"] }
jsonwebtoken = "9"
kube = { version = "1", features = ["client", "runtime", "rustls"] }
k8s-openapi = { version = "0.25", features = ["v1_32"] }
metrics = "0.24"
metrics-exporter-prometheus = "0.17"
moka = { version = "0.12", features = ["future"] }
rand = "0.9"
reqwest = { version = "0.12", default-features = false, features = ["json", "rustls"] }
rust-i18n = "3"
serde = { version = "1", features = ["derive"] }
serde_json = "1"
sqlx = { version = "0.8", features = ["runtime-tokio-rustls", "postgres", "uuid", "chrono", "json", "migrate"] }
thiserror = "2"
tokio = { version = "1", features = ["full"] }
tower = { version = "0.5", features = ["timeout", "limit", "util"] }
tower-http = { version = "0.6", features = ["cors", "trace", "request-id", "compression-gzip"] }
tracing = "0.1"
tracing-subscriber = { version = "0.3", features = ["env-filter", "json"] }
uuid = { version = "1", features = ["v4", "serde"] }

[dev-dependencies]
mockall = "0.13"
testcontainers = "0.25"
tower = { version = "0.5", features = ["util"] }
EOF

cat <<'EOF' > "$SERVICE_DIR/src/lib.rs"
pub mod application;
pub mod config;
pub mod domain;
pub mod error;
pub mod infrastructure;
pub mod presentation;
pub mod state;

rust-i18n::i18n!("i18n", fallback = "pt-BR");
EOF

cat <<'EOF' > "$SERVICE_DIR/src/domain/mod.rs"
pub mod configuration_property;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/application/mod.rs"
pub mod service;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/mod.rs"
pub mod kubernetes;
pub mod persistence;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/persistence/mod.rs"
pub mod repository;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/kubernetes/mod.rs"
pub mod synchronizer;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/presentation/mod.rs"
pub mod routes;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/config.rs"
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
EOF

cat <<'EOF' > "$SERVICE_DIR/src/error.rs"
use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use serde::Serialize;

#[derive(Debug, thiserror::Error)]
pub enum AppError {
    #[error("unauthorized")]
    Unauthorized,
    #[error("forbidden")]
    Forbidden,
    #[error("tenant not resolved")]
    TenantNotResolved,
    #[error("configuration not found")]
    NotFound,
    #[error("conflict: {0}")]
    Conflict(String),
    #[error("validation error: {0}")]
    Validation(String),
    #[error("database error: {0}")]
    Database(#[from] sqlx::Error),
    #[error("kubernetes synchronization error: {0}")]
    Kubernetes(String),
    #[error("internal error: {0}")]
    Internal(String),
}

#[derive(Serialize)]
struct ErrorBody {
    status_code: u16,
    error: String,
    message: String,
    details: Vec<String>,
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let (status, error) = match &self {
            Self::Unauthorized => (StatusCode::UNAUTHORIZED, "Unauthorized"),
            Self::Forbidden => (StatusCode::FORBIDDEN, "Forbidden"),
            Self::TenantNotResolved => (StatusCode::BAD_REQUEST, "TenantResolutionFailed"),
            Self::NotFound => (StatusCode::NOT_FOUND, "ConfigurationNotFound"),
            Self::Conflict(_) => (StatusCode::CONFLICT, "Conflict"),
            Self::Validation(_) => (StatusCode::UNPROCESSABLE_ENTITY, "ValidationError"),
            Self::Database(_) | Self::Kubernetes(_) | Self::Internal(_) => {
                (StatusCode::INTERNAL_SERVER_ERROR, "InternalServerError")
            }
        };

        (
            status,
            Json(ErrorBody {
                status_code: status.as_u16(),
                error: error.to_string(),
                message: self.to_string(),
                details: Vec::new(),
            }),
        )
            .into_response()
    }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/domain/configuration_property.rs"
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize, sqlx::FromRow)]
pub struct ConfigurationProperty {
    pub id: Uuid,
    pub tenant_id: Uuid,
    pub key: String,
    pub encrypted_value: String,
    pub encryption_key_id: String,
    pub storage_target: StorageTarget,
    pub content_type: String,
    pub version: i64,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
    pub created_by: Uuid,
    pub updated_by: Uuid,
    pub deleted_by: Option<Uuid>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "configuration_data.storage_target", rename_all = "UPPERCASE")]
#[serde(rename_all = "UPPERCASE")]
pub enum StorageTarget {
    ConfigMap,
    Secret,
}

impl ConfigurationProperty {
    pub fn soft_delete(&mut self, actor_id: Uuid) {
        let now = Utc::now();
        self.deleted_at = Some(now);
        self.deleted_by = Some(actor_id);
        self.updated_at = now;
        self.updated_by = actor_id;
        self.version += 1;
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateConfigurationRequest {
    pub key: String,
    pub encrypted_value: String,
    pub encryption_key_id: String,
    pub storage_target: StorageTarget,
    #[serde(default = "default_content_type")]
    pub content_type: String,
}

fn default_content_type() -> String {
    "application/octet-stream".to_string()
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfigurationResponse {
    pub id: Uuid,
    pub tenant_id: Uuid,
    pub key: String,
    pub encrypted_value: String,
    pub encryption_key_id: String,
    pub storage_target: StorageTarget,
    pub content_type: String,
    pub version: i64,
    pub updated_at: DateTime<Utc>,
}

impl From<ConfigurationProperty> for ConfigurationResponse {
    fn from(value: ConfigurationProperty) -> Self {
        Self {
            id: value.id,
            tenant_id: value.tenant_id,
            key: value.key,
            encrypted_value: value.encrypted_value,
            encryption_key_id: value.encryption_key_id,
            storage_target: value.storage_target,
            content_type: value.content_type,
            version: value.version,
            updated_at: value.updated_at,
        }
    }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/persistence/repository.rs"
use crate::{
    domain::configuration_property::{ConfigurationProperty, CreateConfigurationRequest},
    error::AppError,
};
use sqlx::PgPool;
use uuid::Uuid;

#[derive(Clone)]
pub struct ConfigurationRepository {
    pool: PgPool,
}

impl ConfigurationRepository {
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    pub async fn set_tenant_context(&self, tenant_id: Uuid) -> Result<(), AppError> {
        sqlx::query("SELECT set_config('app.current_tenant_id', $1, true)")
            .bind(tenant_id.to_string())
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn find_active(
        &self,
        tenant_id: Uuid,
        key: &str,
    ) -> Result<Option<ConfigurationProperty>, AppError> {
        self.set_tenant_context(tenant_id).await?;
        let result = sqlx::query_as::<_, ConfigurationProperty>(
            r#"
            SELECT id, tenant_id, key, encrypted_value, encryption_key_id,
                   storage_target, content_type, version,
                   created_at, updated_at, deleted_at,
                   created_by, updated_by, deleted_by
              FROM configuration_data.configuration_properties
             WHERE tenant_id = $1
               AND key = $2
               AND deleted_at IS NULL
            "#,
        )
        .bind(tenant_id)
        .bind(key)
        .fetch_optional(&self.pool)
        .await?;

        Ok(result)
    }

    pub async fn upsert(
        &self,
        tenant_id: Uuid,
        actor_id: Uuid,
        request: &CreateConfigurationRequest,
    ) -> Result<ConfigurationProperty, AppError> {
        self.set_tenant_context(tenant_id).await?;
        let value = sqlx::query_as::<_, ConfigurationProperty>(
            r#"
            INSERT INTO configuration_data.configuration_properties (
                id, tenant_id, key, encrypted_value, encryption_key_id,
                storage_target, content_type, version,
                created_at, updated_at, created_by, updated_by
            )
            VALUES (
                gen_random_uuid(), $1, $2, $3, $4, $5, $6, 1,
                now(), now(), $7, $7
            )
            ON CONFLICT (tenant_id, key) WHERE deleted_at IS NULL
            DO UPDATE SET
                encrypted_value = EXCLUDED.encrypted_value,
                encryption_key_id = EXCLUDED.encryption_key_id,
                storage_target = EXCLUDED.storage_target,
                content_type = EXCLUDED.content_type,
                version = configuration_data.configuration_properties.version + 1,
                updated_at = now(),
                updated_by = EXCLUDED.updated_by
            RETURNING id, tenant_id, key, encrypted_value, encryption_key_id,
                      storage_target, content_type, version,
                      created_at, updated_at, deleted_at,
                      created_by, updated_by, deleted_by
            "#,
        )
        .bind(tenant_id)
        .bind(&request.key)
        .bind(&request.encrypted_value)
        .bind(&request.encryption_key_id)
        .bind(request.storage_target)
        .bind(&request.content_type)
        .bind(actor_id)
        .fetch_one(&self.pool)
        .await?;

        Ok(value)
    }

    pub async fn soft_delete(
        &self,
        tenant_id: Uuid,
        actor_id: Uuid,
        key: &str,
    ) -> Result<(), AppError> {
        self.set_tenant_context(tenant_id).await?;
        let result = sqlx::query(
            r#"
            UPDATE configuration_data.configuration_properties
               SET deleted_at = now(),
                   deleted_by = $3,
                   updated_at = now(),
                   updated_by = $3,
                   version = version + 1
             WHERE tenant_id = $1
               AND key = $2
               AND deleted_at IS NULL
            "#,
        )
        .bind(tenant_id)
        .bind(key)
        .bind(actor_id)
        .execute(&self.pool)
        .await?;

        if result.rows_affected() == 0 {
            return Err(AppError::NotFound);
        }

        Ok(())
    }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/kubernetes/synchronizer.rs"
use crate::{
    config::Settings,
    domain::configuration_property::{ConfigurationProperty, StorageTarget},
    error::AppError,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use k8s_openapi::{
    api::core::v1::{ConfigMap, Secret},
    ByteString,
};
use kube::{
    api::{Patch, PatchParams},
    Api, Client,
};
use serde_json::json;
use std::{collections::BTreeMap, sync::Arc};
use tokio::{sync::RwLock, time::sleep};
use tracing::{info, warn};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CircuitState {
    Closed,
    Open,
}

#[derive(Clone)]
pub struct KubernetesSynchronizer {
    client: Client,
    settings: Settings,
    circuit_state: Arc<RwLock<CircuitState>>,
    failures: Arc<RwLock<u32>>,
}

impl KubernetesSynchronizer {
    pub fn new(client: Client, settings: Settings) -> Self {
        Self {
            client,
            settings,
            circuit_state: Arc::new(RwLock::new(CircuitState::Closed)),
            failures: Arc::new(RwLock::new(0)),
        }
    }

    pub async fn synchronize(&self, property: &ConfigurationProperty) -> Result<(), AppError> {
        if *self.circuit_state.read().await == CircuitState::Open {
            return Err(AppError::Kubernetes(
                "circuit breaker is open".to_string(),
            ));
        }

        let mut last_error = None;
        for attempt in 1..=self.settings.k8s_sync_max_retries {
            match self.synchronize_once(property).await {
                Ok(()) => {
                    *self.failures.write().await = 0;
                    *self.circuit_state.write().await = CircuitState::Closed;
                    return Ok(());
                }
                Err(error) => {
                    warn!(attempt, error = %error, "kubernetes synchronization failed");
                    last_error = Some(error);
                    sleep(self.settings.retry_delay()).await;
                }
            }
        }

        let mut failures = self.failures.write().await;
        *failures += 1;
        if *failures >= 5 {
            *self.circuit_state.write().await = CircuitState::Open;
        }

        Err(last_error.unwrap_or_else(|| {
            AppError::Kubernetes("unknown synchronization failure".to_string())
        }))
    }

    async fn synchronize_once(
        &self,
        property: &ConfigurationProperty,
    ) -> Result<(), AppError> {
        let name = resource_name(property.tenant_id, &property.key);

        match property.storage_target {
            StorageTarget::ConfigMap => {
                let api: Api<ConfigMap> =
                    Api::namespaced(self.client.clone(), &self.settings.kubernetes_namespace);
                let data = BTreeMap::from([
                    ("encryptedValue".to_string(), property.encrypted_value.clone()),
                    (
                        "encryptionKeyId".to_string(),
                        property.encryption_key_id.clone(),
                    ),
                    ("contentType".to_string(), property.content_type.clone()),
                    ("version".to_string(), property.version.to_string()),
                ]);

                api.patch(
                    &name,
                    &PatchParams::apply("configuration-service").force(),
                    &Patch::Apply(json!({
                        "apiVersion": "v1",
                        "kind": "ConfigMap",
                        "metadata": {
                            "name": name,
                            "labels": {
                                "app.kubernetes.io/managed-by": "configuration-service",
                                "pecai.io/tenant-id": property.tenant_id.to_string()
                            }
                        },
                        "data": data
                    })),
                )
                .await
                .map_err(|e| AppError::Kubernetes(e.to_string()))?;
            }
            StorageTarget::Secret => {
                let api: Api<Secret> =
                    Api::namespaced(self.client.clone(), &self.settings.kubernetes_namespace);
                let encoded = STANDARD.encode(property.encrypted_value.as_bytes());
                let string_data = BTreeMap::from([
                    ("encryptedValue".to_string(), encoded),
                    (
                        "encryptionKeyId".to_string(),
                        property.encryption_key_id.clone(),
                    ),
                    ("contentType".to_string(), property.content_type.clone()),
                    ("version".to_string(), property.version.to_string()),
                ]);

                api.patch(
                    &name,
                    &PatchParams::apply("configuration-service").force(),
                    &Patch::Apply(json!({
                        "apiVersion": "v1",
                        "kind": "Secret",
                        "metadata": {
                            "name": name,
                            "labels": {
                                "app.kubernetes.io/managed-by": "configuration-service",
                                "pecai.io/tenant-id": property.tenant_id.to_string()
                            }
                        },
                        "type": "Opaque",
                        "stringData": string_data
                    })),
                )
                .await
                .map_err(|e| AppError::Kubernetes(e.to_string()))?;
            }
        }

        info!(key = %property.key, tenant_id = %property.tenant_id, "configuration synchronized");
        Ok(())
    }

    pub async fn delete(
        &self,
        tenant_id: uuid::Uuid,
        key: &str,
        target: StorageTarget,
    ) -> Result<(), AppError> {
        let name = resource_name(tenant_id, key);
        match target {
            StorageTarget::ConfigMap => {
                let api: Api<ConfigMap> =
                    Api::namespaced(self.client.clone(), &self.settings.kubernetes_namespace);
                let _ = api.delete(&name, &Default::default()).await;
            }
            StorageTarget::Secret => {
                let api: Api<Secret> =
                    Api::namespaced(self.client.clone(), &self.settings.kubernetes_namespace);
                let _ = api.delete(&name, &Default::default()).await;
            }
        }
        Ok(())
    }
}

fn resource_name(tenant_id: uuid::Uuid, key: &str) -> String {
    let normalized = key
        .to_ascii_lowercase()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect::<String>();
    format!("pecai-{}-{}", tenant_id.simple(), normalized)
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/application/service.rs"
use crate::{
    domain::configuration_property::{
        ConfigurationProperty, ConfigurationResponse, CreateConfigurationRequest,
    },
    error::AppError,
    infrastructure::{
        kubernetes::synchronizer::KubernetesSynchronizer,
        persistence::repository::ConfigurationRepository,
    },
};
use moka::future::Cache;
use std::time::Duration;
use uuid::Uuid;

#[derive(Clone)]
pub struct ConfigurationService {
    repository: ConfigurationRepository,
    kubernetes: KubernetesSynchronizer,
    cache: Cache<String, ConfigurationResponse>,
}

impl ConfigurationService {
    pub fn new(
        repository: ConfigurationRepository,
        kubernetes: KubernetesSynchronizer,
        cache_ttl_seconds: u64,
    ) -> Self {
        Self {
            repository,
            kubernetes,
            cache: Cache::builder()
                .time_to_live(Duration::from_secs(cache_ttl_seconds))
                .max_capacity(10_000)
                .build(),
        }
    }

    fn cache_key(tenant_id: Uuid, key: &str) -> String {
        format!("{tenant_id}:{key}")
    }

    pub async fn get(
        &self,
        tenant_id: Uuid,
        key: &str,
    ) -> Result<ConfigurationResponse, AppError> {
        let cache_key = Self::cache_key(tenant_id, key);
        if let Some(value) = self.cache.get(&cache_key).await {
            return Ok(value);
        }

        let property = self
            .repository
            .find_active(tenant_id, key)
            .await?
            .ok_or(AppError::NotFound)?;

        let response = ConfigurationResponse::from(property);
        self.cache.insert(cache_key, response.clone()).await;
        Ok(response)
    }

    pub async fn create_or_update(
        &self,
        tenant_id: Uuid,
        actor_id: Uuid,
        request: CreateConfigurationRequest,
    ) -> Result<ConfigurationResponse, AppError> {
        validate_request(&request)?;
        let property = self
            .repository
            .upsert(tenant_id, actor_id, &request)
            .await?;

        self.kubernetes.synchronize(&property).await?;
        let response = ConfigurationResponse::from(property);
        self.cache
            .insert(Self::cache_key(tenant_id, &response.key), response.clone())
            .await;
        Ok(response)
    }

    pub async fn delete(
        &self,
        tenant_id: Uuid,
        actor_id: Uuid,
        key: &str,
    ) -> Result<(), AppError> {
        let existing: ConfigurationProperty = self
            .repository
            .find_active(tenant_id, key)
            .await?
            .ok_or(AppError::NotFound)?;

        self.repository
            .soft_delete(tenant_id, actor_id, key)
            .await?;

        self.kubernetes
            .delete(tenant_id, key, existing.storage_target)
            .await?;

        self.cache
            .invalidate(&Self::cache_key(tenant_id, key))
            .await;

        Ok(())
    }
}

fn validate_request(request: &CreateConfigurationRequest) -> Result<(), AppError> {
    if request.key.trim().is_empty() {
        return Err(AppError::Validation("key must not be empty".to_string()));
    }
    if request.encrypted_value.trim().is_empty() {
        return Err(AppError::Validation(
            "encryptedValue must not be empty".to_string(),
        ));
    }
    if request.encryption_key_id.trim().is_empty() {
        return Err(AppError::Validation(
            "encryptionKeyId must not be empty".to_string(),
        ));
    }
    Ok(())
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/state.rs"
use crate::application::service::ConfigurationService;

#[derive(Clone)]
pub struct AppState {
    pub service: ConfigurationService,
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/presentation/routes.rs"
use crate::{
    domain::configuration_property::{ConfigurationResponse, CreateConfigurationRequest},
    error::AppError,
    state::AppState,
};
use axum::{
    extract::{Path, Request, State},
    http::{header::ACCEPT_LANGUAGE, HeaderMap, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
    routing::{delete, get, post},
    Extension, Json, Router,
};
use jsonwebtoken::{decode, Algorithm, DecodingKey, Validation};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use tower::ServiceBuilder;
use tower_http::{request_id::MakeRequestUuid, trace::TraceLayer};
use uuid::Uuid;

#[derive(Debug, Clone)]
pub struct RequestContext {
    pub user_id: Uuid,
    pub tenant_id: Uuid,
    pub roles: HashSet<String>,
    pub locale: String,
}

#[derive(Debug, Deserialize)]
struct Claims {
    sub: String,
    #[serde(rename = "tenantId")]
    tenant_id: Option<String>,
    email: Option<String>,
    #[serde(default)]
    roles: Vec<String>,
    exp: usize,
    iss: String,
    aud: serde_json::Value,
}

#[derive(Debug, Serialize)]
struct DataEnvelope<T> {
    data: T,
    meta: Meta,
    errors: Vec<serde_json::Value>,
}

#[derive(Debug, Serialize)]
struct Meta {
    total: usize,
    page: usize,
    limit: usize,
}

impl<T> DataEnvelope<T> {
    fn one(data: T) -> Self {
        Self {
            data,
            meta: Meta {
                total: 1,
                page: 1,
                limit: 1,
            },
            errors: vec![],
        }
    }
}

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/config", post(create_or_update))
        .route("/config/{key}", get(get_config).delete(delete_config))
        .route("/health", get(health))
        .route("/ready", get(ready))
        .route("/metrics", get(metrics))
        .layer(
            ServiceBuilder::new()
                .set_x_request_id(MakeRequestUuid)
                .layer(TraceLayer::new_for_http()),
        )
        .with_state(state)
}

async fn get_config(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path(key): Path<String>,
) -> Result<Json<DataEnvelope<ConfigurationResponse>>, AppError> {
    authorize(
        &context,
        &[
            "ADMIN",
            "TENANTADMIN",
            "DOCTOR",
            "ASSISTANT",
            "GUARDIAN",
            "RECEPTIONIST",
        ],
    )?;

    let response = state.service.get(context.tenant_id, &key).await?;
    Ok(Json(DataEnvelope::one(response)))
}

async fn create_or_update(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Json(request): Json<CreateConfigurationRequest>,
) -> Result<(StatusCode, Json<DataEnvelope<ConfigurationResponse>>), AppError> {
    authorize(&context, &["ADMIN", "TENANTADMIN"])?;
    let response = state
        .service
        .create_or_update(context.tenant_id, context.user_id, request)
        .await?;
    Ok((StatusCode::CREATED, Json(DataEnvelope::one(response))))
}

async fn delete_config(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path(key): Path<String>,
) -> Result<StatusCode, AppError> {
    authorize(&context, &["ADMIN", "TENANTADMIN"])?;
    state
        .service
        .delete(context.tenant_id, context.user_id, &key)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn health() -> impl IntoResponse {
    Json(serde_json::json!({
        "status": "UP",
        "service": "configuration-service",
        "port": 9393
    }))
}

async fn ready() -> impl IntoResponse {
    Json(serde_json::json!({"status": "READY"}))
}

async fn metrics() -> impl IntoResponse {
    "# metrics are exported through metrics-exporter-prometheus\n"
}

pub async fn authentication_middleware(
    mut request: Request,
    next: Next,
    public_key_pem: String,
    issuer: String,
    audience: String,
    multi_tenant_enabled: bool,
) -> Result<Response, AppError> {
    if matches!(request.uri().path(), "/health" | "/ready" | "/metrics") {
        return Ok(next.run(request).await);
    }

    let token = request
        .headers()
        .get(axum::http::header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .ok_or(AppError::Unauthorized)?;

    let mut validation = Validation::new(Algorithm::RS256);
    validation.set_issuer(&[issuer]);
    validation.set_audience(&[audience]);

    let token_data = decode::<Claims>(
        token,
        &DecodingKey::from_rsa_pem(public_key_pem.as_bytes())
            .map_err(|error| AppError::Internal(error.to_string()))?,
        &validation,
    )
    .map_err(|_| AppError::Unauthorized)?;

    let tenant_id = resolve_tenant_id(
        request.headers(),
        request.uri().host(),
        token_data.claims.tenant_id.as_deref(),
        multi_tenant_enabled,
    )?;

    let locale = resolve_locale(request.headers());
    let context = RequestContext {
        user_id: Uuid::parse_str(&token_data.claims.sub).map_err(|_| AppError::Unauthorized)?,
        tenant_id,
        roles: token_data.claims.roles.into_iter().collect(),
        locale,
    };

    request.extensions_mut().insert(context);
    Ok(next.run(request).await)
}

fn resolve_tenant_id(
    headers: &HeaderMap,
    host: Option<&str>,
    claim_tenant_id: Option<&str>,
    enabled: bool,
) -> Result<Uuid, AppError> {
    if !enabled {
        return claim_tenant_id
            .and_then(|value| Uuid::parse_str(value).ok())
            .ok_or(AppError::TenantNotResolved);
    }

    if let Some(value) = headers
        .get("X-Tenant-ID")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| Uuid::parse_str(value).ok())
    {
        return Ok(value);
    }

    if let Some(value) = claim_tenant_id.and_then(|value| Uuid::parse_str(value).ok()) {
        return Ok(value);
    }

    if let Some(host) = host {
        let first_label = host.split('.').next().unwrap_or_default();
        if let Ok(value) = Uuid::parse_str(first_label) {
            return Ok(value);
        }
    }

    Err(AppError::TenantNotResolved)
}

fn resolve_locale(headers: &HeaderMap) -> String {
    let value = headers
        .get(ACCEPT_LANGUAGE)
        .and_then(|value| value.to_str().ok())
        .unwrap_or("pt-BR")
        .to_ascii_lowercase();

    if value.starts_with("en") {
        "en".to_string()
    } else if value.starts_with("es") {
        "es-MX".to_string()
    } else {
        "pt-BR".to_string()
    }
}

fn authorize(context: &RequestContext, allowed: &[&str]) -> Result<(), AppError> {
    if allowed
        .iter()
        .any(|role| context.roles.contains(*role))
    {
        Ok(())
    } else {
        Err(AppError::Forbidden)
    }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/main.rs"
use axum::{middleware, Router};
use clap::Parser;
use configuration_service::{
    application::service::ConfigurationService,
    config::Settings,
    infrastructure::{
        kubernetes::synchronizer::KubernetesSynchronizer,
        persistence::repository::ConfigurationRepository,
    },
    presentation::routes::{authentication_middleware, router},
    state::AppState,
};
use metrics_exporter_prometheus::PrometheusBuilder;
use sqlx::postgres::PgPoolOptions;
use std::{net::SocketAddr, sync::Arc};
use tower::{limit::RateLimitLayer, timeout::TimeoutLayer};
use tracing::info;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .json()
        .with_env_filter(EnvFilter::from_default_env())
        .init();

    let settings = Settings::parse();

    let _prometheus = PrometheusBuilder::new().install_recorder()?;

    let pool = PgPoolOptions::new()
        .max_connections(20)
        .connect(&settings.database_url)
        .await?;

    sqlx::migrate!("./migrations").run(&pool).await?;

    let kube_client = kube::Client::try_default().await?;
    let repository = ConfigurationRepository::new(pool);
    let kubernetes = KubernetesSynchronizer::new(kube_client, settings.clone());
    let service = ConfigurationService::new(
        repository,
        kubernetes,
        settings.cache_ttl_seconds,
    );
    let state = AppState { service };

    let public_key = settings.jwt_public_key_pem.clone();
    let issuer = settings.jwt_issuer.clone();
    let audience = settings.jwt_audience.clone();
    let multi_tenant_enabled = settings.multi_tenant_enabled;

    let app: Router = router(state)
        .layer(middleware::from_fn(move |request, next| {
            authentication_middleware(
                request,
                next,
                public_key.clone(),
                issuer.clone(),
                audience.clone(),
                multi_tenant_enabled,
            )
        }))
        .layer(TimeoutLayer::new(settings.request_timeout()))
        .layer(RateLimitLayer::new(
            settings.rate_limit_per_second,
            std::time::Duration::from_secs(1),
        ));

    let address: SocketAddr = format!("{}:{}", settings.host, settings.port).parse()?;
    let listener = tokio::net::TcpListener::bind(address).await?;

    info!(%address, "configuration-service listening");
    axum::serve(listener, app).await?;
    Ok(())
}
EOF

cat <<'EOF' > "$SERVICE_DIR/migrations/0001_configuration_schema.sql"
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE SCHEMA IF NOT EXISTS configuration_data;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_type t
          JOIN pg_namespace n ON n.oid = t.typnamespace
         WHERE n.nspname = 'configuration_data'
           AND t.typname = 'storage_target'
    ) THEN
        CREATE TYPE configuration_data.storage_target AS ENUM ('CONFIGMAP', 'SECRET');
    END IF;
END
$$;

CREATE TABLE IF NOT EXISTS configuration_data.configuration_properties (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id UUID NOT NULL,
    key VARCHAR(255) NOT NULL,
    encrypted_value TEXT NOT NULL,
    encryption_key_id VARCHAR(255) NOT NULL,
    storage_target configuration_data.storage_target NOT NULL,
    content_type VARCHAR(255) NOT NULL DEFAULT 'application/octet-stream',
    version BIGINT NOT NULL DEFAULT 1 CHECK (version > 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by UUID NOT NULL,
    updated_by UUID NOT NULL,
    deleted_by UUID NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_configuration_active_key
    ON configuration_data.configuration_properties (tenant_id, key)
    WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS ix_configuration_tenant_updated
    ON configuration_data.configuration_properties (tenant_id, updated_at DESC)
    WHERE deleted_at IS NULL;

ALTER TABLE configuration_data.configuration_properties ENABLE ROW LEVEL SECURITY;
ALTER TABLE configuration_data.configuration_properties FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tenant_isolation_configuration_properties
    ON configuration_data.configuration_properties;

CREATE POLICY tenant_isolation_configuration_properties
    ON configuration_data.configuration_properties
    USING (
        tenant_id = NULLIF(current_setting('app.current_tenant_id', true), '')::uuid
    )
    WITH CHECK (
        tenant_id = NULLIF(current_setting('app.current_tenant_id', true), '')::uuid
    );

COMMENT ON COLUMN configuration_data.configuration_properties.encrypted_value IS
'Ciphertext produced by the requestor. configuration-service stores and returns it without exposing plaintext.';
EOF

cat <<'EOF' > "$SERVICE_DIR/i18n/pt-BR.yml"
service:
  started: "Serviço de configuração iniciado"
configuration:
  created: "Configuração armazenada com sucesso"
  fetched: "Configuração obtida com sucesso"
  deleted: "Configuração removida com sucesso"
  not_found: "Configuração não encontrada"
  invalid_ciphertext: "O valor criptografado informado é inválido"
authorization:
  unauthorized: "Não autenticado"
  forbidden: "Acesso negado"
tenant:
  unresolved: "Não foi possível resolver o tenant"
kubernetes:
  synchronized: "Configuração sincronizada com o Kubernetes"
  failed: "Falha ao sincronizar configuração com o Kubernetes"
EOF

cat <<'EOF' > "$SERVICE_DIR/i18n/en.yml"
service:
  started: "Configuration service started"
configuration:
  created: "Configuration stored successfully"
  fetched: "Configuration fetched successfully"
  deleted: "Configuration removed successfully"
  not_found: "Configuration not found"
  invalid_ciphertext: "The supplied encrypted value is invalid"
authorization:
  unauthorized: "Unauthenticated"
  forbidden: "Access denied"
tenant:
  unresolved: "Tenant could not be resolved"
kubernetes:
  synchronized: "Configuration synchronized with Kubernetes"
  failed: "Failed to synchronize configuration with Kubernetes"
EOF

cat <<'EOF' > "$SERVICE_DIR/i18n/es-MX.yml"
service:
  started: "Servicio de configuración iniciado"
configuration:
  created: "Configuración almacenada correctamente"
  fetched: "Configuración obtenida correctamente"
  deleted: "Configuración eliminada correctamente"
  not_found: "Configuración no encontrada"
  invalid_ciphertext: "El valor cifrado proporcionado no es válido"
authorization:
  unauthorized: "No autenticado"
  forbidden: "Acceso denegado"
tenant:
  unresolved: "No se pudo resolver el tenant"
kubernetes:
  synchronized: "Configuración sincronizada con Kubernetes"
  failed: "Error al sincronizar la configuración con Kubernetes"
EOF

cp "$SERVICE_DIR/i18n/pt-BR.yml" "$SHARED_I18N_DIR/pt-BR.yml"
cp "$SERVICE_DIR/i18n/en.yml" "$SHARED_I18N_DIR/en.yml"
cp "$SERVICE_DIR/i18n/es-MX.yml" "$SHARED_I18N_DIR/es-MX.yml"

cat <<'EOF' > "$SERVICE_DIR/openapi/openapi.yaml"
openapi: 3.1.0
info:
  title: Peç.ai Configuration Service API
  version: 1.0.0
  description: Centralized, tenant-aware encrypted configuration management.
servers:
  - url: http://localhost:9393
paths:
  /config:
    post:
      operationId: createOrUpdateConfiguration
      security:
        - bearerAuth: []
      parameters:
        - $ref: '#/components/parameters/TenantId'
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/CreateConfigurationRequest'
      responses:
        '201':
          description: Configuration stored
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/ConfigurationEnvelope'
        '401':
          $ref: '#/components/responses/Unauthorized'
        '403':
          $ref: '#/components/responses/Forbidden'
  /config/{key}:
    parameters:
      - name: key
        in: path
        required: true
        schema:
          type: string
      - $ref: '#/components/parameters/TenantId'
    get:
      operationId: getConfiguration
      security:
        - bearerAuth: []
      responses:
        '200':
          description: Encrypted configuration value
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/ConfigurationEnvelope'
        '404':
          description: Configuration not found
    delete:
      operationId: deleteConfiguration
      security:
        - bearerAuth: []
      responses:
        '204':
          description: Configuration soft-deleted
  /health:
    get:
      operationId: health
      responses:
        '200':
          description: Service health
  /ready:
    get:
      operationId: readiness
      responses:
        '200':
          description: Service readiness
components:
  parameters:
    TenantId:
      name: X-Tenant-ID
      in: header
      required: false
      schema:
        type: string
        format: uuid
  securitySchemes:
    bearerAuth:
      type: http
      scheme: bearer
      bearerFormat: JWT
  schemas:
    CreateConfigurationRequest:
      type: object
      required:
        - key
        - encryptedValue
        - encryptionKeyId
        - storageTarget
      properties:
        key:
          type: string
        encryptedValue:
          type: string
          description: Ciphertext encrypted by the requestor.
        encryptionKeyId:
          type: string
        storageTarget:
          type: string
          enum: [CONFIGMAP, SECRET]
        contentType:
          type: string
          default: application/octet-stream
    Configuration:
      type: object
      required:
        - id
        - tenantId
        - key
        - encryptedValue
        - encryptionKeyId
        - storageTarget
        - contentType
        - version
        - updatedAt
      properties:
        id:
          type: string
          format: uuid
        tenantId:
          type: string
          format: uuid
        key:
          type: string
        encryptedValue:
          type: string
        encryptionKeyId:
          type: string
        storageTarget:
          type: string
          enum: [CONFIGMAP, SECRET]
        contentType:
          type: string
        version:
          type: integer
          format: int64
        updatedAt:
          type: string
          format: date-time
    ConfigurationEnvelope:
      type: object
      required: [data, meta, errors]
      properties:
        data:
          $ref: '#/components/schemas/Configuration'
        meta:
          type: object
          required: [total, page, limit]
          properties:
            total:
              type: integer
            page:
              type: integer
            limit:
              type: integer
        errors:
          type: array
          items: {}
  responses:
    Unauthorized:
      description: Authentication required
    Forbidden:
      description: Insufficient role
EOF

cp "$SERVICE_DIR/openapi/openapi.yaml" \
  "$SHARED_OPENAPI_DIR/configuration-service.openapi.yaml"

cat <<'EOF' > "$SERVICE_DIR/tests/unit/configuration_property.rs"
use configuration_service::domain::configuration_property::{
    ConfigurationProperty, StorageTarget,
};
use chrono::Utc;
use uuid::Uuid;

#[test]
fn soft_delete_sets_audit_fields_and_increments_version() {
    let actor = Uuid::new_v4();
    let now = Utc::now();

    let mut property = ConfigurationProperty {
        id: Uuid::new_v4(),
        tenant_id: Uuid::new_v4(),
        key: "payment.gateway.secret".to_string(),
        encrypted_value: "ciphertext".to_string(),
        encryption_key_id: "tenant-key-v1".to_string(),
        storage_target: StorageTarget::Secret,
        content_type: "application/octet-stream".to_string(),
        version: 1,
        created_at: now,
        updated_at: now,
        deleted_at: None,
        created_by: actor,
        updated_by: actor,
        deleted_by: None,
    };

    property.soft_delete(actor);

    assert!(property.deleted_at.is_some());
    assert_eq!(property.deleted_by, Some(actor));
    assert_eq!(property.version, 2);
}
EOF

touch "$SERVICE_DIR/tests/integration/api.rs"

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
COPY --from=builder \
  /build/target/x86_64-unknown-linux-musl/release/configuration-service \
  /usr/local/bin/configuration-service
USER pecai
EXPOSE 9393
ENTRYPOINT ["/usr/local/bin/configuration-service"]
EOF

cat <<'EOF' > "$SERVICE_DIR/README.md"
# configuration-service

Centralized, multi-tenant encrypted configuration management for Peç.ai.

## Security model

The caller encrypts the property value before sending it. The service stores and
returns the ciphertext together with the caller-managed `encryptionKeyId`.
Plaintext is never accepted or returned.

## Storage targets

- `CONFIGMAP`: synchronized to a Kubernetes ConfigMap as encrypted text.
- `SECRET`: synchronized to a Kubernetes Secret.

PostgreSQL remains the system of record. Kubernetes resources are projections.

## API

- `POST /config`
- `GET /config/{key}`
- `DELETE /config/{key}`
- `GET /health`
- `GET /ready`
- `GET /metrics`
EOF

cat <<'EOF' > "$DEPLOY_DIR/serviceaccount.yaml"
apiVersion: v1
kind: ServiceAccount
metadata:
  name: configuration-service
  namespace: pecai
EOF

cat <<'EOF' > "$DEPLOY_DIR/rbac.yaml"
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: configuration-service-config-writer
  namespace: pecai
rules:
  - apiGroups: [""]
    resources: ["configmaps", "secrets"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: configuration-service-config-writer
  namespace: pecai
subjects:
  - kind: ServiceAccount
    name: configuration-service
    namespace: pecai
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: configuration-service-config-writer
EOF

cat <<'EOF' > "$DEPLOY_DIR/configmap.yaml"
apiVersion: v1
kind: ConfigMap
metadata:
  name: configuration-service
  namespace: pecai
data:
  SERVICE_HOST: "0.0.0.0"
  SERVICE_PORT: "9393"
  MULTI_TENANT_ENABLED: "true"
  KUBERNETES_NAMESPACE: "pecai"
  JWT_AUDIENCE: "configuration-service"
  CONFIG_CACHE_TTL_SECONDS: "60"
  REQUEST_TIMEOUT_SECONDS: "10"
  RATE_LIMIT_PER_SECOND: "100"
  K8S_SYNC_MAX_RETRIES: "3"
  K8S_SYNC_RETRY_DELAY_MS: "500"
  RUST_LOG: "configuration_service=info,tower_http=info"
EOF

cat <<'EOF' > "$DEPLOY_DIR/secret.yaml"
apiVersion: v1
kind: Secret
metadata:
  name: configuration-service
  namespace: pecai
type: Opaque
stringData:
  DATABASE_URL: postgresql://configuration:password@localhost:5432/configuration
  POSTGRES_DB: configuration
  POSTGRES_USER: configuration
  POSTGRES_PASSWORD: password
  JWT_ISSUER: http://iam-service:9191/realms/pecai
  JWT_PUBLIC_KEY_PEM: |
    -----BEGIN PUBLIC KEY-----
    REPLACE_WITH_KEYCLOAK_REALM_PUBLIC_KEY
    -----END PUBLIC KEY-----
EOF

cat <<'EOF' > "$DEPLOY_DIR/service.yaml"
apiVersion: v1
kind: Service
metadata:
  name: configuration-service
  namespace: pecai
spec:
  selector:
    app.kubernetes.io/name: configuration-service
  ports:
    - name: http
      port: 9393
      targetPort: 9393
    - name: postgres
      port: 5432
      targetPort: 5432
EOF

cat <<'EOF' > "$DEPLOY_DIR/deployment.yaml"
apiVersion: apps/v1
kind: Deployment
metadata:
  name: configuration-service
  namespace: pecai
  labels:
    app.kubernetes.io/name: configuration-service
    app.kubernetes.io/part-of: pecai
spec:
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: configuration-service
  template:
    metadata:
      labels:
        app.kubernetes.io/name: configuration-service
        app.kubernetes.io/part-of: pecai
    spec:
      serviceAccountName: configuration-service
      containers:
        - name: configuration-service
          image: localhost/pecai/configuration-service:latest
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 9393
              name: http
          envFrom:
            - configMapRef:
                name: configuration-service
            - secretRef:
                name: configuration-service
          readinessProbe:
            httpGet:
              path: /ready
              port: http
            initialDelaySeconds: 5
            periodSeconds: 10
          livenessProbe:
            httpGet:
              path: /health
              port: http
            initialDelaySeconds: 15
            periodSeconds: 20
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              cpu: "1"
              memory: 512Mi
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            runAsNonRoot: true
        - name: postgres
          image: docker.io/library/postgres:17-alpine
          ports:
            - containerPort: 5432
              name: postgres
          env:
            - name: POSTGRES_DB
              valueFrom:
                secretKeyRef:
                  name: configuration-service
                  key: POSTGRES_DB
            - name: POSTGRES_USER
              valueFrom:
                secretKeyRef:
                  name: configuration-service
                  key: POSTGRES_USER
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: configuration-service
                  key: POSTGRES_PASSWORD
          volumeMounts:
            - name: postgres-data
              mountPath: /var/lib/postgresql/data
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              cpu: "1"
              memory: 1Gi
      volumes:
        - name: postgres-data
          emptyDir: {}
EOF

cat <<'EOF' > "$DEPLOY_DIR/kustomization.yaml"
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: pecai
resources:
  - serviceaccount.yaml
  - rbac.yaml
  - configmap.yaml
  - secret.yaml
  - deployment.yaml
  - service.yaml
EOF

cat <<'EOF' > "$PODMAN_DIR/run-local.sh"
#!/usr/bin/env bash
set -Eeuo pipefail

POD_NAME="configuration-service"
NETWORK_NAME="pecai"

podman network exists "$NETWORK_NAME" || podman network create "$NETWORK_NAME"
podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" --network "$NETWORK_NAME" -p 9393:9393

podman run -d --pod "$POD_NAME" --name postgres \
  -e POSTGRES_DB=configuration \
  -e POSTGRES_USER=configuration \
  -e POSTGRES_PASSWORD=password \
  docker.io/library/postgres:17-alpine

podman run -d --pod "$POD_NAME" --name configuration-service \
  -e SERVICE_PORT=9393 \
  -e DATABASE_URL=postgresql://configuration:password@localhost:5432/configuration \
  -e KUBERNETES_NAMESPACE=pecai \
  -e MULTI_TENANT_ENABLED=true \
  -e JWT_ISSUER=http://host.containers.internal:9191/realms/pecai \
  -e JWT_AUDIENCE=configuration-service \
  -e JWT_PUBLIC_KEY_PEM="${JWT_PUBLIC_KEY_PEM:?JWT_PUBLIC_KEY_PEM is required}" \
  localhost/pecai/configuration-service:latest
EOF
chmod +x "$PODMAN_DIR/run-local.sh"

cat <<EOF > "$PEC_ROOT/README.configuration-service-rebuild.md"
# configuration-service rebuild

Generated at: $(date -Iseconds)

Canonical location:

\`\`\`text
pecai/backend/configuration-service
\`\`\`

The service stores only requestor-encrypted values and returns ciphertext for
requestor-side decryption.
EOF

echo "Generated configuration-service under: $SERVICE_DIR"
echo "OpenAPI copied to: $SHARED_OPENAPI_DIR/configuration-service.openapi.yaml"
echo "Kubernetes manifests: $DEPLOY_DIR"
