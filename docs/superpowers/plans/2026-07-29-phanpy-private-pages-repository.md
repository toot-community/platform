# Private Phanpy Cloudflare Pages Repository Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Create private repository `jorijn/phanpy`, deploy its reproducible pinned Phanpy build to Cloudflare Pages project `jorijn-phanpy`, and serve it at `https://phanpy.jorijn.dev`.

**Architecture:** A small standalone wrapper repository checks out an exact `cheeaun/phanpy` release, applies narrow security overrides, builds and validates the static artifact, and deploys it with GitHub Actions and Wrangler. Cloudflare Pages and its custom domain are bootstrapped imperatively with local Wrangler and the Cloudflare API; no OpenTofu, Terraform, forked application source, or Cloudflare Git integration is introduced.

**Tech Stack:** Git, GitHub CLI, GitHub Actions, Renovate, Node.js 24, npm, Cloudflare Wrangler 4, Cloudflare Pages REST API, Bash, curl, jq.

## Global Constraints

- GitHub repository: private `jorijn/phanpy`, default branch `main`.
- Cloudflare account ID: `0ae89288096e9795bb1a5d327d89aec5`.
- Cloudflare Direct Upload Pages project: `jorijn-phanpy`.
- Production branch: `main`.
- Production URL: `https://phanpy.jorijn.dev`.
- Branding: `Phanpy`.
- Default Mastodon instance: `social.jorijn.com`.
- Do not set `PHANPY_DEFAULT_INSTANCE_REGISTRATION_URL`.
- Do not set `PHANPY_PRIVACY_POLICY_URL`; retain Phanpy's upstream default privacy-policy link.
- Keep TransLang, Giphy, image-description generation, Rollbar, and Cloudflare Web Analytics disabled.
- Keep Node.js on major version 24 in CI.
- Keep `react-router-dom >= 6.30.4` and `ws >= 8.21.1`.
- Keep `npm audit --omit=dev --audit-level=high` release-blocking.
- Keep the existing `phanpy.toot.community` files, Pages project, domain, and deployment unchanged.
- Do not add OpenTofu, Terraform, Cloudflare state, or Git-integrated Pages builds.
- Use `apply_patch` for local file creation and edits.
- Never print `CLOUDFLARE_API_TOKEN` or `PHANPY_CLOUDFLARE_API_TOKEN`, or pass either token as a literal command-line argument.
- Use the local `CLOUDFLARE_API_TOKEN` only for one-time bootstrap; store only a dedicated account-scoped Pages Edit token from `PHANPY_CLOUDFLARE_API_TOKEN` in GitHub.

---

## File map

All paths below are relative to `/Users/jorijn/Development/phanpy` unless they
start with `/Users/jorijn/Development/tc`.

| File | Responsibility |
| --- | --- |
| `.env.production.local` | Version-controlled Phanpy build-time branding, canonical URL, default instance, language, privacy posture, and disabled TransLang configuration. |
| `.gitignore` | Excludes the temporary upstream checkout, generated distribution, local environment files, and common editor/OS files. |
| `version.env` | Pins one exact upstream Phanpy GitHub release and exposes it to Renovate's regex manager. |
| `headers` | Adds deployment-specific security headers to the generated Pages `_headers` file. |
| `scripts/apply-security-overrides.mjs` | Applies deterministic dependency minimums only when upstream is older. |
| `scripts/finalize-build.mjs` | Validates configuration and build output, then merges security headers into the Pages artifact. |
| `.github/workflows/phanpy.yaml` | Builds once per run, deploys PR previews and `main` production, and smoke-tests the result. |
| `renovate.json` | Updates the pinned Phanpy release and action digests; automerges only a green Phanpy release PR. |
| `README.md` | Documents purpose, behavior, release flow, credentials, bootstrap state, local validation, and recovery. |

---

### Task 1: Create the standalone repository skeleton and build configuration

**Files:**
- Create: `/Users/jorijn/Development/phanpy/.gitignore`
- Create: `/Users/jorijn/Development/phanpy/.env.production.local`
- Create: `/Users/jorijn/Development/phanpy/version.env`
- Create: `/Users/jorijn/Development/phanpy/headers`

**Interfaces:**
- Consumes: current production configuration from `/Users/jorijn/Development/tc/phanpy/`.
- Produces: root-level files read by Task 2's finalizer and Task 3's workflow.

- [ ] **Step 1: Confirm the target path and GitHub repository do not already contain unrelated work**

Run:

```bash
test ! -e /Users/jorijn/Development/phanpy ||
  git -C /Users/jorijn/Development/phanpy -c core.fsmonitor=false status --short
gh repo view jorijn/phanpy --json nameWithOwner,isPrivate,defaultBranchRef 2>/dev/null || true
```

