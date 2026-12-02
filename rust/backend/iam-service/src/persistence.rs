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
    pub tenant_id: Uuid,
    pub user_id: Uuid,
    pub token_hash: String,
    pub expires_at: DateTime<Utc>,
    pub revoked_at: Option<DateTime<Utc>>,
}

#[derive(Debug, sqlx::FromRow)]
pub struct PasswordResetRecord {
    pub id: Uuid,
    pub tenant_id: Uuid,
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
        tenant_id: Uuid,
        is_admin: bool,
    ) -> Result<Transaction<'_, Postgres>, ApiError> {
        let mut transaction = self.pool.begin().await?;
        sqlx::query("SELECT set_config('app.tenant_id', $1, true)")
            .bind(tenant_id.to_string())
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
        tenant_id: Uuid,
        user_id: Uuid,
        token_hash: &str,
        expires_at: DateTime<Utc>,
        actor_id: Uuid,
    ) -> Result<Uuid, ApiError> {
        let id = Uuid::new_v4();
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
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
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(id)
    }

    pub async fn find_active_refresh(
        &self,
        token_hash: &str,
    ) -> Result<Option<RefreshTokenRecord>, ApiError> {
        let mut transaction = self.begin_tenant(Uuid::nil(), true).await?;
        let record = sqlx::query_as::<_, RefreshTokenRecord>(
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
        .fetch_optional(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(record)
    }

    pub async fn rotate_refresh(
        &self,
        tenant_id: Uuid,
        old_hash: &str,
        new_hash: &str,
        actor_id: Uuid,
    ) -> Result<(), ApiError> {
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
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
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(())
    }

    /// Consume and replace in one transaction so parallel refreshes cannot both succeed.
    pub async fn replace_refresh(
        &self,
        tenant_id: Uuid,
        old_hash: &str,
        new_hash: &str,
        expires_at: DateTime<Utc>,
        actor_id: Uuid,
    ) -> Result<(), ApiError> {
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
        let consumed = sqlx::query(
            "UPDATE iam_data.refresh_tokens SET revoked_at = now(), replaced_by_hash = $2,
             updated_at = now(), updated_by = $3 WHERE token_hash = $1
             AND revoked_at IS NULL AND deleted_at IS NULL AND expires_at > now()",
        )
        .bind(old_hash)
        .bind(new_hash)
        .bind(actor_id)
        .execute(&mut *transaction)
        .await?;
        if consumed.rows_affected() != 1 {
            return Err(ApiError::Unauthorized);
        }
        sqlx::query(
            "INSERT INTO iam_data.refresh_tokens (id, tenant_id, user_id, token_hash,
             expires_at, created_at, updated_at, created_by, updated_by)
             VALUES ($1, $2, $3, $4, $5, now(), now(), $3, $3)",
        )
        .bind(Uuid::new_v4())
        .bind(tenant_id)
        .bind(actor_id)
        .bind(new_hash)
        .bind(expires_at)
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn revoke_refresh(
        &self,
        tenant_id: Uuid,
        token_hash: &str,
        actor_id: Uuid,
    ) -> Result<(), ApiError> {
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
        sqlx::query(
            r#"
            UPDATE iam_data.refresh_tokens
            SET revoked_at = now(), updated_at = now(), updated_by = $2
            WHERE token_hash = $1 AND revoked_at IS NULL
            "#,
        )
        .bind(token_hash)
        .bind(actor_id)
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn create_reset_token(
        &self,
        id: Uuid,
        tenant_id: Uuid,
        user_id: Uuid,
        token_hash: &str,
        expires_at: DateTime<Utc>,
        actor_id: Uuid,
    ) -> Result<(), ApiError> {
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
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
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn consume_reset_token(
        &self,
        id: Uuid,
        secret: &str,
        actor_id: Uuid,
    ) -> Result<PasswordResetRecord, ApiError> {
        let mut lookup = self.begin_tenant(Uuid::nil(), true).await?;
        let record = sqlx::query_as::<_, PasswordResetRecord>(
            r#"
            SELECT id, tenant_id, user_id, token_hash, expires_at, consumed_at
            FROM iam_data.password_reset_tokens
            WHERE id = $1 AND deleted_at IS NULL
            "#,
        )
        .bind(id)
        .fetch_optional(&mut *lookup)
        .await?
        .ok_or(ApiError::Unauthorized)?;
        lookup.commit().await?;

        if record.consumed_at.is_some()
            || record.expires_at <= Utc::now()
            || !verify(secret, &record.token_hash)
                .map_err(|error| ApiError::Internal(error.to_string()))?
        {
            return Err(ApiError::Unauthorized);
        }

        let mut transaction = self.begin_tenant(record.tenant_id, false).await?;
        let consumed = sqlx::query(
            r#"
            UPDATE iam_data.password_reset_tokens
            SET consumed_at = now(), updated_at = now(), updated_by = $2
            WHERE id = $1 AND consumed_at IS NULL AND expires_at > now()
            "#,
        )
        .bind(id)
        .bind(actor_id)
        .execute(&mut *transaction)
        .await?;
        if consumed.rows_affected() != 1 {
            return Err(ApiError::Unauthorized);
        }
        transaction.commit().await?;

        Ok(record)
    }

    pub async fn tenant_context(&self, tenant_id: Uuid) -> Result<Value, ApiError> {
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
        let record: Option<(String, Value)> = sqlx::query_as(
            r#"
            SELECT plan, feature_flags
            FROM iam_data.tenants
            WHERE tenant_id = $1 AND active = true AND deleted_at IS NULL
            "#,
        )
        .bind(tenant_id)
        .fetch_optional(&mut *transaction)
        .await?;
        transaction.commit().await?;

        Ok(record
            .map(|(plan, feature_flags)| {
                json!({
                    "tenantId": tenant_id,
                    "plan": plan,
                    "featureFlags": feature_flags
                })
            })
            .unwrap_or_else(|| {
                json!({
                    "tenantId": tenant_id,
                    "plan": "FREE",
                    "featureFlags": {}
                })
            }))
    }

    pub async fn audit(
        &self,
        tenant_id: Uuid,
        actor_id: Option<Uuid>,
        action: &str,
        resource_type: &str,
        resource_id: Option<&str>,
        data: Value,
    ) -> Result<(), ApiError> {
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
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
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(())
    }
}
