# IPv6 Pod Egress Dual-Stack Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Enable native IPv6 outbound pod egress for the tootcommunity-prod Talos Kubernetes cluster by converting the cluster to IPv4-primary dual-stack, while targeting zero service downtime and explicitly not claiming zero-downpath.

**Architecture:** Stage OpenTofu/Talos rendering support first with no live cluster-network change, then stage Talos ingress firewall rules, then add control-plane host IPv6, then enable Kubernetes/Talos dual-stack PodCIDRs and ServiceCIDRs, then enable Cilium IPv6, then recreate workloads gradually. IPv4 stays first everywhere so existing Services and clients keep IPv4-primary behavior.

**Tech Stack:** OpenTofu 1.11, Hetzner Cloud provider, Talos provider, Talos Linux v1.13, Kubernetes v1.35, Cilium 1.19.4, KubeSpan, ArgoCD/Kustomize Helm rendering.

---

## Source Material

Raw source text from the ChatGPT Pro verdict has been preserved verbatim next to this plan so future execution does not depend on transient Codex attachments.

- Preserved: `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-verdict.md`
- Preserved: `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-operating-plan.md`
- Design review addendum: `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.design-review.md`
- Duplicate attachment: `/Users/jorijn/.codex/attachments/45f1b66b-bacc-4a82-a7f0-4d07392cff54/pasted-text.txt`
- Duplicate status: identical to `chatgpt-pro-operating-plan.md`
- Source SHA1 values:

```text
4905c54fece8a4da74ec8b2c311fb2f1bc937e8f  chatgpt-pro-verdict.md
9a9e2150eda899d827c4607ff9f450d9dd55382a  chatgpt-pro-operating-plan.md
9a9e2150eda899d827c4607ff9f450d9dd55382a  duplicate pasted-text.txt
```

## Design Review Status

Five read-only subagents reviewed this plan across Kubernetes, HCloud/OpenTofu, Talos, Cilium, and IPv6 networking/security. Their findings are recorded in `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.design-review.md`.

Execution is blocked unless these design-review gates are satisfied:

- Numeric CIDR overlap validation passes.
- Existing Node IPv6 PodCIDR backfill is proven on Kubernetes v1.35/Talos, or every node running Cilium has a rolling drain/delete/re-register path.
- HCloud control-plane IPv6 uses explicit Primary IPs, or provider auto-allocation is deliberately accepted after a saved targeted plan proves no replacement.
- Talos and HCloud changes are applied node-by-node with health gates; broad `tofu apply` is not used for multi-node network changes.
- Cilium auto-sync cannot race the planned rollout.
- Per-node IPv6 canary validation passes before workload rollout.

## Non-Negotiable Verdict

Native zero-downpath IPv6 pod egress is not available for this cluster.

Definitions to preserve during execution:

- Zero-downpath means no datapath component restart, no pod sandbox recreation, no node disruption, and no active connection interruption. This is not feasible.
- Zero service downtime means user-facing services remain available while infrastructure changes. Individual pods, nodes, Cilium agents, and connections may restart or move. This is the target.

Hard reasons:

- Current Kubernetes Nodes have IPv4-only PodCIDRs.
- Current Cilium has `enable-ipv6: "false"` and `ipam: kubernetes`.
- Cilium Kubernetes host-scope IPAM needs Kubernetes Node PodCIDRs for every enabled address family.
- Existing pods have no global IPv6 address and no IPv6 default route.
- Existing pods must be recreated to get dual-stack pod sandbox networking.
- Cilium agent/operator config changes require a rollout.
- Hetzner Cloud control-plane IPv6 enablement is in-place from state perspective, but provider implementation powers servers off/on for `public_net` updates.

## Current Repo State

These are the files and facts this plan is based on:

- `platform/talos/patches/all-set-up-networking.yaml` is IPv4-only:

```yaml
cluster:
  network:
    podSubnets:
      - 10.244.0.0/16
    serviceSubnets:
      - 10.96.0.0/12
```

- `platform/locals.tf` has one IPv4-only `local.pod_cidr` and passes it to `pod-to-host.yaml.tftpl`.
- `platform/cluster.tf` applies the same static `all-set-up-networking.yaml` patch to control planes and metal workers.
- `platform/compute.tf` has HCloud control-plane servers with `public_net.ipv6_enabled = false`.
- `platform/terraform.auto.tfvars` has 3 control planes: `adams`, `jarkov`, `yukagir`.
- `platform/terraform.auto.tfvars` has 3 metal workers with public IPv6:

```text
yuka   2a01:4f8:211:1adb::2/64
lyuba  2a01:4f8:202:510c::2/64
dima   2a01:4f8:160:8333::2/64
```

- `platform/talos/patches/firewall/00-default-action.yaml` sets Talos host ingress default to block.
- `platform/talos/patches/firewall/kubespan-wireguard.yaml` allows UDP `51820` from `0.0.0.0/0` and `::/0`.
- `platform/talos/patches/firewall/talos-api.yaml.tftpl` allows TCP `50000` and `6443` only from `var.whitelist_admins`.
- `platform/talos/patches/firewall/pod-to-host.yaml.tftpl` allows TCP `4240`, `4244`, `9100`, `10250`, `10257`, `10259` only from `${pod_cidr}`.
- `platform/talos/patches/cp-kubespan.yaml` has endpoint filter `0.0.0.0/0` and excludes the floating IPv4.
- `platform/talos/patches/worker-kubespan.yaml` enables KubeSpan with `allowDownPeerBypass: false`.
- `manifests/applications/cilium/helm-values.yaml` has `ipam.mode: kubernetes`, `k8s.requireIPv4PodCIDR: true`, `ipv4.enabled: true`, no `ipv6.enabled`, and `mtu: 1350`.
- `manifests/applications/cilium/kustomization.yaml` renders Cilium chart `1.19.4`.

Live-cluster findings from the investigation:

- Talos context: `tootcommunity-prod`.
- Talos nodes/endpoints observed: `91.99.223.181`, `116.202.108.178`, `49.13.141.55`.
- Kubernetes nodes were Ready on v1.35.0.
- Talos version observed live: v1.13.3.
- Cilium chart observed live: v1.19.4.
- Live Cilium ConfigMap had `enable-ipv6: "false"`, `enable-ipv4: "true"`, `ipam: kubernetes`, `routing-mode: tunnel`, `tunnel-protocol: vxlan`, `kube-proxy-replacement: "true"`.
- Live node PodCIDRs were IPv4-only:

```text
tc-prod-cp-adams    10.244.12.0/24
tc-prod-cp-jarkov   10.244.11.0/24
tc-prod-cp-yukagir  10.244.9.0/24
tc-prod-wk-dima     10.244.7.0/24
tc-prod-wk-lyuba    10.244.6.0/24
tc-prod-wk-yuka     10.244.8.0/24
```

- Test pod on IPv6-capable worker `tc-prod-wk-yuka` had only IPv4 plus link-local IPv6.
- Test pod `ip -6 route get 2606:4700:4700::1111` returned network unreachable.
- Test pod `curl -6 https://ifconfig.co/ip` failed with network unreachable.

## CIDR Decision

Use these concrete candidate ULA ranges unless preflight proves overlap:

```hcl
pod_cidr_v6     = "fdf1:6270:c3dd:1000::/56"
service_cidr_v6 = "fdf1:6270:c3dd:96::/112"
```

These were derived from the SHA256 prefix of `tootcommunity-prod ipv6 pod egress 2026-06-09`:

```text
f16270c3dd1117e483b3976f4089ce011317a061dbbefd5b05c201e1c3143c6d
```

The derived ULA `/48` is:

```text
fdf1:6270:c3dd::/48
```

Execution must stop if either candidate overlaps with KubeSpan ULA, Hetzner public IPv6, routed internal ranges, or an already planned cluster range. Do not use `fdf1:6270:c3dd:10::/56`; it canonicalizes to `fdf1:6270:c3dd::/56` and overlaps the proposed Service CIDR.

## File Structure

Create:

- `platform/talos/patches/all-set-up-networking.yaml.tftpl` - renders IPv4-only or dual-stack cluster Pod/Service subnet lists.

Modify:

- `platform/variables.tf` - add optional IPv6 CIDR variables and an explicit dual-stack enable switch.
- `platform/terraform.auto.tfvars` - set candidate IPv6 Pod/Service CIDRs while keeping dual-stack disabled until the cutover task.
- `platform/locals.tf` - split v4/v6 CIDR locals, derive cluster-network CIDR lists and firewall CIDR lists.
- `platform/cluster.tf` - use the networking template, pass CIDR lists, and add exact kubelet node IP selection.
- `platform/talos/patches/firewall/pod-to-host.yaml.tftpl` - loop over IPv4 and IPv6 pod CIDRs.
- `platform/compute.tf` - enable HCloud public IPv6 on control-plane servers in the HCloud phase.
- `platform/outputs.tf` - output control-plane IPv6 values for validation.
- `manifests/applications/cilium/helm-values.yaml` - enable IPv6 only after Talos/Kubernetes Node PodCIDRs are dual-stack.
- `platform/README.md` - document the dual-stack variables and rollout warning after the implementation is proven.

