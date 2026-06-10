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

Command:

```bash
source .envrc
tofu -chdir=platform plan -detailed-exitcode -out=/private/tmp/tc-ipv6-dualstack-preflight/part1-live.tfplan
```

Result on 2026-06-10 from branch `codex/ipv6-pod-egress-dual-stack`: passed with exit code `0`.

OpenTofu output:

```text
No changes. Your infrastructure matches the configuration.
```

Note: the Codex process did not inherit `.envrc`, so running the plan without sourcing `.envrc` still fails credential discovery. Source `.envrc` or otherwise provide the same R2/HCloud/Cloudflare/Vault credentials before future OpenTofu commands.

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

## Part 3 Talos firewall IPv6 canary: tc-prod-wk-yuka

Date: 2026-06-10

Scope:

- Stage only the Talos pod-to-host firewall allowlist for the selected IPv6 Pod CIDR.
- Do not enable Talos/Kubernetes dual-stack cluster networking.
- Do not enable Cilium IPv6.
- Apply one node only, then hold and check health.

Repository configuration used for this canary:

```hcl
# platform/terraform.auto.tfvars
pod_cidr_v6 = "fdf1:6270:c3dd:1000::/56"
```

`service_cidr_v6` remains unset in `terraform.auto.tfvars`, and `enable_dual_stack_cluster_network` remains at the default `false`. That means this change renders into the firewall-only CIDR list but does not render IPv6 PodCIDR or ServiceCIDR values into Talos `cluster.network`.

Official documentation checked before applying:

- Talos v1.13 MachineConfig reference says dual-stack kubelet node IP selection should use `machine.kubelet.nodeIP.validSubnets`, with one IPv4 and one IPv6 subnet when dual-stack is enabled.
- Talos v1.13 KubeSpan documentation says KubeSpan assigns each node an address from a cluster-specific IPv6 ULA prefix, and that `advertiseKubernetesNetworks` defaults to `false`.
- Talos v1.13 ingress firewall documentation warns that block-mode ingress firewall can block encapsulated CNI traffic unless explicitly allowed, and recommends `--mode=try` for risky firewall changes.
- Kubernetes dual-stack documentation says kube-controller-manager uses `--cluster-cidr=<IPv4>,<IPv6>` and defaults node CIDR masks to `/24` for IPv4 and `/64` for IPv6.
- Cilium Kubernetes IPAM documentation says Cilium waits for PodCIDRs from Kubernetes for each enabled address family, and `k8s-require-ipv6-pod-cidr` controls waiting for IPv6 PodCIDR availability.
- RFC 4193 defines IPv6 ULA space under `fc00::/7`; locally assigned ULA prefixes use `fd`.

Sources:

- https://docs.siderolabs.com/talos/v1.13/reference/configuration/v1alpha1/config
- https://docs.siderolabs.com/talos/v1.13/networking/kubespan
- https://docs.siderolabs.com/talos/v1.13/networking/ingress-firewall
- https://kubernetes.io/docs/concepts/services-networking/dual-stack/
- https://kubernetes.io/docs/reference/command-line-tools-reference/kube-controller-manager/
- https://docs.cilium.io/en/stable/network/concepts/ipam/kubernetes/
- https://www.rfc-editor.org/rfc/rfc4193.html

CIDR validation:

```text
candidate_pod fdf1:6270:c3dd:1000::/56
planned_service fdf1:6270:c3dd:96::/112
pod_service_overlap False
node_/64_capacity_from_/56 256
within_fd00_8 True
within_site_/48 True True
candidate_live_conflicts 0
```

Live KubeSpan ULA observed before the canary:

```text
fda4:9bd4:6b1:9f02::/64
```

The selected Pod CIDR is inside `fdf1:6270:c3dd::/48`, does not overlap the planned Service CIDR, does not overlap the live KubeSpan ULA, and supplies 256 default Kubernetes IPv6 node `/64`s from the chosen `/56`.

Canary node selection:

```text
7  tc-prod-cp-yukagir
8  tc-prod-cp-adams
8  tc-prod-cp-jarkov
37 tc-prod-wk-yuka
77 tc-prod-wk-lyuba
85 tc-prod-wk-dima
```

