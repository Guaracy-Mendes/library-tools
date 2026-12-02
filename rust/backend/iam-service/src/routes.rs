use std::net::SocketAddr;

use axum::{
    extract::{ConnectInfo, Path, Query, State},
    http::{HeaderMap, StatusCode},
    response::{Html, IntoResponse},
    routing::{delete, get, post, put},
    Json, Router,
};
use bcrypt::hash;
use chrono::{Duration, Utc};
use rand::{distr::Alphanumeric, RngExt};
use serde_json::{json, Value};
use uuid::Uuid;
use validator::Validate;

use crate::{
    error::ApiError,
    i18n::locale_from_headers,
    models::{
        ApiEnvelope, AssignResourceRequest, AssignUserRoleRequest, ChangePasswordRequest,
        CreateResourceRequest, CreateRoleRequest, CreateUserRequest, HealthResponse,
        InternalNotificationMessage, KeycloakTokenResponse, ListUsersQuery, LoginRequest,
        LogoutRequest, PasswordResetAccepted, PasswordResetRequest, RefreshRequest,
    },
    proxy::proxy_keycloak,
    security::{
        decode_claims_from_trusted_token, hash_token, require_role_assignment, require_roles,
    },
    state::AppState,
    tenant::{enforce_tenant, resolve_tenant},
};

pub fn router(state: AppState) -> Router {
    let exposure = crate::exposure::current();
    let mut router = operational_router(state.clone());
    if exposure.password_login {
        router = router.merge(auth_router(state.clone()));
    }
    if exposure.management_api {
        router = router.merge(management_router(state.clone()));
    }
    router.fallback(axum::routing::any(proxy_keycloak).with_state(state))
}

pub fn operational_router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/metrics", get(metrics))
        .route("/docs", get(docs))
        .route("/openapi.yaml", get(openapi))
        .with_state(state)
}

pub fn auth_router(state: AppState) -> Router {
    Router::new()
        .route("/auth/login", post(login))
        .route("/auth/refresh", post(refresh))
        .route("/auth/logout", post(logout))
        .route("/auth/users", post(register_user))
        .route("/auth/users/{id}/password", put(request_password_reset))
        .route("/auth/change-password", put(change_password))
        .with_state(state)
}

pub fn management_router(state: AppState) -> Router {
    Router::new()
        .route("/iam/users", get(list_users).post(create_iam_user))
        .route("/iam/users/{id}", delete(delete_user))
        .route("/iam/roles", post(create_role))
        .route("/iam/role/{name}", delete(delete_role))
        .route("/iam/resources", post(create_resource))
        .route("/iam/resource/{id}", delete(delete_resource))
        .route("/iam/resources/assign", post(assign_resources))
        .route("/iam/users/assign-role", post(assign_user_role))
        .with_state(state)
}

async fn health(State(state): State<AppState>) -> impl IntoResponse {
    let database_ok = sqlx::query_scalar::<_, i32>("SELECT 1")
        .fetch_one(&state.database.pool)
        .await
        .is_ok();
    let keycloak_ok = state.keycloak.realm_available().await;
    let healthy = database_ok && keycloak_ok;

    (
        if healthy {
            StatusCode::OK
        } else {
            StatusCode::SERVICE_UNAVAILABLE
        },
        Json(ApiEnvelope::one(HealthResponse {
            service: state.settings.service_name.clone(),
            status: if healthy { "UP" } else { "DEGRADED" }.to_string(),
            database: if database_ok { "UP" } else { "DOWN" }.to_string(),
            keycloak: if keycloak_ok { "UP" } else { "DOWN" }.to_string(),
            timestamp: Utc::now(),
        })),
    )
}

async fn metrics(State(state): State<AppState>) -> String {
    state.metrics.render()
}

async fn docs() -> Html<&'static str> {
    Html(
        r#"<!doctype html><html><head><meta charset="utf-8"><title>iam-service</title><link rel="stylesheet" href="https://unpkg.com/swagger-ui-dist@5/swagger-ui.css"></head><body><div id="swagger-ui"></div><script src="https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js"></script><script>SwaggerUIBundle({url:'/openapi.yaml',dom_id:'#swagger-ui'});</script></body></html>"#,
    )
}

async fn openapi() -> &'static str {
    include_str!("../openapi/openapi.yaml")
}

