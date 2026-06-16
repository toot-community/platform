# Stalwart Mail Server

A highly-available [Stalwart](https://stalw.art) mail & collaboration server
(SMTP / Submission / IMAP / POP3 / ManageSieve / JMAP + admin UI) for the
**jorijn.com** domain, server FQDN **mail.jorijn.com**.

## Architecture

Stalwart's default RocksDB store is node-local, so HA needs shared external state.
This deployment runs **3 Stalwart replicas** (StatefulSet, pod anti-affinity) backed by:

| Concern              | Backend                                             |
| -------------------- | --------------------------------------------------- |
| Data / metadata      | CloudNativePG Postgres (`database`, 3 instances)    |
| Blobs (bodies/attach)| Cloudflare R2 bucket `stalwart-blobs`               |
| Full-text search     | Postgres (data store)                               |
| Lookup + coordination| Redis (`redis-ha`, pub/sub for cache invalidation)  |
| TLS                  | cert-manager ACME (Cloudflare DNS-01)               |

Exposed via a **NodePort** Service (`externalTrafficPolicy: Local`) with pinned high
ports; an external DNAT layer maps the well-known ports onto them. No Hetzner LB and no
Cilium egress gateway pool (yet).

## Prerequisites (run before the ArgoCD app syncs)

> Run all `vault`/`tofu` commands through `direnv exec` per the repo CLAUDE.md.

### 1. R2 buckets (OpenTofu)

Add the blob + CNPG-backup buckets to `platform/terraform.auto.tfvars` `r2_buckets`,
then `tofu apply`. This creates the buckets and writes their S3 credentials to Vault:

```hcl
stalwart-blobs = {
  vault_secret = {
    path             = "stalwart/blob-s3-credentials"
    access_key_field = "ACCESS_KEY_ID"
    secret_key_field = "ACCESS_SECRET_KEY"
  }
}
stalwart-cnpg-storage = {
  vault_secret = {
    path             = "stalwart/database-s3-credentials"
    access_key_field = "ACCESS_KEY_ID"
    secret_key_field = "ACCESS_SECRET_KEY"
  }
}
```

### 2. Vault app identity (OpenTofu)

Add to `platform/terraform.auto.tfvars` `vault_apps`, then `tofu apply` (this provisions
the Kubernetes auth role + `stalwart-kv-ro` policy bound to the `default` SA in `stalwart`):

```hcl
stalwart = { namespace = "stalwart", audience = "vault" }
```

### 3. Remaining Vault KV secrets

```sh
# Redis: password for the chart (key `auth`) + the URL Stalwart dials (key `REDIS_URL`).
REDIS_PW=$(openssl rand -base64 24)
vault kv put secret/stalwart/redis \
  auth="$REDIS_PW" \
  REDIS_URL="redis://:${REDIS_PW}@redis-ha-haproxy:6379"

# Temporary bootstrap admin (remove from the StatefulSet after onboarding — step 7).
vault kv put secret/stalwart/recovery-admin \
  STALWART_RECOVERY_ADMIN="admin:$(openssl rand -base64 24)"

# Cloudflare API token (Zone:DNS:Edit on jorijn.com) for cert-manager DNS-01.
vault kv put secret/stalwart/cloudflare-api-token api-token="<cf-token>"
```

The `blob-s3-credentials` and `database-s3-credentials` paths are populated by step 1.

### 4. DNS records (Cloudflare)

| Record | Type | Value                          |
| ------ | ---- | ------------------------------ |
| `mail` | A    | public IP of the DNAT endpoint |
| `@`    | MX   | `10 mail.jorijn.com`           |
| SPF    | TXT  | `v=spf1 mx -all`               |
| DMARC  | TXT  | `_dmarc` → `v=DMARC1; p=quarantine; rua=mailto:postmaster@jorijn.com` |

DKIM is generated in the admin UI (step 7); publish the record it produces. Keep
`mail.jorijn.com` **DNS-only** (grey cloud) — Cloudflare's proxy does not pass SMTP/IMAP.

### 5. External DNAT

Map the well-known ports to the pinned NodePorts on the node(s) running Stalwart pods:

```
25 -> 30025   465 -> 30465   587 -> 30587   143 -> 30143   993 -> 30993
110 -> 30110  995 -> 30995   4190 -> 34190  443 -> 30443
```

`externalTrafficPolicy: Local` means only nodes with a Stalwart pod answer, so target
those nodes. Ensure the Hetzner firewall permits inbound 25/465/587/143/993/110/995/4190/443.
Set reverse DNS (PTR) for the public IP to `mail.jorijn.com` for deliverability.

## Deploy

ArgoCD picks up `manifests/applications/argocd/applications/stalwart.yaml` and syncs the
namespace. Verify:

```sh
kubectl -n stalwart get pods            # 3x stalwart, 3x database, redis-ha all Ready
kubectl -n stalwart get certificate stalwart-tls   # Ready=True
kubectl -n stalwart get svc stalwart    # NodePort with the pinned ports
kubectl -n stalwart logs sts/stalwart   # distinct node-id per pod; DB/R2/Redis connected
```

## 7. First-run onboarding (admin UI)

1. Browse to `https://mail.jorijn.com/` (via the 443 DNAT) and log in as `admin` with the
   `STALWART_RECOVERY_ADMIN` password.
2. Create a real admin account; add the `jorijn.com` domain; create mailboxes.
3. Generate **DKIM** keys and publish the DNS record.
4. Enable the **cluster coordinator** (Redis pub/sub) and membership so the 3 nodes share
   cache invalidations — these settings live in the data store, not `config.toml`.
5. Remove the bootstrap admin: delete the `STALWART_RECOVERY_ADMIN` env block from
   `statefulset.yaml` (and the `stalwart/recovery-admin` Vault secret), then re-sync.

## Verifying HA

```sh
# TLS + protocol smoke tests (from a host that reaches the DNAT IP)
openssl s_client -connect mail.jorijn.com:993 -quiet
swaks --to you@jorijn.com --server mail.jorijn.com:587 --tls --auth

# Send a mail, read it back from a different replica, then prove failover:
kubectl -n stalwart delete pod stalwart-0   # mailbox stays reachable via stalwart-1/2
```
