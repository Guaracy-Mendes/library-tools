use anyhow::Context;
use notification_service::{
    config::Settings,
    infrastructure::{
        messaging::{consumers::spawn_consumers, outbox::spawn_outbox_worker, rabbitmq::RabbitMq},
        persistence::NotificationRepository,
        telemetry,
    },
    presentation::router,
    AppState,
};
use sqlx::postgres::PgPoolOptions;
use std::{net::SocketAddr, sync::Arc};
use tokio::signal;
use tracing::{error, info};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let settings = Settings::from_env().context("invalid notification-service configuration")?;
    let metrics = telemetry::init(&settings)?;

    let database = PgPoolOptions::new()
        .max_connections(settings.database_max_connections)
        .acquire_timeout(settings.database_connect_timeout)
        .connect(&settings.database_url)
        .await
        .context("failed to connect to PostgreSQL")?;

    sqlx::migrate!("./migrations")
        .run(&database)
        .await
        .context("failed to run notification-service migrations")?;

    let repository = NotificationRepository::new(database);
    let rabbitmq = RabbitMq::connect(&settings).await?;
    rabbitmq.declare_topology(&settings).await?;

    let state = Arc::new(AppState::new(
        settings.clone(),
        repository,
        rabbitmq,
        metrics,
    ));

    let consumer_handles = spawn_consumers(state.clone()).await?;
    let outbox_handle = spawn_outbox_worker(state.clone());

    let address: SocketAddr = format!("{}:{}", settings.http_host, settings.http_port)
        .parse()
        .context("invalid HTTP listen address")?;

    let listener = tokio::net::TcpListener::bind(address)
        .await
        .context("failed to bind HTTP listener")?;

    info!(%address, "notification-service started");

    let server = axum::serve(
        listener,
        router(state.clone()).into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(shutdown_signal());

    if let Err(error) = server.await {
        error!(%error, "HTTP server terminated unexpectedly");
    }

    outbox_handle.abort();
    for handle in consumer_handles {
        handle.abort();
    }

    Ok(())
}

async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = signal::ctrl_c().await;
    };

    #[cfg(unix)]
    let terminate = async {
        let mut signal = signal::unix::signal(signal::unix::SignalKind::terminate())
            .expect("failed to register SIGTERM handler");
        signal.recv().await;
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }

    tracing::info!("shutdown signal received");
}
