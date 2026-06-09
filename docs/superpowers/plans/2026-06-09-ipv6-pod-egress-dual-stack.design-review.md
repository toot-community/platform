# IPv6 Pod Egress Dual-Stack Design Review

This file records the read-only subagent review requested on 2026-06-09. Five specialists reviewed the plan from separate lenses: Kubernetes, Hetzner/OpenTofu, Talos, Cilium, and IPv6 networking/security.

Primary plan: `docs/superpowers/plans/2026-06-09-ipv6-pod-egress-dual-stack.md`

## Agent Roster

| Lens | Agent | Result |
| --- | --- | --- |
| Kubernetes | `019eab6d-7ec4-7d33-8840-41c2a03c4639` | Critical Node PodCIDR assumption found |
| Hetzner/OpenTofu | `019eab6d-7f8f-7fd2-b5d3-b05b6f919b1e` | High HCloud/IP lifecycle and apply-safety issues found |
| Talos | `019eab6d-7feb-7972-b6b3-14ea15f04926` | High Talos apply, interface, and KubeSpan issues found |
| Cilium | `019eab6d-8048-7df2-80c0-69b000d01e7d` | High Cilium support, ArgoCD, and exposure inventory issues found |
| IPv6 networking/security | `019eab6d-80a7-71c1-b762-ddb458ca3ef2` | Critical overlapping CIDRs found |

## Critical Findings

### 1. The proposed IPv6 Pod and Service CIDRs overlap

Original plan values:

```hcl
pod_cidr_v6     = "fdf1:6270:c3dd:10::/56"
service_cidr_v6 = "fdf1:6270:c3dd:96::/112"
```

`fdf1:6270:c3dd:10::/56` canonicalizes to `fdf1:6270:c3dd::/56`, which includes `fdf1:6270:c3dd:96::/112`. Kubernetes Pod and Service CIDRs must be distinct.

Required correction:

```hcl
pod_cidr_v6     = "fdf1:6270:c3dd:1000::/56"
service_cidr_v6 = "fdf1:6270:c3dd:96::/112"
```

Required verification:

```bash
python3 -c 'import ipaddress; p=ipaddress.ip_network("fdf1:6270:c3dd:1000::/56", strict=False); s=ipaddress.ip_network("fdf1:6270:c3dd:96::/112", strict=False); print(p, s, p.overlaps(s)); assert not p.overlaps(s)'
```

### 2. Existing Nodes may not gain IPv6 PodCIDRs after cluster CIDRs change

The original Task 7 assumed existing IPv4-only Node objects would gain IPv6 `.spec.podCIDRs` after Talos/Kubernetes cluster CIDRs become dual-stack. The Kubernetes reviewer flagged this as unsafe. Node CIDR assignment is tied to Node registration and allocator behavior. If Kubernetes marks existing IPv4 CIDRs as already assigned and does not backfill IPv6 CIDRs, enabling Cilium IPv6 with Kubernetes host-scope IPAM can wedge Cilium agents waiting for IPv6 PodCIDRs.

Required correction:

- Add a gate before Cilium IPv6.
- Either prove Kubernetes v1.35/Talos backfills IPv6 PodCIDRs on existing Nodes, or add a rolling drain/delete/re-register path for every node running Cilium.
- Do not enable Cilium IPv6 until every node with a Cilium agent has IPv4 and IPv6 PodCIDRs.

Required verification:

```bash
kubectl -n kube-system get pods -l k8s-app=cilium -o wide
kubectl get nodes -o json | jq -r '.items[] | [.metadata.name, (.metadata.uid // ""), (.spec.podCIDRs // [] | join(",")), ([.status.addresses[]? | select(.type=="InternalIP") | .address] | join(","))] | @tsv'
```

## High Findings

### HCloud/OpenTofu

- Model control-plane IPv6 using explicit `hcloud_primary_ip` resources instead of provider auto-allocation.
- Plan and apply one control-plane node at a time with saved targeted plans. Verify the plan includes exactly one `hcloud_server.controlplane["name"]` update, no replacement, and no Talos apply.
- Add HCloud/OpenTofu state preflight for existing primary IPs and import any externally existing IPv6 Primary IP before modeling it.
- Add a full `tofu -chdir=platform plan` after all targeted HCloud applies to prove no leftover drift.
- State explicitly that the API endpoint remains IPv4-only because `network.tf` only models an IPv4 floating IP.
- Use a non-empty check before appending `/128` to control-plane IPv6 values in kubelet `validSubnets`.

