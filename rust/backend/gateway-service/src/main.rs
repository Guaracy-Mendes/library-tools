use axum::Router;
use clap::Parser;
use gateway_service::{
    config::Settings,
    infrastructure::{jwt::JwtVerifier, upstream::UpstreamClient},
    middleware::rate_limit::ClientRateLimitLayer,
    presentation::routes::{load_route_table, router},
    state::AppState,
};
use metrics_exporter_prometheus::PrometheusBuilder;
use moka::future::Cache;
use std::{net::SocketAddr, sync::Arc};
use tokio::sync::RwLock;
use tower_http::timeout::TimeoutLayer;
use tracing::info;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .json()
        .with_env_filter(EnvFilter::from_default_env())
        .init();
    let settings = Settings::parse();
    let _recorder = PrometheusBuilder::new().install_recorder()?;
    let state = AppState {
        settings: settings.clone(),
        routes: Arc::new(RwLock::new(
            load_route_table(&settings.routes_config_path).await?,
        )),
        upstream: UpstreamClient::new(settings.clone())?,
        jwt: JwtVerifier::new(settings.clone())?,
        cache: Cache::builder()
            .max_capacity(settings.cache_max_entries)
            .time_to_live(settings.cache_ttl())
            .build(),
    };
    let app: Router = router(state)
        .layer(TimeoutLayer::with_status_code(
            axum::http::StatusCode::GATEWAY_TIMEOUT,
            settings.request_timeout(),
        ))
        .layer(ClientRateLimitLayer::new(
            settings.rate_limit_requests,
            settings.rate_window(),
            settings.trust_x_forwarded_for,
        ));
    let address: SocketAddr = format!("{}:{}", settings.host, settings.port).parse()?;
    let listener = tokio::net::TcpListener::bind(address).await?;
    info!(%address, "gateway-service listening");
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await?;
    Ok(())
}
