use crate::application::service::ConfigurationService;

#[derive(Clone)]
pub struct AppState {
    pub service: ConfigurationService,
}
