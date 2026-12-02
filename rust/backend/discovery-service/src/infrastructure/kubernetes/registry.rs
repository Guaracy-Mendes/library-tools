use crate::{
    config::Settings,
    domain::service_instance::{
        RegisterServiceRequest, RegistrationResult, ServiceEndpoint, ServiceLookup,
    },
    error::AppError,
};
use chrono::Utc;
use k8s_openapi::{
    api::{
        core::v1::{
            EndpointAddress, EndpointPort, EndpointSubset, Endpoints, Service, ServicePort,
            ServiceSpec,
        },
        discovery::v1::{Endpoint, EndpointConditions, EndpointPort as SlicePort, EndpointSlice},
    },
    apimachinery::pkg::util::intstr::IntOrString,
};
use kube::{
    api::{ListParams, ObjectMeta, Patch, PatchParams, PostParams},
    Api, Client, ResourceExt,
};
use std::collections::BTreeMap;
use tokio::net::lookup_host;
use tracing::info;
use uuid::Uuid;

#[derive(Clone)]
pub struct KubernetesRegistry {
    client: Client,
    settings: Settings,
}

impl KubernetesRegistry {
    pub fn new(client: Client, settings: Settings) -> Self {
        Self { client, settings }
    }

    pub async fn register(
        &self,
        request: &RegisterServiceRequest,
        tenant_id: Uuid,
    ) -> Result<RegistrationResult, AppError> {
        request.validate().map_err(AppError::Validation)?;
        let namespace = request
            .namespace
            .clone()
            .unwrap_or_else(|| self.settings.kubernetes_namespace.clone());
        let service_name = normalized_name(&request.service_name)?;
        let registration_id = Uuid::new_v4();

        self.ensure_service(&namespace, &service_name, request, tenant_id)
            .await?;
        self.upsert_endpoint_slice(
            &namespace,
            &service_name,
            request,
            tenant_id,
            registration_id,
        )
        .await?;
        self.upsert_legacy_endpoints(&namespace, &service_name, request)
            .await?;

        let dns_name = format!(
            "{}.{}.svc.{}",
            service_name, namespace, self.settings.cluster_domain
        );

        info!(
            service_name = %service_name,
            instance_id = %request.instance_id,
            namespace = %namespace,
            "service instance registered"
        );

        Ok(RegistrationResult {
            service_name,
            instance_id: request.instance_id.clone(),
            namespace,
            dns_name,
            registered_at: Utc::now(),
            registration_id,
        })
    }