`tc-prod-wk-yuka` was selected because it had the lowest running pod count among workers.

Targeted plan command:

```bash
source .envrc
tofu -chdir=platform plan \
  -target='talos_machine_configuration_apply.metal_worker["yuka"]' \
  -out=/private/tmp/tc-ipv6-dualstack-preflight/part3-yuka.tfplan
```

Targeted plan result:

```text
Plan: 0 to add, 1 to change, 0 to destroy.
```

Only reviewed functional diff:

```diff
ingress:
  - subnet: 10.244.0.0/16
+ - subnet: fdf1:6270:c3dd:1000::/56
```

Targeted apply command:

```bash
source .envrc
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/part3-yuka.tfplan
```

Targeted apply result:

```text
talos_machine_configuration_apply.metal_worker["yuka"]: Modifying...
talos_machine_configuration_apply.metal_worker["yuka"]: Modifications complete after 0s [id=machine_configuration_apply]

Apply complete! Resources: 0 added, 1 changed, 0 destroyed.
```

Talos firewall verification on `136.243.1.98` after apply:

```text
metadata.id: ingress
policy: drop
matchSourceAddress.includeSubnets:
  - 10.244.0.0/16
  - fdf1:6270:c3dd:1000::/56
matchLayer4.protocol: tcp
matchDestinationPort.ranges:
  - 4240
  - 4244
  - 9100
  - 10250
  - 10257
  - 10259
verdict: accept
```

The same source subnet and destination port set appeared in the `prerouting` chain's new-connection allow rule.

Immediate Kubernetes check after apply:

```text
tc-prod-cp-adams     Ready
tc-prod-cp-jarkov    Ready
tc-prod-cp-yukagir   Ready
tc-prod-wk-dima      Ready
tc-prod-wk-lyuba     Ready
tc-prod-wk-yuka      Ready
```

All non-job pods on `tc-prod-wk-yuka` were Running after apply. The only non-Running rows in the full yuka pod listing were completed `nextcloud` CronJob pods.

Talos health command after apply:

```bash
talosctl health -n 91.99.223.181 \
  --control-plane-nodes 91.99.223.181,116.202.108.178,49.13.141.55 \
  --worker-nodes 5.9.13.35,148.251.81.14,136.243.1.98 \
  --endpoints 91.99.223.181,116.202.108.178,49.13.141.55
```

Talos health result after apply:

```text
waiting for etcd to be healthy: OK
waiting for etcd members to be consistent across nodes: OK
waiting for etcd members to be control plane nodes: OK
waiting for apid to be ready: OK
waiting for all nodes memory sizes: OK
waiting for all nodes disk sizes: OK
waiting for no diagnostics: OK
waiting for kubelet to be healthy: OK
waiting for all nodes to finish boot sequence: OK
waiting for all k8s nodes to report: OK
waiting for all control plane static pods to be running: OK
waiting for all control plane components to be ready: OK
waiting for all k8s nodes to report schedulable: OK
```

Talos service check on `tc-prod-wk-yuka`:

```text
apid         running=true healthy=true  health_unknown=false
auditd       running=true healthy=true  health_unknown=false
containerd   running=true healthy=true  health_unknown=false
cri          running=true healthy=true  health_unknown=false
dashboard    running=true healthy=false health_unknown=true
ext-iscsid   running=true healthy=false health_unknown=true
kubelet      running=true healthy=true  health_unknown=false
machined     running=true healthy=true  health_unknown=false
syslogd      running=true healthy=true  health_unknown=false
udevd        running=true healthy=true  health_unknown=false
```

The `dashboard` and `ext-iscsid` health-unknown rows are not a canary regression; the same rows were present on untouched workers `tc-prod-wk-lyuba` and `tc-prod-wk-dima`.

Hold check:

```bash
sleep 60
kubectl get node tc-prod-wk-yuka -o wide
kubectl get pods -A --field-selector spec.nodeName=tc-prod-wk-yuka,status.phase!=Running,status.phase!=Succeeded -o wide
kubectl get events -A --field-selector involvedObject.kind=Node,involvedObject.name=tc-prod-wk-yuka --sort-by=.lastTimestamp
```

