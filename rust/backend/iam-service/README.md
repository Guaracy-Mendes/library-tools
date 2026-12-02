# iam-service

Keycloak-backed IAM BFF for Peç.ai.

## Responsibilities

- Keycloak users, realm roles, clients and authorization resources.
- Local, Google, Facebook and Apple identity.
- Keycloak access tokens containing `sub`, `tenantId`, `email` and `roles`.
- Hashed refresh-token rotation records in PostgreSQL.
- Tenant-aware authorization and PostgreSQL RLS.
- Password recovery with bcrypt cost 12 one-time token hashes.
- Login rate limit of three attempts per minute per source IP.
- Keycloak reverse proxy so both the service API and Keycloak are exposed through port `9191`.

## Local topology

The Podman and Kubernetes definitions run these containers in one pod:

- `postgres` on loopback port `5432`;
- `keycloak` on loopback port `8080`, management port `9000`;
- `iam-service` on port `9191`.

This topology intentionally permits the required Keycloak JDBC URL:

```properties
db-url=jdbc:postgresql://localhost:5432/keycloak
```

## Build

```bash
cargo fmt --all -- --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --all-features
cargo build --release
```

## Keycloak bootstrap

Start the local pod, then execute:

```bash
cd backend/iam-service/scripts/keycloak
./99-bootstrap-all.sh
```

Parameterized roles:

```bash
./10-create-realm-roles.sh ADMIN SYSTEM TENANTADMIN MANAGER SALES CUSTOMER
```

Parameterized users:

```bash
./11-create-realm-users.sh \
  'ADMIN|admin@pec.ai|admin|ADMIN|GLOBAL' \
  'SYSTEM|system@pec.ai|admin|SYSTEM,ADMIN|GLOBAL'
```

The user argument format is:

```text
USERNAME|EMAIL|PASSWORD|ROLE1,ROLE2|TENANT_ID
```

## Reusable adapter and merged IAM

`runtime::build_state` accepts an existing database pool and metrics handle;
`auth_router`, `management_router`, and `operational_router` allow composition
without conflicting route ownership. The standalone entry point remains.
Refresh replacement is atomic, reset-token consumption prevents concurrent
reuse, actor privilege checks protect global role assignments, and tenant
defaults use UUIDs. JWT crypto support is explicitly configured.

The combined standalone project is located at
`/home/drg/dev/projects/FG/sae/ms_dsv/sae_ms_iam`; its comparison and migration
guides distinguish implemented behavior from the source planning documents.