Potentially create later only if preflight disproves the current KubeSpan-only underlay assumption:

- `platform/talos/patches/firewall/cilium-vxlan.yaml.tftpl` - allows UDP `8472` from exact node underlay subnets.

Do not modify in this plan:

- `manifests/applications/*` Services except for selected Services that explicitly need IPv6 ClusterIPs later.
- KubeSpan `advertiseKubernetesNetworks`. Keep it false/unset.
- Cilium routing mode. Keep VXLAN tunnel mode for this migration.

## Global Execution Rules

- Use a fresh branch: `codex/ipv6-pod-egress-dual-stack`.
- Preserve IPv4 as the first PodCIDR and first ServiceCIDR everywhere.
- Do not enable Cilium IPv6 until every node running a Cilium agent, plus every node intended to schedule pods, has both IPv4 and IPv6 `.spec.podCIDRs`.
- Do not mass-restart workloads. Roll canaries first, then namespaces/workloads deliberately.
- Do not add `::/0` to Talos API or Kubernetes API firewall access.
- Apply HCloud control-plane IPv6 one node at a time.
- Treat Cilium rollout as connection-impacting for L7/proxy/Gateway/Ingress paths.
- Use Talos `try` mode for manual firewall/network patches that could lock out host access.
- If a command uses Vault, run it through `direnv exec /Users/jorijn/Development/tc vault` followed by the actual Vault subcommand per `CLAUDE.md`.

## Part Map

Use these parts as pickup boundaries. Do not start a later part until its listed gate is satisfied.

| Part | Scope | Live cluster impact | Can do now? | Exit gate |
| --- | --- | --- | --- | --- |
| Part 0 | Preserve verdict, add design review, define execution boundaries | None | Done | Plan, raw sources, and review addendum exist |
| Part 1 | Offline repo scaffolding for optional dual-stack rendering | None if not applied | Yes, in a branch/worktree | `tofu fmt`, `tofu init -backend=false`, and `tofu validate` pass with `enable_dual_stack_cluster_network=false` |
| Part 2 | Preflight inventory and live read-only checks | Read-only API/Talos access | Yes, if credentials are fresh | State, Cilium, Service exposure, KubeSpan, CIDR overlap, and etcd snapshot captured |
| Part 3 | Stage Talos firewall and KubeSpan/VXLAN decisions | Talos host firewall changes | Not before Part 2 | Firewall rules include IPv6 Pod CIDR; KubeSpan IPv6 policy recorded |
| Part 4 | HCloud control-plane public IPv6 | One CP node may power off/on at a time | Not before Part 2 and KubeSpan decision | Every CP has IPv6 address/route; full OpenTofu plan has no drift |
| Part 5 | Kubelet node IP selection | Talos config per node | Not before Part 4 | Every Cilium-agent node has intended IPv4/IPv6 InternalIP |
| Part 6 | Talos/Kubernetes dual-stack cluster CIDRs | Control-plane/network component change | Not before Part 5 | API/controller-manager flags converge; ServiceCIDR matches; no mixed-control-plane writes |
| Part 7 | Node IPv6 PodCIDR proof or rolling re-registration | Potential node drains/reboots | Not before Part 6 | Every Cilium-agent node has IPv4 and IPv6 PodCIDRs |
| Part 8 | Cilium IPv6 rollout | Cilium DaemonSet/operator rollout | Not before Part 7 | Cilium healthy; rendered/live ConfigMap has IPv6 keys |
| Part 9 | Per-node IPv6 egress validation | Temporary DaemonSet | Not before Part 8 | Every canary pod has IPv6 route and `curl -6` succeeds |
| Part 10 | Workload and selected Service rollout | Workload restarts | Not before Part 9 | Workloads rolled intentionally; selected Services preserve IPv4 primary |

The safe part available immediately is Part 1: code-only, no-apply scaffolding. It still belongs on a branch or worktree because it touches OpenTofu/Talos files. Do not start Part 2 or later without fresh credentials and an operator window.

## Task 0: Preserve Verdict Sources

**Files:**

- Create: `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-verdict.md`
- Create: `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-operating-plan.md`
- Modify: `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.md`

- [x] **Step 1: Create source directory**

```bash
mkdir -p docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources
```

Expected: directory exists.

- [x] **Step 2: Preserve verdict source**

```bash
cp /Users/jorijn/.codex/attachments/5b2a23e7-e9ce-4d3c-8b7e-4895207394ac/pasted-text.txt docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-verdict.md
```

Expected: file exists with 338 lines.

- [x] **Step 3: Preserve canonical operating plan source**

```bash
cp /Users/jorijn/.codex/attachments/ed85c27b-51ae-4aa9-ba57-681fd6cc938f/pasted-text.txt docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-operating-plan.md
```

Expected: file exists with 797 lines.

- [x] **Step 4: Record duplicate source**

```bash
shasum docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-verdict.md docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-operating-plan.md /Users/jorijn/.codex/attachments/45f1b66b-bacc-4a82-a7f0-4d07392cff54/pasted-text.txt
```

Expected: the operating-plan file and duplicate attachment have SHA1 `9a9e2150eda899d827c4607ff9f450d9dd55382a`.

## Task 1: Preflight Inventory and Safety Snapshot

**Files:**

- Create: `/private/tmp/tc-ipv6-dualstack-preflight/*`
- Modify: none

- [ ] **Step 1: Create preflight output directory**

```bash
mkdir -p /private/tmp/tc-ipv6-dualstack-preflight
```

Expected: directory exists.

- [ ] **Step 2: Confirm local Git state before starting**

```bash
git status --short
```

Expected: only this plan and its source files are modified before implementation begins. Stop if unrelated files are dirty and need owner review.

- [ ] **Step 3: Confirm control-plane and cluster health**

```bash
talosctl health
talosctl get members -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/talos-members.before.yaml
kubectl get nodes -o wide > /private/tmp/tc-ipv6-dualstack-preflight/kubernetes-nodes.before.txt
```

Expected: Talos health succeeds; all Kubernetes nodes are Ready.

- [ ] **Step 4: Capture Talos network state**

```bash
talosctl get addresses -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/talos-addresses.before.yaml
talosctl get routes -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/talos-routes.before.yaml
talosctl get kubespanidentities -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/kubespan-identities.before.yaml
talosctl get kubespanpeerstatuses -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/kubespan-peer-statuses.before.yaml
```

Expected: files are written. Inspect for KubeSpan ULA prefixes before accepting `fdf1:6270:c3dd::/48`.

- [ ] **Step 5: Capture Kubernetes/Cilium state**

```bash
kubectl get nodes -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/nodes.before.yaml
kubectl get ciliumnodes -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/ciliumnodes.before.yaml
kubectl -n kube-system get cm cilium-config -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/cilium-config.before.yaml
kubectl get svc -A -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/services.before.yaml
kubectl get svc -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type,NODEPORTS:.spec.ports[*].nodePort,EXTERNAL:.spec.externalIPs,LB:.status.loadBalancer.ingress[*].ip,SOURCES:.spec.loadBalancerSourceRanges' > /private/tmp/tc-ipv6-dualstack-preflight/public-service-exposure.before.txt
kubectl get pods -A -o json | jq -r '.items[] | select(.spec.hostNetwork==true or ([.spec.containers[]?.ports[]? | has("hostPort")] | any)) | [.metadata.namespace,.metadata.name,.spec.nodeName,.spec.hostNetwork,([.spec.containers[]?.ports[]? | select(has("hostPort")) | .hostPort] | join(","))] | @tsv' > /private/tmp/tc-ipv6-dualstack-preflight/hostnetwork-hostport-exposure.before.tsv
```

Expected: Nodes show IPv4-only `.spec.podCIDRs`; Cilium config shows IPv6 disabled. Public Service, NodePort, LoadBalancer, `hostNetwork`, and `hostPort` exposure is captured before adding public IPv6 or enabling Cilium IPv6.

- [ ] **Step 6: Take etcd snapshot**

```bash
talosctl -n 91.99.223.181 etcd snapshot /private/tmp/tc-ipv6-dualstack-preflight/etcd-pre-dualstack.snapshot
```

Expected: snapshot file exists. If `91.99.223.181` is not reachable, use one healthy control-plane endpoint from `talosctl config info` and record the endpoint in `/private/tmp/tc-ipv6-dualstack-preflight/README.txt`.

- [ ] **Step 7: Verify candidate IPv6 CIDRs do not overlap current or planned ranges**