Hold check result:

```text
tc-prod-wk-yuka Ready
No non-Running/non-Succeeded pods on tc-prod-wk-yuka.
No node-level Kubernetes events for tc-prod-wk-yuka.
```

Full OpenTofu plan after the canary:

```bash
source .envrc
tofu -chdir=platform plan
```

Result:

```text
Plan: 0 to add, 5 to change, 0 to destroy.
```

Remaining planned resources:

```text
talos_machine_configuration_apply.controlplane["adams"]
talos_machine_configuration_apply.controlplane["jarkov"]
talos_machine_configuration_apply.controlplane["yukagir"]
talos_machine_configuration_apply.metal_worker["dima"]
talos_machine_configuration_apply.metal_worker["lyuba"]
```

All remaining diffs are the same reviewed `pod-to-host-tcp` addition of `fdf1:6270:c3dd:1000::/56`.

## Part 3 remaining-node rollout

Date: 2026-06-10

After the `tc-prod-wk-yuka` canary stayed healthy, the same firewall-only change was applied to the five remaining nodes one node at a time.

Per-node command pattern:

```bash
source .envrc
tofu -chdir=platform plan -target='<resource address>' -out=/private/tmp/tc-ipv6-dualstack-preflight/part3-<node>.tfplan
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/part3-<node>.tfplan
```

Every targeted plan showed:

```text
Plan: 0 to add, 1 to change, 0 to destroy.
```

Every targeted plan's reviewed functional diff was the same `pod-to-host-tcp` ingress addition:

```diff
ingress:
  - subnet: 10.244.0.0/16
+ - subnet: fdf1:6270:c3dd:1000::/56
```

Applied resources and saved plan files:

```text
talos_machine_configuration_apply.controlplane["adams"]     /private/tmp/tc-ipv6-dualstack-preflight/part3-adams.tfplan
talos_machine_configuration_apply.controlplane["jarkov"]    /private/tmp/tc-ipv6-dualstack-preflight/part3-jarkov.tfplan
talos_machine_configuration_apply.controlplane["yukagir"]   /private/tmp/tc-ipv6-dualstack-preflight/part3-yukagir.tfplan
talos_machine_configuration_apply.metal_worker["dima"]      /private/tmp/tc-ipv6-dualstack-preflight/part3-dima.tfplan
talos_machine_configuration_apply.metal_worker["lyuba"]     /private/tmp/tc-ipv6-dualstack-preflight/part3-lyuba.tfplan
```

Every targeted apply completed with:

```text
Apply complete! Resources: 0 added, 1 changed, 0 destroyed.
```

Per-node verification after each apply:

```text
tc-prod-cp-adams    firewall CIDR rendered in ingress and prerouting; node Ready; Talos health OK; hold OK; no node events.
tc-prod-cp-jarkov   firewall CIDR rendered in ingress and prerouting; node Ready; Talos health OK; hold OK; no node events.
tc-prod-cp-yukagir  firewall CIDR rendered in ingress and prerouting; node Ready; Talos health OK; hold OK; no node events.
tc-prod-wk-dima     firewall CIDR rendered in ingress and prerouting; node Ready; Talos health OK; hold OK; no node events.
tc-prod-wk-lyuba    firewall CIDR rendered in ingress and prerouting; node Ready; Talos health OK; hold OK; no node events.
```

Historical failed/terminated pod rows appeared on `adams`, `dima`, and `lyuba` during the non-running pod checks. Their creation timestamps predated this rollout, so they were treated as retained historical pod objects rather than canary failures:

```text
adams: cilium-operator failed pods from 2026-05-21 and 2026-05-26.
dima: retained failed pods from 2026-05-22 through 2026-06-08.
lyuba: retained failed pods from 2026-05-22 through 2026-06-09T18:55:00Z.
```

Final all-node Talos firewall verification:

```text
adams   91.99.223.181    cidr_occurrences=6
jarkov  116.202.108.178  cidr_occurrences=6
yukagir 49.13.141.55     cidr_occurrences=6
dima    5.9.13.35        cidr_occurrences=6
lyuba   148.251.81.14    cidr_occurrences=6
yuka    136.243.1.98     cidr_occurrences=6
```

