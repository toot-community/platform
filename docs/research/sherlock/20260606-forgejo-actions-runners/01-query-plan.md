# Query Plan

## Core questions

- Wat is de actuele status van Forgejo Actions en de runner?
- Welke runner-implementaties en orchestration-patterns bestaan er?
- Hoe werken registratie, ephemeral runners, autoscaling en isolation?
- Welke Kubernetes-native opties zijn er voor Forgejo/Gitea Actions runners?
- Welke hardening is nu haalbaar zonder user namespaces/Kata Containers?
- Welke upgrade- en compatibility-risico's zijn belangrijk?

## Query matrix

### Primary sources

- `Forgejo Actions runner documentation`
- `Forgejo runner installation registration labels capacity`
- `Forgejo runner Docker Kubernetes Helm chart`
- `Forgejo actions administrator guide security`
- `Forgejo runner release notes`
- `Forgejo runner rootless Docker`
- `Gitea act_runner documentation`
- `Gitea actions runner Kubernetes`

### Kubernetes/orchestration

- `Forgejo runner Kubernetes ephemeral`
- `Forgejo act runner Kubernetes controller`
- `Gitea act_runner Kubernetes scale ephemeral`
- `Forgejo actions operator Kubernetes`
- `Forgejo runner helm chart`
- `actions runner controller Forgejo Gitea support`
- `Kubernetes self hosted CI runners security isolation`

### Security/contrarian

- `Forgejo Actions security risks self hosted runners`
- `Gitea actions self hosted runner security`
- `act_runner docker socket security`
- `CI runner Docker socket privilege escalation`
- `GitHub Actions self-hosted runner ephemeral security`
- `Kubernetes pod security standards restricted`
- `Kubernetes network policy default deny CI runners`

### Logging/secrets/upgrades

- `Forgejo runner metrics logging`
- `Forgejo runner configuration secrets`
- `Forgejo actions secrets documentation`
- `Forgejo runner upgrade compatibility`
- `Gitea act runner labels container options`

## Source types to include

- Forgejo official documentation and Codeberg repositories.
- Gitea official documentation where Forgejo runner heritage or compatibility matters.
- Kubernetes official documentation for Pod Security, RBAC, NetworkPolicy and Secrets.
- CNCF/official docs for relevant runtime and hardening primitives where needed.
- Community/operator projects only if active and clearly source-labeled.

## Completed passes

- Pass 1: primary Forgejo docs and release data completed.
- Pass 2: Kubernetes/orchestration/security comparator sources completed.
- Curiosity pass: Forgejo API release endpoints and current Helm chart location checked; no upstream Forgejo runner controller found.
