use notification_service::{
    domain::notification::NotificationChannel,
    infrastructure::resilience::{CircuitBreaker, FixedWindowRateLimiter},
};
use std::time::Duration;

#[test]
fn channel_names_match_contract() {
    assert_eq!(NotificationChannel::Sms.as_str(), "SMS");
    assert_eq!(NotificationChannel::Email.as_str(), "EMAIL");
    assert_eq!(NotificationChannel::Whatsapp.as_str(), "WHATSAPP");
}

#[test]
fn rate_limiter_rejects_after_limit() {
    let limiter = FixedWindowRateLimiter::new(2);
    assert!(limiter.check("127.0.0.1"));
    assert!(limiter.check("127.0.0.1"));
    assert!(!limiter.check("127.0.0.1"));
}

#[tokio::test]
async fn circuit_breaker_opens_after_threshold() {
    let breaker = CircuitBreaker::new(1, Duration::from_secs(60));
    let first = breaker
        .execute(|| async {
            Err::<(), _>(notification_service::error::AppError::Provider(
                "failed".to_owned(),
            ))
        })
        .await;
    assert!(first.is_err());

    let second = breaker
        .execute(|| async { Ok::<_, notification_service::error::AppError>(()) })
        .await;
    assert!(matches!(
        second,
        Err(notification_service::error::AppError::CircuitOpen)
    ));
}
