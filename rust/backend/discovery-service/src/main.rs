use axum::{middleware, Router};
use clap::Parser;
use discovery_service::{
    application::discovery_service::DiscoveryService,
    config::Settings,
    infrastructure::{
        http::heartbeat_client::HeartbeatClient, kubernetes::registry::KubernetesRegistry,
    },
    presentation::routes::{authentication_middleware, router},
    state::AppState,
};
use metrics_exporter_prometheus::PrometheusBuilder;
use std::net::SocketAddr;
use tower_http::timeout::TimeoutLayer;
use tracing::info;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    // Without an explicit provider, the first Kubernetes API call panics: two rustls providers are linked.
    rustls::crypto::ring::default_provider()
        .install_default()
        .map_err(|_| anyhow::anyhow!("a rustls crypto provider was already installed"))?;
    tracing_subscriber::fmt()
        .json()
        .with_env_filter(EnvFilter::from_default_env())
        .init();

    let settings = Settings::parse();
    let _prometheus = PrometheusBuilder::new().install_recorder()?;

    let kube_client = kube::Client::try_default().await?;
    let registry = KubernetesRegistry::new(kube_client, settings.clone());
    let heartbeat_client = HeartbeatClient::new(settings.clone())?;
    let discovery = DiscoveryService::new(registry, heartbeat_client);
    let state = AppState { discovery };

    let public_key = settings.jwt_public_key_pem.clone();
    let issuer = settings.jwt_issuer.clone();
    let audience = settings.jwt_audience.clone();
    let multi_tenant_enabled = settings.multi_tenant_enabled;

    let app: Router = router(state)
        .layer(middleware::from_fn(move |request, next| {
            authentication_middleware(
                request,
                next,
                public_key.clone(),
                issuer.clone(),
                audience.clone(),
                multi_tenant_enabled,
            )
        }))
        .layer(TimeoutLayer::with_status_code(
            axum::http::StatusCode::GATEWAY_TIMEOUT,
            settings.request_timeout(),
        ));

    let address: SocketAddr = format!("{}:{}", settings.host, settings.port).parse()?;
    let listener = tokio::net::TcpListener::bind(address).await?;

    info!(%address, "discovery-service listening");
    axum::serve(listener, app).await?;
    Ok(())
}
