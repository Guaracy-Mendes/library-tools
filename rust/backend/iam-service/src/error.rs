use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use rust_i18n::t;
use serde::Serialize;

use crate::i18n::normalize_locale;

#[derive(Debug, thiserror::Error)]
pub enum ApiError {
    #[error("unauthorized")]
    Unauthorized,
    #[error("forbidden: {0}")]
    Forbidden(String),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("conflict: {0}")]
    Conflict(String),
    #[error("validation: {0}")]
    Validation(String),
    #[error("rate limited")]
    RateLimited,
    #[error("upstream unavailable: {0}")]
    UpstreamUnavailable(String),
    #[error("database error: {0}")]
    Database(#[from] sqlx::Error),
    #[error("http error: {0}")]
    Http(#[from] reqwest::Error),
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

impl ApiError {
    pub fn into_localized_response(self, locale: &str) -> Response {
        let locale = normalize_locale(locale);
        let (status, key, details) = match &self {
            Self::Unauthorized => (StatusCode::UNAUTHORIZED, "error.unauthorized", vec![]),
            Self::Forbidden(detail) => (
                StatusCode::FORBIDDEN,
                "error.forbidden",
                vec![detail.clone()],
            ),
            Self::NotFound(detail) => (
                StatusCode::NOT_FOUND,
                "error.not-found",
                vec![detail.clone()],
            ),
            Self::Conflict(detail) => {
                (StatusCode::CONFLICT, "error.conflict", vec![detail.clone()])
            }
            Self::Validation(detail) => (
                StatusCode::UNPROCESSABLE_ENTITY,
                "error.validation",
                vec![detail.clone()],
            ),
            Self::RateLimited => (StatusCode::TOO_MANY_REQUESTS, "error.rate-limited", vec![]),
            Self::UpstreamUnavailable(detail) => (
                StatusCode::SERVICE_UNAVAILABLE,
                "error.upstream-unavailable",
                vec![detail.clone()],
            ),
            Self::Database(detail) => (
                StatusCode::INTERNAL_SERVER_ERROR,
                "error.database",
                vec![detail.to_string()],
            ),
            Self::Http(detail) => (
                StatusCode::BAD_GATEWAY,
                "error.upstream",
                vec![detail.to_string()],
            ),
            Self::Internal(detail) => (
                StatusCode::INTERNAL_SERVER_ERROR,
                "error.internal",
                vec![detail.clone()],
            ),
        };

        let body = ErrorBody {
            status_code: status.as_u16(),
            error: status.canonical_reason().unwrap_or("Error").to_string(),
            message: t!(key, locale = locale.as_str()).to_string(),
            details,
        };

        (status, Json(body)).into_response()
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        self.into_localized_response("pt-BR")
    }
}
