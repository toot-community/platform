# Private Phanpy Cloudflare Pages Repository Design

## Goal

Create an independent private GitHub repository, `jorijn/phanpy`, that builds a
pinned upstream Phanpy release and deploys it to the dedicated Cloudflare Pages
project `jorijn-phanpy`, served at `https://phanpy.jorijn.dev`.

The existing `phanpy.toot.community` build, deployment, and infrastructure in
the `jorijn/platform` repository remain unchanged.

## Chosen approach

Use a small deployment-wrapper repository rather than a full Phanpy fork or a
Cloudflare Git-integrated build.

The wrapper repository owns the build configuration, release pin, security
overrides, validation, Renovate configuration, and GitHub Actions workflow. At
build time it checks out the exact configured release from
`cheeaun/phanpy`. GitHub Actions then uploads the validated static artifact to a
Direct Upload Cloudflare Pages project with Wrangler.

This preserves the current reproducible release flow without taking on the
maintenance cost of synchronizing a source fork. It also keeps build settings
and validation under version control instead of storing them only in the
Cloudflare dashboard.

## Repository boundary and structure

The new private repository contains only the files needed to build, validate,
update, deploy, and document this Phanpy installation:

```text
.
├── .env.production.local
├── .github/
│   └── workflows/
│       └── phanpy.yaml
├── .gitignore
├── README.md
├── headers
├── renovate.json
├── scripts/
│   ├── apply-security-overrides.mjs
│   └── finalize-build.mjs
└── version.env
```

The upstream checkout and generated build output are temporary and ignored:

```text
.phanpy-upstream/
dist/
```

No application source is forked or vendored. The repository does not contain
OpenTofu, Terraform, Cloudflare state, or resources from the existing platform
repository.

## Phanpy configuration

The production build uses these values:

```dotenv
PHANPY_CLIENT_NAME="Phanpy"
PHANPY_WEBSITE="https://phanpy.jorijn.dev"
PHANPY_DEFAULT_INSTANCE="social.jorijn.com"
PHANPY_DEFAULT_LANG="en"
PHANPY_REFERRER_POLICY="no-referrer"
PHANPY_TRANSLANG_INSTANCES=""
```

`social.jorijn.com` is a private single-user Mastodon instance. Therefore the
deployment does not set `PHANPY_DEFAULT_INSTANCE_REGISTRATION_URL`.

The deployment does not set `PHANPY_PRIVACY_POLICY_URL`. Phanpy consequently
uses its upstream default privacy-policy URL. Removing the privacy link itself
would require an unnecessary source patch and is out of scope.

Giphy, image-description generation, Rollbar, TransLang, and Cloudflare Web
Analytics remain disabled. Users may still add accounts hosted on compatible
instances other than `social.jorijn.com`.

## Build and deployment flow

The GitHub Actions workflow has one build job and separate preview and
production deployment jobs.

### Build

For pull requests, pushes to `main`, and manual dispatches:

1. Read the exact upstream release from `version.env`.
2. Check out that release from `cheeaun/phanpy` into `.phanpy-upstream`.
3. Configure Node.js 24 with the upstream npm lockfile as the cache key.
4. Copy `.env.production.local` into the upstream checkout.
5. Apply the narrow dependency security overrides only when the upstream
   versions are below the documented minimums.
6. Run `npm ci`.
7. Run `npm audit --omit=dev --audit-level=high`.
8. Run the upstream production build.
9. Finalize and validate the generated artifact.
10. Upload the validated `dist` directory as a short-lived GitHub Actions
    artifact.

The build job has read-only repository permissions.

### Preview

For pull requests, the preview job downloads the validated artifact and uses
Wrangler to deploy it to project `jorijn-phanpy` on a branch named after the
pull request.

The job smoke-tests the deployment URL returned by Wrangler. It verifies:

- the generated page title is `Phanpy`;
- `version.json` contains a commit hash and build time;
- the expected security headers are present.

The workflow reports the deployment through GitHub's deployment and pull
request integrations. A failed build, audit, validation, deployment, or smoke
test blocks the Renovate update.

### Production

For pushes to `main` and manual dispatches, the production job deploys the
validated artifact to the Pages production branch `main`.

It smoke-tests both:

- the immutable deployment URL returned by Wrangler; and
- `https://phanpy.jorijn.dev`.

Testing both addresses distinguishes an artifact or Pages deployment failure
from a custom-domain or DNS failure.

Workflow concurrency cancels stale runs for the same branch or pull request.
Production deploys use the GitHub environment `phanpy-production`.

## Artifact validation and security