Final OpenTofu verification:

```bash
source .envrc
tofu -chdir=platform plan -detailed-exitcode
```

Result:

```text
No changes. Your infrastructure matches the configuration.
```

Final Kubernetes node state:

```text
tc-prod-cp-adams     Ready    control-plane   v1.35.0   91.99.223.181
tc-prod-cp-jarkov    Ready    control-plane   v1.35.0   116.202.108.178
tc-prod-cp-yukagir   Ready    control-plane   v1.35.0   49.13.141.55
tc-prod-wk-dima      Ready    worker          v1.35.0   5.9.13.35
tc-prod-wk-lyuba     Ready    worker          v1.35.0   148.251.81.14
tc-prod-wk-yuka      Ready    worker          v1.35.0   136.243.1.98
```

Final Talos health result:

```text
waiting for etcd to be healthy: OK
waiting for etcd members to be consistent across nodes: OK
waiting for etcd members to be control plane nodes: OK
waiting for apid to be ready: OK
waiting for all nodes memory sizes: OK
waiting for all nodes disk sizes: OK
waiting for no diagnostics: OK
waiting for kubelet to be healthy: OK
waiting for all nodes to finish boot sequence: OK
waiting for all k8s nodes to report: OK
waiting for all control plane static pods to be running: OK
waiting for all control plane components to be ready: OK
waiting for all k8s nodes to report schedulable: OK
```

## Part 4A KubeSpan public IPv6 policy gate

Date: 2026-06-10

Before adding public IPv6 to HCloud control-plane nodes, KubeSpan endpoint advertisement and Talos firewall exposure were aligned to an IPv4-only control-plane policy.

Reason:

- Control-plane `cp-kubespan.yaml` currently filters advertised KubeSpan endpoints to IPv4 only:

```yaml
filters:
  endpoints:
    - 0.0.0.0/0
    - '!${floating_ip}/32'
```

- Existing control-plane KubeSpan peer specs advertise only IPv4 endpoints.
- Existing worker KubeSpan peer specs advertise IPv4 and IPv6 endpoints, because workers already have public IPv6.
- If a future change lets control planes advertise IPv6 KubeSpan endpoints before every control-plane node has a working IPv6 interface and matching firewall rule, peers can try unreachable `[IPv6]:51820` endpoints.

Decision:

```text
KubeSpan IPv6 policy: control planes keep KubeSpan IPv4-only; UDP 51820 over IPv6 is removed for control planes.
```

Implementation:

- `platform/talos/patches/firewall/kubespan-wireguard.yaml` was replaced by `kubespan-wireguard.yaml.tftpl`.
- `platform/locals.tf` now renders role-specific firewall patches:
  - control planes: KubeSpan WireGuard ingress `0.0.0.0/0` only.
  - workers: KubeSpan WireGuard ingress `0.0.0.0/0` and `::/0`.
- `platform/cluster.tf` wires control planes to `local.firewall_patches_controlplane` and workers to `local.firewall_patches_worker`.

Applied resources:

```text
talos_machine_configuration_apply.controlplane["adams"]    /private/tmp/tc-ipv6-dualstack-preflight/part4a-kubespan-adams.tfplan
talos_machine_configuration_apply.controlplane["jarkov"]   /private/tmp/tc-ipv6-dualstack-preflight/part4a-kubespan-jarkov.tfplan
talos_machine_configuration_apply.controlplane["yukagir"]  /private/tmp/tc-ipv6-dualstack-preflight/part4a-kubespan-yukagir.tfplan
```

Each targeted plan showed:

```text
Plan: 0 to add, 1 to change, 0 to destroy.
```

The only functional diff was:

```diff
ingress:
  - subnet: 0.0.0.0/0
- - subnet: ::/0
```

Verification:

```text
adams   91.99.223.181    ipv6_anywhere_rules=0
jarkov  116.202.108.178  ipv6_anywhere_rules=0
yukagir 49.13.141.55     ipv6_anywhere_rules=0
```

