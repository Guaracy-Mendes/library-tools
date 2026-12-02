CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE SCHEMA IF NOT EXISTS logging_data;

CREATE TABLE IF NOT EXISTS logging_data.logging (
    id UUID PRIMARY KEY,
    tenant_id UUID NULL,
    source VARCHAR(120) NOT NULL,
    level VARCHAR(20) NOT NULL DEFAULT 'INFO',
    correlation_id UUID NULL,
    data JSONB NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL
);

CREATE INDEX IF NOT EXISTS idx_logging_tenant_created
    ON logging_data.logging (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_logging_source_created
    ON logging_data.logging (source, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_logging_data_gin
    ON logging_data.logging USING GIN (data);

CREATE TABLE IF NOT EXISTS logging_data.notification_delivery (
    id UUID PRIMARY KEY,
    message_id UUID NOT NULL UNIQUE,
    tenant_id UUID NOT NULL,
    channel VARCHAR(20) NOT NULL,
    recipient_masked VARCHAR(320) NOT NULL,
    template_key VARCHAR(200) NOT NULL,
    status VARCHAR(20) NOT NULL,
    attempt_count INTEGER NOT NULL DEFAULT 0,
    provider_reference VARCHAR(255) NULL,
    last_error TEXT NULL,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    delivered_at TIMESTAMPTZ NULL,
    failed_at TIMESTAMPTZ NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL,
    CONSTRAINT chk_notification_delivery_status
        CHECK (status IN ('PENDING', 'RETRYING', 'DELIVERED', 'FAILED')),
    CONSTRAINT chk_notification_delivery_channel
        CHECK (channel IN ('SMS', 'EMAIL', 'WHATSAPP'))
);

CREATE INDEX IF NOT EXISTS idx_notification_delivery_tenant_status
    ON logging_data.notification_delivery (tenant_id, status, created_at DESC);

CREATE TABLE IF NOT EXISTS logging_data.notification_attempt (
    id UUID PRIMARY KEY,
    message_id UUID NOT NULL,
    tenant_id UUID NOT NULL,
    channel VARCHAR(20) NOT NULL,
    attempt_number INTEGER NOT NULL,
    status VARCHAR(20) NOT NULL,
    provider_reference VARCHAR(255) NULL,
    error_message TEXT NULL,
    attempted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL,
    UNIQUE (message_id, attempt_number)
);

CREATE INDEX IF NOT EXISTS idx_notification_attempt_message
    ON logging_data.notification_attempt (message_id, attempt_number);
