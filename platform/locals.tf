locals {
  # Explicitly designate the first control plane node for bootstrap operations
  # (floating IP assignment, talos bootstrap, kubeconfig retrieval).
  bootstrap_node = keys(var.controlplane_nodes)[0]

  # Pod CIDR — must match cluster.network.podSubnets in all-set-up-networking.yaml.
  pod_cidr = "10.244.0.0/16"

  # Firewall patches shared across CP + workers.
  # Cross-node inter-node ports (kubelet, VXLAN, etcd, hubble, cilium-health) are intentionally
  # NOT allowed from peer public IPs: KubeSpan's nftables marks all peer-destined traffic and
  # forces it through the WireGuard tunnel before egress, and `allowDownPeerBypass: false`
  # ensures fail-closed behaviour when a peer is unreachable.
  # Pod-to-OWN-node-host traffic does not transit KubeSpan (destination is local), so it
  # requires an explicit pod-CIDR-sourced allow rule for the relevant host services.
  # Kubernetes API (6443) is fronted by Teleport, so no admin allow-rule is needed here.
  firewall_patches_all = [
    file("${path.module}/talos/patches/firewall/00-default-action.yaml"),
    file("${path.module}/talos/patches/firewall/kubespan-wireguard.yaml"),
    templatefile("${path.module}/talos/patches/firewall/talos-api.yaml.tftpl", {
      admin_cidrs = var.whitelist_admins
    }),
    templatefile("${path.module}/talos/patches/firewall/pod-to-host.yaml.tftpl", {
      pod_cidr = local.pod_cidr
    }),
  ]
}
