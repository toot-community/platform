# Restore point — heal-missing-remote-media job

Captured immediately before running the avatar/header re-download heal
(`scripts/heal-missing-remote-media.job.yaml`, `DRY_RUN=0`).

## Pre-mutation timestamp (PITR target = restore to JUST BEFORE this)

```
DB now() (authoritative): 2026-05-29 09:52:15 +0000  (UTC)   # run 1: SCOPE=engaged
DB now() (authoritative): 2026-05-30 05:14:17 +0000  (UTC)   # run 2: SCOPE=all (long tail)
```
Run 1: DRY_RUN=0 CONCURRENCY=8 SCOPE=engaged.
Run 2: DRY_RUN=0 CONCURRENCY=12 SCOPE=all (idempotent; re-skips already-healed).

## Database

| | |
|---|---|
| Namespace | `toot-community` |
| CNPG cluster | `database` (primary `database-1`) |
| Postgres image | `ghcr.io/cloudnative-pg/postgresql:17.6` |

## What the job changes

`reset_avatar!` / `reset_header!` re-download from each account's existing
`avatar_remote_url` / `header_remote_url` and rewrite only these `accounts`
columns for remote accounts whose storage object was missing (engaged scope):
`avatar_file_name`, `avatar_content_type`, `avatar_file_size`, `avatar_updated_at`
(and the `header_*` equivalents), plus `updated_at`. New objects are written to
R2; no rows are deleted.

## If a restore is needed (CNPG PITR)

Point-in-time recovery bootstraps a **new** Cluster from the backup + WAL archive
to a target time just before the timestamp above (requires `.spec.backup` /
object-store WAL archiving to have been configured on `database`):

```yaml
# new Cluster manifest, bootstrap section
bootstrap:
  recovery:
    source: database
    recoveryTarget:
      targetTime: "2026-05-29 09:41:30+00"   # a few seconds BEFORE the TS above
externalClusters:
  - name: database
    barmanObjectStore: { ... }   # same store as database's WAL archive
```

Note: this heal is additive (re-downloads media). A full DB restore is a heavy,
last-resort action — prefer re-running the job or `tootctl accounts refresh`
to correct any over/under-heal rather than PITR.
