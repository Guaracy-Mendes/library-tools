use axum::http::HeaderMap;
use uuid::Uuid;

use crate::{config::Settings, error::ApiError, models::AuthContext};

pub fn resolve_tenant(headers: &HeaderMap, settings: &Settings) -> Result<Uuid, ApiError> {
    if !settings.multi_tenant_enabled {
        return Ok(settings.default_tenant_id);
    }

    if let Some(value) = headers
        .get("x-tenant-id")
        .and_then(|value| value.to_str().ok())
        .filter(|value| !value.trim().is_empty())
    {
        return Uuid::parse_str(value.trim()).map_err(|_| {
            ApiError::Validation("o cabeçalho X-Tenant-ID deve conter um UUID válido".to_string())
        });
    }

    Ok(settings.default_tenant_id)
}

pub fn enforce_tenant(request_tenant: Uuid, auth: &AuthContext) -> Result<(), ApiError> {
    if auth.roles.iter().any(|role| role == "SYSTEM") {
        return Ok(());
    }

    if auth.tenant_id != request_tenant {
        return Err(ApiError::Forbidden(
            "cross-tenant access is not allowed".to_string(),
        ));
    }

    Ok(())
}
