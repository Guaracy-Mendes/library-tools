# Notification Service Architecture

## Message ownership

| Exchange | Consumer ownership |
|---|---|
| `message_topic` | notification-service `messageConsumer` |
| `logging_topic` | notification-service `LogConsumer` |
| `chat_topic` | zapChat front-end/realtime domain |
| `event_topic` | respective domain consumers |

The notification service declares all four exchanges but consumes only the message and logging queues.

## Retry model

A failed channel delivery is sent to `message_topic.retry`. The retry queue retains it for 120 seconds and dead-letters it back into `message_topic`. The retry count is carried in the `x-retry-count` message header. After the third attempt, the payload is persisted and a `NotificationFailed` event is written to the transactional outbox.

## Persistence

- `logging_data.logging`: document-style JSONB storage for logging, auditing, tracing, and terminal notification failures.
- `logging_data.notification_delivery`: current delivery status.
- `logging_data.notification_attempt`: immutable attempt history.
- `logging_data.event_inbox`: consumer deduplication.
- `logging_data.event_outbox`: reliable event publication.

## Security

Provider tokens and the internal HTTP token are secrets. Full provider credentials, recipient values, and message tokens must not be logged. Persistence stores only masked recipient values in the delivery projection.
