use std::{collections::HashMap, sync::Arc};

use http::HeaderMap;
use jsonwebtoken::{decode, decode_header, Algorithm, DecodingKey, Validation};
use serde::Deserialize;
use tokio::sync::RwLock;
use uuid::Uuid;

use crate::{config::Settings, error::GatewayError};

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

#[derive(Debug, Deserialize)]
struct Claims {
    #[serde(rename = "tenantId")]
    tenant_id: Option<Uuid>,
    exp: usize,
    iss: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VerifiedToken {
    pub tenant_id: Option<Uuid>,
}

#[derive(Clone)]
pub struct JwtVerifier {
    settings: Settings,
    http: reqwest::Client,
    keys: Arc<RwLock<HashMap<String, DecodingKey>>>,
}

impl JwtVerifier {
    pub fn new(settings: Settings) -> anyhow::Result<Self> {
        let http = reqwest::Client::builder()
            .connect_timeout(settings.connect_timeout())
            .timeout(settings.upstream_timeout())
            .build()?;
        Ok(Self {
            settings,
            http,
            keys: Arc::new(RwLock::new(HashMap::new())),
        })
    }

    pub async fn verify(&self, headers: &HeaderMap) -> Result<VerifiedToken, GatewayError> {
        let token = bearer_token(headers)?;
        let header = decode_header(token).map_err(|_| GatewayError::InvalidAuthentication)?;
        let kid = header.kid.ok_or(GatewayError::InvalidAuthentication)?;
        let key = self.decoding_key(&kid).await?;

        let mut validation = Validation::new(Algorithm::RS256);
        validation.set_issuer(std::slice::from_ref(&self.settings.keycloak_issuer));
        validation.set_audience(std::slice::from_ref(&self.settings.jwt_audience));
        validation.validate_exp = true;
        validation.leeway = 15;

        let claims = decode::<Claims>(token, &key, &validation)
            .map_err(|_| GatewayError::InvalidAuthentication)?
            .claims;
        let _ = (claims.exp, claims.iss);
        Ok(VerifiedToken {
            tenant_id: claims.tenant_id,
        })
    }

    async fn decoding_key(&self, kid: &str) -> Result<DecodingKey, GatewayError> {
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
            .await
            .map_err(|error| GatewayError::UpstreamUnavailable(error.to_string()))?
            .error_for_status()
            .map_err(|error| GatewayError::UpstreamUnavailable(error.to_string()))?
            .json::<Jwks>()
            .await
            .map_err(|error| GatewayError::UpstreamUnavailable(error.to_string()))?;

        let mut keys = self.keys.write().await;
        for jwk in jwks.keys {
            let key = DecodingKey::from_rsa_components(&jwk.n, &jwk.e)
                .map_err(|_| GatewayError::InvalidAuthentication)?;
            keys.insert(jwk.kid, key);
        }
        keys.get(kid)
            .cloned()
            .ok_or(GatewayError::InvalidAuthentication)
    }
}

fn bearer_token(headers: &HeaderMap) -> Result<&str, GatewayError> {
    headers
        .get(http::header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .filter(|value| !value.trim().is_empty())
        .ok_or(GatewayError::AuthenticationRequired)
}
