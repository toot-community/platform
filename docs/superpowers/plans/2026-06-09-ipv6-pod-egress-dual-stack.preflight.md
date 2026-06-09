# IPv6 Pod Egress Preflight Addendum

Date: 2026-06-09

Branch: `codex/ipv6-pod-egress-dual-stack`

## Git conflict resolution

Resolved the incoming/local conflict between:

- Local: `9f5c845 infra: prepare dual-stack Talos rendering`
- Incoming: `0c9527b infra: prepare dual-stack Talos rendering`

The incoming commit was the pre-review version of the same Part 1 change. The resolution kept the reviewed local behavior:

- `cluster_pod_cidrs` and `cluster_service_cidrs` use `concat(...)` without `compact(...)`.
- `enable_dual_stack_cluster_network` uses variable `validation`, not a top-level `check` block.
- The firewall-only CIDR list still uses `compact(...)` so IPv6 pod firewalling can be staged before cluster dual-stack is enabled.

Merge commit: `96bd1a2 Merge origin/codex/ipv6-pod-egress-dual-stack`

Validation:

- `tofu -chdir=platform fmt -check -recursive`: passed.
- `TF_DATA_DIR=/private/tmp/tc-tofu-part1 tofu -chdir=platform validate`: passed outside the sandbox.

## Raw preflight artifacts

Raw files are in:

```text
/private/tmp/tc-ipv6-dualstack-preflight
```

File count: 29

Important files:

- `etcd-pre-dualstack.snapshot`: 446517280 bytes, Talos reported hash `8be71dd2`, revision `184091076`, keys `9227`.
- `talos-nftableschains.before.yaml`: live Talos ingress/KubeSpan nftables chains.
- `talos-addresses.before.yaml` and `talos-routes.before.yaml`: live node addressing/routing.
- `nodes.before.json` and `nodes.before.yaml`: Kubernetes node state.
- `ciliumnodes.before.json` and `ciliumnode-ipam.before.tsv`: Cilium IPAM state.
- `cilium-config.before.yaml` and `cilium-daemonset.before.json`: Cilium runtime config and image.
- `services.before.json`, `public-service-exposure.before.txt`, `public-service-exposure.filtered.before.tsv`: service exposure inventory.
- `pods.before.json`, `hostnetwork-hostport-exposure.before.tsv`, `hostnetwork-hostport-exposure.running.before.tsv`: hostNetwork/hostPort inventory.

Snapshot SHA1:

```text
8ffc8f2105f4dd5976539db3dd64d6e92c1ac86f  /private/tmp/tc-ipv6-dualstack-preflight/etcd-pre-dualstack.snapshot
```

## OpenTofu plan status

Command attempted:

```bash
tofu -chdir=platform plan -detailed-exitcode -out=/private/tmp/tc-ipv6-dualstack-preflight/part1-live.tfplan
```

Result: blocked before planning. The S3 backend credential session is expired.

Error:

```text
No valid credential sources found
failed to refresh cached credentials, create oauth2 token: login session has expired, please reauthenticate
```

This is the remaining gate before any OpenTofu apply. Reauthenticate the AWS/S3 backend credentials, rerun the same plan, and require exit code `0` before treating Part 1 as no-op against real state.

## Cluster health

Talos health passed with explicit node inventory:

```bash
talosctl health -n 91.99.223.181 \
  --control-plane-nodes 91.99.223.181,116.202.108.178,49.13.141.55 \
  --worker-nodes 5.9.13.35,148.251.81.14,136.243.1.98 \
  --endpoints 91.99.223.181,116.202.108.178,49.13.141.55
```

Kubernetes nodes are Ready:

```text
tc-prod-cp-adams     Ready    control-plane   v1.35.0   91.99.223.181     Talos v1.13.4
tc-prod-cp-jarkov    Ready    control-plane   v1.35.0   116.202.108.178   Talos v1.13.4
tc-prod-cp-yukagir   Ready    control-plane   v1.35.0   49.13.141.55      Talos v1.13.4
tc-prod-wk-dima      Ready    worker          v1.35.0   5.9.13.35         Talos v1.13.4
tc-prod-wk-lyuba     Ready    worker          v1.35.0   148.251.81.14     Talos v1.13.4
tc-prod-wk-yuka      Ready    worker          v1.35.0   136.243.1.98      Talos v1.13.3
```

## Current address-family state

Kubernetes Node PodCIDRs and InternalIPs are IPv4-only:

```text
tc-prod-cp-adams     10.244.12.0/24   91.99.223.181
tc-prod-cp-jarkov    10.244.11.0/24   116.202.108.178
tc-prod-cp-yukagir   10.244.9.0/24    49.13.141.55
tc-prod-wk-dima      10.244.7.0/24    5.9.13.35
tc-prod-wk-lyuba     10.244.6.0/24    148.251.81.14
tc-prod-wk-yuka      10.244.8.0/24    136.243.1.98
```

Live ServiceCIDR:

```text
10.96.0.0/12
```

Candidate IPv6 ranges checked:

