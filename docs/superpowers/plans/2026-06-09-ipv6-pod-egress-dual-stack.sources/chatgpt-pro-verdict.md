## Verdict

**Native zero-downpath IPv6 pod egress: No.**

There is no official Kubernetes/Cilium/Talos path that adds **native IPv6 outbound pod egress** to this existing IPv4-only cluster while also avoiding all of the following: pod recreation, node draining/rolling, Cilium datapath component restarts, and active connection interruption.

The key distinction:

| Term                      |                                                                                                                        Meaning here |                                                Feasible? |
| ------------------------- | ----------------------------------------------------------------------------------------------------------------------------------: | -------------------------------------------------------: |
| **Zero-downpath**         |                    No datapath component restart, no pod sandbox recreation, no node disruption, no active connection interruption. |                                                   **No** |
| **Zero service downtime** | User-facing services remain available while infrastructure is changed or migrated. Individual pods/connections may restart or move. | **Yes, realistically via a parallel dual-stack cluster** |

Your current cluster is not merely “missing host IPv6”; Kubernetes classifies cluster IP families from the IPs present on **Pods, Services, and Nodes**, not from incidental interface addresses. Your live state has IPv4-only Node PodCIDRs, Cilium IPv6 disabled, and pods with no global IPv6 address or route, so it is an IPv4-only Kubernetes/Cilium datapath. Kubernetes dual-stack requires the network plugin, kube-apiserver, kubelet/cloud provider, and Nodes/Pods/Services to all carry both families and agree on the primary family. ([Kubernetes][1])

## Why in-place native zero-downpath is not available

Kubernetes dual-stack pod egress requires dual-stack Pod networking, dual-stack-capable node interfaces, and a dual-stack CNI. The official Kubernetes configuration requires dual-stack `--service-cluster-ip-range`, dual-stack `--cluster-cidr`, and for bare-metal dual-stack nodes `--node-ip=<IPv4>,<IPv6>`; it also defaults per-node CIDRs to `/24` for IPv4 and `/64` for IPv6. ([Kubernetes][2])

With Cilium `ipam: kubernetes`, Cilium allocates pod IPs from the Kubernetes Node `PodCIDR`/`podCIDRs`. Cilium explicitly waits on startup until the PodCIDR for **all enabled address families** is available on the Node object. Your Nodes currently only have IPv4 `/24` PodCIDRs, so enabling IPv6 in Cilium before Kubernetes/Talos produces IPv6 PodCIDRs risks agents waiting or becoming unready. ([Cilium Documentatie][3])

A valid dual-stack Node should show one IPv4 and one IPv6 PodCIDR, and a valid dual-stack Pod should show both addresses in `status.podIPs`. Your observed test pod has only IPv4 plus link-local IPv6, so it cannot become a native IPv6 egress pod without CNI/sandbox-level reconfiguration. Kubernetes’ validation model for dual-stack is explicit: Nodes expose both PodCIDR blocks and Pods expose both IPs in `status.podIPs`. ([Kubernetes][4])

Cilium IPv6 is currently disabled. In Cilium 1.19.4 Helm values, `ipv4.enabled` defaults true and `ipv6.enabled` defaults false; `k8s.requireIPv6PodCIDR` is the setting that makes Cilium wait for IPv6 PodCIDRs from Kubernetes. ([Cilium Documentatie][5]) Cilium also documents that many ConfigMap changes require an agent restart, and after Helm/ConfigMap changes the running agent differs from desired config until restarted. ([Cilium Documentatie][6]) Cilium’s own upgrade guidance says L3/L4 traffic is expected to have minimal/no impact, but traffic through user-space proxies such as L7 policy, Ingress, or Gateway API is disrupted during upgrade and must reconnect. ([Cilium Documentatie][7])

Service CIDR conversion is not a pure hot operation either. Kubernetes supports single-to-dual-stack ServiceCIDR conversion preserving the primary family, but official docs say it requires kube-apiserver configuration updates and modification of components including CNI/network plugin, DNS, service mesh, and kube-proxy or equivalent service implementation. Manual reconfiguration may involve restarting agent pods. ([Kubernetes][8])

So the hard blockers are:

1. **Existing pods do not already have IPv6 PodIPs or IPv6 routes.**
2. **Existing Nodes do not have IPv6 PodCIDRs.**
3. **Cilium IPv6 is disabled and needs a Cilium config/agent rollout.**
4. **Kubernetes control-plane/service CIDR config must become dual-stack.**
5. **Pods must be recreated to get dual-stack sandbox networking.**
6. **Hetzner control-plane public IPv6 enablement is not zero-node-downtime.**