The existing security-header policy is retained:

```text
Referrer-Policy: no-referrer
X-Content-Type-Options: nosniff
X-Frame-Options: DENY
Content-Security-Policy: frame-ancestors 'none'
Permissions-Policy: geolocation=(), payment=(), usb=()
```

The finalizer preserves headers generated by upstream Phanpy and appends these
deployment-specific headers. It verifies:

- the installed `react-router-dom` and `ws` versions meet the current security
  minimums;
- the title and PWA manifest use the name `Phanpy`;
- the canonical build contains `social.jorijn.com`;
- the referrer policy is `no-referrer`;
- crawler access remains enabled;
- version metadata exists and is structurally valid;
- the external TransLang endpoint is absent.

Security overrides remain narrow, deterministic, and self-disabling when a
newer upstream release already satisfies the minimums. Production dependency
audit failures remain release-blocking.

## Automated upstream updates

`version.env` pins the upstream release and includes a Renovate regex-manager
annotation. The standalone `renovate.json`:

- discovers new stable `cheeaun/phanpy` GitHub releases;
- treats Phanpy's calendar-and-commit release tags with loose versioning;
- opens a pull request for an update;
- waits for the build, preview deployment, and smoke test;
- automatically merges a green update using Renovate's own PR automerge;
- pins GitHub Action dependencies by digest and allows Renovate to update
  those digests.

Renovate must be granted access to the new private repository.

## Cloudflare bootstrap

Cloudflare resources are deliberately not managed with OpenTofu or Terraform.
Bootstrap is a one-time imperative operation, performed with local Wrangler
where supported and otherwise through the Cloudflare dashboard or API.

The required final state is:

- Cloudflare account ID: `0ae89288096e9795bb1a5d327d89aec5`;
- Direct Upload Pages project: `jorijn-phanpy`;
- production branch: `main`;
- default Pages hostname: `jorijn-phanpy.pages.dev`;
- custom domain: `phanpy.jorijn.dev`;
- proxied DNS association from `phanpy.jorijn.dev` to the Pages project.

Before creating anything, the implementation checks local Wrangler
availability and authentication and inspects whether the Pages project already
exists. Creation is idempotent at the workflow level: an existing correctly
configured project is reused, while a conflicting project or domain stops the
bootstrap for review.

Wrangler is preferred for creating and inspecting the Direct Upload project.
If the installed Wrangler version cannot attach the custom domain or create
the required DNS association, those two steps are completed in the Cloudflare
dashboard or with the Cloudflare API rather than introducing infrastructure
state into the repository.

## GitHub bootstrap and credentials

Create `jorijn/phanpy` as a private repository with `main` as the default
branch. Publish the standalone wrapper files as its initial history; do not
copy the platform repository's history.

The workflow requires the repository secret `CLOUDFLARE_API_TOKEN`. Its token
needs the smallest practical account-scoped `Cloudflare Pages: Edit`
permission. The Cloudflare account ID and Pages project name are non-secret and
remain explicit in the workflow.

If a separate token is needed for the one-time custom-domain or DNS bootstrap,
do not store its broader permissions in GitHub. The long-lived workflow token
remains Pages-only.

The initial production workflow is expected to pass only after all of the
following exist:

1. the Pages project;
2. the custom-domain association and DNS record;
3. the GitHub Actions secret;
4. Renovate access to the private repository.

## Documentation and recovery

The repository README documents:

- the purpose and personal/default-instance behavior of the deployment;
- the pinned-release and Renovate flow;
- the Cloudflare and GitHub bootstrap state;
- required token permissions;
- local build and artifact validation commands;
- preview and production smoke-test behavior;
- how to identify build, Pages deployment, custom-domain, and DNS failures;
- how to perform a manual workflow dispatch after repairing external state.

No automatic deletion or migration of the existing
`phanpy.toot.community` deployment is part of this work.

## Success criteria

The work is complete when:

1. `jorijn/phanpy` exists as a private GitHub repository with the standalone
   wrapper configuration.
2. A pull request can build and deploy a validated preview to
   `jorijn-phanpy`.
3. A push to `main` deploys production successfully.
4. `https://phanpy.jorijn.dev` serves the `Phanpy` build with
   `social.jorijn.com` as its default instance.
5. The deployment has no registration link for the private default instance
   and uses Phanpy's upstream privacy-policy link.
6. The required security headers, security minimums, audit, artifact checks,
   and smoke tests pass.
7. Renovate can propose and automatically merge a green upstream Phanpy
   release update.
8. The existing platform-repository files and `phanpy.toot.community`
   deployment remain unchanged.
