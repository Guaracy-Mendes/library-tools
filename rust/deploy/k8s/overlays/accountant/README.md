# Overlay Kubernetes do Accountant

Este overlay reutiliza as bases dos cinco serviços compartilhados sem alterar a identidade padrão dos demais produtos. Ele aplica o namespace, realm, rotas e imagens locais do Accountant.

Os Secrets referenciados pelos Deployments não são gerados nem armazenados no Git. Antes de aplicar o overlay, crie no namespace `accountant` os Secrets abaixo a partir de um cofre ou de arquivos locais ignorados:

- `configuration-service`: `DATABASE_URL`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `JWT_PUBLIC_KEY_PEM`;
- `discovery-service`: `JWT_PUBLIC_KEY_PEM`;
- `gateway-service`: `ADMIN_API_KEY`;
- `iam-service-secret`: `DATABASE_URL`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD`, `KEYCLOAK_AUTOMATION_CLIENT_SECRET`, `KEYCLOAK_LOGIN_CLIENT_SECRET`, `NOTIFICATION_INTERNAL_TOKEN`;
- `notification-service-secret`: `DATABASE_URL`, credenciais do PostgreSQL e RabbitMQ, `HTTP_INTERNAL_TOKEN` e tokens dos provedores habilitados.

Renderização:

```bash
kubectl kustomize deploy/k8s/overlays/accountant
```

As imagens locais recebem a etiqueta de construção `1.0.0-a1`, e o overlay fixa cada aplicação pelo digest OCI produzido no aceite do marco. Uma reconstrução exige atualização explícita desses digests.