```bash
python3 -c 'import ipaddress; p=ipaddress.ip_network("fdf1:6270:c3dd:1000::/56", strict=False); s=ipaddress.ip_network("fdf1:6270:c3dd:96::/112", strict=False); print(p, s, p.overlaps(s)); assert not p.overlaps(s)'
kubectl get nodes -o json | jq -r '.items[] | (.spec.podCIDRs // [])[]?, (.status.addresses[]? | select(.type=="InternalIP") | .address)' > /private/tmp/tc-ipv6-dualstack-preflight/live-node-ip-ranges.txt
kubectl get servicecidr -o json | jq -r '.items[].spec.cidrs[]?' > /private/tmp/tc-ipv6-dualstack-preflight/live-servicecidrs.txt
kubectl get ipaddress -o json | jq -r '.items[].metadata.name' > /private/tmp/tc-ipv6-dualstack-preflight/live-ipaddresses.txt
talosctl get addresses -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/talos-addresses.overlap-check.yaml
talosctl get routes -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/talos-routes.overlap-check.yaml
if rg 'fdf1:6270:c3dd:1000|fdf1:6270:c3dd:96' /private/tmp/tc-ipv6-dualstack-preflight/live-node-ip-ranges.txt /private/tmp/tc-ipv6-dualstack-preflight/live-servicecidrs.txt /private/tmp/tc-ipv6-dualstack-preflight/live-ipaddresses.txt /private/tmp/tc-ipv6-dualstack-preflight/talos-addresses.overlap-check.yaml /private/tmp/tc-ipv6-dualstack-preflight/talos-routes.overlap-check.yaml; then
  echo "candidate IPv6 CIDR marker already appears in live state"
  exit 1
else
  echo "candidate IPv6 CIDR markers do not appear in live state"
fi
```

Expected: Python prints `False` for Pod/Service overlap. The final `rg` returns no matches. If there are matches, stop and choose a different ULA `/48` before editing OpenTofu.

- [ ] **Step 8: Commit preflight-only docs if desired**

```bash
git add docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.md docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-verdict.md docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.sources/chatgpt-pro-operating-plan.md
git commit -m "docs: add IPv6 pod egress migration plan"
```

Expected: commit succeeds. Skip this step if the user wants docs staged but uncommitted.

## Task 2: Add No-Op Dual-Stack Rendering Support

**Files:**

- Modify: `platform/variables.tf`
- Modify: `platform/locals.tf`
- Rename: `platform/talos/patches/all-set-up-networking.yaml` to `platform/talos/patches/all-set-up-networking.yaml.tftpl`
- Modify: `platform/cluster.tf`
- Modify: `platform/talos/patches/firewall/pod-to-host.yaml.tftpl`

- [x] **Step 1: Create implementation branch**

```bash
git checkout -b codex/ipv6-pod-egress-dual-stack
```

Expected: branch `codex/ipv6-pod-egress-dual-stack` is checked out.

- [x] **Step 2: Add optional IPv6 variables**

In `platform/variables.tf`, add this block after `variable "metal_nodes"`:

```hcl
variable "pod_cidr_v6" {
  description = "Optional IPv6 Pod CIDR for dual-stack Kubernetes networking. Keep null until the Talos/Cilium dual-stack migration starts."
  type        = string
  default     = null

  validation {
    condition     = var.pod_cidr_v6 == null || (can(cidrhost(var.pod_cidr_v6, 0)) && strcontains(var.pod_cidr_v6, ":"))
    error_message = "pod_cidr_v6 must be null or a valid IPv6 CIDR."
  }
}

variable "service_cidr_v6" {
  description = "Optional IPv6 Service CIDR for dual-stack Kubernetes networking. Keep null until the Talos/Cilium dual-stack migration starts."
  type        = string
  default     = null

  validation {
    condition     = var.service_cidr_v6 == null || (can(cidrhost(var.service_cidr_v6, 0)) && strcontains(var.service_cidr_v6, ":"))
    error_message = "service_cidr_v6 must be null or a valid IPv6 CIDR."
  }
}

variable "enable_dual_stack_cluster_network" {
  description = "When true, render IPv6 Pod and Service CIDRs into Talos cluster.network. Keep false while only staging firewall support."
  type        = bool
  default     = false
}

check "dual_stack_cluster_network_has_ipv6_cidrs" {
  assert {
    condition     = !var.enable_dual_stack_cluster_network || (var.pod_cidr_v6 != null && var.service_cidr_v6 != null)
    error_message = "pod_cidr_v6 and service_cidr_v6 must be set before enable_dual_stack_cluster_network can be true."
  }
}
```

- [x] **Step 3: Replace IPv4-only local with v4/v6 CIDR lists**

In `platform/locals.tf`, replace:

```hcl
  # Pod CIDR — must match cluster.network.podSubnets in all-set-up-networking.yaml.
  pod_cidr = "10.244.0.0/16"
```

with:

```hcl
  # IPv4 remains the primary family. Keep these values first in every rendered
  # Kubernetes/Talos subnet list.
  pod_cidr_v4     = "10.244.0.0/16"
  service_cidr_v4 = "10.96.0.0/12"

  cluster_pod_cidrs = var.enable_dual_stack_cluster_network ? [
    local.pod_cidr_v4,
    var.pod_cidr_v6,
  ] : [
    local.pod_cidr_v4,
  ]

  cluster_service_cidrs = var.enable_dual_stack_cluster_network ? [
    local.service_cidr_v4,
    var.service_cidr_v6,
  ] : [
    local.service_cidr_v4,
  ]

  # Firewall rules may be safely staged before Talos/Kubernetes dual-stack is
  # enabled, so include the IPv6 Pod CIDR as soon as it is chosen.
  firewall_pod_cidrs = compact([
    local.pod_cidr_v4,
    var.pod_cidr_v6,
  ])
```

- [x] **Step 4: Pass CIDR list to pod-to-host firewall template**

In `platform/locals.tf`, replace:

```hcl
    templatefile("${path.module}/talos/patches/firewall/pod-to-host.yaml.tftpl", {
      pod_cidr = local.pod_cidr
    }),
```

with:

```hcl
    templatefile("${path.module}/talos/patches/firewall/pod-to-host.yaml.tftpl", {
      pod_cidrs = local.firewall_pod_cidrs
    }),
```

- [x] **Step 5: Rename the static Talos networking patch**

```bash
git mv platform/talos/patches/all-set-up-networking.yaml platform/talos/patches/all-set-up-networking.yaml.tftpl
```

Expected: Git records a rename.

- [x] **Step 6: Render Talos networking from CIDR lists**

Replace the full contents of `platform/talos/patches/all-set-up-networking.yaml.tftpl` with:

```yaml
cluster:
  network:
    podSubnets:
%{ for cidr in pod_cidrs ~}
      - ${cidr}
%{ endfor ~}
    serviceSubnets:
%{ for cidr in service_cidrs ~}
      - ${cidr}
%{ endfor ~}
```

- [x] **Step 7: Use the Talos networking template for control planes**

In `platform/cluster.tf`, in `talos_machine_configuration_apply.controlplane`, replace:

```hcl
    file("${path.module}/talos/patches/all-set-up-networking.yaml"),
```

with:

```hcl
    templatefile("${path.module}/talos/patches/all-set-up-networking.yaml.tftpl", {
      pod_cidrs     = local.cluster_pod_cidrs
      service_cidrs = local.cluster_service_cidrs
    }),
```

- [x] **Step 8: Use the Talos networking template for workers**

In `platform/cluster.tf`, in `talos_machine_configuration_apply.metal_worker`, replace:

```hcl
    file("${path.module}/talos/patches/all-set-up-networking.yaml"),
```

with:

```hcl
    templatefile("${path.module}/talos/patches/all-set-up-networking.yaml.tftpl", {
      pod_cidrs     = local.cluster_pod_cidrs
      service_cidrs = local.cluster_service_cidrs
    }),
```

- [x] **Step 9: Render pod-to-host firewall sources from a list**

In `platform/talos/patches/firewall/pod-to-host.yaml.tftpl`, replace:

```yaml
ingress:
  - subnet: ${pod_cidr}
```

with:

```yaml
ingress:
%{ for cidr in pod_cidrs ~}
  - subnet: ${cidr}
%{ endfor ~}
```

- [x] **Step 10: Format and validate OpenTofu**

```bash
tofu -chdir=platform fmt -recursive
TF_DATA_DIR=/private/tmp/tc-tofu-part1 tofu -chdir=platform init -backend=false -lockfile=readonly
TF_DATA_DIR=/private/tmp/tc-tofu-part1 tofu -chdir=platform validate
```

Expected: `tofu validate` reports success and `.terraform.lock.hcl` remains unchanged. If provider installation needs network, run the init command with operator approval. If provider plugin startup is blocked by the local sandbox, run validate with operator approval; this still does not apply infrastructure.

- [x] **Step 11: Verify this phase is a no-op without IPv6 values**

```bash
git diff -- platform/variables.tf platform/locals.tf platform/cluster.tf platform/talos/patches/all-set-up-networking.yaml.tftpl platform/talos/patches/firewall/pod-to-host.yaml.tftpl
```

Expected: code renders the same IPv4-only Talos cluster network while `pod_cidr_v6 = null` and `enable_dual_stack_cluster_network = false`.

- [x] **Step 12: Commit no-op rendering support**

```bash
git add platform/variables.tf platform/locals.tf platform/cluster.tf platform/talos/patches/all-set-up-networking.yaml.tftpl platform/talos/patches/firewall/pod-to-host.yaml.tftpl
git commit -m "infra: prepare dual-stack Talos network rendering"
```

Expected: commit succeeds.

## Task 3: Stage IPv6 CIDRs and Talos Pod-to-Host Firewall

**Files:**

- Modify: `platform/terraform.auto.tfvars`
- Modify: rendered Talos machine configurations through OpenTofu apply

