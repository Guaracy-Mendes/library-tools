use std::{
    collections::VecDeque,
    sync::Arc,
    time::{Duration, Instant},
};

use dashmap::DashMap;
use tokio::sync::Mutex;

use crate::error::ApiError;

#[derive(Clone)]
pub struct LoginRateLimiter {
    attempts: Arc<DashMap<String, VecDeque<Instant>>>,
    max_per_minute: u32,
}

impl LoginRateLimiter {
    pub fn new(max_per_minute: u32) -> Self {
        Self {
            attempts: Arc::new(DashMap::new()),
            max_per_minute,
        }
    }

    pub fn check(&self, ip: &str) -> Result<(), ApiError> {
        let now = Instant::now();
        let window = Duration::from_secs(60);
        let mut bucket = self.attempts.entry(ip.to_string()).or_default();

        while bucket
            .front()
            .is_some_and(|attempt| now.duration_since(*attempt) > window)
        {
            bucket.pop_front();
        }

        if bucket.len() >= self.max_per_minute as usize {
            return Err(ApiError::RateLimited);
        }

        bucket.push_back(now);
        Ok(())
    }
}

#[derive(Debug)]
struct CircuitState {
    consecutive_failures: u32,
    opened_at: Option<Instant>,
}

#[derive(Clone)]
pub struct CircuitBreaker {
    state: Arc<Mutex<CircuitState>>,
    threshold: u32,
    reset_after: Duration,
}

impl CircuitBreaker {
    pub fn new(threshold: u32, reset_after: Duration) -> Self {
        Self {
            state: Arc::new(Mutex::new(CircuitState {
                consecutive_failures: 0,
                opened_at: None,
            })),
            threshold,
            reset_after,
        }
    }

    pub async fn before_call(&self) -> Result<(), ApiError> {
        let mut state = self.state.lock().await;
        if let Some(opened_at) = state.opened_at {
            if opened_at.elapsed() < self.reset_after {
                return Err(ApiError::UpstreamUnavailable(
                    "Keycloak circuit is open".to_string(),
                ));
            }

            state.opened_at = None;
            state.consecutive_failures = 0;
        }
        Ok(())
    }

    pub async fn success(&self) {
        let mut state = self.state.lock().await;
        state.consecutive_failures = 0;
        state.opened_at = None;
    }

    pub async fn failure(&self) {
        let mut state = self.state.lock().await;
        state.consecutive_failures += 1;
        if state.consecutive_failures >= self.threshold {
            state.opened_at = Some(Instant::now());
        }
    }
}
