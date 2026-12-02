use crate::{
    domain::configuration_property::{ConfigurationProperty, CreateConfigurationRequest},
    error::AppError,
};
use sqlx::{PgPool, Postgres, Transaction};
use uuid::Uuid;

#[derive(Clone)]
pub struct ConfigurationRepository {
    pool: PgPool,
}

impl ConfigurationRepository {
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    async fn begin_tenant(&self, tenant_id: Uuid) -> Result<Transaction<'_, Postgres>, AppError> {
        let mut transaction = self.pool.begin().await?;
        sqlx::query("SELECT set_config('app.current_tenant_id', $1, true)")
            .bind(tenant_id.to_string())
            .execute(&mut *transaction)
            .await?;
        Ok(transaction)
    }

    pub async fn find_active(
        &self,
        tenant_id: Uuid,
        key: &str,
    ) -> Result<Option<ConfigurationProperty>, AppError> {
        let mut transaction = self.begin_tenant(tenant_id).await?;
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
        .fetch_optional(&mut *transaction)
        .await?;
        transaction.commit().await?;

        Ok(result)
    }

    pub async fn upsert(
        &self,
        tenant_id: Uuid,
        actor_id: Uuid,
        request: &CreateConfigurationRequest,
    ) -> Result<ConfigurationProperty, AppError> {
        let mut transaction = self.begin_tenant(tenant_id).await?;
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
        .fetch_one(&mut *transaction)
        .await?;
        transaction.commit().await?;

        Ok(value)
    }

    pub async fn soft_delete(
        &self,
        tenant_id: Uuid,
        actor_id: Uuid,
        key: &str,
    ) -> Result<(), AppError> {
        let mut transaction = self.begin_tenant(tenant_id).await?;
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
        .execute(&mut *transaction)
        .await?;

        if result.rows_affected() == 0 {
            return Err(AppError::NotFound);
        }

        transaction.commit().await?;
        Ok(())
    }
}
