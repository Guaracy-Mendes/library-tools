use std::{
    sync::Arc,
    time::{Duration, Instant},
};

use reqwest::{Method, RequestBuilder, Response};
use serde_json::{json, Value};
use tokio::sync::RwLock;
use uuid::Uuid;

use crate::{
    config::Settings,
    error::ApiError,
    models::{
        AssignResourceRequest, CreateResourceRequest, CreateRoleRequest, CreateUserRequest,
        KeycloakTokenResponse, ListUsersQuery,
    },
    resilience::CircuitBreaker,
};

#[derive(Clone)]
pub struct KeycloakClient {
    settings: Settings,
    http: reqwest::Client,
    circuit_breaker: CircuitBreaker,
    admin_token: Arc<RwLock<Option<CachedToken>>>,
}

#[derive(Clone)]
struct CachedToken {
    value: String,
    expires_at: Instant,
}

impl KeycloakClient {
    pub fn new(settings: Settings, http: reqwest::Client, circuit_breaker: CircuitBreaker) -> Self {
        Self {
            settings,
            http,
            circuit_breaker,
            admin_token: Arc::new(RwLock::new(None)),
        }
    }

    pub async fn password_token(
        &self,
        username: &str,
        password: &str,
    ) -> Result<KeycloakTokenResponse, ApiError> {
        let url = self.realm_url("protocol/openid-connect/token");
        let form = vec![
            ("grant_type", "password".to_string()),
            ("client_id", self.settings.login_client_id.clone()),
            ("client_secret", self.settings.login_client_secret.clone()),
            ("username", username.to_string()),
            ("password", password.to_string()),
            ("scope", "openid profile email".to_string()),
        ];

        self.send_json(|| self.http.post(&url).form(&form)).await
    }

    pub async fn refresh_token(
        &self,
        refresh_token: &str,
    ) -> Result<KeycloakTokenResponse, ApiError> {
        let url = self.realm_url("protocol/openid-connect/token");
        let form = vec![
            ("grant_type", "refresh_token".to_string()),
            ("client_id", self.settings.login_client_id.clone()),
            ("client_secret", self.settings.login_client_secret.clone()),
            ("refresh_token", refresh_token.to_string()),
        ];

        self.send_json(|| self.http.post(&url).form(&form)).await
    }

    pub async fn logout(&self, refresh_token: &str) -> Result<(), ApiError> {
        let url = self.realm_url("protocol/openid-connect/logout");
        let form = vec![
            ("client_id", self.settings.login_client_id.clone()),
            ("client_secret", self.settings.login_client_secret.clone()),
            ("refresh_token", refresh_token.to_string()),
        ];
        self.send_empty(|| self.http.post(&url).form(&form)).await
    }

    pub async fn create_user(&self, request: &CreateUserRequest) -> Result<String, ApiError> {
        let body = json!({
            "username": request.email,
            "email": request.email,
            "firstName": request.first_name,
            "lastName": request.last_name,
            "enabled": request.enabled,
            "emailVerified": false,
            "attributes": {
                "tenantId": [request.tenant_id]
            },
            "credentials": [{
                "type": "password",
                "value": request.password,
                "temporary": false
            }]
        });

        let response = self
            .admin_request(Method::POST, "users")
            .await?
            .json(&body)
            .send()
            .await?;
        let response = ensure_success(response).await?;

        let location = response
            .headers()
            .get("location")
            .and_then(|value| value.to_str().ok())
            .ok_or_else(|| {
                ApiError::UpstreamUnavailable(
                    "Keycloak did not return a user Location header".to_string(),
                )
            })?;

        let user_id = location
            .rsplit('/')
            .next()
            .filter(|value| !value.is_empty())
            .ok_or_else(|| {
                ApiError::UpstreamUnavailable("invalid Keycloak user Location header".to_string())
            })?
            .to_string();

        if !request.roles.is_empty() {
            self.assign_realm_roles(&user_id, &request.roles).await?;
        }

        Ok(user_id)
    }

