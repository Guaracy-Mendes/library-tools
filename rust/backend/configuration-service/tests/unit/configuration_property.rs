use chrono::Utc;
use configuration_service::domain::configuration_property::{ConfigurationProperty, StorageTarget};
use uuid::Uuid;

#[test]
fn soft_delete_sets_audit_fields_and_increments_version() {
    let actor = Uuid::new_v4();
    let now = Utc::now();

    let mut property = ConfigurationProperty {
        id: Uuid::new_v4(),
        tenant_id: Uuid::new_v4(),
        key: "payment.gateway.secret".to_string(),
        encrypted_value: "ciphertext".to_string(),
        encryption_key_id: "tenant-key-v1".to_string(),
        storage_target: StorageTarget::Secret,
        content_type: "application/octet-stream".to_string(),
        version: 1,
        created_at: now,
        updated_at: now,
        deleted_at: None,
        created_by: actor,
        updated_by: actor,
        deleted_by: None,
    };

    property.soft_delete(actor);

    assert!(property.deleted_at.is_some());
    assert_eq!(property.deleted_by, Some(actor));
    assert_eq!(property.version, 2);
}