For the Hetzner/OpenTofu part: the current official `hcloud` provider implementation models `public_net.ipv4_enabled` and `public_net.ipv6_enabled` as optional booleans without `ForceNew` in the shown schema, and a `public_net` change is handled by `updatePublicNet`. However, that update path explicitly powers off the server, performs the IP assignment/unassignment work, and powers it back on. So this is **in-place from Terraform state perspective**, but **not node-zero-downtime**. ([GitHub][9]) Hetzner also documents that assigning/changing a Primary IPv6 on an existing server requires basic network configuration, unlike Primary IPv6 assigned at server creation. ([Hetzner Docs][10])

## Option 1 — in-place IPv4-only to dual-stack

**Technically possible as a controlled rolling conversion, but not zero-downpath.** I would not describe this as safe unless you have spare capacity, HA control plane, HA workloads, good PDBs, and a tested rollback path.

Required changes:

### Talos cluster network

Keep IPv4 first to preserve IPv4 as the primary family.

```yaml
cluster:
  network:
    podSubnets:
      - 10.244.0.0/16
      - <ipv6-pod-cidr>       # sized for /64-per-node allocation
    serviceSubnets:
      - 10.96.0.0/12
      - <ipv6-service-cidr>
```

Talos exposes `cluster.network.podSubnets` and `cluster.network.serviceSubnets` as cluster networking fields. ([Sidero Labs][11]) Be careful with Talos patches: `cluster.network.podSubnets` and `cluster.network.serviceSubnets` are overwritten on strategic merge, not appended, so a patch must include both the existing IPv4 range and the new IPv6 range. ([Sidero Labs][12])

### Kubelet node IP selection

For workers and control-plane nodes that should be dual-stack Nodes:

```yaml
machine:
  kubelet:
    nodeIP:
      validSubnets:
        - <node-ipv4-subnet>
        - <node-ipv6-subnet>
```

Talos v1.13 documents that `machine.kubelet.nodeIP.validSubnets` should contain one IPv4 and one IPv6 subnet for dual-stack. If omitted, Talos picks node IPs based on cluster PodCIDRs, but I would set it explicitly in a mixed Hetzner Cloud + dedicated/bare-metal environment. ([Sidero Labs][11])

### Cilium Helm values

Minimal shape:

```yaml
ipv4:
  enabled: true
ipv6:
  enabled: true

ipam:
  mode: kubernetes

k8s:
  requireIPv4PodCIDR: true
  requireIPv6PodCIDR: true

routingMode: tunnel
tunnelProtocol: vxlan
kubeProxyReplacement: true

enableIPv6Masquerade: true
```

`enableIPv6Masquerade` is relevant if the IPv6 PodCIDR is ULA/private or otherwise not directly routed to the Internet; Kubernetes says off-cluster IPv6 egress from non-publicly routable IPv6 pods needs a mechanism such as IP masquerading, and Cilium’s Helm value enables masquerading of IPv6 endpoint traffic leaving the node. ([Kubernetes][2])

For GitOps/Helm rollout mechanics:

```yaml
rollOutCiliumPods: true
```

or explicitly perform:

```bash
kubectl rollout restart ds/cilium -n kube-system
kubectl rollout restart deploy/cilium-operator -n kube-system
```

Cilium’s Helm reference says `rollOutCiliumPods` automatically rolls Cilium agents when the ConfigMap changes. ([Cilium Documentatie][5])

### Hetzner Cloud / OpenTofu

For control-plane `hcloud_server` resources:

```hcl
public_net {
  ipv4_enabled = true
  ipv6_enabled = true
}
```

Do **not** assume this is downtime-free. The current provider implementation updates `public_net` in place but powers the server off and on around the change. Apply one control-plane node at a time, maintain etcd quorum, and ensure Talos network config can actually configure the assigned IPv6. ([GitHub][9])

### Rollout sequence for in-place conversion

A realistic in-place order would be:

1. Pick non-overlapping IPv6 Pod and Service CIDRs. Use a Pod CIDR large enough for Kubernetes’ `/64` per-node IPv6 allocation default.
2. Add/verify node-level IPv6 on all nodes that should schedule dual-stack pods.
3. Patch Talos control-plane machine configs with dual-stack `podSubnets`, `serviceSubnets`, and kubelet `validSubnets`. Keep IPv4 first.
4. Roll control-plane nodes one at a time and verify kube-apiserver/kube-controller-manager converge on the same dual-stack ranges.
5. Patch/roll workers.
6. Verify every dual-stack Node has both `.spec.podCIDRs` and both IPv4/IPv6 InternalIP addresses.
7. Upgrade Cilium Helm values to enable IPv6 and require IPv6 PodCIDRs.
8. Roll Cilium agents/operator.
9. Recreate workloads gradually so new pod sandboxes receive IPv4 + IPv6 `status.podIPs`.
10. Convert Services that need IPv6 service IPs by setting `ipFamilyPolicy: PreferDualStack` or `RequireDualStack`; Kubernetes allows adding/removing a secondary Service family but not changing the primary family. ([Kubernetes][2])
11. Validate from a fresh pod:

```bash
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.podCIDRs}{"\n"}{end}'
kubectl get pod <pod> -o jsonpath='{.status.podIPs}'
kubectl exec <pod> -- ip -6 route
kubectl exec <pod> -- curl -6 https://ifconfig.co/ip
```

This can be made **service-continuous** for well-replicated stateless workloads, but it is not zero-downpath. Existing pod connections die when those pods are recreated; Cilium agent restarts can disrupt L7/proxy traffic; Hetzner control-plane IPv6 enablement can power off nodes.

## Option 2 — parallel dual-stack cluster

**This is the safest zero-service-downtime path.** It is not zero-downpath for individual workloads, but it avoids invasive mutation of the existing cluster datapath.

Recommended plan:

1. Build a new Talos cluster with dual-stack from bootstrap:

   * HCloud control-plane nodes created with IPv4 + IPv6 enabled from the start.
   * Dedicated/bare-metal workers with configured public IPv6.
   * Talos `podSubnets` and `serviceSubnets` contain IPv4 first, IPv6 second.
   * Talos kubelet `nodeIP.validSubnets` contains one IPv4 and one IPv6 subnet.
   * Cilium 1.19.4 installed with `ipv6.enabled=true`, `ipam.mode=kubernetes`, `k8s.requireIPv4PodCIDR=true`, `k8s.requireIPv6PodCIDR=true`, and the same routing mode unless you intentionally redesign routing.

2. Validate dual-stack before moving workloads:

   * Nodes show one IPv4 and one IPv6 PodCIDR.
   * Nodes show IPv4 and IPv6 InternalIP.
   * Fresh pods show both IP families in `status.podIPs`.
   * Fresh pods can `curl -6` to the Internet.
   * Services that need IPv6 use `PreferDualStack` or `RequireDualStack`.

3. Deploy platform components:

   * Cilium/Hubble config.
   * Ingress/Gateway/LB stack.
   * ExternalDNS/cert-manager.
   * Storage/CSI and backup/restore tooling.
   * Observability and alerting.

4. Migrate workloads gradually:

   * Start with stateless canaries.
   * Move internal dependencies next.
   * Migrate stateful services with app-specific replication, backup/restore, or dual-write strategy.
   * Use DNS, Gateway/Ingress routing, or load balancer target weights to shift traffic in controlled increments.
   * Keep the old IPv4-only cluster serving rollback traffic until the dual-stack cluster is proven stable.

This is the only approach I would call “realistic zero-service-downtime” because rollback is a traffic shift back to the old cluster, not a reversal of Kubernetes/CNI/service-family state inside the same live datapath.

## Option 3 — workarounds

### IPv6 egress proxy

Viable for selected traffic. Deploy a proxy on an IPv6-capable node, then have IPv4-only pods reach the proxy over IPv4 Service/ClusterIP. The proxy opens outbound IPv6 connections.

Trade-offs:

* Not native pod IPv6.
* External source address is the proxy/node IPv6, not the pod IPv6.
* Usually protocol/application aware unless you build transparent interception.
* Can be rolled out with much lower risk than native dual-stack.
* Requires host firewall rules if the proxy uses `hostNetwork` or host ports.

This is the best short-term workaround for specific HTTP(S)/TCP use cases.

### `hostNetwork` workload pinned to IPv6-capable nodes

Works for selected workloads that can safely use the host network namespace. Kubernetes documents that `hostNetwork: true` uses the host network namespace and host ports must match container ports. NetworkPolicy treatment for `hostNetwork` pods is implementation-dependent, and commonly their traffic is treated as node traffic because they have the same IPs as the node. ([Kubernetes][13])

Trade-offs:

* Not native CNI pod IPv6.
* Bypasses normal pod IP identity expectations.
* Host port collisions and wider blast radius.
* Talos ingress firewall treats host-network workloads as host services, so explicit allow rules are required where inbound traffic is needed. ([Sidero Labs][14])

