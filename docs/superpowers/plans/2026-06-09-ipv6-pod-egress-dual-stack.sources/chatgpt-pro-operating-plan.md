## Operating target

Take option 1 as a **controlled in-place dual-stack migration**.

This plan does **not** provide zero-downpath. It aims for **zero service downtime** by preserving IPv4 as the primary family, rolling infra changes in phases, and recreating workloads gradually. Native IPv6 pod egress requires Kubernetes dual-stack PodCIDRs, dual-stack node addresses, dual-stack Cilium, and new pod sandboxes with IPv6 addresses; existing IPv4-only pods will not magically gain IPv6. Kubernetes dual-stack requires dual-stack `service-cluster-ip-range`, dual-stack `cluster-cidr`, dual-stack-capable node interfaces, CNI support, and usually explicit kubelet `--node-ip=<IPv4>,<IPv6>` on bare-metal-like setups. ([Kubernetes][1])

Recommended defaults for your cluster:

| Area               | Recommendation                                                                                                     |
| ------------------ | ------------------------------------------------------------------------------------------------------------------ |
| Primary IP family  | Keep **IPv4 first** everywhere.                                                                                    |
| Pod IPv6 CIDR      | Use a non-overlapping IPv6 ULA prefix unless you have a routed public IPv6 pod prefix.                             |
| IPv6 egress source | Use Cilium IPv6 masquerade initially. Pods get native IPv6, but external source becomes node IPv6.                 |
| Cilium mode        | Keep `routingMode=tunnel`, `tunnelProtocol=vxlan` for this migration. Do not combine with a routing-mode redesign. |
| KubeSpan           | Keep `advertiseKubernetesNetworks=false`; inventory endpoint use before changing IPv6 endpoint filters.            |
| Talos firewall     | Stage IPv6 allow rules before enabling dual-stack Cilium.                                                          |
| Workloads          | Roll workloads gradually after Cilium is dual-stack.                                                               |

---

## Phase 0 — Preconditions and freeze

Do this before touching OpenTofu state.

1. Confirm HA/control-plane safety:

   * At least 3 control-plane nodes.
   * etcd healthy.
   * API reachable through more than one control-plane node.
   * No single-replica critical workloads unless downtime is accepted.

Talos’ own disaster recovery docs assume etcd quorum matters; a 3-node control plane tolerates one failed member, but losing more than one etcd member can break service. ([Sidero Documentation][2])

2. Capture current state:

```bash
talosctl health
talosctl get members
talosctl get kubespanidentities -o yaml
talosctl get kubespanpeerstatuses -o yaml
talosctl get addresses -o wide
talosctl get routes -o wide

kubectl get nodes -o wide
kubectl get nodes -o yaml > nodes.before.yaml
kubectl get ciliumnodes -A -o yaml > ciliumnodes.before.yaml
kubectl -n kube-system get cm cilium-config -o yaml > cilium-config.before.yaml
helm -n kube-system get values cilium > cilium-values.before.yaml
kubectl get svc -A -o yaml > services.before.yaml
```

3. Take an etcd snapshot:

```bash
talosctl -n <control-plane-node> etcd snapshot /tmp/etcd-pre-dualstack.snapshot
```

4. Freeze unrelated cluster changes until the Cilium dual-stack rollout is complete.

---

## Phase 1 — Choose IPv6 CIDRs

Keep your existing IPv4 ranges:

```hcl
pod_cidr_v4     = "10.244.0.0/16"
service_cidr_v4 = "10.96.0.0/12"
```

Add new IPv6 ranges:

```hcl
pod_cidr_v6     = "<ula-or-routed-ipv6-pod-cidr>"
service_cidr_v6 = "<ula-ipv6-service-cidr>"
```

Use something larger than a single `/64` for the Pod CIDR. Kubernetes defaults to `/64` per-node IPv6 PodCIDRs, so a cluster-wide `/64` would effectively give you only one node-sized allocation unless you change node CIDR mask settings. ([Kubernetes][1])

Recommended shape:

```text
IPv6 Pod CIDR:     fdxx:xxxx:xxxx:10::/56
IPv6 Service CIDR: fdxx:xxxx:xxxx:96::/112
```

Hard requirements:

* Do not overlap with:

  * Hetzner public IPv6 node prefixes.
  * KubeSpan ULA prefixes.
  * Existing routed internal prefixes.
  * Future routed pod/service ranges.
