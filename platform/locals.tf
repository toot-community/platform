locals {
  # Explicitly designate the first control plane node for bootstrap operations
  # (floating IP assignment, talos bootstrap, kubeconfig retrieval).
  bootstrap_node = keys(var.controlplane_nodes)[0]

  # IPv4 remains the primary family. Keep these values first in every rendered
  # Kubernetes/Talos subnet list.
  pod_cidr_v4     = "10.244.0.0/16"
  service_cidr_v4 = "10.96.0.0/12"

  cluster_pod_cidrs = concat(
    [local.pod_cidr_v4],
    var.enable_dual_stack_cluster_network ? [var.pod_cidr_v6] : [],
  )

  cluster_service_cidrs = concat(
    [local.service_cidr_v4],
    var.enable_dual_stack_cluster_network ? [var.service_cidr_v6] : [],
  )

  controlplane_kubelet_node_ip_valid_subnets = {
    for node_name, server in hcloud_server.controlplane : node_name => [
      "${server.ipv4_address}/32",
      "${cidrhost(hcloud_primary_ip.controlplane_ipv6[node_name].ip_network, 1)}/128",
    ]
  }

  metal_worker_kubelet_node_ip_valid_subnets = {
    for node_name, node in var.metal_nodes : node_name => [
      "${regex("^([^/]+)", node.public_ipv4_address)[0]}/32",
      "${regex("^([^/]+)", node.public_ipv6_address)[0]}/128",
    ]
  }

  # Firewall rules may be safely staged before Talos/Kubernetes dual-stack is
  # enabled, so include the IPv6 Pod CIDR as soon as it is chosen.
  firewall_pod_cidrs = compact([
    local.pod_cidr_v4,
    var.pod_cidr_v6,
  ])

  # Firewall patches shared across CP + workers.
  # Cross-node inter-node ports (kubelet, VXLAN, etcd, hubble, cilium-health) are intentionally
  # NOT allowed from peer public IPs: KubeSpan's nftables marks all peer-destined traffic and
  # forces it through the WireGuard tunnel before egress, and `allowDownPeerBypass: false`
  # ensures fail-closed behaviour when a peer is unreachable.
  # Pod-to-OWN-node-host traffic does not transit KubeSpan (destination is local), so it
  # requires an explicit pod-CIDR-sourced allow rule for the relevant host services.
  # Kubernetes API (6443) is fronted by Teleport, so no admin allow-rule is needed here.
  controlplane_kubespan_ingress_cidrs = {
    adams   = ["0.0.0.0/0", "::/0"]
    jarkov  = ["0.0.0.0/0", "::/0"]
    yukagir = ["0.0.0.0/0", "::/0"]
  }

  firewall_patches_controlplane = {
    for node_name in keys(var.controlplane_nodes) : node_name => [
      file("${path.module}/talos/patches/firewall/00-default-action.yaml"),
      templatefile("${path.module}/talos/patches/firewall/kubespan-wireguard.yaml.tftpl", {
        ingress_cidrs = local.controlplane_kubespan_ingress_cidrs[node_name]
      }),
      templatefile("${path.module}/talos/patches/firewall/talos-api.yaml.tftpl", {
        admin_cidrs = var.whitelist_admins
      }),
      templatefile("${path.module}/talos/patches/firewall/pod-to-host.yaml.tftpl", {
        pod_cidrs = local.firewall_pod_cidrs
      }),
    ]
  }

  # Workers already have public IPv6 and keep both families available for KubeSpan.
  firewall_patches_worker = [
    file("${path.module}/talos/patches/firewall/00-default-action.yaml"),
    templatefile("${path.module}/talos/patches/firewall/kubespan-wireguard.yaml.tftpl", {
      ingress_cidrs = ["0.0.0.0/0", "::/0"]
    }),
    templatefile("${path.module}/talos/patches/firewall/talos-api.yaml.tftpl", {
      admin_cidrs = var.whitelist_admins
    }),
    templatefile("${path.module}/talos/patches/firewall/pod-to-host.yaml.tftpl", {
      pod_cidrs = local.firewall_pod_cidrs
    }),
  ]

  # Advertise both public address families for KubeSpan, but never advertise the
  # Kubernetes API floating IPv4 as a node endpoint.
  controlplane_kubespan_endpoint_filters = {
    adams = [
      "0.0.0.0/0",
      "::/0",
      "!${hcloud_floating_ip.api.ip_address}/32",
    ]
    jarkov = [
      "0.0.0.0/0",
      "::/0",
      "!${hcloud_floating_ip.api.ip_address}/32",
    ]
    yukagir = [
      "0.0.0.0/0",
      "::/0",
      "!${hcloud_floating_ip.api.ip_address}/32",
    ]
  }
}
