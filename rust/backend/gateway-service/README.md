# gateway-service

Rust/Axum entry point for Peç.ai on port `9595`.

## Responsibilities

- Route matching from `config/routes.yaml`
- Reqwest reverse proxy
- Prefix rewriting and header transformations
- Authentication/tenant-presence filters
- Client-keyed Tower rate limiting
- Timeouts, idempotent retries and per-route circuit breakers
- Moka response caching without Redis
- `pt-BR`, `en` and `es-MX` messages
- Runtime route reload and cache invalidation

## Administrative endpoints

- `GET /gateway/routes`
- `POST /gateway/routes`
- `DELETE /gateway/cache`

They require `X-Gateway-Admin-Key`.

## Rate-limit dependency decision

The package named `tower-rate-limit` is an empty reserved crate. The service uses
Tower's maintained `Layer`/`Service` interfaces and a client-keyed rate-limit
layer implemented in `src/middleware/rate_limit.rs`.
