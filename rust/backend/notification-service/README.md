# notification-service

Rust/Axum notification delivery and logging service for Peç.ai.

## Responsibilities

- Consume `message_topic` through `messageConsumer`.
- Deliver SMS, email, and WhatsApp notifications.
- Retry failed delivery after two minutes, up to three attempts.
- Persist permanently failed delivery payloads.
- Consume `logging_topic` through `LogConsumer`.
- Persist logging, auditing, and tracing data into `logging_data.logging.data` as JSONB.
- Declare but do not consume `chat_topic` or general `event_topic` domain traffic.
- Publish `NotificationDelivered` and `NotificationFailed` through a transactional outbox.

## Local execution

```bash
cp .env.example .env
set -a
. ./.env
set +a
cargo run
```

## Endpoints

- `GET /health`
- `GET /health/live`
- `GET /health/ready`
- `GET /metrics`
- `GET /docs`
- `POST /notifications`
- `GET /notifications/{id}`
