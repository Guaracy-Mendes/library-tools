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
SERVICE_NAME="discovery-service"
SERVICE_DIR="$PEC_ROOT/backend/$SERVICE_NAME"
DEPLOY_DIR="$PEC_ROOT/deploy/k8s/$SERVICE_NAME"
PODMAN_DIR="$PEC_ROOT/deploy/podman/$SERVICE_NAME"
SHARED_OPENAPI_DIR="$PEC_ROOT/shared/contracts/openapi"
SHARED_I18N_DIR="$PEC_ROOT/shared/i18n/$SERVICE_NAME"
TIMESTAMP="$(date +%Y%m%d%H%M%S)"

backup_if_exists() {
  local path="$1"
  if [[ -e "$path" ]]; then
    mv "$path" "${path}.bak.discovery-service-${TIMESTAMP}"
  fi
}

mkdir -p \
  "$SERVICE_DIR/src/domain" \
  "$SERVICE_DIR/src/application" \
  "$SERVICE_DIR/src/infrastructure/kubernetes" \
  "$SERVICE_DIR/src/infrastructure/http" \
  "$SERVICE_DIR/src/presentation" \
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
  "$SERVICE_DIR/src/error.rs" \
  "$SERVICE_DIR/src/state.rs" \
  "$SERVICE_DIR/src/domain/service_instance.rs" \
  "$SERVICE_DIR/src/application/discovery_service.rs" \
  "$SERVICE_DIR/src/infrastructure/kubernetes/registry.rs" \
  "$SERVICE_DIR/src/infrastructure/http/heartbeat_client.rs" \
  "$SERVICE_DIR/src/presentation/routes.rs" \
  "$SERVICE_DIR/openapi/openapi.yaml" \
  "$SERVICE_DIR/Containerfile" \
  "$SERVICE_DIR/README.md" \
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
name = "discovery-service"
version = "0.1.0"
edition = "2021"

[lib]
name = "discovery_service"
path = "src/lib.rs"

[[bin]]
name = "discovery-service"
path = "src/main.rs"

