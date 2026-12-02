use axum::http::{HeaderMap, HeaderValue};
use iam_service::{config::Settings, tenant::resolve_tenant};
use uuid::Uuid;

#[test]
fn header_uuid_has_priority_over_default() {
    let tenant_id = Uuid::new_v4();
    let mut headers = HeaderMap::new();
    headers.insert(
        "x-tenant-id",
        HeaderValue::from_str(&tenant_id.to_string()).expect("valid header"),
    );
    let settings = Settings {
        app_env: "test".into(),
        service_name: "iam-service".into(),
        http_host: "127.0.0.1".into(),
        http_port: 9191,
        database_url: "postgres://unused".into(),
        keycloak_internal_url: "http://127.0.0.1:8080".into(),
        keycloak_public_url: "http://localhost:9191".into(),
        keycloak_realm: "pecai".into(),
        keycloak_admin_realm: "master".into(),
        automation_client_id: "automation-client".into(),
        automation_client_secret: "secret".into(),
        login_client_id: "iam-api".into(),
        login_client_secret: "secret".into(),
        resource_server_client_id: "iam-api".into(),
        notification_service_url: "http://notification".into(),
        notification_internal_token: "internal-secret".into(),
        password_reset_public_url: "http://frontend/reset".into(),
        access_token_ttl_seconds: 900,
        refresh_token_ttl_seconds: 43_200,
        password_reset_ttl_seconds: 900,
        bcrypt_cost: 12,
        login_rate_limit_per_minute: 3,
        request_timeout_ms: 7_000,
        request_retry_attempts: 3,
        circuit_breaker_failure_threshold: 5,
        circuit_breaker_reset_seconds: 30,
        multi_tenant_enabled: true,
        default_tenant_id: Uuid::nil(),
        default_locale: "pt-BR".into(),
    };

    assert_eq!(
        resolve_tenant(&headers, &settings).expect("valid tenant"),
        tenant_id
    );
}