`talosctl health` passed after the control-plane firewall updates, all Kubernetes nodes remained Ready, and KubeSpan peer statuses remained `up` using IPv4 endpoints for control-plane peers.

Future guardrail:

Do not add IPv6 to `cp-kubespan.yaml` endpoint filters as a node-by-node rollout. If control-plane KubeSpan over IPv6 is ever desired, first ensure every control-plane node has a working IPv6 interface/route and matching UDP `51820` IPv6 firewall exposure, then change endpoint filters as a separate cluster-wide policy change.

## Part 4B HCloud public IPv6 canary: tc-prod-cp-adams

Date: 2026-06-10

Scope:

- Model explicit HCloud Primary IPv6 resources for control-plane nodes.
- Apply only `tc-prod-cp-adams`.
- Keep Kubernetes cluster networking IPv4-only.
- Keep Cilium IPv6 disabled.
- Keep control-plane KubeSpan endpoint advertisement IPv4-only.

OpenTofu model change:

```hcl
resource "hcloud_primary_ip" "controlplane_ipv6" {
  for_each    = var.controlplane_nodes
  name        = "${var.resource_prefix}cp-${each.key}-ipv6"
  type        = "ipv6"
  location    = each.value.location
  auto_delete = false
}

resource "hcloud_server" "controlplane" {
  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
    ipv6         = hcloud_primary_ip.controlplane_ipv6[each.key].id
  }
}
```

Outputs added:

```hcl
controlplane_ipv6_addresses
controlplane_ipv6_networks
```

Provider/state preflight:

```text
hcloud_primary_ip schema exposes ip_address and ip_network.
No hcloud_primary_ip resources existed in state before this step.
```

Full saved plan before the canary:

```bash
source .envrc
tofu -chdir=platform plan -detailed-exitcode \
  -out=/private/tmp/tc-ipv6-dualstack-preflight/part4-hcloud-ipv6-full.tfplan
```

Result:

```text
Plan: 3 to add, 3 to change, 0 to destroy.
```

Planned full-scope resources:

```text
hcloud_primary_ip.controlplane_ipv6["adams"]    create
hcloud_primary_ip.controlplane_ipv6["jarkov"]   create
hcloud_primary_ip.controlplane_ipv6["yukagir"]  create
hcloud_server.controlplane["adams"]             update
hcloud_server.controlplane["jarkov"]            update
hcloud_server.controlplane["yukagir"]           update
```

No Talos machine configuration apply resource was planned in the full HCloud IPv6 plan.

Targeted `adams` plan:

```bash
source .envrc
tofu -chdir=platform plan \
  -target='hcloud_primary_ip.controlplane_ipv6["adams"]' \
  -target='hcloud_server.controlplane["adams"]' \
  -out=/private/tmp/tc-ipv6-dualstack-preflight/adams-hcloud-ipv6.plan

tofu -chdir=platform show -json /private/tmp/tc-ipv6-dualstack-preflight/adams-hcloud-ipv6.plan |
  jq -r '.resource_changes[] | [.address, (.change.actions | join(","))] | @tsv'
```

JSON action review:

```text
hcloud_placement_group.controlplane                 no-op
hcloud_primary_ip.controlplane_ipv6["adams"]        create
hcloud_server.controlplane["adams"]                 update
```

Targeted apply:

```bash
source .envrc
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/adams-hcloud-ipv6.plan
```

Apply result:

```text
hcloud_primary_ip.controlplane_ipv6["adams"]: Creation complete
hcloud_server.controlplane["adams"]: Modifications complete after 39s
Apply complete! Resources: 1 added, 1 changed, 0 destroyed.
```

Operational observation:

```text
HCloud public_net IPv6 attachment rebooted tc-prod-cp-adams.
```

Kubernetes node events recorded the reboot and recovery:

```text
Warning Rebooted      node/tc-prod-cp-adams Node tc-prod-cp-adams has been rebooted
Normal  NodeNotReady  node/tc-prod-cp-adams Node tc-prod-cp-adams status is now: NodeNotReady
Normal  NodeReady     node/tc-prod-cp-adams Node tc-prod-cp-adams status is now: NodeReady
```

