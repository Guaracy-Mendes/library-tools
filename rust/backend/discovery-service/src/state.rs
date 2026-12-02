use crate::application::discovery_service::DiscoveryService;

#[derive(Clone)]
pub struct AppState {
    pub discovery: DiscoveryService,
}
