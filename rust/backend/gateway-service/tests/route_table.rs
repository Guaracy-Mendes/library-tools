use gateway_service::domain::route::{
    AuthenticationMode, CachePolicy, GatewayRoute, RetryPolicy, RouteTable,
};
use http::Method;
use std::collections::BTreeMap;

fn route(id: &str, prefix: &str) -> GatewayRoute {
    GatewayRoute {
        id: id.into(),
        path_prefix: prefix.into(),
        upstream: "http://service:8080".into(),
        strip_prefix: true,
        upstream_path_prefix: "/api".into(),
        allowed_methods: vec!["GET".into()],
        authentication: AuthenticationMode::Required,
        require_tenant: true,
        cache: CachePolicy::default(),
        retry: RetryPolicy::default(),
        request_headers: BTreeMap::new(),
        response_headers: BTreeMap::new(),
        remove_request_headers: vec![],
    }
}

#[test]
fn selects_longest_prefix() {
    let mut table = RouteTable {
        routes: vec![route("api", "/api"), route("catalog", "/api/catalog")],
    };
    table.validate().unwrap();
    assert_eq!(
        table
            .find("/api/catalog/products", &Method::GET)
            .unwrap()
            .id,
        "catalog"
    );
    assert!(table.find("/apix", &Method::GET).is_none());
}

#[test]
fn rewrites_path_and_query() {
    assert_eq!(
        route("catalog", "/api/catalog").rewrite("/api/catalog/products?page=2"),
        "/api/products?page=2"
    );
}
