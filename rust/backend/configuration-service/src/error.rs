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
    #[error("tenant not resolved")]
    TenantNotResolved,
    #[error("configuration not found")]
    NotFound,
    #[error("conflict: {0}")]
    Conflict(String),
    #[error("validation error: {0}")]
    Validation(String),
    #[error("database error: {0}")]
    Database(#[from] sqlx::Error),
    #[error("kubernetes synchronization error: {0}")]
    Kubernetes(String),
    #[error("internal error: {0}")]
    Internal(String),
}

#[derive(Serialize)]
struct ErrorBody {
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
            Self::TenantNotResolved => (StatusCode::BAD_REQUEST, "TenantResolutionFailed"),
            Self::NotFound => (StatusCode::NOT_FOUND, "ConfigurationNotFound"),
            Self::Conflict(_) => (StatusCode::CONFLICT, "Conflict"),
            Self::Validation(_) => (StatusCode::UNPROCESSABLE_ENTITY, "ValidationError"),
            Self::Database(_) | Self::Kubernetes(_) | Self::Internal(_) => {
                (StatusCode::INTERNAL_SERVER_ERROR, "InternalServerError")
            }
        };

        (
            status,
            Json(ErrorBody {
                status_code: status.as_u16(),
                error: error.to_string(),
                message: self.to_string(),
                details: Vec::new(),
            }),
        )
            .into_response()
    }
}
