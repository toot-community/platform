# Phanpy for toot.community

This directory defines the reproducible Cloudflare Pages build for
`https://phanpy.toot.community`. Phanpy remains a static client and defaults
login and registration to `toot.community`; it does not restrict users from
adding accounts on other compatible servers.

## Release flow

1. `version.env` pins an exact upstream `cheeaun/phanpy` production release.
2. Renovate opens a pull request for each newer stable release.
3. GitHub Actions builds the pinned source with `.env.production.local`,
   applies the documented security minimums, validates the artifact and
   deploys a Pages preview.
4. A green Renovate pull request auto-merges and deploys the same artifact to
   the Pages production branch.

Renovate performs the merge itself after the GitHub Actions checks pass. This
does not depend on GitHub-native auto-merge or branch protection, which are not
available for this private repository on its current GitHub plan.

Phanpy uses calendar-and-commit release tags rather than semantic versions.
For this deployment every newer upstream production release is therefore
treated as a patch-like update, but it must still pass the build and preview
checks before auto-merge.

The initial release intentionally disables external TransLang, Giphy,
image-description and error-logging integrations. Cloudflare Web Analytics is
also not configured.

The pinned upstream release currently needs narrow dependency overrides for
`react-router-dom` and `ws`. `scripts/apply-security-overrides.mjs` updates the
temporary upstream checkout before `npm ci`, using fixed versions and package
integrities. It becomes a no-op as soon as an upstream release meets those
minimums. The production-dependency audit remains a required build check.

## Infrastructure boundary

OpenTofu manages only the Cloudflare Pages project and its custom-domain
association. DNS for `toot.community` remains intentionally unmanaged.
After the Pages domain exists, create or verify this record outside OpenTofu:

```text
CNAME  phanpy  toot-community-phanpy.pages.dev  (proxied)
```

The workflow requires the repository secret `CLOUDFLARE_API_TOKEN` with the
smallest practical account-scoped `Cloudflare Pages: Edit` permission. The
account ID is non-secret and is fixed in the workflow to the same account used
by `platform/`. The token used when applying `platform/` needs the same Pages
permission; an R2-only platform token is not sufficient.

## Local validation

Check out the pinned Phanpy release into `.phanpy-upstream`, copy
`.env.production.local` into that checkout, then run:

```bash
cd .phanpy-upstream
node ../phanpy/scripts/apply-security-overrides.mjs .
npm ci
npm audit --omit=dev --audit-level=high
npm run build
cd ..
node phanpy/scripts/finalize-build.mjs .phanpy-upstream
```

The finalizer preserves Phanpy's generated Pages headers, adds the deployment
security headers and verifies the branding, default instance, PWA manifest,
robots policy, version metadata and disabled TransLang endpoint.
