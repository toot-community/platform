# Forgejo Actions runners voor code.jorijn.com

Datum: 2026-06-06

## Conclusie

De beste richting is een kleine, eigen Kubernetes runner-orchestrator die Forgejo 15's autoscaling-API gebruikt, per wachtende job een ephemeral Forgejo runner registreert, en daarna exact een Kubernetes Job start die `forgejo-runner one-job --handle ... --wait` uitvoert.

Gebruik geen long-lived shared runner pods als production baseline. Gebruik ook geen host Docker socket of gedeelde DIND daemon. Die patronen zijn functioneel, maar de security boundary is te zwak voor untrusted CI.

De productiebaseline wordt:

- Forgejo v15 LTS of nieuwer. Actueel op 2026-06-06: Forgejo v15.0.2.
- Forgejo Runner v12.8 of nieuwer. Actueel op 2026-06-06: Forgejo Runner v12.10.2, gepubliceerd op 2026-05-26.
- Een controller Deployment in namespace `forgejo-runner-system`.
- Een aparte runner workload namespace, bijvoorbeeld `forgejo-runners`.
- Een Kubernetes Job per Forgejo Actions job.
- Een ephemeral runner token per job, aangemaakt door de controller en nooit gedeeld met de workflow behalve als runner-token.
- `forgejo-runner one-job --handle <job-handle> --wait`, zodat een pod alleen de bedoelde run attempt claimt.
- `runner.capacity=1` en geen gedeelde Docker daemon.
- Dedicated, tainted runner nodes zodra beschikbaar; later dezelfde podspec uitbreiden met `runtimeClassName: kata` en `hostUsers: false` wanneer user namespaces/Kata op het cluster klaar zijn.

## Waarom dit de juiste orchestratorvorm is

Forgejo 15 heeft precies de primitives toegevoegd die een externe autoscaler nodig heeft: jobs uit de queue lezen, runners via de API aanmaken, ephemeral runners registreren en `one-job` gebruiken. De Forgejo maintainer guidance noemt expliciet dat een extern systeem de queue moet monitoren, runners moet creeren, Forgejo Runner moet starten en overbodige runners moet verwijderen. De API levert een job `handle`; `one-job --handle` voorkomt dat een runner door label-overlap per ongeluk een andere job claimt.

Forgejo Runner zelf is nog niet Kubernetes-native. De huidige runner spawnt job/service/step containers via Docker/Podman/LXC. In Kubernetes betekent dat meestal nested containers via DIND. Een bestaande Helm chart kan dit opzetten, maar dat is geen echte orchestrator en blijft een long-lived runner + DIND pattern. Een Kubernetes-native runner backend staat nog in prototype/onderzoek, niet als volwassen productiepad.

## Bronnen

- Forgejo v15 runner registration and modes: https://forgejo.org/docs/v15.0/admin/actions/registration/
- Forgejo v15 security guide for Actions deployments: https://forgejo.org/docs/v15.0/admin/actions/security/
- Forgejo Docker access guide: https://forgejo.org/docs/v15.0/admin/actions/docker-access/
- Forgejo runner configuration and labels: https://forgejo.org/docs/v15.0/admin/actions/configuration/
- Forgejo v15 release notes: https://forgejo.org/2026-04-release-v15-0/
- Forgejo Runner releases API: https://code.forgejo.org/api/v1/repos/forgejo/runner/releases
- Autoscaling Forgejo Runner, Andreas Ahlenstorf, 2026-04-12: https://aahlenst.dev/blog/autoscaling-forgejo-runner/
- Codeberg Actions note on hosted Actions limitations: https://docs.codeberg.org/ci/actions/
- Kubernetes Pod Security Standards: https://kubernetes.io/docs/concepts/security/pod-security-standards/
- Kubernetes namespace labels for Pod Security Admission: https://kubernetes.io/docs/tasks/configure-pod-container/enforce-standards-namespace-labels/
- Kubernetes Jobs TTL cleanup: https://kubernetes.io/docs/concepts/workloads/controllers/job/
- Kubernetes RuntimeClass: https://kubernetes.io/docs/concepts/containers/runtime-class/

