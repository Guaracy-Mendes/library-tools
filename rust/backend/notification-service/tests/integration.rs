#[test]
fn required_rabbitmq_topics_are_declared_in_configuration() {
    let env = include_str!("../.env.example");
    for topic in [
        "message_topic",
        "logging_topic",
        "chat_topic",
        "event_topic",
    ] {
        assert!(env.contains(topic), "missing topic {topic}");
    }
}

#[test]
fn logging_schema_uses_jsonb_data() {
    let migration = include_str!("../migrations/0001_logging_data.sql");
    assert!(migration.contains("data JSONB NOT NULL"));
    assert!(migration.contains("CREATE SCHEMA IF NOT EXISTS logging_data"));
}