    pub async fn list_users(
        &self,
        query: &ListUsersQuery,
        tenant_id: Option<Uuid>,
    ) -> Result<Value, ApiError> {
        let mut params = vec![
            ("first", query.first.unwrap_or(0).to_string()),
            ("max", query.max.unwrap_or(50).min(200).to_string()),
        ];
        if let Some(search) = &query.search {
            params.push(("search", search.clone()));
        }
        if let Some(tenant_id) = tenant_id {
            params.push(("q", format!("tenantId:{tenant_id}")));
        }

        let response = self
            .admin_request(Method::GET, "users")
            .await?
            .query(&params)
            .send()
            .await?;
        Ok(ensure_success(response).await?.json().await?)
    }

    pub async fn get_user(&self, user_id: &str) -> Result<Value, ApiError> {
        let response = self
            .admin_request(Method::GET, &format!("users/{user_id}"))
            .await?
            .send()
            .await?;
        Ok(ensure_success(response).await?.json().await?)
    }

    pub async fn execute_password_reset_email(&self, user_id: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(
                Method::PUT,
                &format!("users/{user_id}/execute-actions-email"),
            )
            .await?
            .json(&json!(["UPDATE_PASSWORD"]))
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn reset_password(&self, user_id: &str, password: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(Method::PUT, &format!("users/{user_id}/reset-password"))
            .await?
            .json(&json!({
                "type": "password",
                "value": password,
                "temporary": false
            }))
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn delete_user(&self, user_id: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(Method::DELETE, &format!("users/{user_id}"))
            .await?
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn create_role(&self, request: &CreateRoleRequest) -> Result<(), ApiError> {
        let response = self
            .admin_request(Method::POST, "roles")
            .await?
            .json(&json!({
                "name": request.name,
                "description": request.description
            }))
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn delete_role(&self, role_name: &str) -> Result<(), ApiError> {
        let response = self
            .admin_request(
                Method::DELETE,
                &format!("roles/{}", urlencoding::encode(role_name)),
            )
            .await?
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn assign_realm_roles(
        &self,
        user_id: &str,
        roles: &[String],
    ) -> Result<(), ApiError> {
        let user = self.get_user(user_id).await?;
        let username = user
            .get("username")
            .and_then(Value::as_str)
            .unwrap_or_default();

        if roles.iter().any(|role| role == "SYSTEM") && username != "SYSTEM" {
            return Err(ApiError::Forbidden(
                "the SYSTEM role can only be assigned to the SYSTEM user".to_string(),
            ));
        }

        let mut representations = Vec::with_capacity(roles.len());
        for role in roles {
            let response = self
                .admin_request(Method::GET, &format!("roles/{}", urlencoding::encode(role)))
                .await?
                .send()
                .await?;
            representations.push(ensure_success(response).await?.json::<Value>().await?);
        }

        let response = self
            .admin_request(
                Method::POST,
                &format!("users/{user_id}/role-mappings/realm"),
            )
            .await?
            .json(&representations)
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn create_resource(
        &self,
        request: &CreateResourceRequest,
    ) -> Result<String, ApiError> {
        let client_uuid = self.resource_server_client_uuid().await?;
        let body = json!({
            "name": request.name,
            "displayName": request.display_name,
            "uris": request.uris,
            "scopes": request.scopes.iter().map(|name| json!({"name": name})).collect::<Vec<_>>()
        });

        let response = self
            .admin_request(
                Method::POST,
                &format!("clients/{client_uuid}/authz/resource-server/resource"),
            )
            .await?
            .json(&body)
            .send()
            .await?;
        let resource: Value = ensure_success(response).await?.json().await?;
        let resource_id = resource
            .get("_id")
            .or_else(|| resource.get("id"))
            .and_then(Value::as_str)
            .ok_or_else(|| {
                ApiError::UpstreamUnavailable(
                    "Keycloak did not return the created resource id".to_string(),
                )
            })?
            .to_string();

        self.assign_resources(&AssignResourceRequest {
            resource_ids: vec![resource_id.clone()],
            roles: vec!["ADMIN".to_string()],
        })
        .await?;

        Ok(resource_id)
    }

    pub async fn delete_resource(&self, resource_id: &str) -> Result<(), ApiError> {
        let client_uuid = self.resource_server_client_uuid().await?;
        let response = self
            .admin_request(
                Method::DELETE,
                &format!("clients/{client_uuid}/authz/resource-server/resource/{resource_id}"),
            )
            .await?
            .send()
            .await?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn assign_resources(&self, request: &AssignResourceRequest) -> Result<(), ApiError> {
        let client_uuid = self.resource_server_client_uuid().await?;

        for role in &request.roles {
            let role_representation = self.realm_role(role).await?;
            let role_id = role_representation
                .get("id")
                .and_then(Value::as_str)
                .ok_or_else(|| ApiError::NotFound(format!("role {role}")))?;

            let suffix = uuid::Uuid::new_v4();
            let policy_response = self
                .admin_request(
                    Method::POST,
                    &format!("clients/{client_uuid}/authz/resource-server/policy/role"),
                )
                .await?
                .json(&json!({
                    "name": format!("{}-policy-{}", role, suffix),
                    "type": "role",
                    "logic": "POSITIVE",
                    "decisionStrategy": "UNANIMOUS",
                    "roles": [{
                        "id": role_id,
                        "required": true
                    }]
                }))
                .send()
                .await?;
            let policy: Value = ensure_success(policy_response).await?.json().await?;
            let policy_id = policy.get("id").and_then(Value::as_str).ok_or_else(|| {
                ApiError::UpstreamUnavailable(
                    "Keycloak did not return the role policy id".to_string(),
                )
            })?;

            let permission_response = self
                .admin_request(
                    Method::POST,
                    &format!("clients/{client_uuid}/authz/resource-server/permission/resource"),
                )
                .await?
                .json(&json!({
                    "name": format!("{}-permission-{}", role, suffix),
                    "type": "resource",
                    "logic": "POSITIVE",
                    "decisionStrategy": "UNANIMOUS",
                    "resources": request.resource_ids,
                    "policies": [policy_id]
                }))
                .send()
                .await?;
            ensure_success(permission_response).await?;
        }

        Ok(())
    }

    pub async fn realm_role(&self, role: &str) -> Result<Value, ApiError> {
        let response = self
            .admin_request(Method::GET, &format!("roles/{}", urlencoding::encode(role)))
            .await?
            .send()
            .await?;
        Ok(ensure_success(response).await?.json().await?)
    }

    pub async fn realm_available(&self) -> bool {
        let url = format!(
            "{}/realms/{}/.well-known/openid-configuration",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm
        );
        self.http
            .get(url)
            .send()
            .await
            .is_ok_and(|response| response.status().is_success())
    }

    async fn resource_server_client_uuid(&self) -> Result<String, ApiError> {
        let path = format!(
            "clients?clientId={}",
            urlencoding::encode(&self.settings.resource_server_client_id)
        );
        let response = self.admin_request(Method::GET, &path).await?.send().await?;
        let clients: Vec<Value> = ensure_success(response).await?.json().await?;
        clients
            .first()
            .and_then(|client| client.get("id"))
            .and_then(Value::as_str)
            .map(str::to_string)
            .ok_or_else(|| ApiError::NotFound(self.settings.resource_server_client_id.clone()))
    }

    async fn admin_request(
        &self,
        method: Method,
        relative_path: &str,
    ) -> Result<RequestBuilder, ApiError> {
        let token = self.admin_token().await?;
        let url = format!(
            "{}/admin/realms/{}/{}",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm,
            relative_path.trim_start_matches('/')
        );
        Ok(self.http.request(method, url).bearer_auth(token))
    }

    async fn admin_token(&self) -> Result<String, ApiError> {
        {
            let cache = self.admin_token.read().await;
            if let Some(token) = cache.as_ref() {
                if token.expires_at > Instant::now() + Duration::from_secs(15) {
                    return Ok(token.value.clone());
                }
            }
        }

        let url = format!(
            "{}/realms/{}/protocol/openid-connect/token",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm
        );
        let form = vec![
            ("grant_type", "client_credentials".to_string()),
            ("client_id", self.settings.automation_client_id.clone()),
            (
                "client_secret",
                self.settings.automation_client_secret.clone(),
            ),
        ];

        let token: Value = self.send_json(|| self.http.post(&url).form(&form)).await?;
        let value = token
            .get("access_token")
            .and_then(Value::as_str)
            .ok_or_else(|| {
                ApiError::UpstreamUnavailable(
                    "Keycloak did not return an automation access token".to_string(),
                )
            })?
            .to_string();
        let expires_in = token
            .get("expires_in")
            .and_then(Value::as_u64)
            .unwrap_or(60);

        *self.admin_token.write().await = Some(CachedToken {
            value: value.clone(),
            expires_at: Instant::now() + Duration::from_secs(expires_in),
        });

        Ok(value)
    }

    fn realm_url(&self, relative_path: &str) -> String {
        format!(
            "{}/realms/{}/{}",
            self.settings.keycloak_internal_url.trim_end_matches('/'),
            self.settings.keycloak_realm,
            relative_path.trim_start_matches('/')
        )
    }

    async fn send_json<T, F>(&self, factory: F) -> Result<T, ApiError>
    where
        T: serde::de::DeserializeOwned,
        F: Fn() -> RequestBuilder,
    {
        let response = self.send_with_retry(factory).await?;
        Ok(response.json::<T>().await?)
    }

    async fn send_empty<F>(&self, factory: F) -> Result<(), ApiError>
    where
        F: Fn() -> RequestBuilder,
    {
        self.send_with_retry(factory).await?;
        Ok(())
    }

    async fn send_with_retry<F>(&self, factory: F) -> Result<Response, ApiError>
    where
        F: Fn() -> RequestBuilder,
    {
        self.circuit_breaker.before_call().await?;
        let attempts = self.settings.request_retry_attempts.max(1);
        let mut last_error = None;

        for attempt in 1..=attempts {
            match factory().send().await {
                Ok(response) if response.status().is_success() => {
                    self.circuit_breaker.success().await;
                    return Ok(response);
                }
                Ok(response) if response.status().is_client_error() => {
                    self.circuit_breaker.success().await;
                    return ensure_success(response).await;
                }
                Ok(response) => {
                    let status = response.status();
                    last_error = Some(ApiError::UpstreamUnavailable(format!(
                        "Keycloak returned {status}"
                    )));
                }
                Err(error) => {
                    last_error = Some(ApiError::Http(error));
                }
            }

            if attempt < attempts {
                tokio::time::sleep(Duration::from_millis(150 * 2_u64.pow(attempt - 1))).await;
            }
        }

        self.circuit_breaker.failure().await;
        Err(last_error.unwrap_or_else(|| {
            ApiError::UpstreamUnavailable("Keycloak request failed".to_string())
        }))
    }
}

async fn ensure_success(response: Response) -> Result<Response, ApiError> {
    let status = response.status();
    if status.is_success() {
        return Ok(response);
    }

    let body = response.text().await.unwrap_or_default();
    match status.as_u16() {
        401 => Err(ApiError::Unauthorized),
        403 => Err(ApiError::Forbidden(body)),
        404 => Err(ApiError::NotFound(body)),
        409 => Err(ApiError::Conflict(body)),
        _ => Err(ApiError::UpstreamUnavailable(format!(
            "Keycloak returned {status}: {body}"
        ))),
    }
}