### Talos

- Replace broad `tofu apply` instructions for Talos apply resources with node-by-node targeted saved plans or `-parallelism=1` and health gates.
- After every Talos apply, inspect `resolved_apply_mode`; `staged_if_needing_reboot` can stage config instead of applying it live.
- Do not use `interface: eth0` for HCloud control-plane static IPv6 fallback. This repo uses `enp1s0`/`enp7s0` in `cp-hcloud-vip-address.yaml`.
- Apply risky HCloud static IPv6 network config first with `talosctl patch machineconfig --mode=try --timeout=5m`.
- Replace `rg`-only VXLAN/KubeSpan checks with route and packet-capture evidence.
- Decide KubeSpan IPv6 exposure before enabling public IPv6 on control planes. Current firewall opens UDP 51820 to `::/0`, while CP endpoint filters only advertise IPv4.

### Cilium

- Cilium 1.19.4 docs guarantee/e2e-test Kubernetes 1.31-1.34, not Kubernetes 1.35. Add a go/no-go gate to upgrade Cilium or explicitly accept the unsupported/untested combination.
- Cilium ArgoCD Application has automated sync enabled. A commit to `main` can roll Cilium before the planned maintenance step. Suspend auto-sync or keep the change off `main` until final gates pass.
- Inventory NodePort, LoadBalancer, externalIPs, loadBalancerSourceRanges, `hostNetwork`, and `hostPort` exposure before adding public IPv6 and before Cilium IPv6.
- Include `underlayProtocol` in the VXLAN decision. Set `underlayProtocol: ipv4` if IPv4 KubeSpan underlay is intended.
- Validate rendered Cilium ConfigMap keys, not Helm values names.
- Use a DaemonSet or one pod per node for IPv6 canary validation.
- Use a network toolbox image, not `curlimages/curl`, because the plan uses `ip`, `nc`, `curl`, and `ping`.

### Kubernetes

- Verify kube-apiserver and kube-controller-manager flag convergence across all control planes before and after dual-stack:
  - kube-apiserver `--service-cluster-ip-range`
  - kube-controller-manager `--cluster-cidr`
  - kube-controller-manager `--service-cluster-ip-range`
  - kube-controller-manager `--node-cidr-mask-size-ipv4`
  - kube-controller-manager `--node-cidr-mask-size-ipv6`
- Freeze Service creation/update while control planes are mixed.
- Rollback windows must account for API objects carrying dual-stack state, including Services, ServiceCIDRs, IPAddress objects, and Node PodCIDRs.
- Replace "schedulable nodes" with "every node with a Cilium agent, unless explicitly excluded."
- For selected Service conversion, prefer only `ipFamilyPolicy: PreferDualStack`; if `ipFamilies` is set, require `[IPv4, IPv6]` and validate `clusterIPs[0]` remains IPv4.

### IPv6 Networking/Security

- Optional VXLAN firewall rule must allow exact node source IPs only, not whole worker public IPv4 subnets or IPv6 `/64`s.
- Verify IPv6 masquerade source per node class. ULA pod egress should appear externally as the scheduled node's public IPv6.
- Add numeric CIDR overlap checks rather than string grep.
- Add pre-Task-5 and pre-Task-8 public listener inventory gates.

## Required Plan Edits Before Execution

The main plan must be treated as blocked until these are true:

- The candidate IPv6 CIDRs are corrected and numeric overlap checks pass.
- Task 7 has a Node PodCIDR backfill or node re-registration subtask before Cilium IPv6.
- HCloud control-plane IPv6 uses explicit Primary IPs or a consciously accepted auto-allocation exception.
- All broad Talos/OpenTofu applies that affect multiple nodes are replaced with node-by-node applies and health gates.
- HCloud static IPv6 fallback uses the actual HCloud interface and Talos `try` mode.
- Cilium auto-sync race is addressed.
- Per-node Cilium/IPv6 validation replaces the single-pod canary.
