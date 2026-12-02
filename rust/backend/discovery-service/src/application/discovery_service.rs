use crate::{
    domain::service_instance::{
        HeartbeatResult, RegisterServiceRequest, RegistrationResult, ServiceLookup,
    },
    error::AppError,
    infrastructure::{
        http::heartbeat_client::HeartbeatClient, kubernetes::registry::KubernetesRegistry,
    },
};
use uuid::Uuid;

#[derive(Clone)]
pub struct DiscoveryService {
    registry: KubernetesRegistry,
    heartbeat_client: HeartbeatClient,
}

impl DiscoveryService {
    pub fn new(registry: KubernetesRegistry, heartbeat_client: HeartbeatClient) -> Self {
        Self {
            registry,
            heartbeat_client,
        }
    }

    pub async fn register(
        &self,
        request: RegisterServiceRequest,
        tenant_id: Uuid,
    ) -> Result<RegistrationResult, AppError> {
        self.registry.register(&request, tenant_id).await
    }

    pub async fn lookup(
        &self,
        service_name: &str,
        namespace: Option<&str>,
    ) -> Result<ServiceLookup, AppError> {
        self.registry.lookup(service_name, namespace).await
    }

    pub async fn heartbeat(
        &self,
        service_name: &str,
        namespace: Option<&str>,
    ) -> Result<HeartbeatResult, AppError> {
        let lookup = self.registry.lookup(service_name, namespace).await?;
        self.heartbeat_client.check(&lookup).await
    }

    pub async fn deregister(
        &self,
        service_name: &str,
        instance_id: &str,
        namespace: Option<&str>,
    ) -> Result<(), AppError> {
        self.registry
            .deregister(service_name, instance_id, namespace)
            .await
    }
}