* Keep IPv4 first in both pod and service subnet lists.
* For public Internet IPv6 egress from ULA pods, keep Cilium IPv6 masquerading enabled. Kubernetes explicitly notes that non-public IPv6 pod addresses need a mechanism such as masquerading/proxying for off-cluster public Internet access. ([Kubernetes][1])

Important distinction:

| Design                               |      Pod has IPv6? | External source address       |
| ------------------------------------ | -----------------: | ----------------------------- |
| ULA PodCIDR + Cilium IPv6 masquerade |                Yes | Node public IPv6              |
| Routed public PodCIDR                |                Yes | Pod IPv6, if routed correctly |
| IPv6 proxy workaround                | No native pod IPv6 | Proxy/node IPv6               |

For this migration, I recommend **ULA PodCIDR + IPv6 masquerade** first. Routed public pod IPv6 can be a later redesign.

---

## Phase 2 — Split the OpenTofu work into separate applies

Do **not** apply Talos dual-stack, HCloud public IPv6, firewall, and Cilium IPv6 in one run.

Use separate PRs/applies:

1. **PR 1:** CIDR variables, Talos firewall/KubeSpan-safe prep, no Cilium IPv6 yet.
2. **PR 2:** Hetzner Cloud control-plane public IPv6, one control-plane node at a time.
3. **PR 3:** Talos Kubernetes dual-stack pod/service subnet config and kubelet node IP selection.
4. **PR 4:** Cilium IPv6 enablement.
5. **PR 5+:** Workload rollouts and Service dual-stack changes.

This sequencing matters because Cilium Kubernetes host-scope IPAM waits for PodCIDRs for all enabled address families. If Cilium IPv6 is enabled before Nodes have IPv6 PodCIDRs, Cilium agents can become unready or stuck waiting. ([Cilium Docs][3])

---

## Phase 3 — OpenTofu model changes

### Locals / variables

Use explicit v4/v6 locals instead of a single `pod_cidr`.

```hcl
locals {
  pod_cidr_v4     = "10.244.0.0/16"
  service_cidr_v4 = "10.96.0.0/12"

  pod_cidr_v6     = var.pod_cidr_v6
  service_cidr_v6 = var.service_cidr_v6

  pod_subnets = [
    local.pod_cidr_v4,
    local.pod_cidr_v6,
  ]

  service_subnets = [
    local.service_cidr_v4,
    local.service_cidr_v6,
  ]
}
```

### Talos cluster network patch

Talos exposes `cluster.network.podSubnets` and `cluster.network.serviceSubnets`; both need the IPv4 and IPv6 ranges. ([Sidero Documentation][4])

```yaml
cluster:
  network:
    podSubnets:
      - 10.244.0.0/16
      - ${pod_cidr_v6}
    serviceSubnets:
      - 10.96.0.0/12
      - ${service_cidr_v6}
```

Be careful: Talos strategic merge patches **overwrite** `cluster.network.podSubnets` and `cluster.network.serviceSubnets`; they are not appended. Every patch must include both IPv4 and IPv6 entries. ([Sidero Documentation][5])

### Kubelet node IP selection

Add explicit dual-stack node IP subnet selection.

```yaml
machine:
  kubelet:
    nodeIP:
      validSubnets:
        - <node-ipv4-subnet-or-subnets>
        - <node-ipv6-subnet-or-subnets>
        # Optional but recommended if kubelet might otherwise pick KubeSpan ULA:
        - "!<kubespan-ula-prefix>"
```

Talos documents `machine.kubelet.nodeIP.validSubnets` and notes that dual-stack should have one IPv4 and one IPv6 subnet. If omitted, Talos derives node IP selection from cluster PodCIDRs, which is too implicit for your mixed Hetzner Cloud + dedicated worker setup. ([Sidero Documentation][6])

Use precise node IPv6 subnets. Do not include the IPv6 PodCIDR or ServiceCIDR here.

---

## Phase 4 — Hetzner Cloud control-plane IPv6

Your HCloud control-plane nodes currently have:

```hcl
public_net {
  ipv4_enabled = true
  ipv6_enabled = false
}
```

Target:

```hcl
public_net {
  ipv4_enabled = true
  ipv6_enabled = true
}
```

But do this **one control-plane node at a time**.

