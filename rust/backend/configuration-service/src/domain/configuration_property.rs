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
#[sqlx(
    type_name = "configuration_data.storage_target",
    rename_all = "UPPERCASE"
)]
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

#[derive(Debug, Clone, Serialize)]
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