## Opties beoordeeld

### 1. Long-lived Forgejo runner Deployment

Niet gebruiken als standaard.

Voordelen:

- Simpel.
- Makkelijk te GitOpsen.

Nadelen:

- Runner credentials blijven lang geldig.
- Jobs delen runner state/cache/daemon lifecycle.
- Compromis van de runner kan toekomstige jobs beinvloeden.
- Autoscaling en job-to-runner matching blijven grof.

Alleen acceptabel voor volledig trusted repos met lage waarde, en dan nog liever niet.

### 2. Shared Docker socket

Niet gebruiken.

Forgejo documenteert dat `container.docker_host: automount` de Docker socket in job containers deelt. Daarmee kan een workflow containers inspecteren/muteren, host storage mounten en host networking misbruiken. Dat is geen production-grade boundary.

### 3. Shared DIND sidecar

Alleen als tijdelijke compatibiliteitspool, niet als default.

DIND voorkomt directe toegang tot de host Docker daemon, maar een gedeelde DIND daemon laat jobs elkaars containers en achtergebleven artifacts zien als `runner.capacity > 1` of meerdere runners dezelfde daemon gebruiken. Gebruik DIND daarom alleen per job-pod, met ephemeral storage en capacity 1.

### 4. Per-job Kubernetes Job + ephemeral runner

Aanbevolen.

Voordelen:

- Een Kubernetes pod/job per Forgejo job.
- Geen runner-credential hergebruik.
- Kubernetes resource requests/limits/quotas werken op de outer pod.
- Pod cleanup kan via `ttlSecondsAfterFinished`.
- Eenvoudige latere migratie naar Kata via `runtimeClassName`.
- Duidelijke audit trail: Forgejo job handle <-> Kubernetes Job.

Nadelen:

- Je bouwt of adopteert een kleine controller.
- Forgejo 15 queue status heeft nog nuance: `waiting` kan door concurrency groups nog niet echt ready zijn. Daarom moet `one-job --wait` en een controller-side timeout gebruikt worden.
- Zonder native backend blijven Docker-based workflows nested in een pod.

### 5. Kubernetes-native Forgejo runner backend

Nog niet kiezen als productiepad.

Er zijn prototypes en er wordt nagedacht over backend plugins, maar dit is geen volwassen, upstream gedragen controller die nu de basis van een secure productie-opstelling moet zijn.

### 6. VM-per-job orchestrator

Security-technisch sterker dan Kubernetes+DIND, vooral voordat Kata/user namespaces klaar zijn. Als de workflows echt untrusted zijn of deployment credentials met hoge impact gebruiken, is dit de betere security boundary. Voor de gevraagde cluster-orchestrator blijft dit een alternatief of toekomstig "high isolation" runner class.

## Orchestrator blueprint

### Controller

Deployment `forgejo-runner-orchestrator`:

- Draait met eigen ServiceAccount in `forgejo-runner-system`.
- Heeft RBAC om alleen in `forgejo-runners` Jobs, Pods, Secrets en Events te maken/lezen/verwijderen.
- Leest Forgejo API token uit VaultStaticSecret.
- Pollt scope-specifieke endpoints, bij voorkeur org/repo scopes in plaats van instance scope:
  - `/api/v1/orgs/{org}/actions/runners/jobs`
  - `/api/v1/repos/{owner}/{repo}/actions/runners/jobs`
- Filtert op ondersteunde labelsets.
- Dedupliceert op `handle`.
- Registreert runner via de bijbehorende scope met `ephemeral: true`.
- Maakt een short-lived Kubernetes Secret met runner UUID/token of schrijft token via init-container naar `emptyDir` tmpfs.
- Maakt een Kubernetes Job met:
  - `ttlSecondsAfterFinished`
  - `activeDeadlineSeconds`
  - labels: `forgejo-runner.jorijn.com/handle`, `repo`, `scope`, `runs-on`
  - owner/finalizer cleanup voor token-secret
  - `backoffLimit: 0`
