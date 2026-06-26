# mastodon-coop-bridge

The deployment expects two Vault KV v2 secrets under `secret/mastodon-coop-bridge/`. They are synced into Kubernetes by Vault Secrets Operator and are deliberately not committed to Git.

```sh
direnv exec platform vault kv put secret/mastodon-coop-bridge/app-secrets \
  MANAGEMENT_CSRF_SECRET="$(openssl rand -base64 48)"

direnv exec platform vault kv put secret/mastodon-coop-bridge/ghcr-pull-secret \
  .dockerconfigjson="$(kubectl create secret docker-registry ghcr-pull-secret \
    --docker-server=ghcr.io \
    --docker-username=jorijn \
    --docker-password="$GHCR_PULL_TOKEN" \
    --docker-email=jorijn@users.noreply.github.com \
    --dry-run=client -o json | jq -r '.data[".dockerconfigjson"]' | base64 -d)"
```

The `platform/terraform.auto.tfvars` Vault app identity entry binds the `mastodon-coop-bridge` Vault role to the app namespace and ServiceAccount.

The service is discovered by Teleport through the same `teleport.dev/enabled=true` and `domain=platform` labels used by the other platform apps. The bridge still expects the configured management identity headers from the trusted proxy path and fails closed without them.
