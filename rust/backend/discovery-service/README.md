# discovery-service

Kubernetes-native service registration and lookup for Peç.ai.

## Registration model

The service creates or reconciles:

1. A selectorless Kubernetes `Service`.
2. A manually managed `EndpointSlice`.
3. A legacy `Endpoints` projection for compatibility.

`EndpointSlice` is the primary source for lookup. `Endpoints` is used as a
compatibility fallback.

## DNS

Lookup returns the canonical service name:

```text
{service}.{namespace}.svc.{cluster-domain}
```

CoreDNS resolves the Service name inside the Kubernetes cluster.

## API

- `POST /discovery/register`
- `GET /discovery/lookup/{service_name}`
- `POST /discovery/heartbeat/{service_name}`
- `DELETE /discovery/deregister/{service_name}/{instance_id}`
- `GET /health`
- `GET /ready`
- `GET /metrics`