### Cilium egress gateway

Not a solution for IPv4-only pods reaching IPv6 destinations. Cilium egress gateway routes IPv4 and IPv6 connections originating from pods via gateway nodes and SNATs them to selected gateway-node IPs, but the pod still needs to originate the relevant IP-family connection. Enabling egress gateway also requires Helm/ConfigMap changes and rolling both Cilium agents and operator pods, so it violates zero-downpath. ([Cilium Documentatie][15])

Useful later in a dual-stack cluster if you want predictable IPv6 egress source IPs. The gateway IP must be assigned to a device on the gateway node. ([Cilium Documentatie][15])

### NAT64/DNS64

Classic DNS64/NAT64 is not the direct answer for **IPv4-only pods reaching IPv6-only destinations**; that direction needs NAT46 or an application proxy. Cilium does expose a standalone NAT46/NAT64 gateway option, disabled by default, using RFC6052-prefixed translation. That is a translation workaround, not native pod IPv6, and enabling it is still a Cilium config/datapath change. ([Cilium Documentatie][5])

## Talos ingress firewall impact

Your `NetworkDefaultActionConfig ingress: block` means host ingress is denied unless explicitly allowed. Talos documents that the ingress firewall limits host services, including Talos services and host-network workloads, and does not affect ordinary pod/service traffic. In block mode, traffic is always allowed on `lo`, `siderolink`, and `kubespan`; encapsulated CNI traffic such as Cilium VXLAN must be explicitly allowed when it arrives over normal interfaces. ([Sidero Labs][14])

### Native dual-stack firewall changes

Add the new IPv6 Pod CIDR as an allowed source to existing pod-to-host rules:

```yaml
# existing source
- subnet: 10.244.0.0/16

# add
- subnet: <ipv6-pod-cidr>
```

Apply that to the host ports you listed:

```text
4240, 4244, 9100, 10250, 10257, 10259
```

For Talos API and Kubernetes API:

```text
50000/tcp
6443/tcp
```

Add admin IPv6 CIDRs **only** if you intend to manage Talos/Kubernetes APIs over IPv6. Do not broaden to `::/0` unless public IPv6 API exposure is intentional.

For Cilium VXLAN:

```yaml
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: cilium-vxlan
portSelector:
  ports:
    - 8472
  protocol: udp
ingress:
  - subnet: <node-ipv4-cluster-subnet>
  - subnet: <node-ipv6-cluster-subnet>
```

Talos’ own example lists Cilium VXLAN as UDP `8472`, and says encapsulated traffic is blocked in `ingress: block` unless explicitly allowed. ([Sidero Labs][14]) If all Cilium encapsulation is guaranteed to arrive only over the `kubespan` interface, Talos allows that interface already; if any encapsulated traffic can arrive over public/private non-KubeSpan interfaces, add the explicit VXLAN rule.

### KubeSpan UDP 51820 over public IPv6

Your current KubeSpan rule allows UDP `51820` from both `0.0.0.0/0` and `::/0`. Once control-plane public IPv6 is enabled, the IPv6 Internet can attempt KubeSpan/WireGuard handshakes on that port. Talos documents UDP `51820` as the KubeSpan transport and recommends that at least one side of node-to-node communication can receive inbound UDP `51820`; it also warns that hostPort `51820` conflicts with KubeSpan. ([Sidero Labs][16])

Risk control:

* Keep it open only where topology requires it.
* Prefer cloud firewall/source restrictions where possible.
* Ensure no `hostNetwork`/`hostPort` workload uses UDP `51820`.
* Review KubeSpan endpoint filters so public IPv6 endpoints are advertised only intentionally.

### HostNetwork/proxy workaround firewall exposure

If an IPv6 egress proxy listens on `hostNetwork`, it is a host service. Under `ingress: block`, add a narrow `NetworkRuleConfig` for the proxy’s listen port, normally allowing only:

```yaml
ingress:
  - subnet: 10.244.0.0/16
```

Add the future IPv6 Pod CIDR only after pods are dual-stack. Do not allow `::/0` unless the proxy is intended to be reachable publicly over IPv6.

## Rollout risks and rollback constraints

