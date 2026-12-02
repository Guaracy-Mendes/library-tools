#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 -m json.tool "$ROOT/../../deploy/k8s/notification-service/definitions.json" >/dev/null
python3 -m json.tool "$ROOT/../../shared/contracts/events/notification/notification-events.v1.schema.json" >/dev/null
grep -q 'CREATE SCHEMA IF NOT EXISTS logging_data' "$ROOT/migrations/0001_logging_data.sql"
grep -q 'data JSONB NOT NULL' "$ROOT/migrations/0001_logging_data.sql"
grep -q 'message_topic' "$ROOT/.env.example"
grep -q 'logging_topic' "$ROOT/.env.example"
grep -q 'chat_topic' "$ROOT/.env.example"
grep -q 'event_topic' "$ROOT/.env.example"
grep -q '120000' "$ROOT/../../deploy/k8s/notification-service/definitions.json"
grep -q 'MESSAGE_MAX_ATTEMPTS=3' "$ROOT/.env.example"

if command -v cargo >/dev/null 2>&1; then
  (
    cd "$ROOT"
    cargo fmt --all -- --check
    cargo check --all-targets
    cargo test
  )
else
  echo "cargo not installed; skipped Rust compilation."
fi

echo "notification-service validation passed."
