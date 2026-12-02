ALTER TABLE logging_data.logging ENABLE ROW LEVEL SECURITY;
ALTER TABLE logging_data.notification_delivery ENABLE ROW LEVEL SECURITY;
ALTER TABLE logging_data.notification_attempt ENABLE ROW LEVEL SECURITY;
ALTER TABLE logging_data.event_outbox ENABLE ROW LEVEL SECURITY;

ALTER TABLE logging_data.logging FORCE ROW LEVEL SECURITY;
ALTER TABLE logging_data.notification_delivery FORCE ROW LEVEL SECURITY;
ALTER TABLE logging_data.notification_attempt FORCE ROW LEVEL SECURITY;
ALTER TABLE logging_data.event_outbox FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS logging_tenant_isolation ON logging_data.logging;
CREATE POLICY logging_tenant_isolation
ON logging_data.logging
USING (
    tenant_id IS NULL
    OR current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    tenant_id IS NULL
    OR current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);

DROP POLICY IF EXISTS notification_delivery_tenant_isolation
ON logging_data.notification_delivery;
CREATE POLICY notification_delivery_tenant_isolation
ON logging_data.notification_delivery
USING (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);

DROP POLICY IF EXISTS notification_attempt_tenant_isolation
ON logging_data.notification_attempt;
CREATE POLICY notification_attempt_tenant_isolation
ON logging_data.notification_attempt
USING (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);

DROP POLICY IF EXISTS event_outbox_tenant_isolation
ON logging_data.event_outbox;
CREATE POLICY event_outbox_tenant_isolation
ON logging_data.event_outbox
USING (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
)
WITH CHECK (
    current_setting('app.is_global_admin', true) = 'true'
    OR tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid
);