- [ ] **Step 1: Set candidate IPv6 CIDRs while keeping dual-stack disabled**

In `platform/terraform.auto.tfvars`, add this block under the cluster settings:

```hcl
pod_cidr_v6     = "fdf1:6270:c3dd:1000::/56"
service_cidr_v6 = "fdf1:6270:c3dd:96::/112"

# Keep false until the Talos/Kubernetes dual-stack cutover task.
enable_dual_stack_cluster_network = false
```

Expected: only firewall templates can render the new IPv6 Pod CIDR in this phase; Talos `cluster.network` remains IPv4-only.

- [ ] **Step 2: Format OpenTofu**

```bash
tofu -chdir=platform fmt -recursive
```

Expected: no formatting diff remains.

- [ ] **Step 3: Plan the firewall staging change**

```bash
tofu -chdir=platform plan
```

Expected:

- `pod-to-host-tcp` rendered ingress includes both `10.244.0.0/16` and `fdf1:6270:c3dd:1000::/56`.
- `cluster.network.podSubnets` still contains only `10.244.0.0/16`.
- `cluster.network.serviceSubnets` still contains only `10.96.0.0/12`.
- No Cilium changes are included.
- No HCloud server public-net changes are included.

- [ ] **Step 4: Apply firewall staging one node at a time**

```bash
tofu -chdir=platform plan -target='talos_machine_configuration_apply.controlplane["adams"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/firewall-adams.plan
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/firewall-adams.plan
talosctl health
tofu -chdir=platform state show 'talos_machine_configuration_apply.controlplane["adams"]' | rg 'apply_mode|resolved_apply_mode'

tofu -chdir=platform plan -target='talos_machine_configuration_apply.controlplane["jarkov"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/firewall-jarkov.plan
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/firewall-jarkov.plan
talosctl health
tofu -chdir=platform state show 'talos_machine_configuration_apply.controlplane["jarkov"]' | rg 'apply_mode|resolved_apply_mode'

tofu -chdir=platform plan -target='talos_machine_configuration_apply.controlplane["yukagir"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/firewall-yukagir.plan
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/firewall-yukagir.plan
talosctl health
tofu -chdir=platform state show 'talos_machine_configuration_apply.controlplane["yukagir"]' | rg 'apply_mode|resolved_apply_mode'

tofu -chdir=platform plan -target='talos_machine_configuration_apply.metal_worker["dima"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/firewall-dima.plan
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/firewall-dima.plan
talosctl health
tofu -chdir=platform state show 'talos_machine_configuration_apply.metal_worker["dima"]' | rg 'apply_mode|resolved_apply_mode'

tofu -chdir=platform plan -target='talos_machine_configuration_apply.metal_worker["lyuba"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/firewall-lyuba.plan
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/firewall-lyuba.plan
talosctl health
tofu -chdir=platform state show 'talos_machine_configuration_apply.metal_worker["lyuba"]' | rg 'apply_mode|resolved_apply_mode'

tofu -chdir=platform plan -target='talos_machine_configuration_apply.metal_worker["yuka"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/firewall-yuka.plan
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/firewall-yuka.plan
talosctl health
tofu -chdir=platform state show 'talos_machine_configuration_apply.metal_worker["yuka"]' | rg 'apply_mode|resolved_apply_mode'
```

Expected: Talos machine configuration apply resources update staged/applied firewall config without enabling dual-stack PodCIDRs. If `resolved_apply_mode` reports staged config that requires a reboot, stop and decide whether to reboot that node before continuing.

- [ ] **Step 5: Inspect Talos rendered firewall state**

```bash
talosctl get nftableschain -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/nftables.after-firewall-stage.yaml
rg 'fdf1:6270:c3dd:1000::/56|10250|9100|4240|4244|10257|10259' /private/tmp/tc-ipv6-dualstack-preflight/nftables.after-firewall-stage.yaml
```

Expected: the IPv6 Pod CIDR appears in host ingress rules for the pod-to-host ports.

- [ ] **Step 6: Commit firewall staging**

```bash
git add platform/terraform.auto.tfvars
git commit -m "infra: stage IPv6 pod CIDR firewall rules"
```

Expected: commit succeeds after apply and validation.

## Task 4: Decide Whether Cilium VXLAN Needs a Talos Firewall Rule

**Files:**

- Modify: none if KubeSpan-only underlay is confirmed
- Potentially create: `platform/talos/patches/firewall/cilium-vxlan.yaml.tftpl`
- Potentially modify: `platform/locals.tf`

- [ ] **Step 1: Confirm current KubeSpan and Cilium underlay behavior**

```bash
talosctl get kubespanpeerstatuses -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/kubespan-peer-statuses.vxlan-check.yaml
kubectl -n kube-system get cm cilium-config -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/cilium-config.vxlan-check.yaml
kubectl -n kube-system get cm cilium-config -o yaml | rg 'underlay-protocol|routing-mode|tunnel-protocol|tunnel-port'
talosctl get routes -o wide > /private/tmp/tc-ipv6-dualstack-preflight/routes.vxlan-check.txt
rg 'routing-mode: tunnel|tunnel-protocol: vxlan|underlay-protocol|kubespan|endpoint|address' /private/tmp/tc-ipv6-dualstack-preflight
```

Expected: Cilium remains VXLAN tunnel mode; the underlay protocol decision is visible; KubeSpan peer paths are visible. If this does not prove VXLAN only arrives on the `kubespan` interface, capture traffic before deciding:

```bash
talosctl -n 136.243.1.98 pcap -i kubespan --duration=30s
talosctl -n 136.243.1.98 pcap -i any --filter 'udp port 8472' --duration=30s
```

- [ ] **Step 2: Keep no VXLAN firewall rule if KubeSpan-only underlay is confirmed**

Record this in the implementation notes:

```text
Cilium VXLAN UDP 8472 is not opened on public/private non-KubeSpan interfaces because cluster design forces cross-node peer traffic through KubeSpan and Talos always allows the kubespan interface. This matches platform/locals.tf comments and allowDownPeerBypass=false.
```

Expected: no file change.

- [ ] **Step 3: If KubeSpan-only underlay is disproven, create a narrow VXLAN rule**

Only perform this step if Step 2 is false. Create `platform/talos/patches/firewall/cilium-vxlan.yaml.tftpl` with exact node source CIDRs collected from preflight:

```yaml
---
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: cilium-vxlan
portSelector:
  ports:
    - 8472
  protocol: udp
ingress:
%{ for cidr in cilium_vxlan_source_cidrs ~}
  - subnet: ${cidr}
%{ endfor ~}
```

Then add it to `local.firewall_patches_all` in `platform/locals.tf` after `kubespan-wireguard.yaml` with exact node IP sources only:

```hcl
    templatefile("${path.module}/talos/patches/firewall/cilium-vxlan.yaml.tftpl", {
      cilium_vxlan_source_cidrs = concat(
        [for name, srv in hcloud_server.controlplane : "${srv.ipv4_address}/32"],
        [for name, ip in hcloud_primary_ip.controlplane_ipv6 : "${ip.ip_address}/128"],
        [for name, node in var.metal_nodes : "${regex("^([^/]+)", node.public_ipv4_address)[0]}/32"],
        [for name, node in var.metal_nodes : "${regex("^([^/]+)", node.public_ipv6_address)[0]}/128"],
      )
    }),
```

Expected: only exact node underlay IPs are allowed. Do not allow whole public IPv4 subnets or IPv6 `/64`s for unauthenticated VXLAN.

- [ ] **Step 4: Validate firewall decision**

```bash
tofu -chdir=platform fmt -recursive
tofu -chdir=platform validate
```

Expected: success.

- [ ] **Step 5: Commit VXLAN firewall decision**

```bash
git add platform/locals.tf platform/talos/patches/firewall/cilium-vxlan.yaml.tftpl
git commit -m "infra: document Cilium VXLAN firewall stance"
```

Expected: commit succeeds if files changed.

If Step 2 confirmed no VXLAN firewall rule is needed, do not run the `git add` command above. Instead, record this exact line in the execution notes:

```text
Cilium VXLAN firewall rule: none, because KubeSpan-only underlay was confirmed.
```

## Task 4A: Decide KubeSpan IPv6 Exposure Before Control-Plane Public IPv6

**Files:**

- Potentially modify: `platform/talos/patches/firewall/kubespan-wireguard.yaml`
- Potentially modify: `platform/talos/patches/cp-kubespan.yaml`
- Potentially create: role-specific KubeSpan firewall patches if control planes and workers need different IPv6 exposure

- [ ] **Step 1: Inspect current KubeSpan endpoint and firewall state**

```bash
talosctl get kubespanendpoints -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/kubespan-endpoints.before-hcloud-ipv6.yaml
talosctl get kubespanpeerspecs -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/kubespan-peer-specs.before-hcloud-ipv6.yaml
talosctl get kubespanpeerstatuses -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/kubespan-peer-statuses.before-hcloud-ipv6.yaml
talosctl get nftableschain -o yaml | rg '51820|::/0'
```

Expected: current KubeSpan endpoints and UDP 51820 host firewall exposure are recorded.

- [ ] **Step 2: Choose control-plane KubeSpan IPv6 policy**

Record exactly one of these decisions in the execution notes:

```text
KubeSpan IPv6 policy: control planes intentionally accept UDP 51820 on public IPv6 and advertise IPv6 endpoints.
```

```text
KubeSpan IPv6 policy: control planes keep KubeSpan IPv4-only; UDP 51820 over IPv6 is removed or role-split for control planes.
```

Expected: the firewall and `cp-kubespan.yaml` endpoint filters match the decision before HCloud control-plane public IPv6 is enabled.

## Task 5: Enable HCloud Public IPv6 on Control Planes One Node at a Time

**Files:**

- Modify: `platform/compute.tf`
- Modify: `platform/outputs.tf`
- Potentially modify: `platform/cluster.tf`
- Potentially create: `platform/talos/patches/cp-hcloud-public-ipv6.yaml.tftpl`

- [ ] **Step 1: Model explicit HCloud Primary IPv6 resources and attach them**

In `platform/compute.tf`, add explicit Primary IPv6 resources before `hcloud_server.controlplane`:

```hcl
resource "hcloud_primary_ip" "controlplane_ipv6" {
  for_each    = var.controlplane_nodes
  name        = "${var.resource_prefix}cp-${each.key}-ipv6"
  type        = "ipv6"
  location    = each.value.location
  auto_delete = false
}
```

Then replace:

```hcl
  public_net {
    ipv4_enabled = true
    ipv6_enabled = false
  }
```

with:

```hcl
  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
    ipv6         = hcloud_primary_ip.controlplane_ipv6[each.key].id
  }
```

Expected: control-plane IPv6 prefixes are modeled before attachment. If an IPv6 Primary IP already exists outside state, import it before adding a duplicate resource.

- [ ] **Step 2: Add control-plane IPv6 outputs**

In `platform/outputs.tf`, add:

```hcl
output "controlplane_ipv6_addresses" {
  description = "Map of control plane node names to their public IPv6 addresses."
  value       = { for name, ip in hcloud_primary_ip.controlplane_ipv6 : name => ip.ip_address }
}

output "controlplane_ipv6_networks" {
  description = "Map of control plane node names to their public IPv6 networks."
  value       = { for name, ip in hcloud_primary_ip.controlplane_ipv6 : name => ip.ip_network }
}
```

Expected: if provider schema lacks `ip_address` or `ip_network` on `hcloud_primary_ip`, stop and inspect the installed hcloud provider schema before continuing.

- [ ] **Step 3: Format, verify provider schema, and plan HCloud IPv6**

```bash
tofu -chdir=platform fmt -recursive
tofu -chdir=platform providers schema -json | jq '.provider_schemas["registry.opentofu.org/hetznercloud/hcloud"].resource_schemas.hcloud_primary_ip.block.attributes | with_entries(select(.key | test("ip|network|location|auto_delete")))'
tofu -chdir=platform state list | rg 'hcloud_server.controlplane|hcloud_primary_ip|hcloud_floating_ip'
tofu -chdir=platform plan
```

Expected:

- HCloud Primary IPv6 resources are created.
- HCloud control-plane servers update `public_net.ipv6_enabled` from false to true and attach the explicit Primary IPv6 resource.
- No resource replacement is planned.
- Talos cluster network remains IPv4-only because `enable_dual_stack_cluster_network = false`.

- [ ] **Step 4: Apply only `adams` HCloud public IPv6 first**

```bash
tofu -chdir=platform plan -target='hcloud_primary_ip.controlplane_ipv6["adams"]' -target='hcloud_server.controlplane["adams"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/adams-hcloud-ipv6.plan
tofu -chdir=platform show -json /private/tmp/tc-ipv6-dualstack-preflight/adams-hcloud-ipv6.plan | jq '.resource_changes[] | {address, actions: .change.actions}'
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/adams-hcloud-ipv6.plan
```

Expected: saved plan includes only `hcloud_primary_ip.controlplane_ipv6["adams"]` creation and `hcloud_server.controlplane["adams"]` update, with no replacement and no Talos apply. Provider may power off/on `tc-prod-cp-adams`. Wait for node Ready before touching another control plane.

- [ ] **Step 5: Validate `adams` after HCloud IPv6**

```bash
kubectl get nodes -o wide
talosctl health
tofu -chdir=platform output -json controlplane_ipv6_addresses > /private/tmp/tc-ipv6-dualstack-preflight/controlplane-ipv6-addresses.after-adams.json
tofu -chdir=platform output -json controlplane_ipv6_networks > /private/tmp/tc-ipv6-dualstack-preflight/controlplane-ipv6-networks.after-adams.json
```

Expected: cluster remains healthy and `adams` has an IPv6 value in OpenTofu outputs.

- [ ] **Step 6: Repeat for `jarkov`**

```bash
tofu -chdir=platform plan -target='hcloud_primary_ip.controlplane_ipv6["jarkov"]' -target='hcloud_server.controlplane["jarkov"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/jarkov-hcloud-ipv6.plan
tofu -chdir=platform show -json /private/tmp/tc-ipv6-dualstack-preflight/jarkov-hcloud-ipv6.plan | jq '.resource_changes[] | {address, actions: .change.actions}'
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/jarkov-hcloud-ipv6.plan
kubectl get nodes -o wide
talosctl health
```

Expected: cluster remains healthy.

- [ ] **Step 7: Repeat for `yukagir`**

```bash
tofu -chdir=platform plan -target='hcloud_primary_ip.controlplane_ipv6["yukagir"]' -target='hcloud_server.controlplane["yukagir"]' -out=/private/tmp/tc-ipv6-dualstack-preflight/yukagir-hcloud-ipv6.plan
tofu -chdir=platform show -json /private/tmp/tc-ipv6-dualstack-preflight/yukagir-hcloud-ipv6.plan | jq '.resource_changes[] | {address, actions: .change.actions}'
tofu -chdir=platform apply /private/tmp/tc-ipv6-dualstack-preflight/yukagir-hcloud-ipv6.plan
kubectl get nodes -o wide
talosctl health
```

Expected: cluster remains healthy.

- [ ] **Step 8: Verify Talos sees control-plane IPv6**

```bash
talosctl get addresses -o wide > /private/tmp/tc-ipv6-dualstack-preflight/talos-addresses.after-hcloud-ipv6.txt
talosctl get routes -o wide > /private/tmp/tc-ipv6-dualstack-preflight/talos-routes.after-hcloud-ipv6.txt
talosctl get links -o wide > /private/tmp/tc-ipv6-dualstack-preflight/talos-links.after-hcloud-ipv6.txt
rg 'inet6|::/0|2a01:' /private/tmp/tc-ipv6-dualstack-preflight/talos-addresses.after-hcloud-ipv6.txt /private/tmp/tc-ipv6-dualstack-preflight/talos-routes.after-hcloud-ipv6.txt
tofu -chdir=platform plan
```

Expected: each control-plane node has global IPv6 and an IPv6 default route. The final full plan shows no leftover HCloud drift. If IPv6 addresses/routes are missing, perform Step 9 before proceeding.

- [ ] **Step 9: Add static HCloud IPv6 Talos config only if Step 8 fails**

Create `platform/talos/patches/cp-hcloud-public-ipv6.yaml.tftpl`:

```yaml
machine:
  network:
    interfaces:
      - interface: enp1s0
        addresses:
          - ${public_ipv6_address}/64
        routes:
          - network: "::/0"
            gateway: fe80::1
```

Before making this authoritative in OpenTofu, canary it on one control-plane node with Talos `try` mode:

```bash
CP_IPV4="$(tofu -chdir=platform output -json controlplane_ips | jq -r '.adams')"
talosctl -n "$CP_IPV4" patch machineconfig --mode=try --timeout=5m --patch @/private/tmp/cp-hcloud-public-ipv6.adams.yaml
talosctl -n "$CP_IPV4" get addresses -o wide
talosctl -n "$CP_IPV4" get routes -o wide
```

Only after the `try` patch succeeds, add this patch to `talos_machine_configuration_apply.controlplane` in `platform/cluster.tf` after `cp-hcloud-vip-address.yaml`:

```hcl
    templatefile("${path.module}/talos/patches/cp-hcloud-public-ipv6.yaml.tftpl", {
      public_ipv6_address = hcloud_primary_ip.controlplane_ipv6[each.key].ip_address
    }),
```

Then apply control planes one at a time and re-run Step 8.

- [ ] **Step 10: Commit HCloud IPv6 support**

```bash
git add platform/compute.tf platform/outputs.tf platform/cluster.tf platform/talos/patches/cp-hcloud-public-ipv6.yaml.tftpl
git commit -m "infra: enable control-plane public IPv6"
```

Expected: commit succeeds. If `cp-hcloud-public-ipv6.yaml.tftpl` was not needed, omit it from `git add`.

## Task 6: Add Exact Kubelet Node IP Selection

**Files:**

- Modify: `platform/cluster.tf`

- [ ] **Step 1: Add control-plane kubelet node IP selection**

In `platform/cluster.tf`, in `talos_machine_configuration_apply.controlplane.config_patches`, add this `yamlencode` block after the `HostnameConfig` block:

```hcl
    yamlencode({
      machine = {
        kubelet = {
          nodeIP = {
            validSubnets = compact([
              "${hcloud_server.controlplane[each.key].ipv4_address}/32",
              length(trimspace(try(hcloud_primary_ip.controlplane_ipv6[each.key].ip_address, ""))) > 0 ? "${hcloud_primary_ip.controlplane_ipv6[each.key].ip_address}/128" : null,
            ])
          }
        }
      }
    }),
```

Expected: kubelet selects the exact HCloud public IPv4 and IPv6 addresses, not KubeSpan ULA or the floating IP.

- [ ] **Step 2: Add metal-worker kubelet node IP selection**

In `platform/cluster.tf`, in `talos_machine_configuration_apply.metal_worker.config_patches`, add this `yamlencode` block after the `HostnameConfig` block:

```hcl
    yamlencode({
      machine = {
        kubelet = {
          nodeIP = {
            validSubnets = [
              "${regex("^([^/]+)", each.value.public_ipv4_address)[0]}/32",
              "${regex("^([^/]+)", each.value.public_ipv6_address)[0]}/128",
            ]
          }
        }
      }
    }),
```

Expected: kubelet selects each worker's exact public IPv4 and IPv6 addresses.

- [ ] **Step 3: Format and validate**

```bash
tofu -chdir=platform fmt -recursive
tofu -chdir=platform validate
```

Expected: success.

- [ ] **Step 4: Plan node IP selection**

```bash
tofu -chdir=platform plan
```

Expected: Talos machine configuration patches change kubelet node IP selection. Cluster Pod/Service CIDRs are still IPv4-only.

- [ ] **Step 5: Apply node IP selection one node at a time**

```bash
for target in \
  'talos_machine_configuration_apply.controlplane["adams"]' \
  'talos_machine_configuration_apply.controlplane["jarkov"]' \
  'talos_machine_configuration_apply.controlplane["yukagir"]' \
  'talos_machine_configuration_apply.metal_worker["dima"]' \
  'talos_machine_configuration_apply.metal_worker["lyuba"]' \
  'talos_machine_configuration_apply.metal_worker["yuka"]'
do
  safe_name="$(printf '%s' "$target" | tr -c '[:alnum:]' '-')"
  tofu -chdir=platform plan -target="$target" -out="/private/tmp/tc-ipv6-dualstack-preflight/nodeip-${safe_name}.plan"
  tofu -chdir=platform apply "/private/tmp/tc-ipv6-dualstack-preflight/nodeip-${safe_name}.plan"
  kubectl get nodes -o wide
  talosctl health
  tofu -chdir=platform state show "$target" | rg 'apply_mode|resolved_apply_mode'
done
```

Expected: nodes stay Ready and show the intended InternalIP families after kubelet reconciliation. If `resolved_apply_mode` reports staged config that requires a reboot, stop and decide whether to reboot that node before continuing.

- [ ] **Step 6: Commit node IP selection**

```bash
git add platform/cluster.tf
git commit -m "infra: pin Talos kubelet node IP selection"
```

Expected: commit succeeds.

## Task 7: Enable Talos/Kubernetes Dual-Stack Cluster CIDRs

**Files:**

- Modify: `platform/terraform.auto.tfvars`
- Modify: rendered Talos machine configurations through OpenTofu apply

- [ ] **Step 1: Turn on dual-stack Talos cluster network rendering**

In `platform/terraform.auto.tfvars`, change:

```hcl
enable_dual_stack_cluster_network = false
```

to:

```hcl
enable_dual_stack_cluster_network = true
```

Expected: the networking template now renders IPv4 first and IPv6 second.

- [ ] **Step 2: Plan Talos dual-stack cluster-network changes**

```bash
tofu -chdir=platform plan
```

Expected:

- `cluster.network.podSubnets` renders `10.244.0.0/16` then `fdf1:6270:c3dd:1000::/56`.
- `cluster.network.serviceSubnets` renders `10.96.0.0/12` then `fdf1:6270:c3dd:96::/112`.
- Cilium Helm values are not changed in this task.

- [ ] **Step 3: Apply Talos dual-stack cluster-network changes one node at a time**

```bash
for target in \
  'talos_machine_configuration_apply.controlplane["adams"]' \
  'talos_machine_configuration_apply.controlplane["jarkov"]' \
  'talos_machine_configuration_apply.controlplane["yukagir"]' \
  'talos_machine_configuration_apply.metal_worker["dima"]' \
  'talos_machine_configuration_apply.metal_worker["lyuba"]' \
  'talos_machine_configuration_apply.metal_worker["yuka"]'
do
  safe_name="$(printf '%s' "$target" | tr -c '[:alnum:]' '-')"
  tofu -chdir=platform plan -target="$target" -out="/private/tmp/tc-ipv6-dualstack-preflight/dualstack-${safe_name}.plan"
  tofu -chdir=platform apply "/private/tmp/tc-ipv6-dualstack-preflight/dualstack-${safe_name}.plan"
  kubectl get nodes -o wide
  talosctl health
  tofu -chdir=platform state show "$target" | rg 'apply_mode|resolved_apply_mode'
done
```

Expected: Talos applies Kubernetes cluster network changes. Control-plane components may roll; wait for health after every node. If `resolved_apply_mode` reports staged config that requires a reboot, stop and decide whether to reboot that node before continuing.

- [ ] **Step 4: Validate ServiceCIDR and Node PodCIDRs**

```bash
kubectl get servicecidr -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/servicecidr.after-talos-dualstack.yaml
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.podCIDRs}{"\n"}{end}' > /private/tmp/tc-ipv6-dualstack-preflight/node-podcidrs.after-talos-dualstack.txt
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .status.addresses[*]}{.type}={.address}{" "}{end}{"\n"}{end}' > /private/tmp/tc-ipv6-dualstack-preflight/node-addresses.after-talos-dualstack.txt
cat /private/tmp/tc-ipv6-dualstack-preflight/node-podcidrs.after-talos-dualstack.txt
cat /private/tmp/tc-ipv6-dualstack-preflight/node-addresses.after-talos-dualstack.txt
```

Expected: every node running a Cilium agent, plus every node intended to schedule pods, has one IPv4 PodCIDR and one IPv6 PodCIDR. Every node running a Cilium agent, plus every node intended to schedule pods, has IPv4 and IPv6 InternalIP.

- [ ] **Step 5: Stop if any node lacks IPv6 PodCIDR**

```bash
rg 'fdf1:6270:c3dd:1000' /private/tmp/tc-ipv6-dualstack-preflight/node-podcidrs.after-talos-dualstack.txt
```

Expected: matches for every node. If any node is missing an IPv6 PodCIDR, do not enable Cilium IPv6.

## Task 7A: Prove Node IPv6 PodCIDR Backfill or Re-Register Nodes

**Files:**

- Modify: live Kubernetes Nodes only if re-registration is required
- Modify: no repo files

- [ ] **Step 1: Compare Cilium-agent node set to dual PodCIDR node set**

```bash
kubectl -n kube-system get pods -l k8s-app=cilium -o wide
kubectl get nodes -o json | jq -r '.items[] | [.metadata.name, (.metadata.uid // ""), (.spec.podCIDRs // [] | join(",")), ([.status.addresses[]? | select(.type=="InternalIP") | .address] | join(","))] | @tsv'
```

Expected: every node with a Cilium agent has two PodCIDRs and both IPv4 and IPv6 InternalIP values. If this is true for all Cilium-agent nodes, record that Kubernetes v1.35/Talos backfilled existing Nodes and proceed to Task 8.

- [ ] **Step 2: Stop if existing Nodes did not receive IPv6 PodCIDRs**

If any Cilium-agent node still has only an IPv4 PodCIDR, do not enable Cilium IPv6. Record this exact execution note:

```text
Existing Node IPv6 PodCIDR backfill failed; Cilium IPv6 is blocked until nodes are re-registered or replaced one at a time.
```

- [ ] **Step 3: Re-register a non-control-plane canary node if backfill failed**

Use this only if Step 2 failed and after confirming workload capacity and PodDisruptionBudgets:

```bash
kubectl cordon tc-prod-wk-yuka
kubectl drain tc-prod-wk-yuka --ignore-daemonsets --delete-emptydir-data
kubectl delete node tc-prod-wk-yuka
talosctl -n 136.243.1.98 reboot
kubectl wait --for=condition=Ready node/tc-prod-wk-yuka --timeout=10m
kubectl get node tc-prod-wk-yuka -o jsonpath='{.metadata.uid}{" "}{.spec.podCIDRs}{"\n"}'
kubectl uncordon tc-prod-wk-yuka
```

Expected: the re-registered node has a new UID and both IPv4 and IPv6 PodCIDRs. If it does not, stop the migration and investigate Kubernetes controller-manager CIDR flags before touching Cilium.

- [ ] **Step 4: Define the full rolling re-registration path if the canary succeeds**

Repeat the Step 3 pattern one node at a time for `tc-prod-wk-lyuba`, `tc-prod-wk-dima`, and then control-plane nodes only after etcd quorum and API access are explicitly protected. Do not re-register more than one node at a time.

- [ ] **Step 5: Commit Talos dual-stack CIDR enablement only after the backfill/re-registration gate**