[dependencies]
anyhow = "1"
async-trait = "0.1"
axum = { version = "0.8", features = ["macros"] }
chrono = { version = "0.4", features = ["serde"] }
clap = { version = "4", features = ["derive", "env"] }
dashmap = "6"
futures = "0.3"
hickory-resolver = { version = "0.25", features = ["tokio"] }
http = "1"
jsonwebtoken = "9"
k8s-openapi = { version = "0.25", features = ["v1_32"] }
kube = { version = "1", features = ["client", "runtime", "rustls", "derive"] }
metrics = "0.24"
metrics-exporter-prometheus = "0.17"
reqwest = { version = "0.12", default-features = false, features = ["json", "rustls"] }
rust-i18n = "3"
serde = { version = "1", features = ["derive"] }
serde_json = "1"
thiserror = "2"
tokio = { version = "1", features = ["full"] }
tower = { version = "0.5", features = ["timeout", "limit", "util"] }
tower-http = { version = "0.6", features = ["cors", "trace", "request-id", "compression-gzip"] }
tracing = "0.1"
tracing-subscriber = { version = "0.3", features = ["env-filter", "json"] }
url = "2"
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
pub mod service_instance;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/application/mod.rs"
pub mod discovery_service;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/mod.rs"
pub mod http;
pub mod kubernetes;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/http/mod.rs"
pub mod heartbeat_client;
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/kubernetes/mod.rs"
pub mod registry;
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
    #[error("tenant could not be resolved")]
    TenantNotResolved,
    #[error("service registration not found")]
    NotFound,
    #[error("service instance already exists")]
    Conflict,
    #[error("invalid request: {0}")]
    Validation(String),
    #[error("service circuit breaker is open")]
    CircuitOpen,
    #[error("kubernetes API error: {0}")]
    Kubernetes(String),
    #[error("DNS lookup error: {0}")]
    Dns(String),
    #[error("heartbeat error: {0}")]
    Heartbeat(String),
    #[error("internal error: {0}")]
    Internal(String),
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ErrorEnvelope {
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
            Self::TenantNotResolved | Self::Validation(_) => {
                (StatusCode::BAD_REQUEST, "BadRequest")
            }
            Self::NotFound => (StatusCode::NOT_FOUND, "NotFound"),
            Self::Conflict => (StatusCode::CONFLICT, "Conflict"),
            Self::CircuitOpen => (StatusCode::SERVICE_UNAVAILABLE, "CircuitOpen"),
            Self::Kubernetes(_) | Self::Dns(_) | Self::Heartbeat(_) | Self::Internal(_) => {
                (StatusCode::INTERNAL_SERVER_ERROR, "InternalServerError")
            }
        };

        (
            status,
            Json(ErrorEnvelope {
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

cat <<'EOF' > "$SERVICE_DIR/src/domain/service_instance.rs"
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RegisterServiceRequest {
    pub service_name: String,
    pub instance_id: String,
    #[serde(default)]
    pub namespace: Option<String>,
    pub host: String,
    pub port: u16,
    #[serde(default = "default_protocol")]
    pub protocol: String,
    #[serde(default = "default_health_path")]
    pub health_path: String,
    #[serde(default)]
    pub metadata: BTreeMap<String, String>,
}

fn default_protocol() -> String {
    "http".to_string()
}

fn default_health_path() -> String {
    "/health".to_string()
}

impl RegisterServiceRequest {
    pub fn validate(&self) -> Result<(), String> {
        if self.service_name.trim().is_empty() {
            return Err("serviceName is required".to_string());
        }
        if self.instance_id.trim().is_empty() {
            return Err("instanceId is required".to_string());
        }
        if self.host.trim().is_empty() {
            return Err("host is required".to_string());
        }
        if self.port == 0 {
            return Err("port must be greater than zero".to_string());
        }
        if !matches!(self.protocol.as_str(), "http" | "https") {
            return Err("protocol must be http or https".to_string());
        }
        if !self.health_path.starts_with('/') {
            return Err("healthPath must start with '/'".to_string());
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServiceEndpoint {
    pub instance_id: String,
    pub host: String,
    pub port: u16,
    pub ready: bool,
    pub health_url: String,
    pub metadata: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServiceLookup {
    pub service_name: String,
    pub namespace: String,
    pub dns_name: String,
    pub cluster_ip: Option<String>,
    pub endpoints: Vec<ServiceEndpoint>,
    pub resolved_addresses: Vec<String>,
    pub discovered_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HeartbeatResult {
    pub service_name: String,
    pub healthy: bool,
    pub checked_instances: usize,
    pub healthy_instances: usize,
    pub failed_instances: Vec<String>,
    pub checked_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RegistrationResult {
    pub service_name: String,
    pub instance_id: String,
    pub namespace: String,
    pub dns_name: String,
    pub registered_at: DateTime<Utc>,
    pub registration_id: Uuid,
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/kubernetes/registry.rs"
use crate::{
    config::Settings,
    domain::service_instance::{
        RegisterServiceRequest, RegistrationResult, ServiceEndpoint, ServiceLookup,
    },
    error::AppError,
};
use chrono::Utc;
use k8s_openapi::{
    api::{
        core::v1::{
            EndpointAddress, EndpointPort, EndpointSubset, Endpoints, Service, ServicePort,
            ServiceSpec,
        },
        discovery::v1::{
            Endpoint, EndpointConditions, EndpointPort as SlicePort, EndpointSlice,
        },
    },
    apimachinery::pkg::util::intstr::IntOrString,
};
use kube::{
    api::{ListParams, ObjectMeta, Patch, PatchParams, PostParams},
    Api, Client, ResourceExt,
};
use serde_json::json;
use std::collections::{BTreeMap, HashMap};
use tokio::net::lookup_host;
use tracing::{info, warn};
use uuid::Uuid;

#[derive(Clone)]
pub struct KubernetesRegistry {
    client: Client,
    settings: Settings,
}

impl KubernetesRegistry {
    pub fn new(client: Client, settings: Settings) -> Self {
        Self { client, settings }
    }

    pub async fn register(
        &self,
        request: &RegisterServiceRequest,
        tenant_id: Uuid,
    ) -> Result<RegistrationResult, AppError> {
        request.validate().map_err(AppError::Validation)?;
        let namespace = request
            .namespace
            .clone()
            .unwrap_or_else(|| self.settings.kubernetes_namespace.clone());
        let service_name = normalized_name(&request.service_name)?;
        let registration_id = Uuid::new_v4();

        self.ensure_service(&namespace, &service_name, request, tenant_id)
            .await?;
        self.upsert_endpoint_slice(
            &namespace,
            &service_name,
            request,
            tenant_id,
            registration_id,
        )
        .await?;
        self.upsert_legacy_endpoints(&namespace, &service_name, request)
            .await?;

        let dns_name = format!(
            "{}.{}.svc.{}",
            service_name, namespace, self.settings.cluster_domain
        );

        info!(
            service_name = %service_name,
            instance_id = %request.instance_id,
            namespace = %namespace,
            "service instance registered"
        );

        Ok(RegistrationResult {
            service_name,
            instance_id: request.instance_id.clone(),
            namespace,
            dns_name,
            registered_at: Utc::now(),
            registration_id,
        })
    }

    async fn ensure_service(
        &self,
        namespace: &str,
        service_name: &str,
        request: &RegisterServiceRequest,
        tenant_id: Uuid,
    ) -> Result<(), AppError> {
        let services: Api<Service> = Api::namespaced(self.client.clone(), namespace);
        let labels = BTreeMap::from([
            (
                "app.kubernetes.io/managed-by".to_string(),
                "discovery-service".to_string(),
            ),
            (
                "app.kubernetes.io/name".to_string(),
                service_name.to_string(),
            ),
            ("pecai.io/tenant-id".to_string(), tenant_id.to_string()),
        ]);

        let service = Service {
            metadata: ObjectMeta {
                name: Some(service_name.to_string()),
                namespace: Some(namespace.to_string()),
                labels: Some(labels),
                annotations: Some(BTreeMap::from([(
                    "pecai.io/registration-mode".to_string(),
                    "manual-endpoints".to_string(),
                )])),
                ..Default::default()
            },
            spec: Some(ServiceSpec {
                selector: None,
                ports: Some(vec![ServicePort {
                    name: Some("http".to_string()),
                    port: i32::from(request.port),
                    protocol: Some("TCP".to_string()),
                    target_port: Some(IntOrString::Int(i32::from(request.port))),
                    ..Default::default()
                }]),
                type_: Some("ClusterIP".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        };

        services
            .patch(
                service_name,
                &PatchParams::apply("discovery-service").force(),
                &Patch::Apply(&service),
            )
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;
        Ok(())
    }

    async fn upsert_endpoint_slice(
        &self,
        namespace: &str,
        service_name: &str,
        request: &RegisterServiceRequest,
        tenant_id: Uuid,
        registration_id: Uuid,
    ) -> Result<(), AppError> {
        let slices: Api<EndpointSlice> = Api::namespaced(self.client.clone(), namespace);
        let slice_name = format!("{}-manual", service_name);

        let current = slices.get_opt(&slice_name).await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        let mut endpoints = current
            .as_ref()
            .map(|slice| slice.endpoints.clone())
            .unwrap_or_default();

        endpoints.retain(|endpoint| {
            endpoint
                .deprecated_topology
                .as_ref()
                .and_then(|topology| topology.get("pecai.io/instance-id"))
                .map(|id| id != &request.instance_id)
                .unwrap_or(true)
        });

        let topology = BTreeMap::from([
            (
                "pecai.io/instance-id".to_string(),
                request.instance_id.clone(),
            ),
            ("pecai.io/tenant-id".to_string(), tenant_id.to_string()),
            (
                "pecai.io/registration-id".to_string(),
                registration_id.to_string(),
            ),
            (
                "pecai.io/health-path".to_string(),
                request.health_path.clone(),
            ),
            (
                "pecai.io/protocol".to_string(),
                request.protocol.clone(),
            ),
        ]);

        endpoints.push(Endpoint {
            addresses: vec![request.host.clone()],
            conditions: Some(EndpointConditions {
                ready: Some(true),
                serving: Some(true),
                terminating: Some(false),
            }),
            deprecated_topology: Some(topology),
            node_name: None,
            zone: None,
            hints: None,
            hostname: Some(request.instance_id.clone()),
            target_ref: None,
        });

        let endpoint_slice = EndpointSlice {
            metadata: ObjectMeta {
                name: Some(slice_name.clone()),
                namespace: Some(namespace.to_string()),
                labels: Some(BTreeMap::from([
                    (
                        "kubernetes.io/service-name".to_string(),
                        service_name.to_string(),
                    ),
                    (
                        "endpointslice.kubernetes.io/managed-by".to_string(),
                        "discovery-service".to_string(),
                    ),
                ])),
                annotations: Some(BTreeMap::from([(
                    "pecai.io/metadata".to_string(),
                    serde_json::to_string(&request.metadata).unwrap_or_else(|_| "{}".to_string()),
                )])),
                ..Default::default()
            },
            address_type: if request.host.contains(':') {
                "IPv6".to_string()
            } else {
                "IPv4".to_string()
            },
            endpoints,
            ports: Some(vec![SlicePort {
                name: Some("http".to_string()),
                port: Some(i32::from(request.port)),
                protocol: Some("TCP".to_string()),
                app_protocol: Some(request.protocol.clone()),
            }]),
        };

        slices
            .patch(
                &slice_name,
                &PatchParams::apply("discovery-service").force(),
                &Patch::Apply(&endpoint_slice),
            )
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        Ok(())
    }

    async fn upsert_legacy_endpoints(
        &self,
        namespace: &str,
        service_name: &str,
        request: &RegisterServiceRequest,
    ) -> Result<(), AppError> {
        let api: Api<Endpoints> = Api::namespaced(self.client.clone(), namespace);
        let current = api
            .get_opt(service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        let mut addresses = current
            .as_ref()
            .and_then(|endpoints| endpoints.subsets.as_ref())
            .and_then(|subsets| subsets.first())
            .and_then(|subset| subset.addresses.clone())
            .unwrap_or_default();

        addresses.retain(|address| {
            address.hostname.as_deref() != Some(request.instance_id.as_str())
        });
        addresses.push(EndpointAddress {
            ip: request.host.clone(),
            hostname: Some(request.instance_id.clone()),
            ..Default::default()
        });

        let endpoints = Endpoints {
            metadata: ObjectMeta {
                name: Some(service_name.to_string()),
                namespace: Some(namespace.to_string()),
                labels: Some(BTreeMap::from([(
                    "app.kubernetes.io/managed-by".to_string(),
                    "discovery-service".to_string(),
                )])),
                ..Default::default()
            },
            subsets: Some(vec![EndpointSubset {
                addresses: Some(addresses),
                not_ready_addresses: None,
                ports: Some(vec![EndpointPort {
                    name: Some("http".to_string()),
                    port: i32::from(request.port),
                    protocol: Some("TCP".to_string()),
                    app_protocol: Some(request.protocol.clone()),
                }]),
            }]),
            ..Default::default()
        };

        api.patch(
            service_name,
            &PatchParams::apply("discovery-service").force(),
            &Patch::Apply(&endpoints),
        )
        .await
        .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        Ok(())
    }

    pub async fn lookup(
        &self,
        service_name: &str,
        namespace: Option<&str>,
    ) -> Result<ServiceLookup, AppError> {
        let namespace = namespace.unwrap_or(&self.settings.kubernetes_namespace);
        let service_name = normalized_name(service_name)?;
        let services: Api<Service> = Api::namespaced(self.client.clone(), namespace);
        let service = services
            .get_opt(&service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
            .ok_or(AppError::NotFound)?;

        let cluster_ip = service
            .spec
            .as_ref()
            .and_then(|spec| spec.cluster_ip.clone())
            .filter(|ip| ip != "None");

        let slices: Api<EndpointSlice> = Api::namespaced(self.client.clone(), namespace);
        let selector = format!("kubernetes.io/service-name={service_name}");
        let slice_list = slices
            .list(&ListParams::default().labels(&selector))
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        let mut endpoints = Vec::new();
        for slice in slice_list {
            let port = slice
                .ports
                .as_ref()
                .and_then(|ports| ports.first())
                .and_then(|port| port.port)
                .unwrap_or(80) as u16;

            let metadata = slice
                .annotations()
                .get("pecai.io/metadata")
                .and_then(|value| serde_json::from_str(value).ok())
                .unwrap_or_default();

            for endpoint in slice.endpoints {
                let instance_id = endpoint
                    .deprecated_topology
                    .as_ref()
                    .and_then(|topology| topology.get("pecai.io/instance-id"))
                    .cloned()
                    .or(endpoint.hostname.clone())
                    .unwrap_or_else(|| "unknown".to_string());

                let protocol = endpoint
                    .deprecated_topology
                    .as_ref()
                    .and_then(|topology| topology.get("pecai.io/protocol"))
                    .cloned()
                    .unwrap_or_else(|| "http".to_string());

                let health_path = endpoint
                    .deprecated_topology
                    .as_ref()
                    .and_then(|topology| topology.get("pecai.io/health-path"))
                    .cloned()
                    .unwrap_or_else(|| "/health".to_string());

                let ready = endpoint
                    .conditions
                    .as_ref()
                    .and_then(|conditions| conditions.ready)
                    .unwrap_or(false);

                for address in endpoint.addresses {
                    endpoints.push(ServiceEndpoint {
                        instance_id: instance_id.clone(),
                        host: address.clone(),
                        port,
                        ready,
                        health_url: format!("{protocol}://{address}:{port}{health_path}"),
                        metadata: metadata.clone(),
                    });
                }
            }
        }

        if endpoints.is_empty() {
            endpoints = self.lookup_legacy_endpoints(&service_name, namespace).await?;
        }

        let dns_name = format!(
            "{}.{}.svc.{}",
            service_name, namespace, self.settings.cluster_domain
        );

        let resolved_addresses = lookup_host((dns_name.as_str(), 0))
            .await
            .map(|addresses| {
                addresses
                    .map(|address| address.ip().to_string())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();

        Ok(ServiceLookup {
            service_name,
            namespace: namespace.to_string(),
            dns_name,
            cluster_ip,
            endpoints,
            resolved_addresses,
            discovered_at: Utc::now(),
        })
    }

    async fn lookup_legacy_endpoints(
        &self,
        service_name: &str,
        namespace: &str,
    ) -> Result<Vec<ServiceEndpoint>, AppError> {
        let api: Api<Endpoints> = Api::namespaced(self.client.clone(), namespace);
        let Some(legacy) = api
            .get_opt(service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
        else {
            return Ok(Vec::new());
        };

        let mut results = Vec::new();
        for subset in legacy.subsets.unwrap_or_default() {
            let port = subset
                .ports
                .as_ref()
                .and_then(|ports| ports.first())
                .map(|port| port.port as u16)
                .unwrap_or(80);

            for address in subset.addresses.unwrap_or_default() {
                let instance_id = address
                    .hostname
                    .clone()
                    .unwrap_or_else(|| address.ip.clone());
                results.push(ServiceEndpoint {
                    instance_id,
                    host: address.ip.clone(),
                    port,
                    ready: true,
                    health_url: format!("http://{}:{}/health", address.ip, port),
                    metadata: BTreeMap::new(),
                });
            }
        }
        Ok(results)
    }

    pub async fn deregister(
        &self,
        service_name: &str,
        instance_id: &str,
        namespace: Option<&str>,
    ) -> Result<(), AppError> {
        let namespace = namespace.unwrap_or(&self.settings.kubernetes_namespace);
        let service_name = normalized_name(service_name)?;

        let slices: Api<EndpointSlice> = Api::namespaced(self.client.clone(), namespace);
        let slice_name = format!("{}-manual", service_name);
        let Some(mut slice) = slices
            .get_opt(&slice_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
        else {
            return Err(AppError::NotFound);
        };

        let previous_len = slice.endpoints.len();
        slice.endpoints.retain(|endpoint| {
            endpoint
                .deprecated_topology
                .as_ref()
                .and_then(|topology| topology.get("pecai.io/instance-id"))
                .map(|id| id != instance_id)
                .unwrap_or_else(|| endpoint.hostname.as_deref() != Some(instance_id))
        });

        if slice.endpoints.len() == previous_len {
            return Err(AppError::NotFound);
        }

        slices
            .replace(&slice_name, &PostParams::default(), &slice)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        self.deregister_legacy(&service_name, instance_id, namespace)
            .await?;

        info!(service_name = %service_name, instance_id = %instance_id, "service instance deregistered");
        Ok(())
    }

    async fn deregister_legacy(
        &self,
        service_name: &str,
        instance_id: &str,
        namespace: &str,
    ) -> Result<(), AppError> {
        let api: Api<Endpoints> = Api::namespaced(self.client.clone(), namespace);
        let Some(mut endpoints) = api
            .get_opt(service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
        else {
            return Ok(());
        };

        if let Some(subsets) = endpoints.subsets.as_mut() {
            for subset in subsets {
                if let Some(addresses) = subset.addresses.as_mut() {
                    addresses.retain(|address| {
                        address.hostname.as_deref() != Some(instance_id)
                    });
                }
            }
        }

        api.replace(service_name, &PostParams::default(), &endpoints)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        Ok(())
    }
}

fn normalized_name(value: &str) -> Result<String, AppError> {
    let normalized = value.trim().to_ascii_lowercase();
    if normalized.is_empty()
        || normalized.len() > 63
        || normalized.starts_with('-')
        || normalized.ends_with('-')
        || !normalized
            .chars()
            .all(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit() || ch == '-')
    {
        return Err(AppError::Validation(
            "serviceName must be a valid DNS-1123 label".to_string(),
        ));
    }
    Ok(normalized)
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/infrastructure/http/heartbeat_client.rs"
use crate::{
    config::Settings,
    domain::service_instance::{HeartbeatResult, ServiceLookup},
    error::AppError,
};
use chrono::Utc;
use dashmap::DashMap;
use reqwest::{Client, StatusCode};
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

    pub async fn check(
        &self,
        lookup: &ServiceLookup,
    ) -> Result<HeartbeatResult, AppError> {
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
                state.open_until =
                    Some(Instant::now() + self.settings.circuit_open_duration());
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
EOF

cat <<'EOF' > "$SERVICE_DIR/src/application/discovery_service.rs"
use crate::{
    domain::service_instance::{
        HeartbeatResult, RegisterServiceRequest, RegistrationResult, ServiceLookup,
    },
    error::AppError,
    infrastructure::{
        http::heartbeat_client::HeartbeatClient,
        kubernetes::registry::KubernetesRegistry,
    },
};
use uuid::Uuid;

#[derive(Clone)]
pub struct DiscoveryService {
    registry: KubernetesRegistry,
    heartbeat_client: HeartbeatClient,
}

impl DiscoveryService {
    pub fn new(registry: KubernetesRegistry, heartbeat_client: HeartbeatClient) -> Self {
        Self {
            registry,
            heartbeat_client,
        }
    }

    pub async fn register(
        &self,
        request: RegisterServiceRequest,
        tenant_id: Uuid,
    ) -> Result<RegistrationResult, AppError> {
        self.registry.register(&request, tenant_id).await
    }

    pub async fn lookup(
        &self,
        service_name: &str,
        namespace: Option<&str>,
    ) -> Result<ServiceLookup, AppError> {
        self.registry.lookup(service_name, namespace).await
    }

    pub async fn heartbeat(
        &self,
        service_name: &str,
        namespace: Option<&str>,
    ) -> Result<HeartbeatResult, AppError> {
        let lookup = self.registry.lookup(service_name, namespace).await?;
        self.heartbeat_client.check(&lookup).await
    }

    pub async fn deregister(
        &self,
        service_name: &str,
        instance_id: &str,
        namespace: Option<&str>,
    ) -> Result<(), AppError> {
        self.registry
            .deregister(service_name, instance_id, namespace)
            .await
    }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/state.rs"
use crate::application::discovery_service::DiscoveryService;

#[derive(Clone)]
pub struct AppState {
    pub discovery: DiscoveryService,
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/presentation/routes.rs"
use crate::{
    domain::service_instance::{
        HeartbeatResult, RegisterServiceRequest, RegistrationResult, ServiceLookup,
    },
    error::AppError,
    state::AppState,
};
use axum::{
    extract::{Path, Query, Request, State},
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
    #[serde(default)]
    roles: Vec<String>,
    exp: usize,
    iss: String,
    aud: serde_json::Value,
}

#[derive(Debug, Deserialize)]
struct NamespaceQuery {
    namespace: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct Envelope<T> {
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

impl<T> Envelope<T> {
    fn one(data: T) -> Self {
        Self {
            data,
            meta: Meta {
                total: 1,
                page: 1,
                limit: 1,
            },
            errors: Vec::new(),
        }
    }
}

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/discovery/register", post(register))
        .route("/discovery/lookup/{service_name}", get(lookup))
        .route(
            "/discovery/heartbeat/{service_name}",
            post(heartbeat),
        )
        .route(
            "/discovery/deregister/{service_name}/{instance_id}",
            delete(deregister),
        )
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

async fn register(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Json(request): Json<RegisterServiceRequest>,
) -> Result<(StatusCode, Json<Envelope<RegistrationResult>>), AppError> {
    authorize(&context)?;
    let result = state.discovery.register(request, context.tenant_id).await?;
    Ok((StatusCode::CREATED, Json(Envelope::one(result))))
}

async fn lookup(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path(service_name): Path<String>,
    Query(query): Query<NamespaceQuery>,
) -> Result<Json<Envelope<ServiceLookup>>, AppError> {
    authorize(&context)?;
    let result = state
        .discovery
        .lookup(&service_name, query.namespace.as_deref())
        .await?;
    Ok(Json(Envelope::one(result)))
}

async fn heartbeat(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path(service_name): Path<String>,
    Query(query): Query<NamespaceQuery>,
) -> Result<Json<Envelope<HeartbeatResult>>, AppError> {
    authorize(&context)?;
    let result = state
        .discovery
        .heartbeat(&service_name, query.namespace.as_deref())
        .await?;
    Ok(Json(Envelope::one(result)))
}

async fn deregister(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path((service_name, instance_id)): Path<(String, String)>,
    Query(query): Query<NamespaceQuery>,
) -> Result<StatusCode, AppError> {
    authorize(&context)?;
    state
        .discovery
        .deregister(&service_name, &instance_id, query.namespace.as_deref())
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn health() -> impl IntoResponse {
    Json(serde_json::json!({
        "status": "UP",
        "service": "discovery-service",
        "port": 9494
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
        token_data.claims.tenant_id.as_deref(),
        multi_tenant_enabled,
    )?;

    request.extensions_mut().insert(RequestContext {
        user_id: Uuid::parse_str(&token_data.claims.sub).map_err(|_| AppError::Unauthorized)?,
        tenant_id,
        roles: token_data.claims.roles.into_iter().collect(),
        locale: resolve_locale(request.headers()),
    });

    Ok(next.run(request).await)
}

fn resolve_tenant_id(
    headers: &HeaderMap,
    claim_tenant_id: Option<&str>,
    enabled: bool,
) -> Result<Uuid, AppError> {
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

    if enabled {
        Err(AppError::TenantNotResolved)
    } else {
        Ok(Uuid::nil())
    }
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

fn authorize(context: &RequestContext) -> Result<(), AppError> {
    if context.roles.contains("ADMIN") || context.roles.contains("TENANTADMIN") {
        Ok(())
    } else {
        Err(AppError::Forbidden)
    }
}
EOF

cat <<'EOF' > "$SERVICE_DIR/src/main.rs"
use axum::{middleware, Router};
use clap::Parser;
use discovery_service::{
    application::discovery_service::DiscoveryService,
    config::Settings,
    infrastructure::{
        http::heartbeat_client::HeartbeatClient,
        kubernetes::registry::KubernetesRegistry,
    },
    presentation::routes::{authentication_middleware, router},
    state::AppState,
};
use metrics_exporter_prometheus::PrometheusBuilder;
use std::net::SocketAddr;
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

    let kube_client = kube::Client::try_default().await?;
    let registry = KubernetesRegistry::new(kube_client, settings.clone());
    let heartbeat_client = HeartbeatClient::new(settings.clone())?;
    let discovery = DiscoveryService::new(registry, heartbeat_client);
    let state = AppState { discovery };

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

    info!(%address, "discovery-service listening");
    axum::serve(listener, app).await?;
    Ok(())
}
EOF

cat <<'EOF' > "$SERVICE_DIR/i18n/pt-BR.yml"
service:
  started: "Serviço de descoberta iniciado"
discovery:
  registered: "Instância registrada com sucesso"
  found: "Serviço localizado com sucesso"
  deregistered: "Instância removida com sucesso"
  not_found: "Serviço ou instância não encontrado"
heartbeat:
  healthy: "Serviço está saudável"
  unhealthy: "Serviço não está saudável"
  circuit_open: "O circuit breaker do serviço está aberto"
authorization:
  unauthorized: "Não autenticado"
  forbidden: "Acesso negado"
tenant:
  unresolved: "Não foi possível resolver o tenant"
validation:
  invalid_service_name: "O nome do serviço é inválido"
EOF

cat <<'EOF' > "$SERVICE_DIR/i18n/en.yml"
service:
  started: "Discovery service started"
discovery:
  registered: "Service instance registered successfully"
  found: "Service located successfully"
  deregistered: "Service instance removed successfully"
  not_found: "Service or instance not found"
heartbeat:
  healthy: "Service is healthy"
  unhealthy: "Service is unhealthy"
  circuit_open: "The service circuit breaker is open"
authorization:
  unauthorized: "Unauthenticated"
  forbidden: "Access denied"
tenant:
  unresolved: "Tenant could not be resolved"
validation:
  invalid_service_name: "The service name is invalid"
EOF

cat <<'EOF' > "$SERVICE_DIR/i18n/es-MX.yml"
service:
  started: "Servicio de descubrimiento iniciado"
discovery:
  registered: "Instancia de servicio registrada correctamente"
  found: "Servicio localizado correctamente"
  deregistered: "Instancia de servicio eliminada correctamente"
  not_found: "Servicio o instancia no encontrado"
heartbeat:
  healthy: "El servicio está saludable"
  unhealthy: "El servicio no está saludable"
  circuit_open: "El circuit breaker del servicio está abierto"
authorization:
  unauthorized: "No autenticado"
  forbidden: "Acceso denegado"
tenant:
  unresolved: "No se pudo resolver el tenant"
validation:
  invalid_service_name: "El nombre del servicio no es válido"
EOF

cp "$SERVICE_DIR/i18n/pt-BR.yml" "$SHARED_I18N_DIR/pt-BR.yml"
cp "$SERVICE_DIR/i18n/en.yml" "$SHARED_I18N_DIR/en.yml"
cp "$SERVICE_DIR/i18n/es-MX.yml" "$SHARED_I18N_DIR/es-MX.yml"

cat <<'EOF' > "$SERVICE_DIR/openapi/openapi.yaml"
openapi: 3.1.0
info:
  title: Peç.ai Discovery Service API
  version: 1.0.0
  description: Kubernetes-native service registration, CoreDNS lookup, and health verification.
servers:
  - url: http://localhost:9494
security:
  - bearerAuth: []
paths:
  /discovery/register:
    post:
      operationId: registerService
      tags: [Discovery]
      parameters:
        - $ref: '#/components/parameters/TenantId'
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/RegisterServiceRequest'
      responses:
        '201':
          description: Service instance registered
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/RegistrationEnvelope'
        '400':
          description: Invalid registration
        '401':
          description: Unauthorized
        '403':
          description: Forbidden
  /discovery/lookup/{service_name}:
    get:
      operationId: lookupService
      tags: [Discovery]
      parameters:
        - $ref: '#/components/parameters/ServiceName'
        - $ref: '#/components/parameters/Namespace'
        - $ref: '#/components/parameters/TenantId'
      responses:
        '200':
          description: Kubernetes Service, DNS, and endpoint information
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/LookupEnvelope'
        '404':
          description: Service not found
  /discovery/heartbeat/{service_name}:
    post:
      operationId: heartbeatService
      tags: [Discovery]
      parameters:
        - $ref: '#/components/parameters/ServiceName'
        - $ref: '#/components/parameters/Namespace'
        - $ref: '#/components/parameters/TenantId'
      responses:
        '200':
          description: Heartbeat result
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/HeartbeatEnvelope'
        '503':
          description: Circuit breaker open
  /discovery/deregister/{service_name}/{instance_id}:
    delete:
      operationId: deregisterService
      tags: [Discovery]
      parameters:
        - $ref: '#/components/parameters/ServiceName'
        - name: instance_id
          in: path
          required: true
          schema:
            type: string
        - $ref: '#/components/parameters/Namespace'
        - $ref: '#/components/parameters/TenantId'
      responses:
        '204':
          description: Service instance deregistered
        '404':
          description: Service instance not found
  /health:
    get:
      security: []
      operationId: health
      responses:
        '200':
          description: Service health
  /ready:
    get:
      security: []
      operationId: readiness
      responses:
        '200':
          description: Service readiness
components:
  securitySchemes:
    bearerAuth:
      type: http
      scheme: bearer
      bearerFormat: JWT
  parameters:
    TenantId:
      name: X-Tenant-ID
      in: header
      required: false
      schema:
        type: string
        format: uuid
    Namespace:
      name: namespace
      in: query
      required: false
      schema:
        type: string
        default: pecai
    ServiceName:
      name: service_name
      in: path
      required: true
      schema:
        type: string
        pattern: '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$'
  schemas:
    RegisterServiceRequest:
      type: object
      required: [serviceName, instanceId, host, port]
      properties:
        serviceName:
          type: string
        instanceId:
          type: string
        namespace:
          type: [string, 'null']
        host:
          type: string
          description: IPv4 or IPv6 endpoint address.
        port:
          type: integer
          minimum: 1
          maximum: 65535
        protocol:
          type: string
          enum: [http, https]
          default: http
        healthPath:
          type: string
          default: /health
        metadata:
          type: object
          additionalProperties:
            type: string
    RegistrationResult:
      type: object
      required: [serviceName, instanceId, namespace, dnsName, registeredAt, registrationId]
      properties:
        serviceName:
          type: string
        instanceId:
          type: string
        namespace:
          type: string
        dnsName:
          type: string
        registeredAt:
          type: string
          format: date-time
        registrationId:
          type: string
          format: uuid
    ServiceEndpoint:
      type: object
      required: [instanceId, host, port, ready, healthUrl, metadata]
      properties:
        instanceId:
          type: string
        host:
          type: string
        port:
          type: integer
        ready:
          type: boolean
        healthUrl:
          type: string
          format: uri
        metadata:
          type: object
          additionalProperties:
            type: string
    ServiceLookup:
      type: object
      required:
        - serviceName
        - namespace
        - dnsName
        - endpoints
        - resolvedAddresses
        - discoveredAt
      properties:
        serviceName:
          type: string
        namespace:
          type: string
        dnsName:
          type: string
        clusterIp:
          type: [string, 'null']
        endpoints:
          type: array
          items:
            $ref: '#/components/schemas/ServiceEndpoint'
        resolvedAddresses:
          type: array
          items:
            type: string
        discoveredAt:
          type: string
          format: date-time
    HeartbeatResult:
      type: object
      required:
        - serviceName
        - healthy
        - checkedInstances
        - healthyInstances
        - failedInstances
        - checkedAt
      properties:
        serviceName:
          type: string
        healthy:
          type: boolean
        checkedInstances:
          type: integer
        healthyInstances:
          type: integer
        failedInstances:
          type: array
          items:
            type: string
        checkedAt:
          type: string
          format: date-time
    Meta:
      type: object
      required: [total, page, limit]
      properties:
        total:
          type: integer
        page:
          type: integer
        limit:
          type: integer
    RegistrationEnvelope:
      type: object
      required: [data, meta, errors]
      properties:
        data:
          $ref: '#/components/schemas/RegistrationResult'
        meta:
          $ref: '#/components/schemas/Meta'
        errors:
          type: array
          items: {}
    LookupEnvelope:
      type: object
      required: [data, meta, errors]
      properties:
        data:
          $ref: '#/components/schemas/ServiceLookup'
        meta:
          $ref: '#/components/schemas/Meta'
        errors:
          type: array
          items: {}
    HeartbeatEnvelope:
      type: object
      required: [data, meta, errors]
      properties:
        data:
          $ref: '#/components/schemas/HeartbeatResult'
        meta:
          $ref: '#/components/schemas/Meta'
        errors:
          type: array
          items: {}
EOF

cp "$SERVICE_DIR/openapi/openapi.yaml" \
  "$SHARED_OPENAPI_DIR/discovery-service.openapi.yaml"

cat <<'EOF' > "$SERVICE_DIR/tests/unit/service_instance.rs"
use discovery_service::domain::service_instance::RegisterServiceRequest;
use std::collections::BTreeMap;

#[test]
fn validates_registration_request() {
    let request = RegisterServiceRequest {
        service_name: "catalog-service".to_string(),
        instance_id: "catalog-service-0".to_string(),
        namespace: Some("pecai".to_string()),
        host: "10.0.0.10".to_string(),
        port: 10050,
        protocol: "http".to_string(),
        health_path: "/health".to_string(),
        metadata: BTreeMap::new(),
    };

    assert!(request.validate().is_ok());
}

#[test]
fn rejects_invalid_health_path() {
    let request = RegisterServiceRequest {
        service_name: "catalog-service".to_string(),
        instance_id: "catalog-service-0".to_string(),
        namespace: Some("pecai".to_string()),
        host: "10.0.0.10".to_string(),
        port: 10050,
        protocol: "http".to_string(),
        health_path: "health".to_string(),
        metadata: BTreeMap::new(),
    };

    assert!(request.validate().is_err());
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
  /build/target/x86_64-unknown-linux-musl/release/discovery-service \
  /usr/local/bin/discovery-service
USER pecai
EXPOSE 9494
ENTRYPOINT ["/usr/local/bin/discovery-service"]
EOF

cat <<'EOF' > "$SERVICE_DIR/README.md"
# discovery-service

Kubernetes-native service registration and lookup for Peç.ai.

## Registration model

The service creates or reconciles:

1. A selectorless Kubernetes `Service`.
2. A manually managed `EndpointSlice`.
3. A legacy `Endpoints` projection for compatibility.

`EndpointSlice` is the primary source for lookup. `Endpoints` is used as a
compatibility fallback.

## DNS

Lookup returns the canonical service name:

```text
{service}.{namespace}.svc.{cluster-domain}
```

CoreDNS resolves the Service name inside the Kubernetes cluster.

## API

- `POST /discovery/register`
- `GET /discovery/lookup/{service_name}`
- `POST /discovery/heartbeat/{service_name}`
- `DELETE /discovery/deregister/{service_name}/{instance_id}`
- `GET /health`
- `GET /ready`
- `GET /metrics`
EOF

cat <<'EOF' > "$DEPLOY_DIR/serviceaccount.yaml"
apiVersion: v1
kind: ServiceAccount
metadata:
  name: discovery-service
  namespace: pecai
EOF

cat <<'EOF' > "$DEPLOY_DIR/rbac.yaml"
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: discovery-service-registry
  namespace: pecai
rules:
  - apiGroups: [""]
    resources: ["services", "endpoints"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: ["discovery.k8s.io"]
    resources: ["endpointslices"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: discovery-service-registry
  namespace: pecai
subjects:
  - kind: ServiceAccount
    name: discovery-service
    namespace: pecai
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: discovery-service-registry
EOF

cat <<'EOF' > "$DEPLOY_DIR/configmap.yaml"
apiVersion: v1
kind: ConfigMap
metadata:
  name: discovery-service
  namespace: pecai
data:
  SERVICE_HOST: "0.0.0.0"
  SERVICE_PORT: "9494"
  KUBERNETES_NAMESPACE: "pecai"
  CLUSTER_DOMAIN: "cluster.local"
  MULTI_TENANT_ENABLED: "true"
  JWT_AUDIENCE: "discovery-service"
  REQUEST_TIMEOUT_SECONDS: "10"
  HEARTBEAT_TIMEOUT_SECONDS: "5"
  HEARTBEAT_MAX_RETRIES: "3"
  HEARTBEAT_RETRY_DELAY_MS: "300"
  RATE_LIMIT_PER_SECOND: "100"
  CIRCUIT_BREAKER_FAILURE_THRESHOLD: "5"
  CIRCUIT_BREAKER_OPEN_SECONDS: "30"
  RUST_LOG: "discovery_service=info,tower_http=info,kube=info"
EOF

cat <<'EOF' > "$DEPLOY_DIR/secret.yaml"
apiVersion: v1
kind: Secret
metadata:
  name: discovery-service
  namespace: pecai
type: Opaque
stringData:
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
  name: discovery-service
  namespace: pecai
spec:
  selector:
    app.kubernetes.io/name: discovery-service
  ports:
    - name: http
      port: 9494
      targetPort: 9494
EOF

cat <<'EOF' > "$DEPLOY_DIR/deployment.yaml"
apiVersion: apps/v1
kind: Deployment
metadata:
  name: discovery-service
  namespace: pecai
  labels:
    app.kubernetes.io/name: discovery-service
    app.kubernetes.io/part-of: pecai
spec:
  replicas: 2
  selector:
    matchLabels:
      app.kubernetes.io/name: discovery-service
  template:
    metadata:
      labels:
        app.kubernetes.io/name: discovery-service
        app.kubernetes.io/part-of: pecai
    spec:
      serviceAccountName: discovery-service
      enableServiceLinks: false
      containers:
        - name: discovery-service
          image: localhost/pecai/discovery-service:latest
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 9494
              name: http
          envFrom:
            - configMapRef:
                name: discovery-service
            - secretRef:
                name: discovery-service
          readinessProbe:
            httpGet:
              path: /ready
              port: http
            initialDelaySeconds: 3
            periodSeconds: 10
          livenessProbe:
            httpGet:
              path: /health
              port: http
            initialDelaySeconds: 10
            periodSeconds: 20
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: "1"
              memory: 256Mi
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            runAsNonRoot: true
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

POD_NAME="discovery-service"
NETWORK_NAME="pecai"

podman network exists "$NETWORK_NAME" || podman network create "$NETWORK_NAME"
podman pod exists "$POD_NAME" && podman pod rm -f "$POD_NAME"
podman pod create --name "$POD_NAME" --network "$NETWORK_NAME" -p 9494:9494

cat >&2 <<'NOTICE'
The local Podman container can expose /health and validate HTTP behavior, but
Kubernetes registration requires an accessible Kubernetes API and mounted
service-account credentials or KUBECONFIG.
NOTICE

podman run -d --pod "$POD_NAME" --name discovery-service \
  -e SERVICE_PORT=9494 \
  -e KUBERNETES_NAMESPACE=pecai \
  -e CLUSTER_DOMAIN=cluster.local \
  -e MULTI_TENANT_ENABLED=true \
  -e JWT_ISSUER=http://host.containers.internal:9191/realms/pecai \
  -e JWT_AUDIENCE=discovery-service \
  -e JWT_PUBLIC_KEY_PEM="${JWT_PUBLIC_KEY_PEM:?JWT_PUBLIC_KEY_PEM is required}" \
  -v "${KUBECONFIG:-$HOME/.kube/config}:/home/pecai/.kube/config:ro,Z" \
  -e KUBECONFIG=/home/pecai/.kube/config \
  localhost/pecai/discovery-service:latest
EOF
chmod +x "$PODMAN_DIR/run-local.sh"

cat <<EOF > "$PEC_ROOT/README.discovery-service-rebuild.md"
# discovery-service rebuild

Generated at: $(date -Iseconds)

Canonical location:

\`\`\`text
pecai/backend/discovery-service
\`\`\`

The service uses Kubernetes Services and EndpointSlices as the primary
registration model, with a legacy Endpoints compatibility projection.
EOF

echo "Generated discovery-service under: $SERVICE_DIR"
echo "OpenAPI copied to: $SHARED_OPENAPI_DIR/discovery-service.openapi.yaml"
echo "Kubernetes manifests: $DEPLOY_DIR"