The current official `hcloud` provider source models `public_net.ipv6_enabled` inside `public_net`, and changes to `public_net` call `updatePublicNet`; that path powers the server off, performs IP assignment/unassignment, and powers it back on. So this is likely not Terraform replacement, but it is node downtime. ([GitHub][7])

Recommended implementation:

```hcl
resource "hcloud_primary_ip" "cp_ipv6" {
  for_each      = var.control_planes
  name          = "${each.key}-ipv6"
  type          = "ipv6"
  assignee_type = "server"
  auto_delete   = false
  datacenter    = each.value.datacenter
}

resource "hcloud_server" "control_plane" {
  # ...

  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
    ipv6         = hcloud_primary_ip.cp_ipv6[each.key].id
  }
}
```

Using explicit `hcloud_primary_ip` is better than provider auto-allocation because you know the IPv6 prefix before final assignment and can configure Talos deterministically.

Hetzner documents that Primary IPv6 assigned at server creation is configured automatically, but assigning or changing a Primary IPv6 on an existing server requires basic network configuration. ([Hetzner Docs][8])

If Talos does not automatically configure the new HCloud IPv6, add per-node static Talos network config. Shape:

```yaml
machine:
  network:
    interfaces:
      - interface: <interface-name>
        addresses:
          - <control-plane-ipv6-address>/64
        routes:
          - network: "::/0"
            gateway: fe80::1
```

Talos supports static addresses and routes through network config, and Hetzner’s documented IPv6 default gateway is `fe80::1`. ([Sidero Documentation][9])

Validation per control-plane node:

```bash
talosctl -n <cp> get addresses -o wide | grep -E 'inet6|<ipv6-prefix>'
talosctl -n <cp> get routes -o wide | grep '::/0'
talosctl -n <cp> get members
talosctl -n <cp> get kubespanpeerstatuses -o wide
kubectl get nodes -o wide
```

Stop after each node and verify etcd/control-plane health before moving to the next.

---

## Phase 5 — KubeSpan policy

Keep KubeSpan enabled, but avoid changing its routing behavior during the dual-stack cutover.

Recommended:

```yaml
machine:
  network:
    kubespan:
      enabled: true
      advertiseKubernetesNetworks: false
```

Talos documents that default Cilium config works with KubeSpan out of the box unless you switch Cilium to native routing; native routing needs additional Cilium settings. Since your Cilium is VXLAN tunnel mode, keep that unchanged for this migration. ([Sidero Documentation][10])

KubeSpan uses UDP `51820`. Talos recommends that at least one side of node-to-node communication can receive inbound UDP `51820`, and warns that hostPort `51820` conflicts with KubeSpan. ([Sidero Documentation][10])

Before enabling public IPv6 on control-plane nodes, inspect whether peers already use IPv6 endpoints:

```bash
talosctl get kubespanpeerstatuses -o yaml | grep -E 'endpoint|address|::'
```

Decision:

| Current KubeSpan state                | Recommendation                                                                                                     |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| Peers already use IPv6 endpoints      | Keep IPv6 endpoint advertisement/firewall open, but accept that public IPv6 expands UDP 51820 exposure.            |
| Peers use only IPv4/private endpoints | Consider filtering KubeSpan endpoint advertisement to known-good IPv4/private ranges before adding CP public IPv6. |
| Mixed or unclear                      | Do not change endpoint filters in the same apply as public IPv6. First enable/verify IPv6, then tighten later.     |

Do **not** set `advertiseKubernetesNetworks=true` unless you intentionally redesign pod routing. That setting is for advertising Kubernetes Pod/Service networks over KubeSpan and is not needed for Cilium VXLAN tunnel mode. ([Sidero Documentation][10])

---

## Phase 6 — Talos ingress firewall changes

Because your Talos default ingress action is `block`, stage firewall rules before enabling Cilium IPv6.

Talos ingress firewall limits host services, including Talos services, kubelet, and `hostNetwork` workloads. It does not govern ordinary pod-to-pod/service traffic. In block mode, traffic is always allowed on `lo`, `siderolink`, and `kubespan`; encapsulated CNI traffic arriving on normal interfaces, such as Cilium VXLAN, must be explicitly allowed. ([Sidero Documentation][11])

### 6.1 Pod-to-host allow rules

Current source:

```yaml
- subnet: 10.244.0.0/16
```

Add:

```yaml
- subnet: ${pod_cidr_v6}
```

For these TCP host ports:

```text
4240, 4244, 9100, 10250, 10257, 10259
```

Example Talos rule shape:

```yaml
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: pod-to-host-observability-and-kubernetes
portSelector:
  ports:
    - 4240
    - 4244
    - 9100
    - 10250
    - 10257
    - 10259
  protocol: tcp
ingress:
  - subnet: 10.244.0.0/16
  - subnet: ${pod_cidr_v6}
```

### 6.2 Talos/Kubernetes API allow rules

Keep:

```text
50000/tcp
6443/tcp
```

allowed only from `whitelist_admins`.

Add admin IPv6 CIDRs only when you intend to manage Talos/Kubernetes APIs over IPv6:

```yaml
ingress:
  - subnet: <admin-ipv4-cidr>
  - subnet: <admin-ipv6-cidr>
```

Do not add `::/0` for API access.

### 6.3 KubeSpan UDP 51820

Current:

```yaml
51820/udp:
  - 0.0.0.0/0
  - ::/0
```

This is functional, but after HCloud control-plane public IPv6 is enabled, the control-plane nodes will be reachable on UDP `51820` over public IPv6 too. That is expected for KubeSpan/WireGuard, but it expands exposure. ([Sidero Documentation][10])

Recommended:

* Keep it open during migration unless you have confirmed KubeSpan does not need public IPv6 endpoints.
* Tighten later with KubeSpan endpoint filters and/or external Hetzner firewall rules.
* Ensure no workload uses `hostNetwork`/`hostPort` UDP `51820`.

### 6.4 Cilium VXLAN UDP 8472

Your Cilium tunnel protocol is VXLAN. Cilium’s default VXLAN tunnel port is UDP `8472`. ([Cilium Docs][12])

If encapsulated traffic can arrive over non-KubeSpan interfaces, add:

```yaml
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: cilium-vxlan
portSelector:
  ports:
    - 8472
  protocol: udp
ingress:
  - subnet: <node-ipv4-subnet-or-subnets>
  - subnet: <node-ipv6-subnet-or-subnets>
```

If all Cilium encapsulation is guaranteed to traverse only the `kubespan` interface, Talos allows that interface already. I would still add a narrow node-subnet VXLAN rule during migration unless you are certain Cilium never uses public/private non-KubeSpan underlay paths.

Apply firewall/network changes with Talos `try` mode first. Talos documents `try` mode as applying config and reverting automatically unless confirmed, which is appropriate for firewall changes with lockout risk. ([Sidero Documentation][13])

---

## Phase 7 — Apply Talos dual-stack Kubernetes config

Apply the Talos cluster network changes to control-plane nodes first, then workers.

Target:

```yaml
cluster:
  network:
    podSubnets:
      - 10.244.0.0/16
      - ${pod_cidr_v6}
    serviceSubnets:
      - 10.96.0.0/12
      - ${service_cidr_v6}

machine:
  kubelet:
    nodeIP:
      validSubnets:
        - <node-ipv4-subnet-or-subnets>
        - <node-ipv6-subnet-or-subnets>
        - "!<kubespan-ula-prefix>"
```

Kubernetes Service IP families come from the kube-apiserver `--service-cluster-ip-range`; all kube-apiservers must use the same values matching the `ServiceCIDR` object. Kubernetes documents single-to-dual-stack ServiceCIDR conversion as requiring kube-apiserver config updates plus network component updates such as CNI, DNS, service mesh, and kube-proxy or equivalent service implementation. ([Kubernetes][14])

Execution order:

1. Apply to one control-plane node.
2. Verify API/etcd health.
3. Apply to the next control-plane node.
4. Repeat until all control-plane nodes converge.
5. Apply to workers in batches.

Validation:

```bash
kubectl get servicecidr kubernetes -o yaml

kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.podCIDRs}{"\n"}{end}'

kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .status.addresses[*]}{.type}={.address}{" "}{end}{"\n"}{end}'
```

Expected before Cilium IPv6:

```text
node-a ["10.244.x.0/24","<ipv6-node-podcidr>/64"]
```

Each dual-stack Node should have one IPv4 and one IPv6 PodCIDR, and one IPv4 and one IPv6 InternalIP. ([Kubernetes][15])

Do not proceed to Cilium until every schedulable node has both PodCIDRs.

---

## Phase 8 — Enable IPv6 in Cilium

Only after Phase 7 validation passes.