```bash
git add platform/terraform.auto.tfvars
git commit -m "infra: enable Talos dual-stack cluster CIDRs"
```

Expected: commit succeeds after live validation proves every Cilium-agent node has dual PodCIDRs.

## Task 8: Enable Cilium IPv6

**Files:**

- Modify: `manifests/applications/cilium/helm-values.yaml`

- [ ] **Step 1: Verify Cilium/Kubernetes support and suspend auto-sync risk**

```bash
kubectl -n argocd get app cilium -o jsonpath='{.spec.syncPolicy.automated.enabled}{"\n"}'
kubectl -n kube-system get pods -l k8s-app=cilium -o jsonpath='{.items[0].spec.containers[0].image}{"\n"}'
kubectl version -o yaml
```

Expected: decide whether Cilium 1.19.4 on Kubernetes 1.35 is accepted for this migration or whether Cilium must be upgraded first. If ArgoCD automated sync is enabled, suspend Cilium auto-sync or keep the Cilium values commit off `main` until every Task 7A gate passes and the operator is ready to roll Cilium.

- [ ] **Step 2: Update Cilium Helm values**

In `manifests/applications/cilium/helm-values.yaml`, update the relevant sections to include:

```yaml
ipam:
  mode: kubernetes

kubeProxyReplacement: true

k8s:
  requireIPv4PodCIDR: true
  requireIPv6PodCIDR: true

routingMode: tunnel
tunnelProtocol: vxlan
underlayProtocol: ipv4

ipv4:
  enabled: true

ipv6:
  enabled: true

enableIPv6Masquerade: true

rollOutCiliumPods: true

mtu: 1350
```

Preserve existing `hubble`, `hostFirewall`, `securityContext`, `operator`, `cgroup`, `k8sServiceHost`, `k8sServicePort`, and `policyAuditMode` sections.

- [ ] **Step 3: Render Cilium manifests locally**

```bash
kustomize build --enable-helm --load-restrictor=LoadRestrictionsNone manifests/applications/cilium > /private/tmp/tc-ipv6-dualstack-preflight/cilium-rendered-dualstack.yaml
rg 'enable-ipv6: "true"|enable-ipv4: "true"|k8s-require-ipv6-pod-cidr: "true"|routing-mode: tunnel|tunnel-protocol: vxlan|underlay-protocol: ipv4|enable-ipv6-masquerade: "true"' /private/tmp/tc-ipv6-dualstack-preflight/cilium-rendered-dualstack.yaml
```

Expected: rendered manifests include IPv6 enabled and Kubernetes IPAM requirements for IPv4 and IPv6.

- [ ] **Step 4: Commit Cilium values before applying through GitOps**

```bash
git add manifests/applications/cilium/helm-values.yaml
git commit -m "infra: enable Cilium IPv6 dual-stack"
```

Expected: commit succeeds.

- [ ] **Step 5: Sync Cilium through ArgoCD or apply the rendered manifests**

Preferred GitOps path:

```bash
argocd app sync cilium
```

Fallback direct path if ArgoCD is unavailable and the operator approves:

```bash
kubectl apply -f /private/tmp/tc-ipv6-dualstack-preflight/cilium-rendered-dualstack.yaml
```

Expected: Cilium DaemonSet and operator roll.

- [ ] **Step 6: Monitor Cilium rollout**

```bash
kubectl -n kube-system rollout status ds/cilium
kubectl -n kube-system rollout status deploy/cilium-operator
kubectl -n kube-system get pods -l k8s-app=cilium -o wide
kubectl -n kube-system get cm cilium-config -o yaml > /private/tmp/tc-ipv6-dualstack-preflight/cilium-config.after-ipv6.yaml
rg 'enable-ipv6: "true"|enable-ipv4: "true"|k8s-require-ipv6-pod-cidr' /private/tmp/tc-ipv6-dualstack-preflight/cilium-config.after-ipv6.yaml
cilium status --wait
cilium hubble status
kubectl -n kube-system exec ds/cilium -- cilium-health status --probe
```

Expected: Cilium rolls successfully and the live config has IPv6 enabled.

## Task 9: Validate Fresh Dual-Stack Pod IPv6 Egress Per Node

**Files:**

- Create: `/private/tmp/tc-ipv6-dualstack-preflight/ipv6-egress-canary-daemonset.yaml`
- Modify: live cluster canary DaemonSet only

- [ ] **Step 1: Create per-node canary manifest**

Create `/private/tmp/tc-ipv6-dualstack-preflight/ipv6-egress-canary-daemonset.yaml`:

```yaml
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: ipv6-egress-canary
  namespace: default
spec:
  selector:
    matchLabels:
      app: ipv6-egress-canary
  template:
    metadata:
      labels:
        app: ipv6-egress-canary
    spec:
      tolerations:
        - operator: Exists
      containers:
        - name: shell
          image: nicolaka/netshoot:latest
          command:
            - sleep
            - "3600"
```

- [ ] **Step 2: Apply per-node canary**

```bash
kubectl apply -f /private/tmp/tc-ipv6-dualstack-preflight/ipv6-egress-canary-daemonset.yaml
kubectl rollout status ds/ipv6-egress-canary --timeout=120s
kubectl get pods -l app=ipv6-egress-canary -o wide
```

Expected: one canary pod is Ready on every node that runs Cilium unless explicitly excluded.

- [ ] **Step 3: Validate pod has both IP families**

```bash
for pod in $(kubectl get pods -l app=ipv6-egress-canary -o name); do
  echo "$pod"
  kubectl get "$pod" -o jsonpath='{.spec.nodeName}{" "}{.status.podIPs}{"\n"}'
  kubectl exec "$pod" -- ip addr
  kubectl exec "$pod" -- ip -6 route
done
```

Expected: every canary pod has IPv4 and IPv6 in `status.podIPs`; every canary pod has an IPv6 route.

- [ ] **Step 4: Validate IPv6 Internet egress and PMTU per node**

```bash
for pod in $(kubectl get pods -l app=ipv6-egress-canary -o name); do
  echo "$pod"
  kubectl exec "$pod" -- ip -6 route get 2606:4700:4700::1111
  kubectl exec "$pod" -- curl -6 https://ifconfig.co/ip
  kubectl exec "$pod" -- ping -6 -c 3 -M do -s 1232 2606:4700:4700::1111
done
```

Expected: route lookup succeeds, `curl -6` returns an IPv6 address, and PMTU ping succeeds for every canary pod. With ULA PodCIDR and Cilium IPv6 masquerade, the external source should match the scheduled node's public IPv6.

- [ ] **Step 5: Validate IPv6 pod-to-host firewall paths**

Run these only against host services expected to answer from pods:

```bash
for pod in $(kubectl get pods -l app=ipv6-egress-canary -o name); do
  NODE_NAME="$(kubectl get "$pod" -o jsonpath='{.spec.nodeName}')"
  NODE_IPV6="$(kubectl get node "$NODE_NAME" -o jsonpath='{range .status.addresses[?(@.type=="InternalIP")]}{.address}{"\n"}{end}' | rg ':')"
  echo "$pod $NODE_NAME $NODE_IPV6"
  kubectl exec "$pod" -- nc -vz "$NODE_IPV6" 10250
  kubectl exec "$pod" -- nc -vz "$NODE_IPV6" 9100
  kubectl exec "$pod" -- nc -vz "$NODE_IPV6" 4240
done
```

Expected: results match existing IPv4 access expectations for kubelet, node-exporter, and cilium-health. If a port is supposed to reject TLS or auth after TCP connect, a TCP connect still proves the Talos firewall path.

- [ ] **Step 6: Delete canary after validation**

```bash
kubectl delete ds ipv6-egress-canary
```

Expected: DaemonSet and canary pods are deleted.

## Task 10: Roll Workloads Gradually

**Files:**

- Modify: live workload pods through rolling restarts
- Modify: no repo files unless a workload needs manifest changes

- [ ] **Step 1: List single-replica workloads before restarting anything**

```bash
kubectl get deploy,statefulset -A -o custom-columns='NS:.metadata.namespace,KIND:.kind,NAME:.metadata.name,REPLICAS:.spec.replicas'
```

Expected: single-replica workloads are identified and either deferred or accepted for interruption.

- [ ] **Step 2: Roll one low-risk stateless Deployment**

```bash
kubectl -n kube-system rollout restart deploy/cilium-operator
kubectl -n kube-system rollout status deploy/cilium-operator
```

Expected: replacement pods have both IPv4 and IPv6 in `status.podIPs`.

- [ ] **Step 3: Validate a restarted workload pod**

```bash
POD="$(kubectl -n kube-system get pod -l io.cilium/app=operator -o jsonpath='{.items[0].metadata.name}')"
kubectl -n kube-system get pod "$POD" -o jsonpath='{.status.podIPs}{"\n"}'
```

Expected: pod has both IPv4 and IPv6 addresses.

- [ ] **Step 4: Roll application workloads namespace by namespace**

Use this pattern for each Deployment that has enough replicas and a safe PDB:

```bash
kubectl -n toot-community rollout restart deploy
kubectl -n toot-community rollout status deploy
kubectl -n toot-community get pods -o wide
```

Expected: user-facing service remains available; new pods are dual-stack.