async fn login(
    State(state): State<AppState>,
    ConnectInfo(address): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<LoginRequest>,
) -> Result<Json<ApiEnvelope<KeycloakTokenResponse>>, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    state.login_rate_limiter.check(&address.ip().to_string())?;

    let requested_tenant = request
        .tenant_id
        .unwrap_or(resolve_tenant(&headers, &state.settings)?);

    let token = state
        .keycloak
        .password_token(&request.email, &request.password)
        .await?;
    let claims = decode_claims_from_trusted_token(&token.access_token)?;
    let token_tenant = claims
        .tenant_id
        .as_deref()
        .map(Uuid::parse_str)
        .transpose()
        .map_err(|_| ApiError::Unauthorized)?
        .unwrap_or(state.settings.default_tenant_id);

    if state.settings.multi_tenant_enabled
        && requested_tenant != token_tenant
        && !claims.effective_roles().iter().any(|role| role == "SYSTEM")
    {
        return Err(ApiError::Forbidden(
            "the authenticated user does not belong to the requested tenant".to_string(),
        ));
    }

    let user_id = Uuid::parse_str(&claims.sub).map_err(|_| ApiError::Unauthorized)?;
    let expires_at = Utc::now()
        + Duration::seconds(
            token
                .refresh_expires_in
                .unwrap_or(state.settings.refresh_token_ttl_seconds),
        );

    state
        .database
        .store_refresh_token(
            token_tenant,
            user_id,
            &hash_token(&token.refresh_token),
            expires_at,
            user_id,
        )
        .await?;

    metrics::counter!("iam_login_success_total").increment(1);
    Ok(Json(ApiEnvelope::one(token)))
}

async fn refresh(
    State(state): State<AppState>,
    Json(request): Json<RefreshRequest>,
) -> Result<Json<ApiEnvelope<KeycloakTokenResponse>>, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;

    let old_hash = hash_token(&request.refresh_token);
    let existing = state
        .database
        .find_active_refresh(&old_hash)
        .await?
        .ok_or(ApiError::Unauthorized)?;

    let token = state.keycloak.refresh_token(&request.refresh_token).await?;
    let claims = decode_claims_from_trusted_token(&token.access_token)?;
    let user_id = Uuid::parse_str(&claims.sub).map_err(|_| ApiError::Unauthorized)?;
    if user_id != existing.user_id {
        return Err(ApiError::Unauthorized);
    }

    let new_hash = hash_token(&token.refresh_token);
    state
        .database
        .replace_refresh(
            existing.tenant_id,
            &old_hash,
            &new_hash,
            Utc::now()
                + Duration::seconds(
                    token
                        .refresh_expires_in
                        .unwrap_or(state.settings.refresh_token_ttl_seconds),
                ),
            user_id,
        )
        .await?;

    Ok(Json(ApiEnvelope::one(token)))
}

async fn logout(
    State(state): State<AppState>,
    Json(request): Json<LogoutRequest>,
) -> Result<StatusCode, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let token_hash = hash_token(&request.refresh_token);
    let existing = state
        .database
        .find_active_refresh(&token_hash)
        .await?
        .ok_or(ApiError::Unauthorized)?;

    state.keycloak.logout(&request.refresh_token).await?;
    state
        .database
        .revoke_refresh(existing.tenant_id, &token_hash, existing.user_id)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn register_user(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateUserRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    create_user_internal(state, headers, request).await
}

async fn create_iam_user(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateUserRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    create_user_internal(state, headers, request).await
}

async fn create_user_internal(
    state: AppState,
    headers: HeaderMap,
    request: CreateUserRequest,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    enforce_tenant(request.tenant_id, &auth)?;

    require_role_assignment(&auth, &request.roles)?;
    let user_id = state.keycloak.create_user(&request).await?;
    state
        .database
        .audit(
            request.tenant_id,
            Some(auth.user_id),
            "USER_CREATED",
            "USER",
            Some(&user_id),
            json!({"email": request.email, "roles": request.roles}),
        )
        .await?;

    Ok((
        StatusCode::CREATED,
        Json(ApiEnvelope::one(json!({"id": user_id}))),
    ))
}

async fn request_password_reset(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(user_id): Path<Uuid>,
    Json(request): Json<PasswordResetRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<PasswordResetAccepted>>), ApiError> {
    if request.user_id != user_id {
        return Err(ApiError::Validation(
            "path and body user ids differ".to_string(),
        ));
    }

    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    let user = state.keycloak.get_user(&user_id.to_string()).await?;
    let tenant_id = user_tenant_id(&user)?;
    enforce_tenant(tenant_id, &auth)?;

    let token_id = Uuid::new_v4();
    let secret: String = rand::rng()
        .sample_iter(Alphanumeric)
        .take(64)
        .map(char::from)
        .collect();
    let reset_token = format!("{token_id}.{secret}");
    let token_hash = hash(&secret, state.settings.bcrypt_cost)
        .map_err(|error| ApiError::Internal(error.to_string()))?;

    state
        .database
        .create_reset_token(
            token_id,
            tenant_id,
            user_id,
            &token_hash,
            Utc::now() + Duration::seconds(state.settings.password_reset_ttl_seconds),
            auth.user_id,
        )
        .await?;

    let email = user
        .get("email")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let reset_url = format!(
        "{}?token={}",
        state.settings.password_reset_public_url,
        urlencoding::encode(&reset_token)
    );
    let message_id = Uuid::new_v4();
    let notification = InternalNotificationMessage {
        id: message_id,
        tenant_id,
        channel: "EMAIL",
        recipient: email.to_string(),
        template_key: "iam.password-reset",
        locale: locale_from_headers(&headers, &state.settings.default_locale),
        subject: "Recuperação de senha".to_string(),
        body: format!("Use o link para redefinir sua senha: {reset_url}"),
        metadata: json!({
            "resetUrl": reset_url,
            "expiresInSeconds": state.settings.password_reset_ttl_seconds
        }),
        correlation_id: token_id,
        created_at: Utc::now(),
    };

    let notification_url = format!(
        "{}/notifications",
        state
            .settings
            .notification_service_url
            .trim_end_matches('/')
    );
    state
        .http
        .post(notification_url)
        .header(
            "x-internal-token",
            &state.settings.notification_internal_token,
        )
        .header("x-tenant-id", tenant_id.to_string())
        .header("x-request-id", token_id.to_string())
        .json(&notification)
        .send()
        .await?
        .error_for_status()?;

    Ok((
        StatusCode::ACCEPTED,
        Json(ApiEnvelope::one(PasswordResetAccepted {
            user_id,
            message_id,
            expires_in_seconds: state.settings.password_reset_ttl_seconds,
        })),
    ))
}

