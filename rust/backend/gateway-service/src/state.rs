use crate::{
    config::Settings,
    domain::route::RouteTable,
    infrastructure::{jwt::JwtVerifier, upstream::UpstreamClient},
};
use moka::future::Cache;
use serde::Serialize;
use std::sync::Arc;
use tokio::sync::RwLock;

#[derive(Debug, Clone, Serialize)]
pub struct CachedResponse {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

#[derive(Clone)]
pub struct AppState {
    pub settings: Settings,
    pub routes: Arc<RwLock<RouteTable>>,
    pub upstream: UpstreamClient,
    pub jwt: JwtVerifier,
    pub cache: Cache<String, CachedResponse>,
}
