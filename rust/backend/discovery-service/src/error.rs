use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use serde::Serialize;

#[derive(Debug, thiserror::Error)]
pub enum AppError {
    #[error("unauthorized")]
    Unauthorized,
    #[error("forbidden")]
    Forbidden,
    #[error("tenant could not be resolved")]
    TenantNotResolved,
    #[error("service registration not found")]
    NotFound,
    #[error("service instance already exists")]
    Conflict,
    #[error("invalid request: {0}")]
    Validation(String),
    #[error("service circuit breaker is open")]
    CircuitOpen,
    #[error("kubernetes API error: {0}")]
    Kubernetes(String),
    #[error("DNS lookup error: {0}")]
    Dns(String),
    #[error("heartbeat error: {0}")]
    Heartbeat(String),
    #[error("internal error: {0}")]
    Internal(String),
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ErrorEnvelope {
    status_code: u16,
    error: String,
    message: String,
    details: Vec<String>,
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let (status, error) = match &self {
            Self::Unauthorized => (StatusCode::UNAUTHORIZED, "Unauthorized"),
            Self::Forbidden => (StatusCode::FORBIDDEN, "Forbidden"),
            Self::TenantNotResolved | Self::Validation(_) => {
                (StatusCode::BAD_REQUEST, "BadRequest")
            }
            Self::NotFound => (StatusCode::NOT_FOUND, "NotFound"),
            Self::Conflict => (StatusCode::CONFLICT, "Conflict"),
            Self::CircuitOpen => (StatusCode::SERVICE_UNAVAILABLE, "CircuitOpen"),
            Self::Kubernetes(_) | Self::Dns(_) | Self::Heartbeat(_) | Self::Internal(_) => {
                (StatusCode::INTERNAL_SERVER_ERROR, "InternalServerError")
            }
        };

        (
            status,
            Json(ErrorEnvelope {
                status_code: status.as_u16(),
                error: error.to_string(),
                message: self.to_string(),
                details: Vec::new(),
            }),
        )
            .into_response()
    }
}