- Start runner command:
  - `forgejo-runner one-job --url https://code.jorijn.com --uuid ... --token-url file:///runner-token/token --handle ... --wait --label ...`

Belangrijk: de Forgejo PAT/API token blijft alleen in de controller. Runner pods krijgen alleen de single-job runner token.

### Runner pod classes

Gebruik expliciete labelclasses in workflows:

- `runs-on: [tc-linux, untrusted]` voor algemene CI zonder Docker socket.
- `runs-on: [tc-linux, docker-build]` voor workflows die Docker-compatible build nodig hebben.
- Later `runs-on: [tc-linux, kata]` wanneer Kata actief is.

Voor label-order: Forgejo gebruikt de eerste label met een execution environment als runtime. De orchestrator moet daarom alle labels met dezelfde mapping aan `forgejo-runner` doorgeven en documenteren dat workflows de canonical volgorde gebruiken.

### Docker/build policy

Default runner:

- Geen host Docker socket.
- Geen `container.privileged`.
- `container.valid_volumes: []`.
- `container.docker_host: "-"` tenzij de job class expliciet Docker nodig heeft.
- Pinned runner images en pinned default job images.

Docker-build runner:

- Per Kubernetes Job een eigen DIND sidecar of rootless build backend.
- Geen gedeelde `/var/lib/docker` PVC.
- `runner.capacity=1`.
- Outer pod memory/cpu/ephemeral-storage limits hard instellen.
- DIND alleen bereikbaar op loopback/pod-local netwerk.
- Na job alles weg via Job TTL.

Als Docker-in-Docker privileged nodig blijkt, moet deze class op dedicated tainted runner nodes draaien en niet op algemene applicatienodes.

## Kubernetes hardening

Namespaces:

- `forgejo-runner-system`: controller, restricted Pod Security waar mogelijk.
- `forgejo-runners`: job pods, default-deny network, strict quotas.
- Eventueel `forgejo-runners-privileged-build`: alleen voor DIND/Kata overgangsklasse.

Pod security:

- Enforce `restricted` waar runner podspecs dat toelaten.
- Container defaults:
  - `allowPrivilegeEscalation: false`
  - `capabilities.drop: ["ALL"]`
  - `seccompProfile.type: RuntimeDefault`
  - `runAsNonRoot: true`
  - `readOnlyRootFilesystem: true` waar mogelijk
- Voor privileged DIND geen algemene namespace-uitzondering mengen met gewone runners; aparte namespace en aparte nodes.

RBAC:

- Controller mag geen cluster-admin.
- Controller mag geen Secrets lezen buiten eigen namespaces.
- Runner pods krijgen `automountServiceAccountToken: false`.
- Runner pod ServiceAccount zonder Kubernetes API rechten.

Network:

- Default deny ingress en egress.
- Controller egress alleen naar:
  - `code.jorijn.com` / Forgejo API
  - Kubernetes API
  - Vault/VSO indien direct nodig
  - DNS
- Runner egress alleen naar:
  - `code.jorijn.com`
  - toegestane registries/package mirrors
  - DNS
- Blokkeer RFC1918/cluster-service CIDRs vanuit untrusted runner pods, behalve expliciet toegestane endpoints.
- Met Cilium: gebruik CiliumNetworkPolicy/FQDN policies voor registry allowlists als reguliere NetworkPolicy te grof is.

Resource controls:

- Namespace ResourceQuota voor max pods, CPU, memory, ephemeral-storage.
- LimitRange met defaults en maxima.
- Per Job:
  - `activeDeadlineSeconds`
  - CPU/memory/ephemeral-storage requests en limits
  - `ttlSecondsAfterFinished`
  - `backoffLimit: 0`
- Controller-level max concurrent jobs per label/scope.

Scheduling:

- Dedicated runner node pool zodra praktisch.
- Taints/tolerations: runner workloads mogen naar runner nodes; normale apps niet.
- Node affinity voor privileged/DIND class.
- Later `runtimeClassName: kata` voor high-isolation classes.

Secrets:

