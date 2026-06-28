# Project Rules

## CLI Tools

- Always run `vault` commands through `direnv exec` (e.g., `direnv exec /Users/jorijn/Development/tc vault ...`) to ensure the correct environment variables (VAULT_ADDR, VAULT_TOKEN, etc.) are loaded.

## Observability

- Treat the manifests in this repository as the source of truth. Do not change live monitoring components with ad hoc `kubectl edit` or Helm commands unless the user explicitly asks for an emergency live change.
- Cilium and Hubble observability is configured in `manifests/applications/cilium/helm-values.yaml`. The cluster expects Cilium agent, Cilium operator, Hubble, and Hubble relay metrics to be scraped through ServiceMonitors.
- Hubble metrics should keep DNS query visibility, drops, TCP, flow, and ICMP metrics enabled. These are the primary evidence sources for short inter-node or pod-network incidents.
- Cilium-provided Grafana dashboards are enabled through the same Cilium Helm values. Grafana discovers them through ConfigMaps labeled `grafana_dashboard: "1"`.
- Robusta is configured in `manifests/applications/robusta/helm-values.yaml`. Keep resource-watch persistence enabled so Kubernetes resource changes and events remain available for post-incident timelines.
- Robusta Holmes is wired to VictoriaMetrics and VictoriaLogs. Use it as a correlation layer, not as the only evidence source.
- VictoriaMetrics, Grafana, and default dashboards are configured under `manifests/applications/victoriametrics/`. Repository-owned dashboards live in `manifests/applications/victoriametrics/dashboards/`.
- VictoriaLogs and Vector are configured under `manifests/applications/victorialogs/`. Use VictoriaLogs for pod/application logs and Robusta context; Talos or host-level logs need separate forwarding if the question requires node/kernel proof.
- For incident investigations, start read-only. Capture current state and retained history before proposing restarts, rollouts, drains, or destructive cleanup.

## Validation

- After Cilium observability changes, run `kubectl kustomize --enable-helm manifests/applications/cilium` and confirm the rendered output contains ServiceMonitors for `cilium-agent`, `cilium-operator`, `hubble`, and `hubble-relay`.
- After Robusta changes, run `kubectl kustomize --enable-helm manifests/applications/robusta` and check that `DISABLE_RESOURCE_WATCH_PERSISTENCE` is not present unless persistence is intentionally disabled.
- Use `git -c core.fsmonitor=false status --short` for status checks in this repository.
