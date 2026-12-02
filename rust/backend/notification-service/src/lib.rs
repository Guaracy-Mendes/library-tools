rust_i18n::i18n!("locales", fallback = "pt-BR");

pub mod application;
pub mod config;
pub mod domain;
pub mod error;
pub mod infrastructure;
pub mod presentation;
pub mod state;

pub use state::AppState;