Target Cilium Helm values:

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

rollOutCiliumPods: true
```

Cilium defaults are currently IPv4 enabled and IPv6 disabled; `k8s.requireIPv6PodCIDR` makes Cilium require IPv6 PodCIDRs, and Cilium Kubernetes host-scope IPAM allocates pod IPs from Kubernetes Node PodCIDRs. ([Cilium Docs][12])

`enableIPv6Masquerade` enables masquerading of IPv6 endpoint traffic leaving the node, which is what you want for ULA pod IPv6 egress through node public IPv6. ([Cilium Docs][12])

Use a full values file, not a minimal patch with accidental defaults.

```bash
helm upgrade cilium cilium/cilium \
  --namespace kube-system \
  --version 1.19.4 \
  -f cilium-values-dualstack.yaml
```

With `rollOutCiliumPods=true`, Cilium rolls agent pods automatically when the ConfigMap changes. Cilium documents that many ConfigMap changes require agent restarts; the live agent config otherwise differs from the desired ConfigMap. ([Cilium Docs][16])

Monitor:

```bash
kubectl -n kube-system rollout status ds/cilium
kubectl -n kube-system rollout status deploy/cilium-operator

kubectl -n kube-system exec ds/cilium -- cilium status
kubectl get ciliumnodes -o yaml | grep -E 'ipv6|IPv6|cidr|address' -i
```

Expected impact:

* L3/L4 traffic should generally keep working during a controlled Cilium rollout.
* L7/proxy traffic, Cilium Ingress, Gateway API, or L7 policy traffic can be disrupted and reconnect during Cilium agent restarts. ([Cilium Docs][17])

---

## Phase 9 — Validate fresh dual-stack pods

Create a canary pod after Cilium is rolled out.

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: ipv6-egress-canary
spec:
  restartPolicy: Never
  containers:
    - name: shell
      image: curlimages/curl:latest
      command: ["sleep", "3600"]
```

Validate:

```bash
kubectl get pod ipv6-egress-canary -o jsonpath='{.status.podIPs}{"\n"}'

kubectl exec ipv6-egress-canary -- ip addr
kubectl exec ipv6-egress-canary -- ip -6 route
kubectl exec ipv6-egress-canary -- ip -6 route get 2606:4700:4700::1111
kubectl exec ipv6-egress-canary -- curl -6 https://ifconfig.co/ip
```

Expected:

* `status.podIPs` contains IPv4 and IPv6.
* Pod has an IPv6 default route.
* `curl -6` succeeds.
* Source IP observed externally is likely the node IPv6 if using IPv6 masquerade.

Kubernetes’ validation docs expect dual-stack Pods to show both IP families in `status.podIPs`. ([Kubernetes][15])

Also validate pod-to-host firewall paths from a fresh dual-stack pod:

```bash
kubectl exec ipv6-egress-canary -- nc -vz <node-ipv6> 10250
kubectl exec ipv6-egress-canary -- nc -vz <node-ipv6> 9100
kubectl exec ipv6-egress-canary -- nc -vz <node-ipv6> 4240
```

Use the actual access expectations for those ports; the point is to confirm the Talos firewall permits the new IPv6 PodCIDR sources.

---

## Phase 10 — Gradual workload rollout

Existing pods remain IPv4-only until recreated. Roll workloads gradually.

Recommended order:

1. Low-risk stateless workloads.
2. Internal services with replicas.
3. Edge/ingress workloads.
4. Stateful workloads with app-specific migration steps.
5. Singletons last.

Examples:

```bash
kubectl -n <ns> rollout restart deploy/<name>
kubectl -n <ns> rollout status deploy/<name>
```

For StatefulSets, use workload-specific sequencing. Do not blindly restart all StatefulSets.

After each rollout:

```bash
kubectl -n <ns> get pods -o wide
kubectl -n <ns> get pod <pod> -o jsonpath='{.status.podIPs}{"\n"}'
kubectl -n <ns> exec <pod> -- curl -6 https://ifconfig.co/ip
```

---

## Phase 11 — Services

Do not mass-change Services unless you need IPv6 Service IPs. For outbound pod egress, pods having IPv6 is enough.

For Services that should become dual-stack:

```yaml
spec:
  ipFamilyPolicy: PreferDualStack
```

or, for strict dual-stack requirement:

```yaml
spec:
  ipFamilyPolicy: RequireDualStack
```

