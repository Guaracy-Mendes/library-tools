CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE SCHEMA IF NOT EXISTS iam_data;

CREATE TABLE IF NOT EXISTS iam_data.tenants (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id UUID NOT NULL UNIQUE,
    plan VARCHAR(20) NOT NULL DEFAULT 'FREE'
        CHECK (plan IN ('FREE', 'PRO', 'ENTERPRISE')),
    active BOOLEAN NOT NULL DEFAULT TRUE,
    feature_flags JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

CREATE TABLE IF NOT EXISTS iam_data.refresh_tokens (
    id UUID PRIMARY KEY,
    tenant_id UUID NOT NULL,
    user_id UUID NOT NULL,
    token_hash TEXT NOT NULL UNIQUE,
    replaced_by_hash TEXT,
    expires_at TIMESTAMPTZ NOT NULL,
    revoked_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL,
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

CREATE INDEX IF NOT EXISTS refresh_tokens_user_idx
    ON iam_data.refresh_tokens (tenant_id, user_id)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS refresh_tokens_active_idx
    ON iam_data.refresh_tokens (token_hash)
    WHERE revoked_at IS NULL AND deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS iam_data.password_reset_tokens (
    id UUID PRIMARY KEY,
    tenant_id UUID NOT NULL,
    user_id UUID NOT NULL,
    token_hash TEXT NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    consumed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL,
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

CREATE TABLE IF NOT EXISTS iam_data.audit_log (
    id UUID PRIMARY KEY,
    tenant_id UUID NOT NULL,
    actor_id UUID,
    action VARCHAR(100) NOT NULL,
    resource_type VARCHAR(100) NOT NULL,
    resource_id VARCHAR(255),
    data JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL,
    deleted_at TIMESTAMPTZ,
    created_by UUID,
    updated_by UUID,
    deleted_by UUID
);

INSERT INTO iam_data.tenants (
    tenant_id, plan, active, feature_flags, created_by, updated_by
) VALUES (
    '00000000-0000-0000-0000-000000000000', 'FREE', TRUE, '{}'::jsonb, NULL, NULL
) ON CONFLICT (tenant_id) DO NOTHING;

ALTER TABLE iam_data.tenants ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam_data.refresh_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam_data.password_reset_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam_data.audit_log ENABLE ROW LEVEL SECURITY;

ALTER TABLE iam_data.tenants FORCE ROW LEVEL SECURITY;
ALTER TABLE iam_data.refresh_tokens FORCE ROW LEVEL SECURITY;
ALTER TABLE iam_data.password_reset_tokens FORCE ROW LEVEL SECURITY;
ALTER TABLE iam_data.audit_log FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tenants_tenant_policy ON iam_data.tenants;
CREATE POLICY tenants_tenant_policy ON iam_data.tenants
USING (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);

DROP POLICY IF EXISTS refresh_tokens_tenant_policy ON iam_data.refresh_tokens;
CREATE POLICY refresh_tokens_tenant_policy ON iam_data.refresh_tokens
USING (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);

DROP POLICY IF EXISTS password_reset_tenant_policy ON iam_data.password_reset_tokens;
CREATE POLICY password_reset_tenant_policy ON iam_data.password_reset_tokens
USING (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);

DROP POLICY IF EXISTS audit_log_tenant_policy ON iam_data.audit_log;
CREATE POLICY audit_log_tenant_policy ON iam_data.audit_log
USING (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    current_setting('app.is_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);
