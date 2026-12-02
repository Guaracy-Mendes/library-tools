use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RegisterServiceRequest {
    pub service_name: String,
    pub instance_id: String,
    #[serde(default)]
    pub namespace: Option<String>,
    pub host: String,
    pub port: u16,
    #[serde(default = "default_protocol")]
    pub protocol: String,
    #[serde(default = "default_health_path")]
    pub health_path: String,
    #[serde(default)]
    pub metadata: BTreeMap<String, String>,
}

fn default_protocol() -> String {
    "http".to_string()
}

fn default_health_path() -> String {
    "/health".to_string()
}

impl RegisterServiceRequest {
    pub fn validate(&self) -> Result<(), String> {
        if self.service_name.trim().is_empty() {
            return Err("serviceName is required".to_string());
        }
        if self.instance_id.trim().is_empty() {
            return Err("instanceId is required".to_string());
        }
        if self.host.trim().is_empty() {
            return Err("host is required".to_string());
        }
        if self.port == 0 {
            return Err("port must be greater than zero".to_string());
        }
        if !matches!(self.protocol.as_str(), "http" | "https") {
            return Err("protocol must be http or https".to_string());
        }
        if !self.health_path.starts_with('/') {
            return Err("healthPath must start with '/'".to_string());
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServiceEndpoint {
    pub instance_id: String,
    pub host: String,
    pub port: u16,
    pub ready: bool,
    pub health_url: String,
    pub metadata: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServiceLookup {
    pub service_name: String,
    pub namespace: String,
    pub dns_name: String,
    pub cluster_ip: Option<String>,
    pub endpoints: Vec<ServiceEndpoint>,
    pub resolved_addresses: Vec<String>,
    pub discovered_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HeartbeatResult {
    pub service_name: String,
    pub healthy: bool,
    pub checked_instances: usize,
    pub healthy_instances: usize,
    pub failed_instances: Vec<String>,
    pub checked_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RegistrationResult {
    pub service_name: String,
    pub instance_id: String,
    pub namespace: String,
    pub dns_name: String,
    pub registered_at: DateTime<Utc>,
    pub registration_id: Uuid,
}