OpenTofu IPv6 outputs after the canary:

```json
{"adams":"2a01:4f8:c17:9731::"}
{"adams":"2a01:4f8:c17:9731::/64"}
```

Talos address verification on `adams`:

```text
eth0      2a01:4f8:c17:9731::1/64
external 2a01:4f8:c17:9731::1/128
```

Talos route verification on `adams`:

```text
family: inet6
dst: ""
gateway: fe80::1
outLinkName: eth0
table: main
priority: 1024
protocol: static
```

KubeSpan verification after adding public IPv6:

```text
tc-prod-cp-adams allowedIPs include 2a01:4f8:c17:9731::1/128.
tc-prod-cp-adams endpoints remain IPv4-only: 91.99.223.181:51820.
tc-prod-cp-adams peer status remains up with lastUsedEndpoint 91.99.223.181:51820.
```

Post-hold health:

```text
All Kubernetes nodes Ready.
talosctl health passed.
adams control-plane static pods Running after restart.
```

Remaining OpenTofu plan after `adams`:

```text
Plan: 2 to add, 2 to change, 0 to destroy.
```

Remaining resources:

```text
hcloud_primary_ip.controlplane_ipv6["jarkov"]   create
hcloud_primary_ip.controlplane_ipv6["yukagir"]  create
hcloud_server.controlplane["jarkov"]            update
hcloud_server.controlplane["yukagir"]           update
```

## Part 4B HCloud public IPv6 remaining control-plane nodes

Date: 2026-06-10

Scope:

- Continue HCloud public IPv6 for the remaining control-plane nodes.
- Apply one node at a time with saved targeted OpenTofu plans.
- Keep Kubernetes cluster networking IPv4-only.
- Keep Cilium IPv6 disabled.
- Keep control-plane KubeSpan endpoint advertisement IPv4-only.

Etcd leader check before continuing:

```bash
source .envrc
talosctl etcd status \
  -n 91.99.223.181,116.202.108.178,49.13.141.55 \
  --endpoints 91.99.223.181,116.202.108.178,49.13.141.55
```

Result before applying the final two nodes:

```text
tc-prod-cp-jarkov was etcd leader.
jarkov member ID:  fac5cd0f9e0bc99a
yukagir member ID: 7d78ac974dc295b6
adams member ID:   8d2df92972e0b48d
```

Rollout order decision:

```text
Apply tc-prod-cp-yukagir first.
Apply tc-prod-cp-jarkov last because it was the etcd leader.
Before touching jarkov, re-check etcd leadership and forfeit leadership if jarkov is still leader.
```

### tc-prod-cp-yukagir

Targeted `yukagir` plan:

```bash
source .envrc
tofu -chdir=platform plan \
  -target='hcloud_primary_ip.controlplane_ipv6["yukagir"]' \
  -target='hcloud_server.controlplane["yukagir"]' \
  -out=/private/tmp/tc-ipv6-dualstack-preflight/yukagir-hcloud-ipv6.plan

tofu -chdir=platform show -json /private/tmp/tc-ipv6-dualstack-preflight/yukagir-hcloud-ipv6.plan |
  jq -r '.resource_changes[] | [.address, (.change.actions | join(","))] | @tsv'
```

JSON action review:

```text
hcloud_placement_group.controlplane                 no-op
hcloud_primary_ip.controlplane_ipv6["yukagir"]      create
hcloud_server.controlplane["yukagir"]               update
```

Targeted apply:

```bash
source .envrc
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/yukagir-hcloud-ipv6.plan
```

Apply result:

```text
hcloud_primary_ip.controlplane_ipv6["yukagir"]: Creation complete
hcloud_server.controlplane["yukagir"]: Modifications complete after 27s
Apply complete! Resources: 1 added, 1 changed, 0 destroyed.
```

OpenTofu IPv6 outputs after `yukagir`:

```text
controlplane_ipv6_addresses = {
  "adams" = "2a01:4f8:c17:9731::"
  "yukagir" = "2a01:4f8:c015:23b3::"
}
controlplane_ipv6_networks = {
  "adams" = "2a01:4f8:c17:9731::/64"
  "yukagir" = "2a01:4f8:c015:23b3::/64"
}
```