    async fn ensure_service(
        &self,
        namespace: &str,
        service_name: &str,
        request: &RegisterServiceRequest,
        tenant_id: Uuid,
    ) -> Result<(), AppError> {
        let services: Api<Service> = Api::namespaced(self.client.clone(), namespace);
        let labels = BTreeMap::from([
            (
                "app.kubernetes.io/managed-by".to_string(),
                "discovery-service".to_string(),
            ),
            (
                "app.kubernetes.io/name".to_string(),
                service_name.to_string(),
            ),
            ("pecai.io/tenant-id".to_string(), tenant_id.to_string()),
        ]);

        let service = Service {
            metadata: ObjectMeta {
                name: Some(service_name.to_string()),
                namespace: Some(namespace.to_string()),
                labels: Some(labels),
                annotations: Some(BTreeMap::from([(
                    "pecai.io/registration-mode".to_string(),
                    "manual-endpoints".to_string(),
                )])),
                ..Default::default()
            },
            spec: Some(ServiceSpec {
                selector: None,
                ports: Some(vec![ServicePort {
                    name: Some("http".to_string()),
                    port: i32::from(request.port),
                    protocol: Some("TCP".to_string()),
                    target_port: Some(IntOrString::Int(i32::from(request.port))),
                    ..Default::default()
                }]),
                type_: Some("ClusterIP".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        };

        services
            .patch(
                service_name,
                &PatchParams::apply("discovery-service").force(),
                &Patch::Apply(&service),
            )
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;
        Ok(())
    }

    async fn upsert_endpoint_slice(
        &self,
        namespace: &str,
        service_name: &str,
        request: &RegisterServiceRequest,
        tenant_id: Uuid,
        registration_id: Uuid,
    ) -> Result<(), AppError> {
        let slices: Api<EndpointSlice> = Api::namespaced(self.client.clone(), namespace);
        let slice_name = format!("{}-manual", service_name);

        let current = slices
            .get_opt(&slice_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        let mut endpoints = current
            .as_ref()
            .map(|slice| slice.endpoints.clone())
            .unwrap_or_default();

        endpoints.retain(|endpoint| {
            endpoint
                .deprecated_topology
                .as_ref()
                .and_then(|topology| topology.get("pecai.io/instance-id"))
                .map(|id| id != &request.instance_id)
                .unwrap_or(true)
        });

        let topology = BTreeMap::from([
            (
                "pecai.io/instance-id".to_string(),
                request.instance_id.clone(),
            ),
            ("pecai.io/tenant-id".to_string(), tenant_id.to_string()),
            (
                "pecai.io/registration-id".to_string(),
                registration_id.to_string(),
            ),
            (
                "pecai.io/health-path".to_string(),
                request.health_path.clone(),
            ),
            ("pecai.io/protocol".to_string(), request.protocol.clone()),
        ]);

        endpoints.push(Endpoint {
            addresses: vec![request.host.clone()],
            conditions: Some(EndpointConditions {
                ready: Some(true),
                serving: Some(true),
                terminating: Some(false),
            }),
            deprecated_topology: Some(topology),
            node_name: None,
            zone: None,
            hints: None,
            hostname: Some(request.instance_id.clone()),
            target_ref: None,
        });

        let endpoint_slice = EndpointSlice {
            metadata: ObjectMeta {
                name: Some(slice_name.clone()),
                namespace: Some(namespace.to_string()),
                labels: Some(BTreeMap::from([
                    (
                        "kubernetes.io/service-name".to_string(),
                        service_name.to_string(),
                    ),
                    (
                        "endpointslice.kubernetes.io/managed-by".to_string(),
                        "discovery-service".to_string(),
                    ),
                ])),
                annotations: Some(BTreeMap::from([(
                    "pecai.io/metadata".to_string(),
                    serde_json::to_string(&request.metadata).unwrap_or_else(|_| "{}".to_string()),
                )])),
                ..Default::default()
            },
            address_type: if request.host.contains(':') {
                "IPv6".to_string()
            } else {
                "IPv4".to_string()
            },
            endpoints,
            ports: Some(vec![SlicePort {
                name: Some("http".to_string()),
                port: Some(i32::from(request.port)),
                protocol: Some("TCP".to_string()),
                app_protocol: Some(request.protocol.clone()),
            }]),
        };

        slices
            .patch(
                &slice_name,
                &PatchParams::apply("discovery-service").force(),
                &Patch::Apply(&endpoint_slice),
            )
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        Ok(())
    }

    async fn upsert_legacy_endpoints(
        &self,
        namespace: &str,
        service_name: &str,
        request: &RegisterServiceRequest,
    ) -> Result<(), AppError> {
        let api: Api<Endpoints> = Api::namespaced(self.client.clone(), namespace);
        let current = api
            .get_opt(service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        let mut addresses = current
            .as_ref()
            .and_then(|endpoints| endpoints.subsets.as_ref())
            .and_then(|subsets| subsets.first())
            .and_then(|subset| subset.addresses.clone())
            .unwrap_or_default();

        addresses
            .retain(|address| address.hostname.as_deref() != Some(request.instance_id.as_str()));
        addresses.push(EndpointAddress {
            ip: request.host.clone(),
            hostname: Some(request.instance_id.clone()),
            ..Default::default()
        });

        let endpoints = Endpoints {
            metadata: ObjectMeta {
                name: Some(service_name.to_string()),
                namespace: Some(namespace.to_string()),
                labels: Some(BTreeMap::from([(
                    "app.kubernetes.io/managed-by".to_string(),
                    "discovery-service".to_string(),
                )])),
                ..Default::default()
            },
            subsets: Some(vec![EndpointSubset {
                addresses: Some(addresses),
                not_ready_addresses: None,
                ports: Some(vec![EndpointPort {
                    name: Some("http".to_string()),
                    port: i32::from(request.port),
                    protocol: Some("TCP".to_string()),
                    app_protocol: Some(request.protocol.clone()),
                }]),
            }]),
        };

        api.patch(
            service_name,
            &PatchParams::apply("discovery-service").force(),
            &Patch::Apply(&endpoints),
        )
        .await
        .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        Ok(())
    }

    pub async fn lookup(
        &self,
        service_name: &str,
        namespace: Option<&str>,
    ) -> Result<ServiceLookup, AppError> {
        let namespace = namespace.unwrap_or(&self.settings.kubernetes_namespace);
        let service_name = normalized_name(service_name)?;
        let services: Api<Service> = Api::namespaced(self.client.clone(), namespace);
        let service = services
            .get_opt(&service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
            .ok_or(AppError::NotFound)?;

        let cluster_ip = service
            .spec
            .as_ref()
            .and_then(|spec| spec.cluster_ip.clone())
            .filter(|ip| ip != "None");

        let slices: Api<EndpointSlice> = Api::namespaced(self.client.clone(), namespace);
        let selector = format!("kubernetes.io/service-name={service_name}");
        let slice_list = slices
            .list(&ListParams::default().labels(&selector))
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        let mut endpoints = Vec::new();
        for slice in slice_list {
            let port = slice
                .ports
                .as_ref()
                .and_then(|ports| ports.first())
                .and_then(|port| port.port)
                .unwrap_or(80) as u16;

            let metadata: BTreeMap<String, String> = slice
                .annotations()
                .get("pecai.io/metadata")
                .and_then(|value| serde_json::from_str(value).ok())
                .unwrap_or_default();

            for endpoint in slice.endpoints {
                let instance_id = endpoint
                    .deprecated_topology
                    .as_ref()
                    .and_then(|topology| topology.get("pecai.io/instance-id"))
                    .cloned()
                    .or(endpoint.hostname.clone())
                    .unwrap_or_else(|| "unknown".to_string());

                let protocol = endpoint
                    .deprecated_topology
                    .as_ref()
                    .and_then(|topology| topology.get("pecai.io/protocol"))
                    .cloned()
                    .unwrap_or_else(|| "http".to_string());

                let health_path = endpoint
                    .deprecated_topology
                    .as_ref()
                    .and_then(|topology| topology.get("pecai.io/health-path"))
                    .cloned()
                    .unwrap_or_else(|| "/health".to_string());

                let ready = endpoint
                    .conditions
                    .as_ref()
                    .and_then(|conditions| conditions.ready)
                    .unwrap_or(false);

                for address in endpoint.addresses {
                    endpoints.push(ServiceEndpoint {
                        instance_id: instance_id.clone(),
                        host: address.clone(),
                        port,
                        ready,
                        health_url: format!("{protocol}://{address}:{port}{health_path}"),
                        metadata: metadata.clone(),
                    });
                }
            }
        }

        if endpoints.is_empty() {
            endpoints = self
                .lookup_legacy_endpoints(&service_name, namespace)
                .await?;
        }

        let dns_name = format!(
            "{}.{}.svc.{}",
            service_name, namespace, self.settings.cluster_domain
        );

        let resolved_addresses = lookup_host((dns_name.as_str(), 0))
            .await
            .map(|addresses| {
                addresses
                    .map(|address| address.ip().to_string())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();

        Ok(ServiceLookup {
            service_name,
            namespace: namespace.to_string(),
            dns_name,
            cluster_ip,
            endpoints,
            resolved_addresses,
            discovered_at: Utc::now(),
        })
    }

    async fn lookup_legacy_endpoints(
        &self,
        service_name: &str,
        namespace: &str,
    ) -> Result<Vec<ServiceEndpoint>, AppError> {
        let api: Api<Endpoints> = Api::namespaced(self.client.clone(), namespace);
        let Some(legacy) = api
            .get_opt(service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
        else {
            return Ok(Vec::new());
        };

        let mut results = Vec::new();
        for subset in legacy.subsets.unwrap_or_default() {
            let port = subset
                .ports
                .as_ref()
                .and_then(|ports| ports.first())
                .map(|port| port.port as u16)
                .unwrap_or(80);

            for address in subset.addresses.unwrap_or_default() {
                let instance_id = address
                    .hostname
                    .clone()
                    .unwrap_or_else(|| address.ip.clone());
                results.push(ServiceEndpoint {
                    instance_id,
                    host: address.ip.clone(),
                    port,
                    ready: true,
                    health_url: format!("http://{}:{}/health", address.ip, port),
                    metadata: BTreeMap::new(),
                });
            }
        }
        Ok(results)
    }

    pub async fn deregister(
        &self,
        service_name: &str,
        instance_id: &str,
        namespace: Option<&str>,
    ) -> Result<(), AppError> {
        let namespace = namespace.unwrap_or(&self.settings.kubernetes_namespace);
        let service_name = normalized_name(service_name)?;

        let slices: Api<EndpointSlice> = Api::namespaced(self.client.clone(), namespace);
        let slice_name = format!("{}-manual", service_name);
        let Some(mut slice) = slices
            .get_opt(&slice_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
        else {
            return Err(AppError::NotFound);
        };

        let previous_len = slice.endpoints.len();
        slice.endpoints.retain(|endpoint| {
            endpoint
                .deprecated_topology
                .as_ref()
                .and_then(|topology| topology.get("pecai.io/instance-id"))
                .map(|id| id != instance_id)
                .unwrap_or_else(|| endpoint.hostname.as_deref() != Some(instance_id))
        });

        if slice.endpoints.len() == previous_len {
            return Err(AppError::NotFound);
        }

        slices
            .replace(&slice_name, &PostParams::default(), &slice)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        self.deregister_legacy(&service_name, instance_id, namespace)
            .await?;

        info!(service_name = %service_name, instance_id = %instance_id, "service instance deregistered");
        Ok(())
    }

    async fn deregister_legacy(
        &self,
        service_name: &str,
        instance_id: &str,
        namespace: &str,
    ) -> Result<(), AppError> {
        let api: Api<Endpoints> = Api::namespaced(self.client.clone(), namespace);
        let Some(mut endpoints) = api
            .get_opt(service_name)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?
        else {
            return Ok(());
        };

        if let Some(subsets) = endpoints.subsets.as_mut() {
            for subset in subsets {
                if let Some(addresses) = subset.addresses.as_mut() {
                    addresses.retain(|address| address.hostname.as_deref() != Some(instance_id));
                }
            }
        }

        api.replace(service_name, &PostParams::default(), &endpoints)
            .await
            .map_err(|error| AppError::Kubernetes(error.to_string()))?;

        Ok(())
    }
}

fn normalized_name(value: &str) -> Result<String, AppError> {
    let normalized = value.trim().to_ascii_lowercase();
    if normalized.is_empty()
        || normalized.len() > 63
        || normalized.starts_with('-')
        || normalized.ends_with('-')
        || !normalized
            .chars()
            .all(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit() || ch == '-')
    {
        return Err(AppError::Validation(
            "serviceName must be a valid DNS-1123 label".to_string(),
        ));
    }
    Ok(normalized)
}