| Risk                                                  | Why it matters                                                                                                     | Mitigation                                                                        |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------- |
| Cilium IPv6 enabled before IPv6 Node PodCIDRs exist   | Cilium host-scope IPAM waits for PodCIDRs for enabled address families.                                            | Make Talos/Kubernetes dual-stack Node PodCIDRs appear before rolling Cilium IPv6. |
| Talos patch removes IPv4 CIDRs                        | `podSubnets` and `serviceSubnets` are overwritten on merge.                                                        | Include both existing IPv4 and new IPv6 CIDRs in every patch.                     |
| Service primary family accidentally changes           | Kubernetes allows adding/removing secondary Service families but not changing primary family of existing Services. | Keep IPv4 CIDR first.                                                             |
| HCloud IPv6 enablement powers off control-plane nodes | Provider updates `public_net` in place but powers off/on.                                                          | One control-plane node at a time; maintain etcd quorum.                           |
| Existing pods stay IPv4-only                          | Dual-stack pods must have both IPs in `status.podIPs`; old sandboxes will not magically gain routable IPv6.        | Roll deployments/statefulsets intentionally.                                      |
| Active connections break                              | Pod recreation kills connections; Cilium L7/proxy traffic can be disrupted during agent rollout.                   | Parallel cluster or HA rolling workload migration.                                |
| Firewall blocks new IPv6 pod-to-host traffic          | Current allow rules only include `10.244.0.0/16`.                                                                  | Add IPv6 Pod CIDR to pod-to-host allow rules.                                     |
| VXLAN blocked outside KubeSpan                        | Talos block mode blocks encapsulated traffic unless allowed.                                                       | Add UDP 8472 from node IPv4/IPv6 cluster subnets where needed.                    |
| Rollback becomes stateful                             | Once Services/pods/configs are dual-stack, rollback requires Cilium/Talos config reversal and more pod rollouts.   | Prefer parallel cluster; keep old cluster as rollback target.                     |

## Recommendation

Use a **parallel Talos dual-stack cluster** and migrate traffic/workloads gradually. It is the only path that can credibly achieve **zero service downtime** while avoiding a risky in-place conversion of the existing cluster datapath.

For the existing cluster, use an **IPv6 egress proxy** as the lowest-risk interim workaround for selected outbound IPv6 needs. Native IPv6 pod egress in the existing cluster requires a real dual-stack conversion and therefore cannot be zero-downpath.

[1]: https://kubernetes.io/docs/concepts/cluster-administration/networking/ "Cluster Networking | Kubernetes"
[2]: https://kubernetes.io/docs/concepts/services-networking/dual-stack/ "IPv4/IPv6 dual-stack | Kubernetes"
[3]: https://docs.cilium.io/en/stable/network/concepts/ipam/kubernetes/ "Kubernetes Host Scope — Cilium 1.19.4 documentation"
[4]: https://kubernetes.io/docs/tasks/network/validate-dual-stack/ "Validate IPv4/IPv6 dual-stack | Kubernetes"
[5]: https://docs.cilium.io/en/stable/helm-reference/ "Helm Reference — Cilium 1.19.4 documentation"
[6]: https://docs.cilium.io/en/stable/configuration/configmap-drift-detection/ "ConfigMap drift detection — Cilium 1.19.4 documentation"
[7]: https://docs.cilium.io/en/stable/operations/upgrade/ "Upgrade Guide — Cilium 1.19.4 documentation"
[8]: https://kubernetes.io/docs/tasks/network/reconfigure-default-service-ip-ranges/ "Kubernetes Default ServiceCIDR Reconfiguration | Kubernetes"
[9]: https://github.com/hetznercloud/terraform-provider-hcloud/blob/main/internal/server/resource.go "terraform-provider-hcloud/internal/server/resource.go at main · hetznercloud/terraform-provider-hcloud · GitHub"
[10]: https://docs.hetzner.com/cloud/servers/primary-ips/primary-ip-configuration/ "Primary IP Configuration - Hetzner Docs"
[11]: https://docs.siderolabs.com/talos/v1.13/reference/configuration/v1alpha1/config "MachineConfig - Sidero Documentation"
[12]: https://docs.siderolabs.com/talos/v1.13/configure-your-talos-cluster/system-configuration/patching "Configuration Patches - Sidero Documentation"
[13]: https://kubernetes.io/docs/reference/kubernetes-api/core/pod-v1/ "Pod | Kubernetes"
[14]: https://docs.siderolabs.com/talos/v1.13/networking/ingress-firewall "Ingress Firewall - Sidero Documentation"
[15]: https://docs.cilium.io/en/stable/network/egress-gateway/egress-gateway/ "Egress Gateway — Cilium 1.19.4 documentation"
[16]: https://docs.siderolabs.com/talos/v1.13/networking/kubespan "KubeSpan - Sidero Documentation"
