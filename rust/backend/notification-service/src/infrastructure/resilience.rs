use crate::error::{AppError, AppResult};
use dashmap::DashMap;
use std::{
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::sync::Mutex;

#[derive(Clone)]
pub struct CircuitBreaker {
    inner: Arc<Mutex<CircuitState>>,
    failure_threshold: u32,
    open_duration: Duration,
}

#[derive(Debug)]
struct CircuitState {
    consecutive_failures: u32,
    open_until: Option<Instant>,
}

impl CircuitBreaker {
    pub fn new(failure_threshold: u32, open_duration: Duration) -> Self {
        Self {
            inner: Arc::new(Mutex::new(CircuitState {
                consecutive_failures: 0,
                open_until: None,
            })),
            failure_threshold,
            open_duration,
        }
    }

    pub async fn execute<F, Fut, T>(&self, operation: F) -> AppResult<T>
    where
        F: FnOnce() -> Fut,
        Fut: std::future::Future<Output = AppResult<T>>,
    {
        {
            let mut state = self.inner.lock().await;
            if let Some(open_until) = state.open_until {
                if Instant::now() < open_until {
                    return Err(AppError::CircuitOpen);
                }
                state.open_until = None;
                state.consecutive_failures = 0;
            }
        }

        match operation().await {
            Ok(value) => {
                let mut state = self.inner.lock().await;
                state.consecutive_failures = 0;
                state.open_until = None;
                Ok(value)
            }
            Err(error) => {
                let mut state = self.inner.lock().await;
                state.consecutive_failures += 1;
                if state.consecutive_failures >= self.failure_threshold {
                    state.open_until = Some(Instant::now() + self.open_duration);
                }
                Err(error)
            }
        }
    }
}

#[derive(Clone)]
pub struct FixedWindowRateLimiter {
    limit: u32,
    windows: Arc<DashMap<String, RateWindow>>,
}

#[derive(Clone, Copy)]
struct RateWindow {
    started_at: Instant,
    count: u32,
}

impl FixedWindowRateLimiter {
    pub fn new(limit: u32) -> Self {
        Self {
            limit,
            windows: Arc::new(DashMap::new()),
        }
    }

    pub fn check(&self, key: &str) -> bool {
        let now = Instant::now();
        let mut window = self.windows.entry(key.to_owned()).or_insert(RateWindow {
            started_at: now,
            count: 0,
        });

        if now.duration_since(window.started_at) >= Duration::from_secs(60) {
            window.started_at = now;
            window.count = 0;
        }

        if window.count >= self.limit {
            return false;
        }

        window.count += 1;
        true
    }
}