Expected:

- the local path does not exist, or it is an empty/clean checkout intended for this task;
- the GitHub command returns not found, or returns the already-created private repository `jorijn/phanpy`.

Stop for review if either target contains unrelated files or history.

- [ ] **Step 2: Create the local repository on `main`**

Create `/Users/jorijn/Development/phanpy`, then run:

```bash
git -C /Users/jorijn/Development/phanpy init -b main
```

Expected: an empty Git repository whose current branch is `main`.

- [ ] **Step 3: Write the ignore policy**

Create `.gitignore` with:

```gitignore
.phanpy-upstream/
dist/
.env
.env.local
.dev.vars
.wrangler/
.DS_Store
node_modules/
```

- [ ] **Step 4: Write the Phanpy build configuration**

Create `.env.production.local` with:

```dotenv
PHANPY_CLIENT_NAME="Phanpy"
PHANPY_WEBSITE="https://phanpy.jorijn.dev"
PHANPY_DEFAULT_INSTANCE="social.jorijn.com"
PHANPY_DEFAULT_LANG="en"
PHANPY_REFERRER_POLICY="no-referrer"

# External translation stays disabled, as do Giphy, image-description
# generation, Rollbar, and Cloudflare Web Analytics.
PHANPY_TRANSLANG_INSTANCES=""
```

Do not add either of these keys:

```text
PHANPY_DEFAULT_INSTANCE_REGISTRATION_URL
PHANPY_PRIVACY_POLICY_URL
```

- [ ] **Step 5: Pin the current upstream release**

Create `version.env` with:

```dotenv
PHANPY_VERSION=2026.06.23.05dcc55 # renovate: datasource=github-releases depName=cheeaun/phanpy
```

- [ ] **Step 6: Write the Pages security headers**

Create `headers` with:

```text
/*
  Referrer-Policy: no-referrer
  X-Content-Type-Options: nosniff
  X-Frame-Options: DENY
  Content-Security-Policy: frame-ancestors 'none'
  Permissions-Policy: geolocation=(), payment=(), usb=()
```

- [ ] **Step 7: Run static configuration assertions**

Run:

```bash
grep -Fx 'PHANPY_CLIENT_NAME="Phanpy"' .env.production.local
grep -Fx 'PHANPY_WEBSITE="https://phanpy.jorijn.dev"' .env.production.local
grep -Fx 'PHANPY_DEFAULT_INSTANCE="social.jorijn.com"' .env.production.local
! grep -Eq '^PHANPY_DEFAULT_INSTANCE_REGISTRATION_URL=' .env.production.local
! grep -Eq '^PHANPY_PRIVACY_POLICY_URL=' .env.production.local
grep -Fx 'PHANPY_TRANSLANG_INSTANCES=""' .env.production.local
grep -Eq '^PHANPY_VERSION=[^[:space:]#]+ # renovate: datasource=github-releases depName=cheeaun/phanpy$' version.env
```

Expected: every command exits zero.

---

### Task 2: Port security overrides and build-artifact validation

**Files:**
- Create: `/Users/jorijn/Development/phanpy/scripts/apply-security-overrides.mjs`
- Create: `/Users/jorijn/Development/phanpy/scripts/finalize-build.mjs`

**Interfaces:**
- Consumes: Task 1's `.env.production.local` and `headers`, plus an upstream checkout path passed as `process.argv[2]`.
- Produces: a validated `.phanpy-upstream/dist/_headers` artifact; exits non-zero for incorrect branding, domain, default instance, privacy/registration configuration, dependency versions, crawler policy, version metadata, or TransLang configuration.

- [ ] **Step 1: Port the dependency override script unchanged**

Use `apply_patch` to create `scripts/apply-security-overrides.mjs` with the
exact contents of:

```text
/Users/jorijn/Development/tc/phanpy/scripts/apply-security-overrides.mjs
```

Verify byte-for-byte equality:

```bash
cmp scripts/apply-security-overrides.mjs \
  /Users/jorijn/Development/tc/phanpy/scripts/apply-security-overrides.mjs
```

Expected: exit zero. This preserves the exact pinned package versions,
integrities, and self-disabling comparison logic.

- [ ] **Step 2: Port the finalizer before changing its installation-specific assertions**

Use `apply_patch` to create `scripts/finalize-build.mjs` with the exact contents
of:

```text
/Users/jorijn/Development/tc/phanpy/scripts/finalize-build.mjs
```

At this point the script intentionally still expects `Phanpy for
toot.community`.

