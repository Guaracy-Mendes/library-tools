CREATE TABLE IF NOT EXISTS logging_data.event_inbox (
    id UUID PRIMARY KEY,
    message_id UUID NOT NULL,
    consumer_name VARCHAR(180) NOT NULL,
    attempt_number INTEGER NOT NULL DEFAULT 1,
    payload JSONB NOT NULL,
    processed_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL DEFAULT 'notification-service',
    updated_by VARCHAR(120) NOT NULL DEFAULT 'notification-service',
    deleted_by VARCHAR(120) NULL,
    UNIQUE (message_id, consumer_name, attempt_number)
);

CREATE TABLE IF NOT EXISTS logging_data.event_outbox (
    id UUID PRIMARY KEY,
    event_name VARCHAR(180) NOT NULL,
    event_version INTEGER NOT NULL,
    aggregate_id UUID NOT NULL,
    aggregate_type VARCHAR(120) NOT NULL,
    tenant_id UUID NOT NULL,
    correlation_id UUID NULL,
    causation_id UUID NULL,
    payload JSONB NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    available_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    published_at TIMESTAMPTZ NULL,
    last_error TEXT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ NULL,
    created_by VARCHAR(120) NOT NULL,
    updated_by VARCHAR(120) NOT NULL,
    deleted_by VARCHAR(120) NULL
);

CREATE INDEX IF NOT EXISTS idx_notification_outbox_pending
    ON logging_data.event_outbox (available_at, created_at)
    WHERE published_at IS NULL;
