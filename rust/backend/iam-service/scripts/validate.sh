#!/usr/bin/env bash
set -euo pipefail
SERVICE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

bash -n "$SERVICE_DIR"/scripts/keycloak/*.sh
grep -q '^db=postgres$' "$SERVICE_DIR/config/keycloak.conf"
grep -q '^db-url=jdbc:postgresql://localhost:5432/keycloak$' "$SERVICE_DIR/config/keycloak.conf"
grep -q 'type: LoadBalancer' "$SERVICE_DIR/../../deploy/k8s/iam-service/service.yaml"
grep -q 'LOGIN_RATE_LIMIT_PER_MINUTE=3' "$SERVICE_DIR/.env.example"
grep -q 'BCRYPT_COST=12' "$SERVICE_DIR/.env.example"

if command -v cargo >/dev/null 2>&1; then
  (
    cd "$SERVICE_DIR"
    cargo fmt --all -- --check
    cargo check --all-features
    cargo test --all-features
  )
else
  echo "cargo not found; skipped Rust compilation"
fi

echo "iam-service validation completed"