Operational observation:

```text
HCloud public_net IPv6 attachment rebooted tc-prod-cp-yukagir.
```

Kubernetes node events recorded the reboot and recovery:

```text
Warning Rebooted node/tc-prod-cp-yukagir Node tc-prod-cp-yukagir has been rebooted, boot id: 31782742-8b77-4fc4-b9c6-da341ec3324e
```

Talos address verification on `yukagir`:

```text
eth0      2a01:4f8:c015:23b3::1/64
external 2a01:4f8:c015:23b3::1/128
```

Talos route verification on `yukagir`:

```text
family: inet6
dst: ""
gateway: fe80::1
outLinkName: eth0
table: main
priority: 1024
protocol: static
```

KubeSpan verification after adding public IPv6:

```text
tc-prod-cp-yukagir allowedIPs include 2a01:4f8:c015:23b3::1/128.
tc-prod-cp-yukagir endpoints remain IPv4-only: 49.13.141.55:51820.
```

Post-hold health:

```text
All Kubernetes nodes Ready.
talosctl health passed.
Initial talosctl health saw one transient etcd read reset from 49.13.141.55, then etcd became healthy.
The delayed stability pass showed all nodes Ready and talosctl health OK.
```

### tc-prod-cp-jarkov

Etcd leader check before applying `jarkov`:

```text
tc-prod-cp-jarkov was still etcd leader.
leader member ID: fac5cd0f9e0bc99a
```

Leadership was moved away from `jarkov` before the expected reboot:

```bash
source .envrc
talosctl etcd forfeit-leadership \
  -n 116.202.108.178 \
  --endpoints 91.99.223.181,116.202.108.178,49.13.141.55

talosctl etcd status \
  -n 91.99.223.181,116.202.108.178,49.13.141.55 \
  --endpoints 91.99.223.181,116.202.108.178,49.13.141.55
```

Result after forfeiting leadership:

```text
tc-prod-cp-yukagir became etcd leader.
leader member ID: 7d78ac974dc295b6
raft term: 75
```

Targeted `jarkov` plan:

```bash
source .envrc
tofu -chdir=platform plan \
  -target='hcloud_primary_ip.controlplane_ipv6["jarkov"]' \
  -target='hcloud_server.controlplane["jarkov"]' \
  -out=/private/tmp/tc-ipv6-dualstack-preflight/jarkov-hcloud-ipv6.plan

tofu -chdir=platform show -json /private/tmp/tc-ipv6-dualstack-preflight/jarkov-hcloud-ipv6.plan |
  jq -r '.resource_changes[] | [.address, (.change.actions | join(","))] | @tsv'
```

JSON action review:

```text
hcloud_placement_group.controlplane                 no-op
hcloud_primary_ip.controlplane_ipv6["jarkov"]       create
hcloud_server.controlplane["jarkov"]                update
```

Targeted apply:

```bash
source .envrc
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/jarkov-hcloud-ipv6.plan
```

Apply result:

```text
hcloud_primary_ip.controlplane_ipv6["jarkov"]: Creation complete
hcloud_server.controlplane["jarkov"]: Modifications complete after 39s
Apply complete! Resources: 1 added, 1 changed, 0 destroyed.
```

Final OpenTofu IPv6 outputs after `jarkov`:

```text
controlplane_ipv6_addresses = {
  "adams" = "2a01:4f8:c17:9731::"
  "jarkov" = "2a01:4f8:c015:bf96::"
  "yukagir" = "2a01:4f8:c015:23b3::"
}
controlplane_ipv6_networks = {
  "adams" = "2a01:4f8:c17:9731::/64"
  "jarkov" = "2a01:4f8:c015:bf96::/64"
  "yukagir" = "2a01:4f8:c015:23b3::/64"
}
```

Operational observation:

```text
HCloud public_net IPv6 attachment rebooted tc-prod-cp-jarkov.
```

Kubernetes node events recorded the reboot and recovery:

```text
Normal  RegisteredNode node/tc-prod-cp-jarkov Node tc-prod-cp-jarkov event: Registered Node tc-prod-cp-jarkov in Controller
Warning Rebooted       node/tc-prod-cp-jarkov Node tc-prod-cp-jarkov has been rebooted, boot id: ce9a2c3e-0407-46f8-929f-1c73705d6def
```

Talos address verification on `jarkov`:

```text
eth0      2a01:4f8:c015:bf96::1/64
external 2a01:4f8:c015:bf96::1/128
```

Talos route verification on `jarkov`:

```text
family: inet6
dst: ""
gateway: fe80::1
outLinkName: eth0
table: main
priority: 1024
protocol: static
```

KubeSpan verification after adding public IPv6:

```text
tc-prod-cp-jarkov allowedIPs include 2a01:4f8:c015:bf96::1/128.
tc-prod-cp-jarkov endpoints remain IPv4-only: 116.202.108.178:51820.
tc-prod-cp-jarkov lastUsedEndpoint remains IPv4-only: 116.202.108.178:51820.
```

Post-hold health:

```text
All Kubernetes nodes Ready.
talosctl health passed.
During recovery, talosctl health briefly saw jarkov control-plane static pods missing and kube-scheduler not ready, then both checks became OK.
The delayed stability pass showed all nodes Ready and talosctl health OK.
```

### Final Part 4B verification

Final Kubernetes node readiness:

```text
tc-prod-cp-adams     Ready
tc-prod-cp-jarkov    Ready
tc-prod-cp-yukagir   Ready
tc-prod-wk-dima      Ready
tc-prod-wk-lyuba     Ready
tc-prod-wk-yuka      Ready
```

Final Talos health:

```text
waiting for etcd to be healthy: OK
waiting for etcd members to be consistent across nodes: OK
waiting for etcd members to be control plane nodes: OK
waiting for apid to be ready: OK
waiting for no diagnostics: OK
waiting for kubelet to be healthy: OK
waiting for all control plane static pods to be running: OK
waiting for all control plane components to be ready: OK
waiting for all k8s nodes to report schedulable: OK
```

Final etcd status:

```text
adams   member 8d2df92972e0b48d   leader 7d78ac974dc295b6   errors: none
yukagir member 7d78ac974dc295b6   leader 7d78ac974dc295b6   errors: none
jarkov  member fac5cd0f9e0bc99a   leader 7d78ac974dc295b6   errors: none
```

Final OpenTofu convergence check:

```bash
source .envrc
tofu -chdir=platform plan -detailed-exitcode
```

Result:

```text
No changes. Your infrastructure matches the configuration.
```

Final control-plane KubeSpan firewall verification:

```text
adams   machineconfig kubespan-wireguard ingress: 0.0.0.0/0 only; no ::/0
jarkov  machineconfig kubespan-wireguard ingress: 0.0.0.0/0 only; no ::/0
yukagir machineconfig kubespan-wireguard ingress: 0.0.0.0/0 only; no ::/0
```

Final control-plane KubeSpan endpoint verification:

```text
tc-prod-cp-adams   endpoint 91.99.223.181:51820;   lastUsedEndpoint 91.99.223.181:51820
tc-prod-cp-jarkov  endpoint 116.202.108.178:51820; lastUsedEndpoint 116.202.108.178:51820
tc-prod-cp-yukagir endpoint 49.13.141.55:51820;    lastUsedEndpoint 49.13.141.55:51820
```

Local verification:

```text
tofu -chdir=platform fmt -check -recursive: pass
git diff --check: pass
```

Known local warning:

```text
git emitted: error: fsmonitor_ipc__send_query: unspecified error on '.git/fsmonitor--daemon.ipc'
This warning did not cause git diff --check or git status to fail.
```

## Next gate

Part 4B is applied and healthy on all three HCloud control-plane nodes. The cluster is still not Kubernetes/Cilium dual-stack: `enable_dual_stack_cluster_network` remains disabled, Kubernetes PodCIDRs remain IPv4-only, and Cilium IPv6 remains disabled.

Next actionable step is to commit and push the OpenTofu/docs changes so the repository records the live HCloud IPv6 state and the control-plane KubeSpan IPv4-only firewall policy.
