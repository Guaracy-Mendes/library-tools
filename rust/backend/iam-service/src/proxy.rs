use axum::{
    body::{to_bytes, Body},
    extract::State,
    http::{header, HeaderName, Request, Response},
};

use crate::{error::ApiError, exposure, state::AppState};
use std::sync::OnceLock;

/// A reverse proxy must hand Keycloak's redirects (for example the 302 back to the client after sign-in) to the
/// browser, so this client never follows them.
fn proxy_client(state: &AppState) -> &'static reqwest::Client {
    static CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
    CLIENT.get_or_init(|| {
        reqwest::Client::builder()
            .timeout(std::time::Duration::from_millis(
                state.settings.request_timeout_ms,
            ))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .expect("proxy HTTP client")
    })
}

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
    let policy = exposure::current();
    if !policy.realm_allowed(parts.uri.path()) {
        return Response::builder()
            .status(axum::http::StatusCode::NOT_FOUND)
            .body(Body::empty())
            .map_err(|error| ApiError::Internal(error.to_string()));
    }
    let url = format!(
        "{}{}",
        state.settings.keycloak_internal_url.trim_end_matches('/'),
        path
    );

    let bytes = to_bytes(body, 16 * 1024 * 1024)
        .await
        .map_err(|error| ApiError::Internal(error.to_string()))?;
    if policy.refuses_password_grant(parts.uri.path(), &bytes) {
        return Response::builder()
            .status(axum::http::StatusCode::BAD_REQUEST)
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(
                r#"{"error":"unauthorized_client","error_description":"Password grant is not permitted"}"#,
            ))
            .map_err(|error| ApiError::Internal(error.to_string()));
    }
    let mut upstream = proxy_client(&state).request(parts.method, url);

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

    let builder = copy_response_headers(Response::builder().status(status), &headers);

    builder
        .body(Body::from(bytes))
        .map_err(|error| ApiError::Internal(error.to_string()))
}

/// Copies every response header value except hop-by-hop ones. `iter()` yields each value with its name, so repeated
/// headers such as several `Set-Cookie` (Keycloak sets AUTH_SESSION_ID, KC_RESTART and others) all survive;
/// `into_iter()` names only a header's first value and silently dropped the rest.
fn copy_response_headers(
    mut builder: axum::http::response::Builder,
    headers: &reqwest::header::HeaderMap,
) -> axum::http::response::Builder {
    for (name, value) in headers.iter() {
        if !is_hop_by_hop(name) {
            builder = builder.header(name, value);
        }
    }
    builder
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_set_cookie_is_forwarded_and_hop_headers_are_not() {
        let mut headers = reqwest::header::HeaderMap::new();
        headers.append(
            header::SET_COOKIE,
            "AUTH_SESSION_ID=a; Path=/realms/customers/"
                .parse()
                .unwrap(),
        );
        headers.append(
            header::SET_COOKIE,
            "KC_RESTART=b; Path=/realms/customers/".parse().unwrap(),
        );
        headers.append(header::CONNECTION, "keep-alive".parse().unwrap());
        let response = copy_response_headers(Response::builder(), &headers)
            .body(Body::empty())
            .unwrap();
        let cookies: Vec<_> = response
            .headers()
            .get_all(header::SET_COOKIE)
            .iter()
            .collect();
        assert_eq!(cookies.len(), 2);
        assert!(response.headers().get(header::CONNECTION).is_none());
    }
}