- [ ] **Step 3: Run the old finalizer against a new-brand fixture to prove the assertion needs changing**

Run:

```bash
node --check scripts/apply-security-overrides.mjs
node --check scripts/finalize-build.mjs
grep -F 'Phanpy for toot.community' scripts/finalize-build.mjs
```

Expected: syntax checks pass and the final grep finds the obsolete branding,
demonstrating that the copied validator does not yet meet the new
configuration.

- [ ] **Step 4: Update the finalizer's branding, domain, and config assertions**

Modify `scripts/finalize-build.mjs` so its initial `Promise.all` also reads the
wrapper configuration:

```js
const [
  indexHtml,
  robots,
  versionText,
  extraHeaders,
  envText,
  distEntries,
  routerPackage,
  wsPackage,
] = await Promise.all([
  read('index.html'),
  read('robots.txt'),
  read('version.json'),
  readFile(path.join(configDir, 'headers'), 'utf8'),
  readFile(path.join(configDir, '.env.production.local'), 'utf8'),
  readdir(distDir, { recursive: true }),
  readFile(
    path.join(upstreamDir, 'node_modules/react-router-dom/package.json'),
    'utf8',
  ).then(JSON.parse),
  readFile(path.join(upstreamDir, 'node_modules/ws/package.json'), 'utf8').then(
    JSON.parse,
  ),
]);
```

Replace the toot.community branding assertions with:

```js
assert.match(indexHtml, /<title>Phanpy<\/title>/);
assert.match(indexHtml, /https:\/\/phanpy\.jorijn\.dev/);
assert.match(indexHtml, /content="no-referrer"/);
assert.match(
  envText,
  /^PHANPY_DEFAULT_INSTANCE="social\.jorijn\.com"$/m,
);
assert.doesNotMatch(
  envText,
  /^PHANPY_DEFAULT_INSTANCE_REGISTRATION_URL=/m,
);
assert.doesNotMatch(envText, /^PHANPY_PRIVACY_POLICY_URL=/m);
```

Change the PWA assertions to:

```js
assert.equal(manifest.name, 'Phanpy');
assert.equal(manifest.short_name, 'Phanpy');
```

Change the JavaScript default-instance assertion to:

```js
assert.match(javascript, /social\.jorijn\.com/);
```

Keep the existing assertions for:

```text
react-router-dom >= 6.30.4
ws >= 8.21.1
robots.txt allows /
version.json commitHash and buildTime
translang.phanpy.social absent
```

- [ ] **Step 5: Check out the exact upstream release for the local test**

From `/Users/jorijn/Development/phanpy`, run:

```bash
source version.env
git clone --depth 1 --branch "$PHANPY_VERSION" \
  https://github.com/cheeaun/phanpy.git .phanpy-upstream
cp .env.production.local .phanpy-upstream/.env.production.local
```

Expected: `.phanpy-upstream` is at release
`2026.06.23.05dcc55` and contains the new build configuration.

- [ ] **Step 6: Apply the security overrides and install dependencies**

Run:

```bash
node scripts/apply-security-overrides.mjs .phanpy-upstream
npm ci --prefix .phanpy-upstream
npm audit --prefix .phanpy-upstream --omit=dev --audit-level=high
```

Expected:

- the override script reports the applied minimums or that upstream already
  satisfies them;
- `npm ci` succeeds from the upstream lockfile;
- the production audit exits zero.

- [ ] **Step 7: Build and finalize the artifact**

Run:

```bash
npm run build --prefix .phanpy-upstream
node scripts/finalize-build.mjs .phanpy-upstream
```

Expected: the finalizer prints JSON containing:

```json
{
  "securityMinimums": {
    "reactRouterDom": "6.30.4",
    "ws": "8.21.1"
  },
  "externalFeatures": {
    "giphy": false,
    "imageDescriptionGenerator": false,
    "rollbar": false,
    "translang": false
  }
}
```

The exact object also contains the generated build time, commit hash, and PWA
manifest filename.

- [ ] **Step 8: Verify the finalized headers**

Run:

```bash
grep -F 'Referrer-Policy: no-referrer' .phanpy-upstream/dist/_headers
grep -F 'X-Content-Type-Options: nosniff' .phanpy-upstream/dist/_headers
grep -F "Content-Security-Policy: frame-ancestors 'none'" .phanpy-upstream/dist/_headers
```

Expected: all required deployment headers are present after upstream headers
are preserved.

---

### Task 3: Add Renovate and GitHub Actions release automation

**Files:**
- Create: `/Users/jorijn/Development/phanpy/renovate.json`
- Create: `/Users/jorijn/Development/phanpy/.github/workflows/phanpy.yaml`

