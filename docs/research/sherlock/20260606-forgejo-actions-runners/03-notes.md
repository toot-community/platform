# Notes

## Core Forgejo facts

- Forgejo Actions executes workflows stored under `.forgejo/workflows`; Forgejo itself does not run jobs. It dispatches work to separately installed Forgejo Runner processes.
- Forgejo Runner is remote code execution by design. The security model depends heavily on registration scope, labels, execution mode, container engine access, network placement and secrets policy.
- Current Forgejo release page on 2026-06-06 shows Forgejo `v15.0.2` released 2026-05-12, LTS until 2027-07-15. Previous LTS is `v11.0.14`, supported until 2026-07-16.
- Forgejo Runner release API shows current runner `v12.10.2`, published 2026-05-26.
- Forgejo v15.0 adds important Actions primitives: OIDC, ephemeral runners, web/API runner registration and improved reusable workflow dispatch.
- OIDC needs Forgejo v15.0 and Forgejo Runner > v12.5.0 according to the v15.0 announcement.
- Forgejo runner v12.7.0 added multiple server/scope connections in config, useful for IaC and reducing `.runner` state file reliance.

## Runner registration and lifecycle

- Registration can be global, organization/user, or repository scoped. Repository scope is the narrowest risk boundary.
- Runner credentials are UUID + token. Tokens identify/authenticate the runner.
- Forgejo v15 web/API registration can create runners and return UUID/token.
- Ephemeral mode is enforced by Forgejo: a runner gets at most one job before Forgejo removes its registration.
- Ephemeral runners require `forgejo-runner one-job`; `daemon` exits if asked to run an ephemeral registration.
- Caveat: Forgejo only removes an ephemeral runner after it receives one job and completes or times out. It can linger if it never receives a job, so an external orchestrator needs TTL cleanup.

## Execution modes and isolation

- `docker`/Podman labels run steps as root inside a container image. Images already pulled are not automatically updated.
- `host` labels provide no isolation; official docs warn that one job can permanently destroy the host.
- LXC offers stronger isolation than shared Docker/DIND in Forgejo docs, but service containers are unsupported and resource controls are weaker.
- Docker socket exposure is the largest immediate footgun. Forgejo docs state host Docker socket access lets workflows inspect/mutate all host Docker resources and potentially mount `/`.
- DinD isolates from the host daemon but still has major risks if shared across multiple concurrent jobs. Capacity should be 1 per DIND daemon if used at all.

## Kubernetes/orchestrator options

- Upstream Forgejo has an official runner and an official Forgejo Helm chart, but no mature Forgejo-specific Kubernetes runner controller was found.
- The current chart repo is `forgejo-helm/forgejo-helm`; current release `v17.1.0` follows Forgejo `v15.0.2`. It packages the server, not a runner orchestrator.
- Gitea Enterprise has an Actions Runner Controller with runner scale sets. It requires Gitea Enterprise activation and is not a direct Forgejo solution.
- GitHub ARC is useful as an architecture comparator but targets GitHub's runner APIs and is not Forgejo-compatible.
- Best current path for Forgejo: implement a small controller/orchestrator around the Forgejo API and official `forgejo-runner one-job`, creating a Kubernetes Job per CI job.

## Security hardening now

- Use isolated namespaces: one for the controller, one or more for runner pods by trust tier.
- Use Pod Security Admission: `restricted` for controller and non-Docker runners; separate more permissive namespace only for a quarantined docker-build lane if DinD is unavoidable.
- Use dedicated tainted CI nodes so untrusted build pods never co-schedule with production workloads.
- Use NetworkPolicy default deny, then explicit egress only to Forgejo, approved registries/package mirrors, DNS and required external endpoints.
- Do not mount host Docker socket, hostPath, hostNetwork, hostPID or hostIPC into runner pods.
- Set `automountServiceAccountToken: false` for runner pods; they should not need Kubernetes API credentials.
- Set resource requests/limits, ephemeral-storage limits, activeDeadlineSeconds and Forgejo runner timeout.
- Set `runner.capacity: 1` per runner pod and avoid shared DinD/caches across trust boundaries.
- Prefer OIDC federation to long-lived deploy secrets. Use repo-specific access tokens where static API tokens remain necessary.

## Logging/upgrades

- Forgejo stores job logs and artifacts server-side; defaults found: logs 365 days, artifacts 90 days.
- Kubernetes must retain controller and runner pod logs separately; ephemeral runners disappear, so central log collection is required.
- Subscribe to Forgejo security announcements and pin runner images. Upgrade staging first because runner protocol/config changed around v12.7+ and Actions behavior changed in v15.

## Curiosity pass

- Direct HTML under `code.forgejo.org` is protected by Anubis, but the Forgejo API endpoints were accessible and provided release/repo metadata.
- Search for a Forgejo runner controller did not find an upstream project. External community tools exist, but none looked mature enough to recommend as the security boundary for `code.jorijn.com`.
