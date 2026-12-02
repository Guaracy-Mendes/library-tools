use axum::{
    body::Body,
    http::{header::CONTENT_TYPE, Response, StatusCode},
};
use rust_i18n::t;
use serde::Serialize;

#[derive(Debug, thiserror::Error)]
pub enum GatewayError {
    #[error("route not found")]
    RouteNotFound,
    #[error("method not allowed")]
    MethodNotAllowed,
    #[error("authentication required")]
    AuthenticationRequired,
    #[error("invalid authentication token")]
    InvalidAuthentication,
    #[error("tenant required")]
    TenantRequired,
    #[error("token tenant does not match requested tenant")]
    TenantMismatch,
    #[error("payload too large")]
    PayloadTooLarge,
    #[error("circuit open")]
    CircuitOpen,
    #[error("upstream timeout")]
    UpstreamTimeout,
    #[error("upstream unavailable: {0}")]
    UpstreamUnavailable(String),
    #[error("invalid configuration: {0}")]
    InvalidConfiguration(String),
    #[error("internal error: {0}")]
    Internal(String),
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ErrorBody {
    status_code: u16,
    error: String,
    message: String,
    details: Vec<String>,
}

impl GatewayError {
    pub fn response(&self, locale: &str) -> Response<Body> {
        let (status, code, key) = match self {
            Self::RouteNotFound => (
                StatusCode::NOT_FOUND,
                "ROUTE_NOT_FOUND",
                "errors.route_not_found",
            ),
            Self::MethodNotAllowed => (
                StatusCode::METHOD_NOT_ALLOWED,
                "METHOD_NOT_ALLOWED",
                "errors.method_not_allowed",
            ),
            Self::AuthenticationRequired => (
                StatusCode::UNAUTHORIZED,
                "AUTHENTICATION_REQUIRED",
                "errors.authentication_required",
            ),
            Self::InvalidAuthentication => (
                StatusCode::UNAUTHORIZED,
                "INVALID_AUTHENTICATION",
                "errors.invalid_authentication",
            ),
            Self::TenantRequired => (
                StatusCode::BAD_REQUEST,
                "TENANT_REQUIRED",
                "errors.tenant_required",
            ),
            Self::TenantMismatch => (
                StatusCode::FORBIDDEN,
                "TENANT_MISMATCH",
                "errors.tenant_mismatch",
            ),
            Self::PayloadTooLarge => (
                StatusCode::PAYLOAD_TOO_LARGE,
                "PAYLOAD_TOO_LARGE",
                "errors.payload_too_large",
            ),
            Self::CircuitOpen => (
                StatusCode::SERVICE_UNAVAILABLE,
                "CIRCUIT_OPEN",
                "errors.circuit_open",
            ),
            Self::UpstreamTimeout => (
                StatusCode::GATEWAY_TIMEOUT,
                "UPSTREAM_TIMEOUT",
                "errors.upstream_timeout",
            ),
            Self::UpstreamUnavailable(_) => (
                StatusCode::BAD_GATEWAY,
                "UPSTREAM_UNAVAILABLE",
                "errors.upstream_unavailable",
            ),
            Self::InvalidConfiguration(_) | Self::Internal(_) => (
                StatusCode::INTERNAL_SERVER_ERROR,
                "INTERNAL_ERROR",
                "errors.internal",
            ),
        };
        let details = match self {
            Self::UpstreamUnavailable(v) | Self::InvalidConfiguration(v) | Self::Internal(v) => {
                vec![v.clone()]
            }
            _ => vec![],
        };
        let payload = ErrorBody {
            status_code: status.as_u16(),
            error: code.into(),
            message: t!(key, locale = locale).into_owned(),
            details,
        };
        let body = serde_json::to_vec(&payload).unwrap_or_default();
        Response::builder()
            .status(status)
            .header(CONTENT_TYPE, "application/json")
            .body(Body::from(body))
            .unwrap_or_else(|_| Response::new(Body::empty()))
    }
}

pub fn locale(headers: &http::HeaderMap) -> &'static str {
    let value = headers
        .get(http::header::ACCEPT_LANGUAGE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("pt-BR")
        .to_ascii_lowercase();
    if value.starts_with("en") {
        "en"
    } else if value.starts_with("es") {
        "es-MX"
    } else {
        "pt-BR"
    }
}
