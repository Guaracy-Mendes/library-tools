use crate::{
    application::proxy::proxy,
    domain::route::RouteTable,
    error::{locale, GatewayError},
    state::AppState,
};
use axum::{
    body::Body,
    extract::State,
    http::{HeaderMap, Response, StatusCode},
    response::IntoResponse,
    routing::{delete, get},
    Json, Router,
};
use std::path::Path;
use tower::ServiceBuilder;
use tower_http::{
    catch_panic::CatchPanicLayer,
    compression::CompressionLayer,
    request_id::{MakeRequestUuid, PropagateRequestIdLayer, SetRequestIdLayer},
    trace::TraceLayer,
};

pub fn router(state: AppState) -> Router {
    let request_id = http::header::HeaderName::from_static("x-request-id");
    let prefix = state
        .settings
        .operational_path_prefix
        .trim_end_matches('/')
        .to_owned();
    Router::new()
        .route(&format!("{prefix}/health"), get(health))
        .route(&format!("{prefix}/ready"), get(ready))
        .route(&format!("{prefix}/metrics"), get(metrics))
        .route("/gateway/routes", get(list_routes).post(reload_routes))
        .route("/gateway/cache", delete(clear_cache))
        .fallback(proxy)
        .layer(
            ServiceBuilder::new()
                .layer(SetRequestIdLayer::new(request_id.clone(), MakeRequestUuid))
                .layer(PropagateRequestIdLayer::new(request_id))
                .layer(TraceLayer::new_for_http())
                .layer(CompressionLayer::new())
                .layer(CatchPanicLayer::new()),
        )
        .with_state(state)
}

async fn health() -> impl IntoResponse {
    Json(serde_json::json!({"status":"UP","service":"gateway-service","port":9595}))
}
async fn ready(State(state): State<AppState>) -> impl IntoResponse {
    Json(serde_json::json!({"status":"READY","routeCount":state.routes.read().await.routes.len()}))
}
async fn metrics() -> impl IntoResponse {
    "# Prometheus recorder installed\n"
}

async fn list_routes(State(state): State<AppState>, headers: HeaderMap) -> Response<Body> {
    let lang = locale(&headers);
    if let Err(error) = admin(&state, &headers) {
        return error.response(lang);
    }
    let table = state.routes.read().await;
    Json(serde_json::json!({"data":table.routes,"meta":{"total":table.routes.len(),"page":1,"limit":table.routes.len()},"errors":[]})).into_response()
}
async fn reload_routes(State(state): State<AppState>, headers: HeaderMap) -> Response<Body> {
    let lang = locale(&headers);
    if let Err(error) = admin(&state, &headers) {
        return error.response(lang);
    }
    match load_route_table(&state.settings.routes_config_path).await {
        Ok(table) => {
            let count = table.routes.len();
            *state.routes.write().await = table;
            state.cache.invalidate_all();
            Json(serde_json::json!({"data":{"reloaded":true,"routeCount":count},"meta":{"total":1,"page":1,"limit":1},"errors":[]})).into_response()
        }
        Err(error) => error.response(lang),
    }
}
async fn clear_cache(State(state): State<AppState>, headers: HeaderMap) -> Response<Body> {
    let lang = locale(&headers);
    if let Err(error) = admin(&state, &headers) {
        return error.response(lang);
    }
    state.cache.invalidate_all();
    StatusCode::NO_CONTENT.into_response()
}
fn admin(state: &AppState, headers: &HeaderMap) -> Result<(), GatewayError> {
    // Constant-time comparison so the key cannot be recovered by timing; an empty configured key never matches.
    let configured = state.settings.admin_api_key.as_bytes();
    let matches = headers
        .get("x-gateway-admin-key")
        .map(|v| v.as_bytes())
        .is_some_and(|candidate| {
            !configured.is_empty()
                && bool::from(subtle::ConstantTimeEq::ct_eq(candidate, configured))
        });
    if matches {
        Ok(())
    } else {
        Err(GatewayError::AuthenticationRequired)
    }
}
pub async fn load_route_table(path: &Path) -> Result<RouteTable, GatewayError> {
    let source = tokio::fs::read_to_string(path)
        .await
        .map_err(|e| GatewayError::InvalidConfiguration(e.to_string()))?;
    let mut table: RouteTable = serde_yaml::from_str(&source)
        .map_err(|e| GatewayError::InvalidConfiguration(e.to_string()))?;
    table
        .validate()
        .map_err(GatewayError::InvalidConfiguration)?;
    Ok(table)
}
