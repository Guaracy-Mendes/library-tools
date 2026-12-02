use crate::{
    domain::route::{AuthenticationMode, GatewayRoute},
    error::{locale, GatewayError},
    infrastructure::upstream::UpstreamRequest,
    state::{AppState, CachedResponse},
};
use axum::{
    body::{to_bytes, Body},
    extract::{ConnectInfo, State},
    http::{HeaderMap, HeaderName, HeaderValue, Request, Response, StatusCode},
};
use std::net::SocketAddr;
use uuid::Uuid;

#[axum::debug_handler]
pub async fn proxy(
    State(state): State<AppState>,
    ConnectInfo(connect): ConnectInfo<SocketAddr>,
    request: Request<Body>,
) -> Response<Body> {
    let language = locale(request.headers());
    match proxy_inner(state, connect, request).await {
        Ok(response) => response,
        Err(error) => error.response(language),
    }
}

async fn proxy_inner(
    state: AppState,
    connect: SocketAddr,
    request: Request<Body>,
) -> Result<Response<Body>, GatewayError> {
    let (parts, body) = request.into_parts();
    let path = parts.uri.path();
    let route = {
        let table = state.routes.read().await;
        table
            .find(path, &parts.method)
            .cloned()
            .ok_or(GatewayError::RouteNotFound)?
    };
    validate(&state, &route, &parts.headers).await?;

    if parts
        .headers
        .get(http::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<usize>().ok())
        .is_some_and(|v| v > state.settings.max_request_body_bytes)
    {
        return Err(GatewayError::PayloadTooLarge);
    }
    let body = to_bytes(body, state.settings.max_request_body_bytes)
        .await
        .map_err(|_| GatewayError::PayloadTooLarge)?
        .to_vec();
    let path_and_query = parts
        .uri
        .path_and_query()
        .map(|v| v.as_str())
        .unwrap_or(path);
    let rewritten = route.rewrite(path_and_query);
    let url = format!("{}{}", route.upstream.trim_end_matches('/'), rewritten);
    let cache_key = cache_key(&route, &parts.method, &url, &parts.headers);

    if route.cacheable(&parts.method) {
        if let Some(value) = state.cache.get(&cache_key).await {
            metrics::counter!("gateway_cache_hits_total", "route" => route.id.clone()).increment(1);
            return Ok(build_response(value, true));
        }
        metrics::counter!("gateway_cache_misses_total", "route" => route.id.clone()).increment(1);
    }

    let request_id = parts
        .headers
        .get("x-request-id")
        .and_then(|v| v.to_str().ok())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| Uuid::new_v4().to_string());
    let ip = connect.ip().to_string();
    let upstream = state
        .upstream
        .execute(UpstreamRequest {
            route: &route,
            method: parts.method.clone(),
            url: &url,
            headers: &parts.headers,
            body,
            request_id: &request_id,
            client_ip: Some(&ip),
        })
        .await?;

    let mut headers = upstream.headers;
    for (name, value) in &route.response_headers {
        if let (Ok(name), Ok(value)) = (HeaderName::try_from(name), HeaderValue::try_from(value)) {
            headers.retain(|(existing, _)| existing != name);
            headers.push((name, value));
        }
    }
    let cached = CachedResponse {
        status: upstream.status.as_u16(),
        headers: headers
            .iter()
            .filter_map(|(n, v)| v.to_str().ok().map(|v| (n.to_string(), v.to_string())))
            .collect(),
        body: upstream.body,
    };
    if route.cacheable(&parts.method)
        && cache_status(upstream.status)
        && cache_allowed(&cached.headers)
    {
        state.cache.insert(cache_key, cached.clone()).await;
    }
    metrics::counter!("gateway_requests_total", "route" => route.id.clone()).increment(1);
    Ok(build_response(cached, false))
}

async fn validate(
    state: &AppState,
    route: &GatewayRoute,
    headers: &HeaderMap,
) -> Result<(), GatewayError> {
    let has_token = headers.contains_key(http::header::AUTHORIZATION);
    let verified = match route.authentication {
        AuthenticationMode::Required => Some(state.jwt.verify(headers).await?),
        AuthenticationMode::Optional if has_token => Some(state.jwt.verify(headers).await?),
        AuthenticationMode::None | AuthenticationMode::Optional => None,
    };

    if route.require_tenant {
        let tenant_id = headers
            .get("x-tenant-id")
            .and_then(|value| value.to_str().ok())
            .ok_or(GatewayError::TenantRequired)
            .and_then(|value| Uuid::parse_str(value).map_err(|_| GatewayError::TenantRequired))?;
        ensure_tenant_match(tenant_id, verified.and_then(|token| token.tenant_id))?;
    }
    Ok(())
}

fn ensure_tenant_match(
    requested_tenant: Uuid,
    token_tenant: Option<Uuid>,
) -> Result<(), GatewayError> {
    if token_tenant.is_some_and(|token_tenant| token_tenant != requested_tenant) {
        Err(GatewayError::TenantMismatch)
    } else {
        Ok(())
    }
}
fn cache_key(
    route: &GatewayRoute,
    method: &http::Method,
    url: &str,
    headers: &HeaderMap,
) -> String {
    let mut key = format!("{}|{}|{}", route.id, method, url);
    for header in &route.cache.vary_headers {
        key.push_str(&format!(
            "|{}={}",
            header.to_ascii_lowercase(),
            headers
                .get(header)
                .and_then(|v| v.to_str().ok())
                .unwrap_or_default()
        ));
    }
    key
}
fn build_response(value: CachedResponse, hit: bool) -> Response<Body> {
    let mut builder = Response::builder()
        .status(StatusCode::from_u16(value.status).unwrap_or(StatusCode::BAD_GATEWAY))
        .header("x-gateway-cache", if hit { "HIT" } else { "MISS" });
    for (name, value) in value.headers {
        if let (Ok(name), Ok(value)) = (HeaderName::try_from(name), HeaderValue::try_from(value)) {
            builder = builder.header(name, value);
        }
    }
    builder
        .body(Body::from(value.body))
        .unwrap_or_else(|_| Response::new(Body::empty()))
}
fn cache_status(status: StatusCode) -> bool {
    status.is_success() || matches!(status, StatusCode::NOT_FOUND | StatusCode::GONE)
}
fn cache_allowed(headers: &[(String, String)]) -> bool {
    !headers.iter().any(|(n, v)| {
        n.eq_ignore_ascii_case("cache-control") && {
            let v = v.to_ascii_lowercase();
            v.contains("private") || v.contains("no-store")
        }
    })
}

#[cfg(test)]
mod tests {
    use super::ensure_tenant_match;
    use crate::error::GatewayError;
    use uuid::Uuid;

    #[test]
    fn rejeita_tenant_do_cabecalho_diferente_do_token() {
        let requested = Uuid::new_v4();
        let token = Uuid::new_v4();

        assert!(matches!(
            ensure_tenant_match(requested, Some(token)),
            Err(GatewayError::TenantMismatch)
        ));
    }

    #[test]
    fn aceita_tenant_do_cabecalho_igual_ao_token() {
        let tenant = Uuid::new_v4();
        assert!(ensure_tenant_match(tenant, Some(tenant)).is_ok());
    }
}
