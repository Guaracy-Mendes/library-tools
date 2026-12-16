use http::Method;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RouteTable {
    pub routes: Vec<GatewayRoute>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GatewayRoute {
    pub id: String,
    pub path_prefix: String,
    pub upstream: String,
    #[serde(default)]
    pub strip_prefix: bool,
    #[serde(default)]
    pub upstream_path_prefix: String,
    #[serde(default)]
    pub allowed_methods: Vec<String>,
    #[serde(default = "default_authentication")]
    pub authentication: AuthenticationMode,
    #[serde(default)]
    pub require_tenant: bool,
    #[serde(default)]
    pub cache: CachePolicy,
    #[serde(default)]
    pub retry: RetryPolicy,
    #[serde(default)]
    pub request_headers: BTreeMap<String, String>,
    #[serde(default)]
    pub response_headers: BTreeMap<String, String>,
    #[serde(default)]
    pub remove_request_headers: Vec<String>,
    #[serde(default)]
    pub circuit: CircuitPolicy,
}

/// Transport failures (connect errors, timeouts) always count toward opening the circuit. Upstream 5xx responses
/// count too unless `countServerErrors` is false, for upstreams whose 5xx is a deliberate answer (for example a
/// degraded readiness 503) rather than a sign the upstream is down.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CircuitPolicy {
    #[serde(default = "count_server_errors")]
    pub count_server_errors: bool,
}
impl Default for CircuitPolicy {
    fn default() -> Self {
        Self {
            count_server_errors: true,
        }
    }
}
fn count_server_errors() -> bool {
    true
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum AuthenticationMode {
    None,
    Optional,
    #[default]
    Required,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CachePolicy {
    #[serde(default)]
    pub enabled: bool,
    #[serde(default = "cache_methods")]
    pub methods: Vec<String>,
    pub ttl_seconds: Option<u64>,
    #[serde(default = "vary_headers")]
    pub vary_headers: Vec<String>,
}
impl Default for CachePolicy {
    fn default() -> Self {
        Self {
            enabled: false,
            methods: cache_methods(),
            ttl_seconds: None,
            vary_headers: vary_headers(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RetryPolicy {
    #[serde(default = "retry_methods")]
    pub methods: Vec<String>,
    pub max_attempts: Option<u32>,
}
impl Default for RetryPolicy {
    fn default() -> Self {
        Self {
            methods: retry_methods(),
            max_attempts: None,
        }
    }
}

fn default_authentication() -> AuthenticationMode {
    AuthenticationMode::Required
}
fn cache_methods() -> Vec<String> {
    vec!["GET".into(), "HEAD".into()]
}
fn vary_headers() -> Vec<String> {
    vec![
        "accept".into(),
        "accept-language".into(),
        "x-tenant-id".into(),
    ]
}
fn retry_methods() -> Vec<String> {
    vec![
        "GET".into(),
        "HEAD".into(),
        "OPTIONS".into(),
        "PUT".into(),
        "DELETE".into(),
    ]
}

impl RouteTable {
    pub fn validate(&mut self) -> Result<(), String> {
        if self.routes.is_empty() {
            return Err("at least one route is required".into());
        }
        self.routes
            .sort_by_key(|route| std::cmp::Reverse(route.path_prefix.len()));
        for route in &mut self.routes {
            route.validate()?;
            // A cached answer must never be served to a different caller: key every authenticated route's cache
            // by the credential, whatever varyHeaders the configuration lists.
            if route.cache.enabled
                && !matches!(route.authentication, AuthenticationMode::None)
                && !route
                    .cache
                    .vary_headers
                    .iter()
                    .any(|h| h.eq_ignore_ascii_case("authorization"))
            {
                route.cache.vary_headers.push("authorization".into());
            }
        }
        Ok(())
    }
    pub fn find(&self, path: &str, method: &Method) -> Option<&GatewayRoute> {
        self.routes
            .iter()
            .find(|r| matches_prefix(path, &r.path_prefix) && r.allows(method))
    }
}

impl GatewayRoute {
    pub fn validate(&self) -> Result<(), String> {
        if self.id.trim().is_empty() {
            return Err("route id is required".into());
        }
        if !self.path_prefix.starts_with('/') {
            return Err(format!("{} pathPrefix must start with /", self.id));
        }
        let url =
            url::Url::parse(&self.upstream).map_err(|e| format!("{} upstream: {e}", self.id))?;
        if !matches!(url.scheme(), "http" | "https") {
            return Err(format!("{} upstream must use HTTP(S)", self.id));
        }
        Ok(())
    }
    pub fn allows(&self, method: &Method) -> bool {
        self.allowed_methods.is_empty()
            || self
                .allowed_methods
                .iter()
                .any(|v| v.eq_ignore_ascii_case(method.as_str()))
    }
    pub fn cacheable(&self, method: &Method) -> bool {
        self.cache.enabled
            && self
                .cache
                .methods
                .iter()
                .any(|v| v.eq_ignore_ascii_case(method.as_str()))
    }
    pub fn retryable(&self, method: &Method) -> bool {
        self.retry
            .methods
            .iter()
            .any(|v| v.eq_ignore_ascii_case(method.as_str()))
    }
    pub fn rewrite(&self, path_and_query: &str) -> String {
        let (path, query) = path_and_query
            .split_once('?')
            .map(|v| (v.0, Some(v.1)))
            .unwrap_or((path_and_query, None));
        let stripped = if self.strip_prefix {
            path.strip_prefix(&self.path_prefix).unwrap_or(path)
        } else {
            path
        };
        let suffix = if stripped.is_empty() {
            "/".to_string()
        } else if stripped.starts_with('/') {
            stripped.to_string()
        } else {
            format!("/{stripped}")
        };
        let result = format!(
            "{}{}",
            self.upstream_path_prefix.trim_end_matches('/'),
            suffix
        );
        query.map(|q| format!("{result}?{q}")).unwrap_or(result)
    }
}

fn matches_prefix(path: &str, prefix: &str) -> bool {
    prefix == "/"
        || path == prefix
        || (path.starts_with(prefix) && path.as_bytes().get(prefix.len()) == Some(&b'/'))
}
