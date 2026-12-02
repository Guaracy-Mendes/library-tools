use crate::{config::Settings, domain::route::GatewayRoute, error::GatewayError};
use dashmap::DashMap;
use http::{HeaderMap, HeaderName, HeaderValue, Method, StatusCode};
use reqwest::Client;
use std::{sync::Arc, time::Instant};
use tokio::time::sleep;
use tracing::warn;

#[derive(Debug, Clone)]
struct Circuit {
    failures: u32,
    open_until: Option<Instant>,
}

#[derive(Debug, Clone)]
pub struct UpstreamResponse {
    pub status: StatusCode,
    pub headers: Vec<(HeaderName, HeaderValue)>,
    pub body: Vec<u8>,
}

pub struct UpstreamRequest<'a> {
    pub route: &'a GatewayRoute,
    pub method: Method,
    pub url: &'a str,
    pub headers: &'a HeaderMap,
    pub body: Vec<u8>,
    pub request_id: &'a str,
    pub client_ip: Option<&'a str>,
}

#[derive(Clone)]
pub struct UpstreamClient {
    client: Client,
    settings: Settings,
    circuits: Arc<DashMap<String, Circuit>>,
}

impl UpstreamClient {
    pub fn new(settings: Settings) -> Result<Self, GatewayError> {
        let client = Client::builder()
            .connect_timeout(settings.connect_timeout())
            .timeout(settings.upstream_timeout())
            .http2_adaptive_window(true)
            // Redirects are returned to the client unchanged (OIDC hand-offs, BFF navigation).
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|e| GatewayError::Internal(e.to_string()))?;
        Ok(Self {
            client,
            settings,
            circuits: Arc::new(DashMap::new()),
        })
    }

    pub async fn execute(
        &self,
        request: UpstreamRequest<'_>,
    ) -> Result<UpstreamResponse, GatewayError> {
        let UpstreamRequest {
            route,
            method,
            url,
            headers,
            body,
            request_id,
            client_ip,
        } = request;
        self.ensure_closed(&route.id)?;
        let attempts = if route.retryable(&method) {
            route
                .retry
                .max_attempts
                .unwrap_or(self.settings.upstream_max_retries)
                .max(1)
        } else {
            1
        };
        let mut last = None;

        for attempt in 1..=attempts {
            let mut request = self
                .client
                .request(method.clone(), url)
                .header("x-request-id", request_id)
                .header("x-gateway-service", "gateway-service");
            if let Some(ip) = client_ip {
                request = request.header("x-forwarded-for", ip);
            }
            for (name, value) in headers {
                if forward_header(name.as_str(), route) {
                    request = request.header(name, value);
                }
            }
            for (name, value) in &route.request_headers {
                request = request.header(name, value);
            }
            if !body.is_empty() {
                request = request.body(body.clone());
            }

            match request.send().await {
                Ok(response) => {
                    let status = response.status();
                    if status.is_server_error() && attempt < attempts {
                        last = Some(format!("HTTP {status}"));
                        self.delay(attempt).await;
                        continue;
                    }
                    let headers = response
                        .headers()
                        .iter()
                        .filter(|(n, _)| !hop_header(n.as_str()))
                        .map(|(n, v)| (n.clone(), v.clone()))
                        .collect();
                    let body = response
                        .bytes()
                        .await
                        .map_err(|e| GatewayError::UpstreamUnavailable(e.to_string()))?
                        .to_vec();
                    if status.is_server_error() && route.circuit.count_server_errors {
                        self.failure(&route.id);
                    } else {
                        self.success(&route.id);
                    }
                    return Ok(UpstreamResponse {
                        status,
                        headers,
                        body,
                    });
                }
                Err(error) => {
                    last = Some(error.to_string());
                    warn!(route = %route.id, attempt, error = %error, "upstream request failed");
                    if attempt < attempts {
                        self.delay(attempt).await;
                    }
                }
            }
        }
        self.failure(&route.id);
        let detail = last.unwrap_or_else(|| "unknown upstream failure".into());
        if detail.to_ascii_lowercase().contains("timed out") {
            Err(GatewayError::UpstreamTimeout)
        } else {
            Err(GatewayError::UpstreamUnavailable(detail))
        }
    }

    fn ensure_closed(&self, route: &str) -> Result<(), GatewayError> {
        if let Some(state) = self.circuits.get(route) {
            if state.open_until.is_some_and(|until| until > Instant::now()) {
                return Err(GatewayError::CircuitOpen);
            }
        }
        Ok(())
    }
    fn success(&self, route: &str) {
        self.circuits.insert(
            route.into(),
            Circuit {
                failures: 0,
                open_until: None,
            },
        );
    }
    fn failure(&self, route: &str) {
        let mut state = self.circuits.entry(route.into()).or_insert(Circuit {
            failures: 0,
            open_until: None,
        });
        state.failures += 1;
        if state.failures >= self.settings.circuit_failure_threshold {
            state.open_until = Some(Instant::now() + self.settings.circuit_open());
        }
    }
    async fn delay(&self, attempt: u32) {
        sleep(self.settings.retry_delay() * 2u32.saturating_pow(attempt.saturating_sub(1))).await;
    }
}

fn forward_header(name: &str, route: &GatewayRoute) -> bool {
    !hop_header(name)
        && !name.eq_ignore_ascii_case("host")
        && !name.eq_ignore_ascii_case("content-length")
        && !name.eq_ignore_ascii_case("x-forwarded-for")
        && !route
            .remove_request_headers
            .iter()
            .any(|v| v.eq_ignore_ascii_case(name))
}
fn hop_header(name: &str) -> bool {
    matches!(
        name.to_ascii_lowercase().as_str(),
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
