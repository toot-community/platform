# Brief

## Interpreted task

Onderzoek Forgejo Actions runners voor `code.jorijn.com`, met focus op een production-grade en zeer secure orchestratorlaag.

## Scope

- Forgejo Actions runner/`act_runner`/Forgejo runner status, registratie en compatibiliteit.
- Orchestratie-opties voor runners: statisch, Docker-in-Docker/socket, Kubernetes-native, Helm, operators/controllers.
- Ephemeral runners, autoscaling, isolation, secrets, networking, logging/metrics en upgrades.
- Concrete security hardening die nu al kan, met user namespaces en Kata Containers later als toekomstpad maar buiten implementatiescope.
- Eindresultaat: brongebonden risicoanalyse, aanbeveling en implementatieblauwdruk.

## Assumptions

- `code.jorijn.com` is een self-hosted Forgejo instance met Actions enabled of gepland.
- Er is al een onderliggend cluster aanwezig, maar dit onderzoek focust op de runner-orchestratorlaag en niet op cluster-bootstrap.
- De voorkeur ligt bij production-grade security boven maximale GitHub Actions compatibiliteit.

## Exclusions

- Volledige implementatie van user namespaces, Kata Containers of nested VM isolation.
- Migratie van workflows zelf, tenzij relevant voor runner/security-risico's.
- CI-provider vergelijking buiten Forgejo/Gitea-compatible runners, behalve waar relevant als contrast.

## Output goal

Een Nederlandstalige, compacte maar feitelijke aanbeveling met bronverwijzingen, actuele versies/compatibiliteit, risico's en een concrete blueprint.
