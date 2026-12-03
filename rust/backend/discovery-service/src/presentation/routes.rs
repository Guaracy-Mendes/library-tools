use crate::{
    domain::service_instance::{
        HeartbeatResult, RegisterServiceRequest, RegistrationResult, ServiceLookup,
    },
    error::AppError,
    state::AppState,
};
use axum::{
    extract::{Path, Query, Request, State},
    http::{header::ACCEPT_LANGUAGE, HeaderMap, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
    routing::{delete, get, post},
    Extension, Json, Router,
};
use jsonwebtoken::{decode, Algorithm, DecodingKey, Validation};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use tower::ServiceBuilder;
use tower_http::{request_id::MakeRequestUuid, trace::TraceLayer, ServiceBuilderExt};
use uuid::Uuid;

#[derive(Debug, Clone)]
pub struct RequestContext {
    pub user_id: Uuid,
    pub tenant_id: Uuid,
    pub roles: HashSet<String>,
    pub locale: String,
}

#[derive(Debug, Deserialize)]
struct Claims {
    sub: String,
    #[serde(rename = "tenantId")]
    tenant_id: Option<String>,
    #[serde(default)]
    roles: Vec<String>,
}

#[derive(Debug, Deserialize)]
struct NamespaceQuery {
    namespace: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct Envelope<T> {
    data: T,
    meta: Meta,
    errors: Vec<serde_json::Value>,
}

#[derive(Debug, Serialize)]
struct Meta {
    total: usize,
    page: usize,
    limit: usize,
}

impl<T> Envelope<T> {
    fn one(data: T) -> Self {
        Self {
            data,
            meta: Meta {
                total: 1,
                page: 1,
                limit: 1,
            },
            errors: Vec::new(),
        }
    }
}

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/discovery/register", post(register))
        .route("/discovery/lookup/{service_name}", get(lookup))
        .route("/discovery/heartbeat/{service_name}", post(heartbeat))
        .route(
            "/discovery/deregister/{service_name}/{instance_id}",
            delete(deregister),
        )
        .route("/health", get(health))
        .route("/ready", get(ready))
        .route("/metrics", get(metrics))
        .layer(
            ServiceBuilder::new()
                .set_x_request_id(MakeRequestUuid)
                .layer(TraceLayer::new_for_http()),
        )
        .with_state(state)
}

async fn register(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Json(request): Json<RegisterServiceRequest>,
) -> Result<(StatusCode, Json<Envelope<RegistrationResult>>), AppError> {
    authorize(&context)?;
    let result = state.discovery.register(request, context.tenant_id).await?;
    Ok((StatusCode::CREATED, Json(Envelope::one(result))))
}

async fn lookup(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path(service_name): Path<String>,
    Query(query): Query<NamespaceQuery>,
) -> Result<Json<Envelope<ServiceLookup>>, AppError> {
    authorize(&context)?;
    let result = state
        .discovery
        .lookup(&service_name, query.namespace.as_deref())
        .await?;
    Ok(Json(Envelope::one(result)))
}

async fn heartbeat(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path(service_name): Path<String>,
    Query(query): Query<NamespaceQuery>,
) -> Result<Json<Envelope<HeartbeatResult>>, AppError> {
    authorize(&context)?;
    let result = state
        .discovery
        .heartbeat(&service_name, query.namespace.as_deref())
        .await?;
    Ok(Json(Envelope::one(result)))
}

async fn deregister(
    State(state): State<AppState>,
    Extension(context): Extension<RequestContext>,
    Path((service_name, instance_id)): Path<(String, String)>,
    Query(query): Query<NamespaceQuery>,
) -> Result<StatusCode, AppError> {
    authorize(&context)?;
    state
        .discovery
        .deregister(&service_name, &instance_id, query.namespace.as_deref())
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn health() -> impl IntoResponse {
    Json(serde_json::json!({
        "status": "UP",
        "service": "discovery-service",
        "port": 9494
    }))
}

async fn ready() -> impl IntoResponse {
    Json(serde_json::json!({"status": "READY"}))
}

async fn metrics() -> impl IntoResponse {
    "# metrics are exported through metrics-exporter-prometheus\n"
}

pub async fn authentication_middleware(
    mut request: Request,
    next: Next,
    public_key_pem: String,
    issuer: String,
    audience: String,
    multi_tenant_enabled: bool,
) -> Result<Response, AppError> {
    if matches!(request.uri().path(), "/health" | "/ready" | "/metrics") {
        return Ok(next.run(request).await);
    }

    let token = request
        .headers()
        .get(axum::http::header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .ok_or(AppError::Unauthorized)?;

    let mut validation = Validation::new(Algorithm::RS256);
    validation.set_issuer(&[issuer]);
    validation.set_audience(&[audience]);

    let token_data = decode::<Claims>(
        token,
        &DecodingKey::from_rsa_pem(public_key_pem.as_bytes())
            .map_err(|error| AppError::Internal(error.to_string()))?,
        &validation,
    )
    .map_err(|_| AppError::Unauthorized)?;

    let tenant_id = resolve_tenant_id(
        request.headers(),
        token_data.claims.tenant_id.as_deref(),
        multi_tenant_enabled,
    )?;
    let locale = resolve_locale(request.headers());

    request.extensions_mut().insert(RequestContext {
        user_id: Uuid::parse_str(&token_data.claims.sub).map_err(|_| AppError::Unauthorized)?,
        tenant_id,
        roles: token_data.claims.roles.into_iter().collect(),
        locale,
    });

    Ok(next.run(request).await)
}

fn resolve_tenant_id(
    headers: &HeaderMap,
    claim_tenant_id: Option<&str>,
    enabled: bool,
) -> Result<Uuid, AppError> {
    let claim = claim_tenant_id.and_then(|value| Uuid::parse_str(value).ok());

    if let Some(header) = headers.get("X-Tenant-ID") {
        let header = header
            .to_str()
            .ok()
            .and_then(|value| Uuid::parse_str(value).ok())
            .ok_or(AppError::TenantNotResolved)?;
        if claim.is_some_and(|claim| claim != header) {
            return Err(AppError::Forbidden);
        }
        return Ok(header);
    }

    if let Some(claim) = claim {
        return Ok(claim);
    }

    if enabled {
        Err(AppError::TenantNotResolved)
    } else {
        Ok(Uuid::nil())
    }
}

fn resolve_locale(headers: &HeaderMap) -> String {
    let value = headers
        .get(ACCEPT_LANGUAGE)
        .and_then(|value| value.to_str().ok())
        .unwrap_or("pt-BR")
        .to_ascii_lowercase();

    if value.starts_with("en") {
        "en".to_string()
    } else if value.starts_with("es") {
        "es-MX".to_string()
    } else {
        "pt-BR".to_string()
    }
}

fn authorize(context: &RequestContext) -> Result<(), AppError> {
    if context.roles.contains("ADMIN") || context.roles.contains("TENANTADMIN") {
        Ok(())
    } else {
        Err(AppError::Forbidden)
    }
}

#[cfg(test)]
mod tests {
    use super::resolve_tenant_id;
    use crate::error::AppError;
    use axum::http::{HeaderMap, HeaderValue};
    use uuid::Uuid;

    #[test]
    fn rejeita_cabecalho_de_outro_espaco() {
        let token_tenant = Uuid::new_v4();
        let header_tenant = Uuid::new_v4();
        let mut headers = HeaderMap::new();
        headers.insert(
            "X-Tenant-ID",
            HeaderValue::from_str(&header_tenant.to_string()).expect("cabeçalho UUID"),
        );

        assert!(matches!(
            resolve_tenant_id(&headers, Some(&token_tenant.to_string()), true),
            Err(AppError::Forbidden)
        ));
    }

    /// Cada serviço é compilado sozinho na sua imagem: sem um provedor criptográfico habilitado no próprio pacote, o
    /// jsonwebtoken entra em pânico na primeira verificação em vez de recusar o token.
    #[test]
    fn recusa_assinatura_invalida_sem_panico() {
        use jsonwebtoken::{decode, Algorithm, DecodingKey, Validation};
        const CHAVE_PUBLICA: &str = "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAssYReTJaOLx1NcuD+KZp\nfBurunH1/8aN2KQczDMOMRJzBx3/6/RzzhTESbDGS9A9KgSlpjHruz3yWJIDbO58\nc+oSBjgvWaOG5SjnO/HLbVyeuSJfSmq3r+BKYkcc2tHxNWsBKCfxldeNy2yRu31U\nDQhMOv4sVyHyZuHDzGnDEQ9a3gKeXbkG34vIvyoqpg2QufyPAyuFXydRqgkQKI0F\nb9eF7a4cC+JyYsdSjfxpTkhijOrxBg1L6paRas1rEnWY3QLq4fkLXoJ94SA9e1Xo\nr5vLA3we2TZJ5NPAMJ+5pP6I+CMudCu4OZ1iqdwK0ahJvy6cNXx00L2pya8teqiN\niQIDAQAB\n-----END PUBLIC KEY-----";
        // Cabeçalho RS256, declarações mínimas e uma assinatura que não confere.
        let token = "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJ4IiwiZXhwIjo0MTAyNDQ0ODAwfQ.c2lnbmF0dXJh";
        let chave = DecodingKey::from_rsa_pem(CHAVE_PUBLICA.as_bytes()).expect("chave pública RSA");
        let resultado =
            decode::<serde_json::Value>(token, &chave, &Validation::new(Algorithm::RS256));
        assert!(resultado.is_err());
    }
}
