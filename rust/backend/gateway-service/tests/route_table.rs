use gateway_service::domain::route::{
    AuthenticationMode, CachePolicy, CircuitPolicy, GatewayRoute, RetryPolicy, RouteTable,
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
        circuit: CircuitPolicy::default(),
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

#[test]
fn root_prefix_is_a_catch_all_after_specific_routes() {
    let mut table = RouteTable {
        routes: vec![route("everything", "/"), route("catalog", "/api/catalog")],
    };
    table.validate().unwrap();
    assert_eq!(
        table.find("/api/catalog/x", &Method::GET).unwrap().id,
        "catalog"
    );
    assert_eq!(
        table.find("/auth/customer/login", &Method::GET).unwrap().id,
        "everything"
    );
    assert_eq!(table.find("/", &Method::GET).unwrap().id, "everything");
}

#[test]
fn circuit_counts_server_errors_unless_disabled() {
    assert!(CircuitPolicy::default().count_server_errors);
    let table: RouteTable = serde_yaml::from_str(
        "routes:\n  - id: app\n    pathPrefix: /\n    upstream: http://127.0.0.1:4190\n    circuit: { countServerErrors: false }\n  - id: other\n    pathPrefix: /other\n    upstream: http://127.0.0.1:4191\n",
    )
    .unwrap();
    assert!(!table.routes[0].circuit.count_server_errors);
    assert!(
        table.routes[1].circuit.count_server_errors,
        "omitted keeps the library default"
    );
}

#[test]
fn authenticated_cached_routes_always_vary_by_credential() {
    let mut cached = route("catalog", "/api/catalog");
    cached.cache.enabled = true;
    cached.cache.vary_headers = vec!["accept".into()];
    let mut public = route("public", "/public");
    public.authentication = AuthenticationMode::None;
    public.cache.enabled = true;
    public.cache.vary_headers = vec!["accept".into()];
    let mut table = RouteTable {
        routes: vec![cached, public],
    };
    table.validate().unwrap();
    let find = |id: &str| table.routes.iter().find(|r| r.id == id).unwrap();
    let varies = |id: &str| find(id).cache.vary_headers.iter().any(|h| h == "authorization");
    assert!(varies("catalog"));
    assert!(!varies("public"));
}
