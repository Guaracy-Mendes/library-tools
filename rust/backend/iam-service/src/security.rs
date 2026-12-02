use std::{collections::HashMap, sync::Arc};

use axum::http::HeaderMap;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use jsonwebtoken::{decode, decode_header, Algorithm, DecodingKey, Validation};
use reqwest::Client;
use serde::Deserialize;
use tokio::sync::RwLock;
use uuid::Uuid;

use crate::{
    config::Settings,
    error::ApiError,
    models::{AuthContext, KeycloakClaims},
};

#[derive(Debug, Deserialize)]
struct Jwks {
    keys: Vec<Jwk>,
}

#[derive(Debug, Deserialize)]
struct Jwk {
    kid: String,
    n: String,
    e: String,
}

#[derive(Clone)]
pub struct JwtVerifier {
    settings: Settings,
    http: Client,
    keys: Arc<RwLock<HashMap<String, DecodingKey>>>,
}

impl JwtVerifier {
    pub fn new(settings: Settings, http: Client) -> Self {
        Self {
            settings,
            http,
            keys: Arc::new(RwLock::new(HashMap::new())),
        }
    }

    pub async fn authenticate(&self, headers: &HeaderMap) -> Result<AuthContext, ApiError> {
        let token = bearer_token(headers)?;
        let header = decode_header(token).map_err(|_| ApiError::Unauthorized)?;
        let kid = header.kid.ok_or(ApiError::Unauthorized)?;
        let key = self.decoding_key(&kid).await?;

        let mut validation = Validation::new(Algorithm::RS256);
        validation.set_issuer(&[self.settings.issuer()]);
        validation.set_audience(std::slice::from_ref(
            &self.settings.resource_server_client_id,
        ));
        validation.validate_exp = true;
        validation.leeway = 15;

        let claims = decode::<KeycloakClaims>(token, &key, &validation)
            .map_err(|_| ApiError::Unauthorized)?
            .claims;
        let roles = claims.effective_roles();

        Ok(AuthContext {
            user_id: Uuid::parse_str(&claims.sub).map_err(|_| ApiError::Unauthorized)?,
            tenant_id: claims
                .tenant_id
                .as_deref()
                .map(Uuid::parse_str)
                .transpose()
                .map_err(|_| ApiError::Unauthorized)?
                .unwrap_or(self.settings.default_tenant_id),
            email: claims.email.unwrap_or_default(),
            roles,
        })
    }

    async fn decoding_key(&self, kid: &str) -> Result<DecodingKey, ApiError> {
        if let Some(key) = self.keys.read().await.get(kid).cloned() {
            return Ok(key);
        }

        let url = format!(
            "{}/realms/{}/protocol/openid-connect/certs",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm
        );
        let jwks = self
            .http
            .get(url)
            .send()
            .await?
            .error_for_status()?
            .json::<Jwks>()
            .await?;

        let mut keys = self.keys.write().await;
        for jwk in jwks.keys {
            let key = DecodingKey::from_rsa_components(&jwk.n, &jwk.e)
                .map_err(|error| ApiError::Internal(error.to_string()))?;
            keys.insert(jwk.kid, key);
        }

        keys.get(kid).cloned().ok_or(ApiError::Unauthorized)
    }
}

pub fn require_roles(auth: &AuthContext, roles: &[&str]) -> Result<(), ApiError> {
    if auth.has_any_role(roles) {
        Ok(())
    } else {
        Err(ApiError::Forbidden(format!(
            "one of the following roles is required: {}",
            roles.join(", ")
        )))
    }
}

pub fn hash_token(token: &str) -> String {
    use sha2::{Digest, Sha256};
    let digest = Sha256::digest(token.as_bytes());
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(digest)
}

pub fn decode_claims_from_trusted_token(token: &str) -> Result<KeycloakClaims, ApiError> {
    let payload = token.split('.').nth(1).ok_or(ApiError::Unauthorized)?;
    let bytes = URL_SAFE_NO_PAD
        .decode(payload)
        .map_err(|_| ApiError::Unauthorized)?;
    serde_json::from_slice(&bytes).map_err(|_| ApiError::Unauthorized)
}

fn bearer_token(headers: &HeaderMap) -> Result<&str, ApiError> {
    headers
        .get("authorization")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .ok_or(ApiError::Unauthorized)
}

/// Tenant administrators cannot grant realm-global privileges; ADMIN cannot grant SYSTEM.
pub fn require_role_assignment(auth: &AuthContext, roles: &[String]) -> Result<(), ApiError> {
    let system = auth.roles.iter().any(|role| role == "SYSTEM");
    let admin = auth.roles.iter().any(|role| role == "ADMIN");
    if roles
        .iter()
        .any(|role| (role == "SYSTEM" && !system) || (role == "ADMIN" && !system && !admin))
    {
        return Err(ApiError::Forbidden(
            "the actor cannot grant global privileges".into(),
        ));
    }
    Ok(())
}
