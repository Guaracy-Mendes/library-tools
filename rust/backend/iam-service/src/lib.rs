rust_i18n::i18n!("locales", fallback = "pt-BR");

pub mod config;
pub mod error;
pub mod exposure;
pub mod i18n;
pub mod keycloak;
pub mod models;
pub mod persistence;
pub mod proxy;
pub mod resilience;
pub mod routes;
pub mod runtime;
pub mod security;
pub mod state;
pub mod tenant;
