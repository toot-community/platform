# Project Rules

## CLI Tools

- Always run `vault` commands through `direnv exec` (e.g., `direnv exec /Users/jorijn/Development/tc vault ...`) to ensure the correct environment variables (VAULT_ADDR, VAULT_TOKEN, etc.) are loaded.
- Manage the `platform/` infrastructure with OpenTofu, not Terraform. Use `tofu` for init/plan/apply/validate, and do not run `terraform` in this repository because it rewrites the OpenTofu lockfile/provider namespace.
- For read-only OpenTofu validation that should not touch the configured backend, use a temporary data directory, for example `TF_DATA_DIR=/tmp/tc-platform-tfdata tofu -chdir=platform init -backend=false -input=false` followed by `TF_DATA_DIR=/tmp/tc-platform-tfdata tofu -chdir=platform validate`.

## Observability

- Treat the manifests in this repository as the source of truth. Do not change live monitoring components with ad hoc `kubectl edit` or Helm commands unless the user explicitly asks for an emergency live change.
- Talos host firewall rules live under `platform/talos/patches/firewall/` and are rendered through OpenTofu in `platform/`. Pod-to-own-node host traffic is default-denied unless explicitly allowed in `pod-to-host.yaml.tftpl`.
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
- After Talos platform changes, run `tofu -chdir=platform fmt -check -diff` and validate with OpenTofu, not Terraform. If backend access is not needed, use `TF_DATA_DIR` under `/tmp` with `tofu init -backend=false` before `tofu validate`.
- After Robusta changes, run `kubectl kustomize --enable-helm manifests/applications/robusta` and check that `DISABLE_RESOURCE_WATCH_PERSISTENCE` is not present unless persistence is intentionally disabled.
- Use `git -c core.fsmonitor=false status --short` for status checks in this repository.