async fn change_password(
    State(state): State<AppState>,
    Json(request): Json<ChangePasswordRequest>,
) -> Result<StatusCode, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;

    let (id, secret) = request
        .reset_token
        .split_once('.')
        .ok_or(ApiError::Unauthorized)?;
    let id = Uuid::parse_str(id).map_err(|_| ApiError::Unauthorized)?;
    let record = state.database.consume_reset_token(id, secret, id).await?;

    state
        .keycloak
        .reset_password(&record.user_id.to_string(), &request.new_password)
        .await?;

    Ok(StatusCode::NO_CONTENT)
}

async fn list_users(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<ListUsersQuery>,
) -> Result<Json<ApiEnvelope<Value>>, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN", "SYSTEM"])?;
    let tenant_filter = (!auth.roles.iter().any(|role| role == "SYSTEM")).then_some(auth.tenant_id);
    let data = state.keycloak.list_users(&query, tenant_filter).await?;
    Ok(Json(ApiEnvelope::one(data)))
}

async fn delete_user(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(user_id): Path<Uuid>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN"])?;
    let user = state.keycloak.get_user(&user_id.to_string()).await?;
    let tenant_id = user_tenant_id(&user)?;
    enforce_tenant(tenant_id, &auth)?;

    state.keycloak.delete_user(&user_id.to_string()).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn create_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateRoleRequest>,
) -> Result<StatusCode, ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "SYSTEM"])?;
    if request.name == "SYSTEM" && !auth.roles.iter().any(|role| role == "SYSTEM") {
        return Err(ApiError::Forbidden(
            "only the SYSTEM actor may create the SYSTEM role".to_string(),
        ));
    }
    state.keycloak.create_role(&request).await?;
    Ok(StatusCode::CREATED)
}

async fn delete_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(role_name): Path<String>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "SYSTEM"])?;
    if role_name == "SYSTEM" && !auth.roles.iter().any(|role| role == "SYSTEM") {
        return Err(ApiError::Forbidden(
            "only the SYSTEM actor may delete the SYSTEM role".to_string(),
        ));
    }
    state.keycloak.delete_role(&role_name).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn create_resource(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<CreateResourceRequest>,
) -> Result<(StatusCode, Json<ApiEnvelope<Value>>), ApiError> {
    request
        .validate()
        .map_err(|error| ApiError::Validation(error.to_string()))?;
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "SYSTEM"])?;

    let resource_id = state.keycloak.create_resource(&request).await?;
    Ok((
        StatusCode::CREATED,
        Json(ApiEnvelope::one(
            json!({"id": resource_id, "adminAssigned": true}),
        )),
    ))
}

async fn delete_resource(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(resource_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "SYSTEM"])?;
    state.keycloak.delete_resource(&resource_id).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn assign_resources(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<AssignResourceRequest>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "SYSTEM"])?;
    state.keycloak.assign_resources(&request).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn assign_user_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<AssignUserRoleRequest>,
) -> Result<StatusCode, ApiError> {
    let auth = state.jwt.authenticate(&headers).await?;
    require_roles(&auth, &["ADMIN", "TENANTADMIN", "SYSTEM"])?;
    let user = state
        .keycloak
        .get_user(&request.user_id.to_string())
        .await?;
    enforce_tenant(user_tenant_id(&user)?, &auth)?;
    require_role_assignment(&auth, &request.roles)?;
    state
        .keycloak
        .assign_realm_roles(&request.user_id.to_string(), &request.roles)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

fn user_tenant_id(user: &Value) -> Result<Uuid, ApiError> {
    user.get("attributes")
        .and_then(|attributes| attributes.get("tenantId"))
        .and_then(Value::as_array)
        .and_then(|values| values.first())
        .and_then(Value::as_str)
        .ok_or_else(|| ApiError::Validation("usuário sem atributo tenantId".to_string()))
        .and_then(|tenant_id| {
            Uuid::parse_str(tenant_id).map_err(|_| {
                ApiError::Validation("o atributo tenantId do usuário deve ser UUID".to_string())
            })
        })
}
