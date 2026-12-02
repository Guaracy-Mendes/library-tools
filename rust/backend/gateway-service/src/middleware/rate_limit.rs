use axum::{
    body::Body,
    http::{Request, Response, StatusCode},
};
use dashmap::DashMap;
use futures::future::BoxFuture;
use std::{
    convert::Infallible,
    net::SocketAddr,
    sync::Arc,
    task::{Context, Poll},
    time::{Duration, Instant},
};
use tower::{Layer, Service};

#[derive(Clone)]
pub struct ClientRateLimitLayer {
    buckets: Arc<DashMap<String, (Instant, u64)>>,
    limit: u64,
    window: Duration,
    trust_forwarded: bool,
}
impl ClientRateLimitLayer {
    pub fn new(limit: u64, window: Duration, trust_forwarded: bool) -> Self {
        Self {
            buckets: Arc::new(DashMap::new()),
            limit,
            window,
            trust_forwarded,
        }
    }
}
impl<S> Layer<S> for ClientRateLimitLayer {
    type Service = ClientRateLimitService<S>;
    fn layer(&self, inner: S) -> Self::Service {
        ClientRateLimitService {
            inner,
            buckets: self.buckets.clone(),
            limit: self.limit,
            window: self.window,
            trust_forwarded: self.trust_forwarded,
        }
    }
}

#[derive(Clone)]
pub struct ClientRateLimitService<S> {
    inner: S,
    buckets: Arc<DashMap<String, (Instant, u64)>>,
    limit: u64,
    window: Duration,
    trust_forwarded: bool,
}
impl<S> Service<Request<Body>> for ClientRateLimitService<S>
where
    S: Service<Request<Body>, Response = Response<Body>, Error = Infallible>
        + Clone
        + Send
        + 'static,
    S::Future: Send + 'static,
{
    type Response = Response<Body>;
    type Error = Infallible;
    type Future = BoxFuture<'static, Result<Self::Response, Self::Error>>;
    fn poll_ready(&mut self, cx: &mut Context<'_>) -> Poll<Result<(), Self::Error>> {
        self.inner.poll_ready(cx)
    }
    fn call(&mut self, request: Request<Body>) -> Self::Future {
        let key = client_key(&request, self.trust_forwarded);
        let now = Instant::now();
        let mut bucket = self.buckets.entry(key).or_insert((now, 0));
        if now.duration_since(bucket.0) >= self.window {
            *bucket = (now, 0);
        }
        bucket.1 += 1;
        if bucket.1 > self.limit {
            let retry_after = self
                .window
                .saturating_sub(now.duration_since(bucket.0))
                .as_secs()
                .max(1);
            let response = Response::builder().status(StatusCode::TOO_MANY_REQUESTS)
                .header("content-type", "application/json").header("retry-after", retry_after.to_string())
                .body(Body::from(r#"{"statusCode":429,"error":"RATE_LIMIT_EXCEEDED","message":"Rate limit exceeded","details":[]}"#))
                .unwrap_or_else(|_| Response::new(Body::empty()));
            return Box::pin(async move { Ok(response) });
        }
        drop(bucket);
        let mut inner = self.inner.clone();
        Box::pin(async move { inner.call(request).await })
    }
}

fn client_key(request: &Request<Body>, trust_forwarded: bool) -> String {
    if trust_forwarded {
        if let Some(value) = request
            .headers()
            .get("x-forwarded-for")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.split(',').next())
        {
            return value.trim().to_string();
        }
    }
    request
        .extensions()
        .get::<axum::extract::ConnectInfo<SocketAddr>>()
        .map(|v| v.0.ip().to_string())
        .unwrap_or_else(|| "unknown".into())
}
