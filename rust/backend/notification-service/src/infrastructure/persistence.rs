use crate::{
    domain::{
        events::DomainEventEnvelope,
        notification::{DeliveryView, NotificationMessage},
    },
    error::AppResult,
};
use chrono::Utc;
use serde_json::Value;
use sqlx::{PgPool, Postgres, Transaction};
use uuid::Uuid;

#[derive(Clone)]
pub struct NotificationRepository {
    pool: PgPool,
}

impl NotificationRepository {
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    pub async fn ready(&self) -> AppResult<()> {
        sqlx::query("SELECT 1").execute(&self.pool).await?;
        Ok(())
    }

    async fn begin_tenant(
        &self,
        tenant_id: Option<Uuid>,
        is_global_admin: bool,
    ) -> AppResult<Transaction<'_, Postgres>> {
        let mut transaction = self.pool.begin().await?;
        sqlx::query("SELECT set_config('app.tenant_id', $1, true)")
            .bind(tenant_id.map(|value| value.to_string()).unwrap_or_default())
            .execute(&mut *transaction)
            .await?;
        sqlx::query("SELECT set_config('app.is_global_admin', $1, true)")
            .bind(if is_global_admin { "true" } else { "false" })
            .execute(&mut *transaction)
            .await?;
        Ok(transaction)
    }

    pub async fn claim_inbox(
        &self,
        message_id: Uuid,
        consumer_name: &str,
        attempt_number: i32,
        payload: &Value,
    ) -> AppResult<bool> {
        let result = sqlx::query_scalar::<_, Uuid>(
            r#"
            INSERT INTO logging_data.event_inbox
                (
                    id, message_id, consumer_name, attempt_number, payload,
                    processed_at, created_at, updated_at
                )
            VALUES
                ($1, $2, $3, $4, $5, now(), now(), now())
            ON CONFLICT (message_id, consumer_name, attempt_number) DO NOTHING
            RETURNING id
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(message_id)
        .bind(consumer_name)
        .bind(attempt_number)
        .bind(payload)
        .fetch_optional(&self.pool)
        .await?;

        Ok(result.is_some())
    }

    pub async fn ensure_delivery(&self, message: &NotificationMessage) -> AppResult<()> {
        let mut transaction = self.begin_tenant(Some(message.tenant_id), false).await?;
        sqlx::query(
            r#"
            INSERT INTO logging_data.notification_delivery
                (
                    id, message_id, tenant_id, channel, recipient_masked, template_key,
                    status, attempt_count, metadata, created_at, updated_at,
                    created_by, updated_by
                )
            VALUES
                ($1, $2, $3, $4, $5, $6, 'PENDING', 0, $7, now(), now(),
                 'messageConsumer', 'messageConsumer')
            ON CONFLICT (message_id) DO NOTHING
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(message.id)
        .bind(message.tenant_id)
        .bind(message.channel.as_str())
        .bind(mask_recipient(&message.recipient))
        .bind(&message.template_key)
        .bind(&message.metadata)
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;

        Ok(())
    }

    pub async fn mark_retrying(
        &self,
        message: &NotificationMessage,
        attempt: u32,
        error: &str,
    ) -> AppResult<()> {
        let mut transaction = self.begin_tenant(Some(message.tenant_id), false).await?;
        update_delivery(
            &mut transaction,
            message.id,
            "RETRYING",
            attempt,
            None,
            Some(error),
        )
        .await?;
        insert_attempt(
            &mut transaction,
            message,
            attempt,
            "RETRYING",
            None,
            Some(error),
        )
        .await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn mark_delivered(
        &self,
        message: &NotificationMessage,
        attempt: u32,
        provider_reference: &str,
        event: &DomainEventEnvelope,
    ) -> AppResult<()> {
        let mut transaction = self.begin_tenant(Some(message.tenant_id), false).await?;
        update_delivery(
            &mut transaction,
            message.id,
            "DELIVERED",
            attempt,
            Some(provider_reference),
            None,
        )
        .await?;
        insert_attempt(
            &mut transaction,
            message,
            attempt,
            "DELIVERED",
            Some(provider_reference),
            None,
        )
        .await?;
        insert_outbox(&mut transaction, event).await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn mark_failed(
        &self,
        message: &NotificationMessage,
        attempt: u32,
        error: &str,
        event: &DomainEventEnvelope,
    ) -> AppResult<()> {
        let mut transaction = self.begin_tenant(Some(message.tenant_id), false).await?;
        update_delivery(
            &mut transaction,
            message.id,
            "FAILED",
            attempt,
            None,
            Some(error),
        )
        .await?;
        insert_attempt(
            &mut transaction,
            message,
            attempt,
            "FAILED",
            None,
            Some(error),
        )
        .await?;
        insert_outbox(&mut transaction, event).await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn persist_log(
        &self,
        tenant_id: Option<Uuid>,
        source: &str,
        level: &str,
        correlation_id: Option<Uuid>,
        data: Value,
    ) -> AppResult<Uuid> {
        let id = Uuid::new_v4();
        let mut transaction = self.begin_tenant(tenant_id, false).await?;
        sqlx::query(
            r#"
            INSERT INTO logging_data.logging
                (
                    id, tenant_id, source, level, correlation_id, data,
                    created_at, updated_at, created_by, updated_by
                )
            VALUES
                ($1, $2, $3, $4, $5, $6, now(), now(), 'LogConsumer', 'LogConsumer')
            "#,
        )
        .bind(id)
        .bind(tenant_id)
        .bind(source)
        .bind(level)
        .bind(correlation_id)
        .bind(data)
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;

        Ok(id)
    }

    pub async fn get_delivery(&self, id: Uuid, tenant_id: Uuid) -> AppResult<Option<DeliveryView>> {
        let mut transaction = self.begin_tenant(Some(tenant_id), false).await?;
        let row = sqlx::query_as::<_, DeliveryRow>(
            r#"
            SELECT id, message_id, tenant_id, channel, recipient_masked, status,
                   attempt_count, provider_reference, last_error, created_at, updated_at
            FROM logging_data.notification_delivery
            WHERE id = $1 AND tenant_id = $2 AND deleted_at IS NULL
            "#,
        )
        .bind(id)
        .bind(tenant_id)
        .fetch_optional(&mut *transaction)
        .await?;
        transaction.commit().await?;

        Ok(row.map(DeliveryView::from))
    }

    pub async fn fetch_outbox_batch(&self, limit: i64) -> AppResult<Vec<OutboxRow>> {
        let mut transaction = self.begin_tenant(None, true).await?;
        let rows = sqlx::query_as::<_, OutboxRow>(
            r#"
            SELECT id, event_name, aggregate_id, tenant_id, payload, attempts
            FROM logging_data.event_outbox
            WHERE published_at IS NULL
              AND available_at <= now()
            ORDER BY created_at
            LIMIT $1
            "#,
        )
        .bind(limit)
        .fetch_all(&mut *transaction)
        .await?;
        transaction.commit().await?;

        Ok(rows)
    }

    pub async fn mark_outbox_published(&self, id: Uuid) -> AppResult<()> {
        let mut transaction = self.begin_tenant(None, true).await?;
        sqlx::query(
            r#"
            UPDATE logging_data.event_outbox
            SET published_at = now(), updated_at = now(), last_error = NULL
            WHERE id = $1
            "#,
        )
        .bind(id)
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(())
    }

    pub async fn mark_outbox_failed(&self, id: Uuid, error: &str) -> AppResult<()> {
        let mut transaction = self.begin_tenant(None, true).await?;
        sqlx::query(
            r#"
            UPDATE logging_data.event_outbox
            SET attempts = attempts + 1,
                last_error = $2,
                available_at = now() + make_interval(secs => LEAST(300, power(2, attempts + 1)::int)),
                updated_at = now()
            WHERE id = $1
            "#,
        )
        .bind(id)
        .bind(error)
        .execute(&mut *transaction)
        .await?;
        transaction.commit().await?;
        Ok(())
    }
}

async fn update_delivery(
    transaction: &mut Transaction<'_, Postgres>,
    message_id: Uuid,
    status: &str,
    attempt: u32,
    provider_reference: Option<&str>,
    error: Option<&str>,
) -> AppResult<()> {
    sqlx::query(
        r#"
        UPDATE logging_data.notification_delivery
        SET status = $2,
            attempt_count = $3,
            provider_reference = COALESCE($4, provider_reference),
            last_error = $5,
            delivered_at = CASE WHEN $2 = 'DELIVERED' THEN now() ELSE delivered_at END,
            failed_at = CASE WHEN $2 = 'FAILED' THEN now() ELSE failed_at END,
            updated_at = now(),
            updated_by = 'messageConsumer'
        WHERE message_id = $1
        "#,
    )
    .bind(message_id)
    .bind(status)
    .bind(attempt as i32)
    .bind(provider_reference)
    .bind(error)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

async fn insert_attempt(
    transaction: &mut Transaction<'_, Postgres>,
    message: &NotificationMessage,
    attempt: u32,
    status: &str,
    provider_reference: Option<&str>,
    error: Option<&str>,
) -> AppResult<()> {
    sqlx::query(
        r#"
        INSERT INTO logging_data.notification_attempt
            (
                id, message_id, tenant_id, channel, attempt_number, status,
                provider_reference, error_message, attempted_at,
                created_at, updated_at, created_by, updated_by
            )
        VALUES
            ($1, $2, $3, $4, $5, $6, $7, $8, now(), now(), now(),
             'messageConsumer', 'messageConsumer')
        "#,
    )
    .bind(Uuid::new_v4())
    .bind(message.id)
    .bind(message.tenant_id)
    .bind(message.channel.as_str())
    .bind(attempt as i32)
    .bind(status)
    .bind(provider_reference)
    .bind(error)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

async fn insert_outbox(
    transaction: &mut Transaction<'_, Postgres>,
    event: &DomainEventEnvelope,
) -> AppResult<()> {
    sqlx::query(
        r#"
        INSERT INTO logging_data.event_outbox
            (
                id, event_name, event_version, aggregate_id, aggregate_type,
                tenant_id, correlation_id, causation_id, payload, available_at,
                created_at, updated_at, created_by, updated_by
            )
        VALUES
            ($1, $2, $3, $4, $5, $6, $7, $8, $9, now(), now(), now(),
             'notification-service', 'notification-service')
        "#,
    )
    .bind(event.event_id)
    .bind(&event.event_name)
    .bind(event.event_version as i32)
    .bind(event.aggregate_id)
    .bind(&event.aggregate_type)
    .bind(event.tenant_id)
    .bind(event.correlation_id)
    .bind(event.causation_id)
    .bind(serde_json::to_value(event)?)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

fn mask_recipient(recipient: &str) -> String {
    let chars: Vec<char> = recipient.chars().collect();
    if chars.len() <= 4 {
        return "****".to_owned();
    }

    format!(
        "{}***{}",
        chars.iter().take(2).collect::<String>(),
        chars.iter().rev().take(2).rev().collect::<String>()
    )
}

#[derive(sqlx::FromRow)]
struct DeliveryRow {
    id: Uuid,
    message_id: Uuid,
    tenant_id: Uuid,
    channel: String,
    recipient_masked: String,
    status: String,
    attempt_count: i32,
    provider_reference: Option<String>,
    last_error: Option<String>,
    created_at: chrono::DateTime<Utc>,
    updated_at: chrono::DateTime<Utc>,
}

impl From<DeliveryRow> for DeliveryView {
    fn from(row: DeliveryRow) -> Self {
        Self {
            id: row.id,
            message_id: row.message_id,
            tenant_id: row.tenant_id,
            channel: row.channel,
            recipient_masked: row.recipient_masked,
            status: row.status,
            attempt_count: row.attempt_count,
            provider_reference: row.provider_reference,
            last_error: row.last_error,
            created_at: row.created_at,
            updated_at: row.updated_at,
        }
    }
}

#[derive(Debug, Clone, sqlx::FromRow)]
pub struct OutboxRow {
    pub id: Uuid,
    pub event_name: String,
    pub aggregate_id: Uuid,
    pub tenant_id: Uuid,
    pub payload: Value,
    pub attempts: i32,
}
