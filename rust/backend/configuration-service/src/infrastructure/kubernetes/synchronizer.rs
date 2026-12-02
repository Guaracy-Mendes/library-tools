use crate::{
    config::Settings,
    domain::configuration_property::{ConfigurationProperty, StorageTarget},
    error::AppError,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use k8s_openapi::api::core::v1::{ConfigMap, Secret};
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
            return Err(AppError::Kubernetes("circuit breaker is open".to_string()));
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

        Err(last_error
            .unwrap_or_else(|| AppError::Kubernetes("unknown synchronization failure".to_string())))
    }

    async fn synchronize_once(&self, property: &ConfigurationProperty) -> Result<(), AppError> {
        let name = resource_name(property.tenant_id, &property.key);

        match property.storage_target {
            StorageTarget::ConfigMap => {
                let api: Api<ConfigMap> =
                    Api::namespaced(self.client.clone(), &self.settings.kubernetes_namespace);
                let data = BTreeMap::from([
                    (
                        "encryptedValue".to_string(),
                        property.encrypted_value.clone(),
                    ),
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