**Interfaces:**
- Consumes: Task 1's root configuration, Task 2's scripts, GitHub secret `CLOUDFLARE_API_TOKEN`, and GitHub-generated `GITHUB_TOKEN`.
- Produces: blocking build validation, PR preview deployment, production deployment from `main`, Pages deployment metadata, and production/custom-domain smoke tests.

- [ ] **Step 1: Create the standalone Renovate configuration**

Create `renovate.json` with:

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": [
    "config:best-practices"
  ],
  "labels": [
    "renovate"
  ],
  "customManagers": [
    {
      "customType": "regex",
      "managerFilePatterns": [
        "^version\\.env$"
      ],
      "matchStrings": [
        "PHANPY_VERSION=(?<currentValue>[^\\s#]+)\\s+# renovate: datasource=(?<datasource>[^\\s]+) depName=(?<depName>[^\\s]+)"
      ],
      "versioningTemplate": "loose"
    }
  ],
  "packageRules": [
    {
      "matchDatasources": [
        "github-releases"
      ],
      "matchPackageNames": [
        "cheeaun/phanpy"
      ],
      "automerge": true,
      "automergeType": "pr",
      "platformAutomerge": false,
      "ignoreTests": false,
      "addLabels": [
        "dependency::phanpy"
      ]
    }
  ]
}
```

- [ ] **Step 2: Validate Renovate before adding CI**

Run:

```bash
npx --yes --package renovate renovate-config-validator renovate.json
```

Expected: Renovate reports that `renovate.json` is valid.

- [ ] **Step 3: Port the existing workflow as the starting point**

Use `apply_patch` to create `.github/workflows/phanpy.yaml` from:

```text
/Users/jorijn/Development/tc/.github/workflows/phanpy.yaml
```

Do not change the pinned action digests while porting. They are already
reviewed and Renovate can update them later.

- [ ] **Step 4: Make workflow paths and commands standalone**

Set the trigger paths for pull requests and pushes to:

```yaml
paths:
  - .env.production.local
  - .github/workflows/phanpy.yaml
  - headers
  - renovate.json
  - scripts/**
  - version.env
```

Change the global project name:

```yaml
env:
  CLOUDFLARE_ACCOUNT_ID: 0ae89288096e9795bb1a5d327d89aec5
  PAGES_PROJECT: jorijn-phanpy
  PRODUCTION_URL: https://phanpy.jorijn.dev
```

Change the root-level build commands to:

```yaml
- name: Read pinned Phanpy version
  id: version
  shell: bash
  run: |
    set -euo pipefail
    source version.env
    echo "value=${PHANPY_VERSION}" >> "${GITHUB_OUTPUT}"

- name: Configure build
  run: cp .env.production.local .phanpy-upstream/.env.production.local

- name: Apply temporary security overrides
  run: node scripts/apply-security-overrides.mjs .phanpy-upstream

- name: Finalize and validate artifact
  run: node scripts/finalize-build.mjs .phanpy-upstream
```

Keep the upstream checkout path `.phanpy-upstream` and artifact path
`.phanpy-upstream/dist`.

- [ ] **Step 5: Update preview smoke-test branding**

In the preview job, change the title assertion to:

```bash
grep --quiet --fixed-strings '<title>Phanpy</title>' <<<"${body}" || return 1
```

Keep the existing 12 attempts, five-second retry interval, version metadata
check, and `X-Content-Type-Options` header check.

- [ ] **Step 6: Smoke-test both the production deployment URL and custom domain**

Set the production environment metadata:

```yaml
environment:
  name: phanpy-production
  url: https://phanpy.jorijn.dev
```

Replace the production smoke-test step with:

```yaml
- name: Smoke-test production deployment
  env:
    DEPLOYMENT_URL: ${{ steps.deploy.outputs.deployment-url }}
    PRODUCTION_URL: ${{ env.PRODUCTION_URL }}
  shell: bash
  run: |
    set -euo pipefail
    smoke_test() {
      local url="$1"
      local body headers version
      body="$(curl --fail --silent --show-error --connect-timeout 10 --max-time 30 "${url}/")" || return 1
      grep --quiet --fixed-strings '<title>Phanpy</title>' <<<"${body}" || return 1
      version="$(curl --fail --silent --show-error --connect-timeout 10 --max-time 30 "${url}/version.json")" || return 1
      jq --exit-status '.commitHash and .buildTime' <<<"${version}" >/dev/null || return 1
      headers="$(curl --fail --silent --show-error --head --connect-timeout 10 --max-time 30 "${url}/")" || return 1
      grep --quiet --ignore-case --fixed-strings 'x-content-type-options: nosniff' <<<"${headers}"
    }
    for url in "${DEPLOYMENT_URL}" "${PRODUCTION_URL}"; do
      for attempt in {1..12}; do
        if smoke_test "${url}"; then
          break
        fi
        if [[ "${attempt}" == 12 ]]; then
          echo "::error::Production URL ${url} did not become ready within the smoke-test window"
          exit 1
        fi
        echo "${url} not ready (attempt ${attempt}/12); retrying in 5 seconds"
        sleep 5
      done
    done
```

- [ ] **Step 7: Check workflow invariants locally**

Run:

```bash
grep -F 'PAGES_PROJECT: jorijn-phanpy' .github/workflows/phanpy.yaml
grep -F 'PRODUCTION_URL: https://phanpy.jorijn.dev' .github/workflows/phanpy.yaml
grep -F "repository: cheeaun/phanpy" .github/workflows/phanpy.yaml
grep -F "node-version: 24" .github/workflows/phanpy.yaml
grep -F "npm audit --omit=dev --audit-level=high" .github/workflows/phanpy.yaml
grep -F "apiToken: \${{ secrets.CLOUDFLARE_API_TOKEN }}" .github/workflows/phanpy.yaml
grep -F "'<title>Phanpy</title>'" .github/workflows/phanpy.yaml
! grep -F 'toot-community-phanpy' .github/workflows/phanpy.yaml
! grep -F 'Phanpy for toot.community' .github/workflows/phanpy.yaml
```

Expected: all positive assertions match and both negative assertions find
nothing.

---

### Task 4: Document and commit the standalone repository

**Files:**
- Create: `/Users/jorijn/Development/phanpy/README.md`
- Verify: all files under `/Users/jorijn/Development/phanpy`

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces: a locally committed, reproducible standalone wrapper ready for Cloudflare and GitHub bootstrap.

- [ ] **Step 1: Write the repository README**

Create `README.md` with these exact facts and sections:

```markdown
# Phanpy

Private deployment wrapper for [Phanpy](https://github.com/cheeaun/phanpy),
served at <https://phanpy.jorijn.dev>.

The site is primarily for Jorijn. It defaults login to the private,
single-user Mastodon instance `social.jorijn.com`, but Phanpy still allows
accounts from other compatible servers. It does not advertise a registration
URL. The Privacy Policy link uses Phanpy's upstream default.

## Release flow

1. `version.env` pins an exact upstream `cheeaun/phanpy` release.
2. Renovate opens a pull request for each newer stable release.
3. GitHub Actions builds the pinned source, applies temporary security
   minimums, audits production dependencies, validates the artifact, and
   deploys a Cloudflare Pages preview.
4. Renovate merges a green update and `main` deploys to production.

## Cloudflare

- Account: `0ae89288096e9795bb1a5d327d89aec5`
- Direct Upload Pages project: `jorijn-phanpy`
- Pages hostname: `jorijn-phanpy.pages.dev`
- Production domain: `phanpy.jorijn.dev`
- Production branch: `main`

The project and custom domain are bootstrapped imperatively and are not
managed by OpenTofu or Terraform. The workflow requires repository secret
`CLOUDFLARE_API_TOKEN` with account-scoped `Cloudflare Pages: Edit`.

## Local validation

```bash
source version.env
git clone --depth 1 --branch "$PHANPY_VERSION" \
  https://github.com/cheeaun/phanpy.git .phanpy-upstream
cp .env.production.local .phanpy-upstream/.env.production.local
node scripts/apply-security-overrides.mjs .phanpy-upstream
npm ci --prefix .phanpy-upstream
npm audit --prefix .phanpy-upstream --omit=dev --audit-level=high
npm run build --prefix .phanpy-upstream
node scripts/finalize-build.mjs .phanpy-upstream
```

The finalizer checks branding, canonical URL, default instance, privacy and
registration configuration, dependency minimums, PWA metadata, robots policy,
version metadata, disabled TransLang, and security headers.

## Recovery

- A build or audit failure blocks deployment before Cloudflare is changed.
- A preview failure is isolated to the pull-request branch.
- Production smoke-tests both the immutable Pages deployment URL and
  `https://phanpy.jorijn.dev`; this separates artifact failures from
  custom-domain or DNS failures.
- After repairing external state, rerun the `Phanpy` workflow with
  `workflow_dispatch`.
```

- [ ] **Step 2: Run the complete local quality gate**

Run:

```bash
git diff --check
node --check scripts/apply-security-overrides.mjs
node --check scripts/finalize-build.mjs
npx --yes --package renovate renovate-config-validator renovate.json
npm audit --prefix .phanpy-upstream --omit=dev --audit-level=high
npm run build --prefix .phanpy-upstream
node scripts/finalize-build.mjs .phanpy-upstream
```

Expected: every command exits zero.

- [ ] **Step 3: Confirm the wrapper has no platform or Cloudflare state**

Run:

```bash
! find . -type f \( -name '*.tf' -o -name '*.tfstate' -o -name '*.tfvars' \) -print -quit | grep .
! rg -n 'phanpy\.toot\.community|toot-community-phanpy' \
  .env.production.local .github headers README.md renovate.json scripts version.env
git -c core.fsmonitor=false status --short
```

Expected: no infrastructure-state files or old installation values are found;
only the intended new repository files are untracked.

- [ ] **Step 4: Commit the standalone implementation**

Run:

```bash
git add .env.production.local .github .gitignore README.md headers renovate.json scripts version.env
git commit -m "feat: deploy private Phanpy site"
```

Expected: one root commit on local `main`.

---

### Task 5: Bootstrap the Cloudflare Direct Upload project and domain

**Files:**
- Read: `/Users/jorijn/Development/phanpy/.phanpy-upstream/dist`
- External: Cloudflare Pages project `jorijn-phanpy`
- External: Cloudflare Pages domain `phanpy.jorijn.dev`

**Interfaces:**
- Consumes: Task 2's validated artifact and a local `CLOUDFLARE_API_TOKEN`.
- Produces: an active Direct Upload Pages project, an initial production deployment, and active custom-domain/DNS association.

- [ ] **Step 1: Verify local Wrangler authentication without exposing the token**

Run through the platform repository's direnv environment:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  test -n "${CLOUDFLARE_API_TOKEN:-}" &&
  CLOUDFLARE_ACCOUNT_ID=0ae89288096e9795bb1a5d327d89aec5 \
    npx --yes wrangler@4 whoami
'
```

Expected: Wrangler identifies the intended account. Do not continue if the
token is absent or the account ID differs.

- [ ] **Step 2: Inspect before creating the Pages project**

Run:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  CLOUDFLARE_ACCOUNT_ID=0ae89288096e9795bb1a5d327d89aec5 \
    npx --yes wrangler@4 pages project list --json
'
```

Expected:

- if `jorijn-phanpy` is absent, continue to creation;
- if it exists with production branch `main`, reuse it;
- if it exists with conflicting settings or Git integration, stop for review.

- [ ] **Step 3: Create the project only when absent**

Run only when Step 2 found no project:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  CLOUDFLARE_ACCOUNT_ID=0ae89288096e9795bb1a5d327d89aec5 \
    npx --yes wrangler@4 pages project create jorijn-phanpy \
      --production-branch main
'
```

Expected: Wrangler creates `jorijn-phanpy.pages.dev` as a Direct Upload
project.

- [ ] **Step 4: Seed production with the locally validated artifact**

Run:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  cd /Users/jorijn/Development/phanpy
  CLOUDFLARE_ACCOUNT_ID=0ae89288096e9795bb1a5d327d89aec5 \
    npx --yes wrangler@4 pages deploy .phanpy-upstream/dist \
      --project-name jorijn-phanpy \
      --branch main
'
```

Expected: Wrangler returns a successful production deployment URL under
`jorijn-phanpy.pages.dev`.

- [ ] **Step 5: Inspect and add the custom domain idempotently**

First query:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  curl --silent --show-error \
    "https://api.cloudflare.com/client/v4/accounts/0ae89288096e9795bb1a5d327d89aec5/pages/projects/jorijn-phanpy/domains/phanpy.jorijn.dev" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}"
'
```

If the response says the domain does not exist, add it:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  curl --fail-with-body --silent --show-error \
    "https://api.cloudflare.com/client/v4/accounts/0ae89288096e9795bb1a5d327d89aec5/pages/projects/jorijn-phanpy/domains" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: application/json" \
    --data "{\"name\":\"phanpy.jorijn.dev\"}" |
  jq --exit-status ".success and .result.name == \"phanpy.jorijn.dev\""
'
```

If the domain already exists on `jorijn-phanpy`, reuse it. Stop rather than
reassigning it if Cloudflare reports a conflicting project or hostname.

Because `jorijn.dev` is a zone in the same Cloudflare account, the Pages
custom-domain flow creates the required proxied DNS association.

- [ ] **Step 6: Wait for the domain and certificate to become active**

Poll the domain endpoint without printing the token:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  for attempt in $(seq 1 30); do
    status="$(
      curl --fail --silent --show-error \
        "https://api.cloudflare.com/client/v4/accounts/0ae89288096e9795bb1a5d327d89aec5/pages/projects/jorijn-phanpy/domains/phanpy.jorijn.dev" \
        -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" |
      jq --raw-output ".result.status"
    )"
    if [ "$status" = active ]; then
      exit 0
    fi
    if [ "$status" = blocked ] || [ "$status" = error ]; then
      exit 1
    fi
    sleep 10
  done
  exit 1
'
```

Expected: status becomes `active` within five minutes.

- [ ] **Step 7: Smoke-test both Cloudflare hostnames**

Run:

```bash
curl --fail --silent --show-error https://jorijn-phanpy.pages.dev/ |
  grep --fixed-strings '<title>Phanpy</title>'
curl --fail --silent --show-error https://phanpy.jorijn.dev/ |
  grep --fixed-strings '<title>Phanpy</title>'
curl --fail --silent --show-error --head https://phanpy.jorijn.dev/ |
  grep --ignore-case --fixed-strings 'x-content-type-options: nosniff'
```

Expected: both hosts serve the new build and the custom domain includes the
security header.

---

### Task 6: Publish the private GitHub repository and verify production CI

**Files:**
- External: private GitHub repository `jorijn/phanpy`
- External: repository secret `CLOUDFLARE_API_TOKEN`
- External: GitHub environment `phanpy-production`

**Interfaces:**
- Consumes: Task 4's local root commit and Task 5's ready Cloudflare project/domain.
- Produces: private GitHub repository with a green production workflow on `main`.

- [ ] **Step 1: Verify GitHub authentication and repository absence**

Run:

```bash
gh auth status
gh repo view jorijn/phanpy --json nameWithOwner,isPrivate,url 2>/dev/null || true
```

Expected: GitHub CLI is authenticated as an identity allowed to create
`jorijn/phanpy`; the repository is absent or is the empty private repository
created for this task.

- [ ] **Step 2: Create the private repository without pushing**

If absent, from `/Users/jorijn/Development/phanpy` run:

```bash
gh repo create jorijn/phanpy \
  --private \
  --description "Private reproducible Phanpy deployment for phanpy.jorijn.dev" \
  --homepage "https://phanpy.jorijn.dev" \
  --source . \
  --remote origin
```

Expected: `origin` points to `jorijn/phanpy`, and:

```bash
gh repo view jorijn/phanpy --json nameWithOwner,isPrivate |
  jq --exit-status '.nameWithOwner == "jorijn/phanpy" and .isPrivate'
```

exits zero.

- [ ] **Step 3: Create the production environment**

Run:

```bash
gh api --method PUT repos/jorijn/phanpy/environments/phanpy-production
```

Expected: GitHub returns environment name `phanpy-production`.

- [ ] **Step 4: Confirm a dedicated Pages-only workflow token is available**

The long-lived GitHub secret must not reuse a broader platform token. Verify a
dedicated token has been loaded without displaying it:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  test -n "${PHANPY_CLOUDFLARE_API_TOKEN:-}"
'
```

Expected: exit zero. If it is absent, create a Cloudflare API token restricted
to account `0ae89288096e9795bb1a5d327d89aec5` with only `Cloudflare Pages:
Edit`, load it as `PHANPY_CLOUDFLARE_API_TOKEN`, and repeat this check. Do not
substitute the broader bootstrap token.

- [ ] **Step 5: Store the Pages-only token as a repository secret**

Run without echoing the value:

```bash
direnv exec /Users/jorijn/Development/tc sh -c '
  test -n "${PHANPY_CLOUDFLARE_API_TOKEN:-}"
  printf "%s" "${PHANPY_CLOUDFLARE_API_TOKEN}" |
    gh secret set CLOUDFLARE_API_TOKEN --repo jorijn/phanpy
'
gh secret list --repo jorijn/phanpy
```

Expected: the list contains the secret name `CLOUDFLARE_API_TOKEN`; GitHub
never returns or logs its value.

- [ ] **Step 6: Push `main` and watch the production workflow**

Run:

```bash
git push -u origin main
```

Wait for GitHub to register the push-triggered workflow, then capture and watch
the run:

```bash
run_id=""
for attempt in $(seq 1 12); do
  run_id="$(
    gh run list \
      --repo jorijn/phanpy \
      --workflow Phanpy \
      --limit 1 \
      --json databaseId \
      --jq '.[0].databaseId'
  )"
  [ -n "$run_id" ] && break
  sleep 5
done
test -n "$run_id"
gh run watch "$run_id" --repo jorijn/phanpy --exit-status
```

Expected: build and production jobs succeed; the production job validates both
the deployment URL and `https://phanpy.jorijn.dev`.

- [ ] **Step 7: Inspect the completed production run**

Run:

```bash
gh run view "$run_id" --repo jorijn/phanpy
curl --fail --silent --show-error https://phanpy.jorijn.dev/version.json |
  jq --exit-status '.commitHash and .buildTime'
```

Expected: GitHub reports a successful `Phanpy` run and the live version
metadata is valid.

---

### Task 7: Verify PR previews and Renovate access

**Files:**
- Modify: `/Users/jorijn/Development/phanpy/README.md`
- Modify: `/Users/jorijn/Development/phanpy/.env.production.local`
- External: GitHub pull request in `jorijn/phanpy`
- External: Renovate GitHub App access

**Interfaces:**
- Consumes: Task 6's green `main` deployment.
- Produces: a real green PR preview check, a workflow-status badge on `main`, and confirmed Renovate configuration/access.

- [ ] **Step 1: Create a useful preview-verification branch**

Run:

```bash
git switch -c codex/add-workflow-badge
```

Add this badge immediately below `# Phanpy` in `README.md`:

```markdown
[![Phanpy](https://github.com/jorijn/phanpy/actions/workflows/phanpy.yaml/badge.svg)](https://github.com/jorijn/phanpy/actions/workflows/phanpy.yaml)
```

Add this explanatory comment immediately above
`PHANPY_DEFAULT_INSTANCE="social.jorijn.com"` in `.env.production.local`:

```dotenv
# The default instance is private; registration and custom privacy URLs are intentionally unset.
```

The `.env.production.local` change is intentionally build-relevant and causes
the path-filtered pull-request workflow to execute, while the README badge is a
useful permanent result of the verification PR.

Commit and push:

```bash
git add .env.production.local README.md
git commit -m "docs: add deployment status badge"
git push -u origin codex/add-workflow-badge
```

- [ ] **Step 2: Open the pull request and watch the preview workflow**

Run:

```bash
gh pr create \
  --repo jorijn/phanpy \
  --base main \
  --head codex/add-workflow-badge \
  --title "docs: add deployment status badge" \
  --body "Verifies the standalone Phanpy pull-request build, Cloudflare Pages preview deployment, and smoke test."
gh pr checks --repo jorijn/phanpy --watch --fail-fast
```

Expected: `Build and validate` and `Deploy preview` succeed. The preview check
or PR metadata contains a `*.jorijn-phanpy.pages.dev` deployment URL.

- [ ] **Step 3: Merge the verified documentation PR**

Run:

```bash
gh pr merge --repo jorijn/phanpy --squash --delete-branch
git switch main
git pull --ff-only
```

Expected: the badge is on `main`; the merge-triggered production run succeeds.

- [ ] **Step 4: Verify the Renovate config on the published repository**

Run:

```bash
gh api repos/jorijn/phanpy/contents/renovate.json |
  jq --exit-status '.name == "renovate.json"'
gh api repos/jorijn/phanpy/contents/version.env |
  jq --exit-status '.name == "version.env"'
```

Then confirm in the Renovate GitHub App installation settings that
`jorijn/phanpy` is included when repository access is restricted to selected
repositories. If the installation uses all repositories, no change is needed.

- [ ] **Step 5: Perform the final end-to-end verification**

Run:

```bash
gh repo view jorijn/phanpy --json nameWithOwner,isPrivate,defaultBranchRef,url |
  jq --exit-status '
    .nameWithOwner == "jorijn/phanpy" and
    .isPrivate and
    .defaultBranchRef.name == "main"
  '
gh run list --repo jorijn/phanpy --workflow Phanpy --status success --limit 2
curl --fail --silent --show-error https://phanpy.jorijn.dev/ |
  grep --fixed-strings '<title>Phanpy</title>'
curl --fail --silent --show-error --head https://phanpy.jorijn.dev/ |
  grep --ignore-case --fixed-strings 'x-content-type-options: nosniff'
curl --fail --silent --show-error https://phanpy.jorijn.dev/version.json |
  jq --exit-status '.commitHash and .buildTime'
git -C /Users/jorijn/Development/tc -c core.fsmonitor=false status --short
```

Expected:

- `jorijn/phanpy` is private with default branch `main`;
- the production and preview-validation workflows are green;
- the live custom domain serves `Phanpy` with valid version metadata and
  security headers;
- the platform repository has no implementation changes to
  `.github/workflows/phanpy.yaml`, `phanpy/`, or `platform/phanpy.tf`;
- only the already-approved design and implementation-plan documentation
  commits exist in the platform repository.
