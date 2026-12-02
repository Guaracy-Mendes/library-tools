use crate::{
    config::Settings,
    infrastructure::{
        messaging::rabbitmq::RabbitMq, persistence::NotificationRepository,
        providers::ProviderRegistry, telemetry::MetricsHandle,
    },
};
use std::sync::Arc;

pub struct AppState {
    pub settings: Settings,
    pub repository: NotificationRepository,
    pub rabbitmq: RabbitMq,
    pub providers: ProviderRegistry,
    pub metrics: MetricsHandle,
}

impl AppState {
    pub fn new(
        settings: Settings,
        repository: NotificationRepository,
        rabbitmq: RabbitMq,
        metrics: MetricsHandle,
    ) -> Self {
        let providers = ProviderRegistry::new(&settings);

        Self {
            settings,
            repository,
            rabbitmq,
            providers,
            metrics,
        }
    }
}

pub type SharedState = Arc<AppState>;
