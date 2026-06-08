# Claims

| Claim | Sources | Confidence | Notes |
|---|---|---:|---|
| Forgejo delegates Actions execution to separately installed Forgejo Runner processes. | https://forgejo.org/docs/latest/admin/actions/ | High | Direct official documentation. |
| Forgejo Actions runner deployment is RCE by design and must be treated as a high-risk boundary. | https://forgejo.org/docs/latest/admin/actions/; https://forgejo.org/docs/v15.0/admin/actions/security/ | High | Explicit in official docs. |
| Current Forgejo stable/LTS line on 2026-06-06 is v15.0.2, supported until 2027-07-15. | https://forgejo.org/releases/ | High | Fetched release page directly. |
| Current Forgejo Runner release on 2026-06-06 is v12.10.2, published 2026-05-26. | https://code.forgejo.org/api/v1/repos/forgejo/runner/releases | High | Fetched via official Forgejo API. |
| Forgejo v15.0 introduced ephemeral runners and API/web runner registration. | https://forgejo.org/2026-04-release-v15-0/; https://forgejo.org/docs/latest/admin/actions/registration/ | High | Direct release announcement and docs. |
| OIDC support requires Forgejo v15.0 plus Forgejo Runner > v12.5.0. | https://forgejo.org/2026-04-release-v15-0/ | High | Direct release announcement. |
| Ephemeral runners get at most one job and must be run with `forgejo-runner one-job`. | https://forgejo.org/docs/latest/admin/actions/registration/; https://forgejo.org/docs/v15.0/admin/actions/security/ | High | Direct official docs. |
| Ephemeral runners can linger if they never receive a job, so an external reaper is needed. | https://forgejo.org/docs/v15.0/admin/actions/security/ | High | Official docs say there is currently no way to influence this behavior. |
| Global runners increase blast radius; repository registration is the tightest scope. | https://forgejo.org/docs/latest/admin/actions/registration/; https://forgejo.org/docs/v15.0/admin/actions/security/ | High | Direct official docs. |
| `host` execution mode provides no useful isolation. | https://forgejo.org/docs/latest/admin/actions/configuration/; https://forgejo.org/docs/v15.0/admin/actions/security/ | High | Direct official warning. |
| Exposing host Docker socket to jobs is effectively host compromise for untrusted workflows. | https://forgejo.org/docs/latest/admin/actions/docker-access/; https://docs.gitea.com/usage/actions/act-runner | High | Forgejo and Gitea docs both warn. |
| DinD is safer than host socket but unsafe when shared by concurrent jobs. | https://forgejo.org/docs/latest/admin/actions/docker-access/ | High | Direct official notes. |
| Forgejo Helm chart exists and is current, but is for Forgejo server packaging, not a runner autoscaling controller. | https://code.forgejo.org/api/v1/repos/forgejo-helm/forgejo-helm; https://code.forgejo.org/api/v1/repos/forgejo-helm/forgejo-helm/releases | Medium-high | API and inspected values search found no runner config. |
| Gitea Enterprise ARC exists but is not a Forgejo solution because it requires Gitea Enterprise. | https://docs.gitea.com/enterprise/features/actions-runner-controller | High | Prerequisites state Gitea Enterprise activation. |
| Kubernetes hardening should use namespace-scoped RBAC, PSS, NetworkPolicy, Secrets encryption/least privilege and resource limits. | https://kubernetes.io/docs/concepts/security/rbac-good-practices/; https://kubernetes.io/docs/concepts/security/pod-security-standards/; https://kubernetes.io/docs/concepts/services-networking/network-policies/; https://kubernetes.io/docs/concepts/configuration/secret/; https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/ | High | Official Kubernetes docs. |
| RuntimeClass is the right future integration point for Kata-style runtime selection. | https://kubernetes.io/docs/concepts/containers/runtime-class/ | High | Official docs describe runtime selection and hardware virtualization tradeoff. |