Kubernetes allows adding or removing a secondary Service IP family, but the primary Service IP family is immutable. Keeping IPv4 first preserves existing IPv4-primary behavior. ([Kubernetes][1])

Validation:

```bash
kubectl get svc -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,FAMILIES:.spec.ipFamilies,POLICY:.spec.ipFamilyPolicy,IPS:.spec.clusterIPs'
```

---

## Rollback plan

### Rollback window A — before Cilium IPv6

Rollback is still manageable.

Actions:

1. Revert Talos `podSubnets` / `serviceSubnets` to IPv4-only.
2. Revert kubelet `validSubnets` if needed.
3. Leave firewall IPv6 allow rules in place or remove them later.
4. Leave HCloud IPv6 assigned if harmless, or disable it later one control-plane node at a time.

Caveat: disabling HCloud public IPv6 again will also use the provider public-net update path and can power off/on the server. ([GitHub][7])

### Rollback window B — after Cilium IPv6, before workload rollout

Actions:

```yaml
ipv6:
  enabled: false

k8s:
  requireIPv6PodCIDR: false
```

Then roll Cilium agents back.

```bash
helm rollback cilium <previous-revision> -n kube-system
kubectl -n kube-system rollout status ds/cilium
```

Then revert Talos dual-stack config if needed.

Impact:

* Cilium agents restart again.
* New canary dual-stack pods should be deleted/recreated.
* Existing long-lived connections may be interrupted if they traverse restarted datapath/proxy components.

### Rollback window C — after workload rollout

This is harder.

Actions:

1. Stop rolling more workloads.
2. Roll affected workloads back or recreate them after reverting Cilium/Talos.
3. Patch dual-stack Services back to IPv4-only where needed.
4. Disable Cilium IPv6.
5. Revert Talos dual-stack config.

Constraints:

* Active IPv6 connections will break.
* Dual-stack pods must be recreated.
* Services with dual-stack secondary IPs must be handled before removing IPv6 ServiceCIDR assumptions.
* This is no longer a simple infra rollback.

---

## Main risks and controls

| Risk                                                        | Control                                                                                                 |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| Cilium enabled for IPv6 before Nodes have IPv6 PodCIDRs     | Gate Cilium rollout on `.spec.podCIDRs` showing both families on every schedulable node.                |
| Talos patch accidentally removes IPv4 CIDRs                 | Always render full `podSubnets` and `serviceSubnets`; Talos overwrites those lists on merge.            |
| HCloud control-plane node powers off during IPv6 assignment | One control-plane node per apply; verify etcd/API health after each.                                    |
| Kubelet picks KubeSpan ULA as node IPv6                     | Use precise `machine.kubelet.nodeIP.validSubnets`; exclude KubeSpan ULA if needed.                      |
| ULA pods cannot reach public IPv6 Internet                  | Keep `enableIPv6Masquerade=true`.                                                                       |
| Talos firewall blocks IPv6 pod-to-host traffic              | Add `${pod_cidr_v6}` to existing pod-to-host allow rules before Cilium rollout.                         |
| Cilium VXLAN blocked outside KubeSpan                       | Add UDP `8472` allow rule from node IPv4/IPv6 subnets if VXLAN can arrive over non-KubeSpan interfaces. |
| KubeSpan public IPv6 exposure increases                     | Inventory endpoints, keep UDP `51820` intentional, tighten with endpoint filters/cloud firewall later.  |
| L7 traffic disruption during Cilium restart                 | Roll during a maintenance window for L7/Ingress/Gateway traffic; expect reconnects.                     |
| Existing pods remain IPv4-only                              | Roll workloads intentionally after Cilium is dual-stack.                                                |

---

## Go / no-go checkpoints

Proceed to Cilium IPv6 only when all are true:

```bash
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.podCIDRs}{"\n"}{end}'
```

Every schedulable node has:

```text
["10.244.x.0/24","<ipv6-node-podcidr>/64"]
```

And:

```bash
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .status.addresses[*]}{.type}={.address}{" "}{end}{"\n"}{end}'
```

Every schedulable node has IPv4 and IPv6 `InternalIP`.

Proceed to workload rollout only when:

```bash
kubectl -n kube-system rollout status ds/cilium
kubectl -n kube-system rollout status deploy/cilium-operator
kubectl get ciliumnodes -o yaml | grep -i ipv6
```