- Pod CIDR: `fdf1:6270:c3dd:1000::/56`
- Service CIDR: `fdf1:6270:c3dd:96::/112`

Python overlap result:

```text
fdf1:6270:c3dd:1000::/56 fdf1:6270:c3dd:96::/112 False
```

Exact-prefix search result: no `fdf1:6270:c3dd:1000` or `fdf1:6270:c3dd:96` markers appeared in live node IPs, live ServiceCIDRs, live IPAddress objects, Talos addresses, or Talos routes.

## Cilium state

Live Cilium image:

```text
quay.io/cilium/cilium:v1.19.4@sha256:2eb67991eaa9368ba199c2fac2c573cb0ffdeb79184533344f42fc9a7ff6af3c
```

Important live config:

```text
enable-ipv4: "true"
enable-ipv6: "false"
enable-ipv6-masquerade: "true"
ipam: kubernetes
k8s-require-ipv6-pod-cidr: "false"
kube-proxy-replacement: "true"
routing-mode: tunnel
tunnel-protocol: vxlan
```

CiliumNode IPAM is IPv4-only:

```text
tc-prod-cp-adams     10.244.12.0/24
tc-prod-cp-jarkov    10.244.11.0/24
tc-prod-cp-yukagir   10.244.9.0/24
tc-prod-wk-dima      10.244.7.0/24
tc-prod-wk-lyuba     10.244.6.0/24
tc-prod-wk-yuka      10.244.8.0/24
```

Official compatibility check:

- Cilium 1.19.4 docs list Kubernetes `1.32, 1.33, 1.34, 1.35` as e2e tested and guaranteed compatible for the listed APIs.
- The Cilium 1.19.0 release notes say Cilium dependencies were updated to Kubernetes v1.35.
- For Kubernetes host-scope IPAM, Cilium waits for PodCIDRs for every enabled address family; enabling IPv6 therefore depends on Kubernetes backfilling IPv6 `.spec.podCIDRs` or on a controlled node re-registration path.

Sources:

- https://docs.cilium.io/en/stable/network/kubernetes/compatibility/
- https://github.com/cilium/cilium/releases/tag/v1.19.0
- https://docs.cilium.io/en/stable/network/concepts/ipam/kubernetes/

## Talos firewalling state

Live firewall source:

```text
/private/tmp/tc-ipv6-dualstack-preflight/talos-nftableschains.before.yaml
```

Observed live shape:

- Talos ingress chain policy is `drop`.
- `lo`, `siderolink`, and `kubespan` interfaces are accepted.
- Established/related conntrack is accepted; invalid conntrack is dropped.
- ICMPv6 is accepted with a rate limit.
- KubeSpan WireGuard UDP `51820` accepts source `0.0.0.0/0` and `::/0`.
- Admin access to TCP `6443` and `50000` is limited to the configured IPv4 admin CIDRs.
- Pod-to-host allow rules currently include `10.244.0.0/16` only.
- No live allow rule currently contains the planned IPv6 Pod CIDR.

Implications:

- Part 1's templated pod-to-host firewall rule is still needed before Cilium IPv6 rollout, because Cilium/metrics/kubelet host ports currently rely on pod-CIDR-sourced host access.
- Do not open public UDP `8472` for Cilium VXLAN unless the design changes away from KubeSpan-only inter-node paths. Talos docs warn block-mode ingress firewall also blocks encapsulated CNI traffic unless explicitly allowed, and Cilium documents VXLAN as UDP `8472`; this repo intentionally keeps inter-node CNI traffic on KubeSpan.
- Any future public IPv6 on control-plane nodes must be paired with explicit Talos ingress review because Talos firewall documents are address-family aware and the live admin rules are IPv4-only.

Sources:

- https://docs.siderolabs.com/talos/v1.11/networking/ingress-firewall
- https://docs.cilium.io/en/stable/operations/system_requirements/

## Service and host exposure

Service inventory:

```text
ClusterIP  115
```

No current `NodePort`, `LoadBalancer`, or `externalIPs` Services were found in `services.before.json`; the filtered public exposure table is intentionally empty.

HostNetwork/hostPort inventory:

- Full table: `174` entries, including failed historical pods.
- Running-only table: `29` entries.
- Running entries are Cilium agents, Cilium Envoy, Cilium operator, control-plane static pods, and VictoriaMetrics node-exporter.

This reinforces that Talos firewalling must be treated as part of the IPv6 rollout even if there are no public Kubernetes Services today.

## Next gate

Before Part 3 or any live config change:

1. Reauthenticate AWS/S3 backend credentials.
2. Rerun:

   ```bash
   tofu -chdir=platform plan -detailed-exitcode -out=/private/tmp/tc-ipv6-dualstack-preflight/part1-live.tfplan
   ```

3. Require exit code `0` for the current branch before changing tfvars or applying anything.
4. If the plan is no-op, proceed to Part 3: stage only Talos firewall IPv6 pod-to-host support by setting `pod_cidr_v6 = "fdf1:6270:c3dd:1000::/56"` while leaving `enable_dual_stack_cluster_network = false`.
