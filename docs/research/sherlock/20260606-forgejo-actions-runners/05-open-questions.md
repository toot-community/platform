# Open Questions

- Exact Forgejo API endpoint and token scope for org/repo-level ephemeral registration should be verified against the live `code.jorijn.com` version before implementation. The v15 release announcement demonstrates `/api/v1/admin/actions/runners`; UI/docs describe multiple scopes and say HTTP API exposes `ephemeral`.
- Whether Forgejo emits a `workflow_job` webhook suitable for autoscaling should be validated on the live instance. If not, use polling plus bounded warm capacity.
- Docker image build strategy needs a separate decision: no host socket; choose between no-Docker lane, isolated per-job DinD, or rootless/sandboxed builder later.
- Exact CNI capabilities matter for egress hardening. Kubernetes NetworkPolicy alone is L3/L4 and behavior varies by plugin; DNS/FQDN policy may require Cilium/Calico-specific policy.
- Forgejo Runner's metrics surface was not found as a stable primary source. Plan log-based and controller-owned metrics unless the selected runner version exposes Prometheus-compatible metrics in its generated config.
