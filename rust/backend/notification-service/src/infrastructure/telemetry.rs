use crate::config::Settings;
use anyhow::Result;
use metrics_exporter_prometheus::{PrometheusBuilder, PrometheusHandle};
use opentelemetry::global;
use opentelemetry_sdk::propagation::TraceContextPropagator;
use tracing_subscriber::{layer::SubscriberExt, util::SubscriberInitExt, EnvFilter};

pub type MetricsHandle = PrometheusHandle;

pub fn init(settings: &Settings) -> Result<MetricsHandle> {
    global::set_text_map_propagator(TraceContextPropagator::new());

    let metrics = PrometheusBuilder::new().install_recorder()?;

    let filter = EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| EnvFilter::new("notification_service=info,tower_http=info"));

    tracing_subscriber::registry()
        .with(filter)
        .with(tracing_subscriber::fmt::layer().json())
        .init();

    tracing::info!(
        service_name = %settings.otel_service_name,
        otlp_endpoint = ?settings.otel_exporter_otlp_endpoint,
        "OpenTelemetry trace-context propagation initialized"
    );

    Ok(metrics)
}
