# configuration-service

Centralized, multi-tenant encrypted configuration management for Peç.ai.

## Security model

The caller encrypts the property value before sending it. The service stores and
returns the ciphertext together with the caller-managed `encryptionKeyId`.
Plaintext is never accepted or returned.

## Storage targets

- `CONFIGMAP`: synchronized to a Kubernetes ConfigMap as encrypted text.
- `SECRET`: synchronized to a Kubernetes Secret.

PostgreSQL remains the system of record. Kubernetes resources are projections.

## API

- `POST /config`
- `GET /config/{key}`
- `DELETE /config/{key}`
- `GET /health`
- `GET /ready`
- `GET /metrics`
