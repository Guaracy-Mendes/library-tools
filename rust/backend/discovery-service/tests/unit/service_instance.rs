use discovery_service::domain::service_instance::RegisterServiceRequest;
use std::collections::BTreeMap;

#[test]
fn validates_registration_request() {
    let request = RegisterServiceRequest {
        service_name: "catalog-service".to_string(),
        instance_id: "catalog-service-0".to_string(),
        namespace: Some("pecai".to_string()),
        host: "10.0.0.10".to_string(),
        port: 10050,
        protocol: "http".to_string(),
        health_path: "/health".to_string(),
        metadata: BTreeMap::new(),
    };

    assert!(request.validate().is_ok());
}

#[test]
fn rejects_invalid_health_path() {
    let request = RegisterServiceRequest {
        service_name: "catalog-service".to_string(),
        instance_id: "catalog-service-0".to_string(),
        namespace: Some("pecai".to_string()),
        host: "10.0.0.10".to_string(),
        port: 10050,
        protocol: "http".to_string(),
        health_path: "health".to_string(),
        metadata: BTreeMap::new(),
    };

    assert!(request.validate().is_err());
}