And a fresh canary pod passes:

```bash
kubectl get pod ipv6-egress-canary -o jsonpath='{.status.podIPs}{"\n"}'
kubectl exec ipv6-egress-canary -- ip -6 route get 2606:4700:4700::1111
kubectl exec ipv6-egress-canary -- curl -6 https://ifconfig.co/ip
```

---

## Recommended final rollout order

1. Choose IPv6 Pod/Service CIDRs and confirm no overlap with KubeSpan ULA.
2. Add OpenTofu variables/locals for v4+v6 subnet lists.
3. Stage Talos firewall IPv6 pod-to-host rules.
4. Add/verify Cilium VXLAN UDP `8472` firewall rule if non-KubeSpan underlay is possible.
5. Inventory KubeSpan endpoints; do not change KubeSpan routing behavior yet.
6. Enable HCloud public IPv6 on control-plane nodes one at a time.
7. Add/verify Talos host IPv6 config on control-plane nodes.
8. Apply Talos dual-stack `podSubnets`, `serviceSubnets`, and kubelet `validSubnets`.
9. Wait until all Nodes show IPv4+IPv6 PodCIDRs and InternalIPs.
10. Enable Cilium IPv6 with Kubernetes IPAM and IPv6 masquerade.
11. Validate fresh canary pod IPv6 egress.
12. Roll workloads gradually.
13. Convert selected Services to `PreferDualStack` only where IPv6 Service IPs are needed.
14. Tighten KubeSpan IPv6 endpoint/firewall exposure after the cluster is stable.

[1]: https://kubernetes.io/docs/concepts/services-networking/dual-stack/ "IPv4/IPv6 dual-stack | Kubernetes"
[2]: https://docs.siderolabs.com/talos/v1.13/build-and-extend-talos/cluster-operations-and-maintenance/disaster-recovery?utm_source=chatgpt.com "Disaster Recovery - Sidero Documentation"
[3]: https://docs.cilium.io/en/stable/network/concepts/ipam/kubernetes/ "Kubernetes Host Scope — Cilium 1.19.4 documentation"
[4]: https://docs.siderolabs.com/talos/v1.13/reference/configuration/v1alpha1/config "MachineConfig - Sidero Documentation"
[5]: https://docs.siderolabs.com/talos/v1.13/configure-your-talos-cluster/system-configuration/patching "Configuration Patches - Sidero Documentation"
[6]: https://docs.siderolabs.com/talos/v1.13/reference/configuration/v1alpha1/config?utm_source=chatgpt.com "MachineConfig - Sidero Documentation"
[7]: https://github.com/hetznercloud/terraform-provider-hcloud/blob/main/internal/server/resource.go "terraform-provider-hcloud/internal/server/resource.go at main · hetznercloud/terraform-provider-hcloud · GitHub"
[8]: https://docs.hetzner.com/cloud/servers/primary-ips/primary-ip-configuration/?utm_source=chatgpt.com "Primary IP Configuration"
[9]: https://docs.siderolabs.com/talos/v1.13/reference/configuration/network/linkconfig?utm_source=chatgpt.com "LinkConfig - Sidero Documentation"
[10]: https://docs.siderolabs.com/talos/v1.13/networking/kubespan "KubeSpan - Sidero Documentation"
[11]: https://docs.siderolabs.com/talos/v1.13/networking/ingress-firewall "Ingress Firewall - Sidero Documentation"
[12]: https://docs.cilium.io/en/stable/helm-reference/ "Helm Reference — Cilium 1.19.4 documentation"
[13]: https://docs.siderolabs.com/talos/v1.13/configure-your-talos-cluster/system-configuration/editing-machine-configuration?utm_source=chatgpt.com "Edit Machine Configuration - Sidero Documentation"
[14]: https://kubernetes.io/docs/tasks/network/reconfigure-default-service-ip-ranges/ "Kubernetes Default ServiceCIDR Reconfiguration | Kubernetes"
[15]: https://kubernetes.io/docs/tasks/network/validate-dual-stack/ "Validate IPv4/IPv6 dual-stack | Kubernetes"
[16]: https://docs.cilium.io/en/stable/configuration/ "Configuration — Cilium 1.19.4 documentation"
[17]: https://docs.cilium.io/en/stable/operations/upgrade/?utm_source=chatgpt.com "Upgrade Guide — Cilium 1.19.4 documentation"