- Forgejo API token in Vault, niet in Git.
- Token zo smal mogelijk. Huidige Forgejo API scopes zijn nog breed voor runner management; compenseer met repo/org-scope tokens waar mogelijk en strikte Vault access.
- Gebruik Forgejo OIDC voor deployments naar externe systemen in plaats van langlevende deploy secrets in workflows.
- Geen org/global secrets aan untrusted PR workflows.

Observability:

- Controller metrics:
  - queue jobs by label/scope/status
  - jobs launched/completed/failed/timed out
  - orphaned Forgejo runners
  - API errors/rate-limit/auth failures
  - pod scheduling latency
- Emit Kubernetes Events voor each job handle.
- Log Forgejo job handle, repo, labelset, Kubernetes Job name, runner UUID, but never token.
- Alerts:
  - queue age > threshold
  - failed runner registration
  - stuck waiting pod
  - job timeout
  - orphan runner cleanup failures

## GitOps layout voor deze repo

Voorgestelde structuur:

```text
manifests/applications/forgejo-runner-orchestrator/
  kustomization.yaml
  namespace.yaml
  serviceaccount.yaml
  rbac.yaml
  deployment.yaml
  configmap.yaml
  vault-auth.yaml
  forgejo-api-token.yaml
  networkpolicies.yaml
  resourcequota.yaml
  limitrange.yaml
  podmonitor.yaml

manifests/applications/argocd/applications/forgejo-runner-orchestrator.yaml
```

De controller zelf kan in Go of Rust, maar Go is de pragmatische keuze door Kubernetes client-go, controller-runtime, Prometheus metrics en eenvoudige static container builds.

## Minimum viable production rollout

1. Upgrade/confirm Forgejo v15.x LTS en pin Forgejo Runner op de actuele v12.x patchrelease; op 2026-06-06 is dat v12.10.2.
2. Maak een repo- of org-scoped Forgejo token voor runner management en bewaar dit in Vault.
3. Deploy controller met read-only config: alleen queue poll en metrics, nog geen Jobs.
4. Enable een allowlisted label, bijvoorbeeld `tc-linux`.
5. Controller maakt per waiting job een ephemeral runner en Kubernetes Job.
6. Start met max concurrency 1-2.
7. Laat runner pods geen Kubernetes service account token mounten.
8. Voeg default deny egress toe en open alleen Forgejo + DNS + strikt noodzakelijke registries.
9. Voeg cleanup loops toe:
   - Kubernetes Jobs ouder dan TTL
   - Forgejo ephemeral runners die geen pod meer hebben
   - pods die deadline overschrijden
10. Pas daarna een aparte `docker-build` class toe, met per-job DIND en dedicated nodes.

## Open risico's

- Forgejo heeft nog geen ideaal `ready` job status signaal; `waiting` kan geblokkeerd zijn door concurrency groups. Mitigatie: `--handle --wait`, controller timeout en lage poll-frequentie.
- Token scopes voor runner management zijn nog grover dan ideaal. Mitigatie: scope per repo/org, Vault, korte controller secret exposure en auditing.
- DIND blijft zwak zonder Kata/user namespaces. Mitigatie: DIND niet default maken, per-job DIND, no shared PVC, dedicated nodes.
- Kubernetes NetworkPolicy ziet nested DIND containers niet als aparte pods; de outer pod boundary is de policy boundary.
- Forgejo Actions ecosystem is jonger dan GitHub/GitLab CI. Codeberg geeft zelf aan hosted Actions beperkt aan te bieden wegens security en bus factor; hou upgrades en release notes actief bij.

## Besluit

Ik zou dit niet neerzetten als "Forgejo runner Helm chart installeren". Ik zou een kleine, eigen orchestrator bouwen die de Forgejo v15 API primitives strak gebruikt, en runner pods beschouwen als hostile workloads. De eerste veilige versie hoeft niet groot te zijn: queue poller, ephemeral registration, Kubernetes Job launcher, cleanup, metrics en hard admission/network/resource policies. Dat sluit aan op je bestaande Argo CD/Vault/Cilium/KEDA/Talos setup en geeft een duidelijke migratieroute naar user namespaces en Kata Containers.
