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
