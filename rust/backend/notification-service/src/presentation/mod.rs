use crate::{
    domain::notification::NotificationMessage,
    error::{AppError, AppResult},
    infrastructure::resilience::FixedWindowRateLimiter,
    state::SharedState,
};
use axum::{
    extract::{ConnectInfo, Path, Request, State},
    http::{header, HeaderMap, StatusCode},
    middleware::{self, Next},
    response::{Html, IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};
use serde::Serialize;
use std::{net::SocketAddr, sync::Arc, time::Duration};
use tower::ServiceBuilder;
use tower_http::{
    compression::CompressionLayer,
    cors::CorsLayer,
    limit::RequestBodyLimitLayer,
    request_id::{MakeRequestUuid, PropagateRequestIdLayer, SetRequestIdLayer},
    timeout::TimeoutLayer,
    trace::TraceLayer,
};
use uuid::Uuid;

pub fn router(state: SharedState) -> Router {
    let rate_limiter = Arc::new(FixedWindowRateLimiter::new(
        state.settings.http_rate_limit_per_minute,
    ));

    Router::new()
        .route("/health", get(health))
        .route("/health/live", get(live))
        .route("/health/ready", get(ready))
        .route("/metrics", get(metrics))
        .route("/openapi.yaml", get(openapi))
        .route("/docs", get(docs))
        .route("/notifications", post(queue_notification))
        .route("/notifications/{id}", get(get_notification))
        .route_layer(middleware::from_fn_with_state(
            rate_limiter,
            rate_limit_middleware,
        ))
        .layer(
            ServiceBuilder::new()
                .layer(SetRequestIdLayer::new(
                    header::HeaderName::from_static("x-request-id"),
                    MakeRequestUuid,
                ))
                .layer(PropagateRequestIdLayer::new(
                    header::HeaderName::from_static("x-request-id"),
                ))
                .layer(TraceLayer::new_for_http())
                .layer(CompressionLayer::new())
                .layer(RequestBodyLimitLayer::new(2 * 1024 * 1024))
                .layer(CorsLayer::permissive())
                .layer(TimeoutLayer::with_status_code(
                    StatusCode::GATEWAY_TIMEOUT,
                    Duration::from_secs(10),
                )),
        )
        .with_state(state)
}

#[derive(Serialize)]
struct Envelope<T: Serialize> {
    data: T,
    meta: serde_json::Value,
    errors: Vec<serde_json::Value>,
}

async fn live() -> impl IntoResponse {
    Json(Envelope {
        data: serde_json::json!({"status": "UP"}),
        meta: serde_json::json!({}),
        errors: Vec::new(),
    })
}

async fn ready(State(state): State<SharedState>) -> AppResult<impl IntoResponse> {
    state.repository.ready().await?;
    let _rabbitmq_channel = state.rabbitmq.consumer_channel().await?;
    Ok(Json(Envelope {
        data: serde_json::json!({"status": "UP", "database": "UP", "rabbitmq": "UP"}),
        meta: serde_json::json!({}),
        errors: Vec::new(),
    }))
}

async fn health(State(state): State<SharedState>) -> AppResult<impl IntoResponse> {
    ready(State(state)).await
}

async fn metrics(State(state): State<SharedState>) -> impl IntoResponse {
    (
        [(header::CONTENT_TYPE, "text/plain; version=0.0.4")],
        state.metrics.render(),
    )
}

async fn openapi() -> impl IntoResponse {
    (
        [(header::CONTENT_TYPE, "application/yaml")],
        include_str!("../../openapi/openapi.yaml"),
    )
}

async fn docs() -> Html<&'static str> {
    Html(
        r#"<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>notification-service API</title>
  <link rel="stylesheet" href="https://unpkg.com/swagger-ui-dist@5/swagger-ui.css">
</head>
<body>
<div id="swagger-ui"></div>
<script src="https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js"></script>
<script>SwaggerUIBundle({url:'/openapi.yaml',dom_id:'#swagger-ui'});</script>
</body>
</html>"#,
    )
}

async fn queue_notification(
    State(state): State<SharedState>,
    headers: HeaderMap,
    Json(mut message): Json<NotificationMessage>,
) -> AppResult<impl IntoResponse> {
    let tenant_id = authorize_internal(&state, &headers)?;
    if tenant_id != message.tenant_id {
        return Err(AppError::Forbidden);
    }

    if message.id.is_nil() {
        message.id = Uuid::new_v4();
    }

    state
        .rabbitmq
        .publish_json(
            &state.settings.rabbitmq_message_exchange,
            "notification.send.api",
            &message,
            lapin::types::FieldTable::default(),
        )
        .await?;

    Ok((
        StatusCode::ACCEPTED,
        Json(Envelope {
            data: serde_json::json!({"messageId": message.id, "status": "QUEUED"}),
            meta: serde_json::json!({}),
            errors: Vec::new(),
        }),
    ))
}

async fn get_notification(
    State(state): State<SharedState>,
    headers: HeaderMap,
    Path(id): Path<Uuid>,
) -> AppResult<impl IntoResponse> {
    let tenant_id = authorize_internal(&state, &headers)?;

    let delivery = state
        .repository
        .get_delivery(id, tenant_id)
        .await?
        .ok_or(AppError::NotFound)?;

    Ok(Json(Envelope {
        data: delivery,
        meta: serde_json::json!({}),
        errors: Vec::new(),
    }))
}

fn authorize_internal(state: &SharedState, headers: &HeaderMap) -> AppResult<Uuid> {
    let candidate = headers
        .get("x-internal-token")
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default();

    if !state.settings.internal_token_matches(candidate) {
        return Err(AppError::Unauthorized);
    }

    headers
        .get("x-tenant-id")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| Uuid::parse_str(value).ok())
        .ok_or(AppError::Unauthorized)
}

async fn rate_limit_middleware(
    State(limiter): State<Arc<FixedWindowRateLimiter>>,
    ConnectInfo(address): ConnectInfo<SocketAddr>,
    request: Request,
    next: Next,
) -> Result<Response, AppError> {
    let key = request
        .headers()
        .get("x-forwarded-for")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.split(',').next())
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
        .unwrap_or_else(|| address.ip().to_string());

    if !limiter.check(&key) {
        return Err(AppError::RateLimited);
    }

    Ok(next.run(request).await)
}
