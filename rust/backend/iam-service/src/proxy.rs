use axum::{
    body::{to_bytes, Body},
    extract::State,
    http::{header, HeaderName, Request, Response},
};

use crate::{error::ApiError, state::AppState};

pub async fn proxy_keycloak(
    State(state): State<AppState>,
    request: Request<Body>,
) -> Result<Response<Body>, ApiError> {
    let (parts, body) = request.into_parts();
    let path = parts
        .uri
        .path_and_query()
        .map(|value| value.as_str())
        .unwrap_or("/");
    let url = format!(
        "{}{}",
        state.settings.keycloak_internal_url.trim_end_matches('/'),
        path
    );

    let bytes = to_bytes(body, 16 * 1024 * 1024)
        .await
        .map_err(|error| ApiError::Internal(error.to_string()))?;
    let mut upstream = state.http.request(parts.method, url);

    for (name, value) in &parts.headers {
        if !is_hop_by_hop(name) && name != header::HOST {
            upstream = upstream.header(name, value);
        }
    }

    let public_url = reqwest::Url::parse(&state.settings.keycloak_public_url)
        .map_err(|error| ApiError::Internal(error.to_string()))?;
    let host = public_url
        .host_str()
        .ok_or_else(|| ApiError::Internal("Keycloak public URL has no host".into()))?;
    let forwarded_host = match public_url.port() {
        Some(port) => format!("{host}:{port}"),
        None => host.to_string(),
    };
    upstream = upstream
        .header("x-forwarded-host", forwarded_host)
        .header("x-forwarded-proto", public_url.scheme());

    let response = upstream.body(bytes).send().await?;
    let status = response.status();
    let headers = response.headers().clone();
    let bytes = response.bytes().await?;

    let mut builder = Response::builder().status(status);
    for (name, value) in headers {
        if let Some(name) = name {
            if !is_hop_by_hop(&name) {
                builder = builder.header(name, value);
            }
        }
    }

    builder
        .body(Body::from(bytes))
        .map_err(|error| ApiError::Internal(error.to_string()))
}

fn is_hop_by_hop(name: &HeaderName) -> bool {
    matches!(
        name.as_str().to_ascii_lowercase().as_str(),
        "connection"
            | "keep-alive"
            | "proxy-authenticate"
            | "proxy-authorization"
            | "te"
            | "trailer"
            | "transfer-encoding"
            | "upgrade"
    )
}