- [ ] **Step 5: Handle StatefulSets manually**

For each StatefulSet, inspect before action:

```bash
kubectl -n toot-community get statefulset -o wide
kubectl -n toot-community describe statefulset
```

Expected: operator decides app-specific sequence before restarting. Do not blindly restart all StatefulSets.

## Task 11: Convert Only Selected Services to Dual-Stack

**Files:**

- Modify: selected Service manifests only when IPv6 Service ClusterIPs are required

- [ ] **Step 1: Inventory Service IP family state**

```bash
kubectl get svc -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,FAMILIES:.spec.ipFamilies,POLICY:.spec.ipFamilyPolicy,IPS:.spec.clusterIPs'
kubectl get svc -A -o json | jq -r '.items[] | select((.spec.clusterIP // "") == "None" or (.spec.selector == null) or (.spec.type == "LoadBalancer") or (.spec.ipFamilies != null)) | [.metadata.namespace,.metadata.name,.spec.type,(.spec.clusterIP // ""),(.spec.ipFamilies // [] | join(",")),(.spec.clusterIPs // [] | join(","))] | @tsv'
```

Expected: existing Services remain IPv4-primary. Headless, selectorless, LoadBalancer, and explicitly family-pinned Services are inventoried before any selected Service conversion.

- [ ] **Step 2: Leave Services unchanged for outbound-only IPv6 egress**

Record this decision in implementation notes:

```text
Outbound IPv6 pod egress does not require dual-stack ClusterIPs. Services stay unchanged unless an inbound/service-discovery IPv6 requirement exists.
```

Expected: no repo change.

- [ ] **Step 3: For a selected Service that needs dual-stack ClusterIPs, set PreferDualStack**

Patch the owning manifest with:

```yaml
spec:
  ipFamilyPolicy: PreferDualStack
```

Expected: Kubernetes adds a secondary IPv6 ClusterIP while preserving IPv4 as primary. Do not set `ipFamilies` unless the manifest explicitly requires it; if `ipFamilies` is set, it must be `[IPv4, IPv6]`.

- [ ] **Step 4: Validate selected Service**

```bash
kubectl -n toot-community get svc -o custom-columns='NAME:.metadata.name,FAMILIES:.spec.ipFamilies,POLICY:.spec.ipFamilyPolicy,IPS:.spec.clusterIPs'
```

Expected: selected Service shows IPv4 first, IPv6 second, and `clusterIPs[0]` remains IPv4.

## Task 12: Document Final State and Rollback Windows

**Files:**

- Modify: `platform/README.md`
- Modify: this plan with checked steps and actual execution notes

- [ ] **Step 1: Add platform README warning**

In `platform/README.md`, add this section after "Networking: KubeSpan":

```markdown
## Dual-Stack Networking

The cluster is IPv4-primary dual-stack. Keep IPv4 first in Talos `podSubnets` and `serviceSubnets`; changing the primary family can break existing Service assumptions. IPv6 pod egress depends on Kubernetes Node IPv6 PodCIDRs, Cilium IPv6, and pods recreated after Cilium is dual-stack.

Do not enable Cilium IPv6 before every node running a Cilium agent, plus every node intended to schedule pods, has both IPv4 and IPv6 `.spec.podCIDRs`. Talos host ingress firewall is default-deny; keep the IPv6 Pod CIDR in the pod-to-host allow rule for kubelet, node-exporter, Cilium health, Hubble, and control-plane metrics ports.
```

- [ ] **Step 2: Record final live values in this plan**

Append an "Execution Notes" section with:

```markdown
## Execution Notes

- Actual IPv6 Pod CIDR: not executed yet
- Actual IPv6 Service CIDR: not executed yet
- HCloud control-plane IPv6 addresses: not executed yet
- Cilium rollout time: not executed yet
- Canary pod IPv6 result: not executed yet
- Workload namespaces rolled: not executed yet
- Services converted to PreferDualStack: not executed yet
- Rollback window currently available: not executed yet
```

Fill every bullet with the actual value or the word `none` after execution. Do not leave blank bullets.

- [ ] **Step 3: Document rollback window A before Cilium IPv6**

If Cilium IPv6 has not been enabled:

```text
Rollback: set enable_dual_stack_cluster_network=false, keep or remove IPv6 firewall allow rules, and apply Talos config. HCloud IPv6 can remain assigned if harmless. Disabling HCloud IPv6 again may power off/on each control-plane server.
```

- [ ] **Step 4: Document rollback window B after Cilium IPv6 but before workload rollout**

If Cilium IPv6 is enabled but workloads are not rolled:

```text
Rollback: helm/ArgoCD rollback Cilium to IPv4-only values, wait for Cilium agents/operator, then set enable_dual_stack_cluster_network=false and apply Talos config. Delete/recreate any canary dual-stack pods.
```

Before reverting Talos component flags, verify no Services have secondary IPv6 ClusterIPs and no IPv6 `IPAddress` objects remain:

```bash
kubectl get svc -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,FAMILIES:.spec.ipFamilies,IPS:.spec.clusterIPs'
kubectl get ipaddress -o yaml
```

- [ ] **Step 5: Document rollback window C after workload rollout**

If workloads have been rolled:

```text
Rollback: stop further rollouts, reverse Cilium values, recreate affected workloads, patch any dual-stack Services back to IPv4-only where needed, then reverse Talos dual-stack config. Active IPv6 connections break.
```

If any Services were converted to dual-stack, remove their secondary IPv6 family first and wait for Kubernetes `IPAddress` cleanup. If Nodes were re-registered to obtain IPv6 PodCIDRs, document the node rollback mechanism before removing dual-stack cluster CIDRs; do not assume reverting Talos config removes Node `.spec.podCIDRs`.

- [ ] **Step 6: Format docs and commit**

```bash
git add platform/README.md docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.md
git commit -m "docs: record dual-stack migration execution state"
```

Expected: commit succeeds.

## Final Go / No-Go Gates

Before Cilium IPv6:

```bash
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.podCIDRs}{"\n"}{end}'
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .status.addresses[*]}{.type}={.address}{" "}{end}{"\n"}{end}'
```

Required:

- Every node running a Cilium agent, plus every node intended to schedule pods, has IPv4 and IPv6 PodCIDRs.
- Every node running a Cilium agent, plus every node intended to schedule pods, has IPv4 and IPv6 InternalIP.
- Talos firewall includes the IPv6 Pod CIDR for pod-to-host ports.
- Cilium VXLAN underlay decision is recorded.

Before workload rollout:

```bash
kubectl -n kube-system rollout status ds/cilium
kubectl -n kube-system rollout status deploy/cilium-operator
kubectl rollout status ds/ipv6-egress-canary --timeout=120s
for pod in $(kubectl get pods -l app=ipv6-egress-canary -o name); do kubectl get "$pod" -o jsonpath='{.spec.nodeName}{" "}{.status.podIPs}{"\n"}'; kubectl exec "$pod" -- ip -6 route get 2606:4700:4700::1111; kubectl exec "$pod" -- curl -6 https://ifconfig.co/ip; done
```

Required:

- Cilium is healthy.
- Every canary DaemonSet pod has IPv4 and IPv6.
- Every canary DaemonSet pod has successful IPv6 route lookup.
- Every canary DaemonSet pod has successful `curl -6`.

## Source Links from Verdict

- Kubernetes dual-stack: https://kubernetes.io/docs/concepts/services-networking/dual-stack/
- Kubernetes cluster networking: https://kubernetes.io/docs/concepts/cluster-administration/networking/
- Kubernetes validate dual-stack: https://kubernetes.io/docs/tasks/network/validate-dual-stack/
- Kubernetes ServiceCIDR reconfiguration: https://kubernetes.io/docs/tasks/network/reconfigure-default-service-ip-ranges/
- Cilium Kubernetes host-scope IPAM: https://docs.cilium.io/en/stable/network/concepts/ipam/kubernetes/
- Cilium Helm reference: https://docs.cilium.io/en/stable/helm-reference/
- Cilium configuration: https://docs.cilium.io/en/stable/configuration/
- Cilium upgrade guide: https://docs.cilium.io/en/stable/operations/upgrade/
- Cilium routing: https://docs.cilium.io/en/stable/network/concepts/routing/
- Cilium egress gateway: https://docs.cilium.io/en/stable/network/egress-gateway/egress-gateway/
- Talos machine config reference: https://docs.siderolabs.com/talos/v1.13/reference/configuration/v1alpha1/config
- Talos configuration patching: https://docs.siderolabs.com/talos/v1.13/configure-your-talos-cluster/system-configuration/patching
- Talos edit machine configuration and try mode: https://docs.siderolabs.com/talos/v1.13/configure-your-talos-cluster/system-configuration/editing-machine-configuration
- Talos ingress firewall: https://docs.siderolabs.com/talos/v1.13/networking/ingress-firewall
- Talos KubeSpan: https://docs.siderolabs.com/talos/v1.13/networking/kubespan
- Hetzner Primary IP configuration: https://docs.hetzner.com/cloud/servers/primary-ips/primary-ip-configuration/
- hcloud provider server implementation: https://github.com/hetznercloud/terraform-provider-hcloud/blob/main/internal/server/resource.go
