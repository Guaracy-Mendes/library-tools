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

    pub async fn get(&self, tenant_id: Uuid, key: &str) -> Result<ConfigurationResponse, AppError> {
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

    pub async fn delete(&self, tenant_id: Uuid, actor_id: Uuid, key: &str) -> Result<(), AppError> {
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
