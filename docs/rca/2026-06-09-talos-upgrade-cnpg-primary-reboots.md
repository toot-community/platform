# 2026-06-09 - Talos upgrade rebooted `toot.community` Postgres primaries

## Summary

The Talos v1.13.4 upgrade ran with `talosctl upgrade --drain=false`. Commit
`b2bfe0f` added that flag to avoid the Longhorn replica-drain problem the
script was changed for, but it also meant worker nodes were rebooted without a
Kubernetes drain or a planned CloudNativePG switchover.

The `toot.community` Postgres cluster does not use Longhorn for database
storage. Its data and WAL PVCs use `local-path`, with one instance on each
worker:

| Instance | Node | Role during incident |
|---|---|---|
| `database-1` | `tc-prod-wk-lyuba` | promoted during first failover, then rebooted |
| `database-2` | `tc-prod-wk-dima` | primary before worker upgrades, promoted again |
| `database-3` | `tc-prod-wk-yuka` | replica |

The worker upgrade order was `dima`, `lyuba`, `yuka`. That hit the active
primary on `dima`, waited several minutes for CNPG to promote `database-1` on
`lyuba`, and then immediately rebooted `lyuba`, which had become the new
primary. The result was two back-to-back write-primary outages:

| Window | Primary lost | New primary ready | Duration |
|---|---:|---:|---:|
| First failover | 20:17:32 CEST | 20:22:55 CEST | ~5m23s |
| Second failover | 20:28:06 CEST | 20:33:00 CEST | ~4m55s |

Longhorn warnings in the upgrade log were real, but they were not the cause of
the Postgres outage. The affected Longhorn volumes were for workloads such as
Redis, Elasticsearch, VictoriaLogs, VictoriaMetrics, VictoriaTraces, n8n, and
Nextcloud. They delayed the script's progression and made the run noisy, but
the toot.community database outage came from rebooting local-path CNPG
primaries.

No data loss was observed. CNPG promoted replicas at matching WAL positions,
advanced through timelines 35 and 36, and the cluster is healthy now with
`database-2` as current primary.

## Impact

- `toot.community` lost its writable database endpoint twice during the worker
  upgrades.
- Existing application and pooler connections saw `server shutting down`,
  connection refused, DNS, timeout, and no-route errors while CNPG was deciding
  and executing failover.
- The app-visible outage was much longer than the expected few-second failover
  because CNPG did not begin the configured 15 second failover window until
  several minutes after each primary had started shutting down.
- The final worker reboot (`tc-prod-wk-yuka`) only affected a replica and did
  not trigger another primary failover.

## Timeline (CEST / UTC)

Times are from the captured upgrade run, Kubernetes object state, CNPG operator
logs, Postgres instance-manager logs, and pgbouncer logs.

| CEST | UTC | Event |
|---|---|---|
| 20:06:42 | 18:06:42 | Upgrade starts for Talos v1.13.4. Nodes discovered: three control planes, then `dima`, `lyuba`, `yuka`. |
| 20:06:42-20:15:54 | 18:06:42-18:15:54 | Control planes upgrade successfully. No database failover observed. |
| 20:15:54 | 18:15:54 | Worker upgrade starts for `tc-prod-wk-dima`. `database-2`, the current primary, is on this node. |
| 20:17:32 | 18:17:32 | `database-2` receives SIGTERM and begins Postgres smart shutdown. Clients start receiving `database system is shutting down`. |
| 20:17:32 | 18:17:32 | A CNPG operator pod on `dima` loses leader election during the node shutdown. |
| 20:17:33 | 18:17:33 | CNPG operator pod on `lyuba` acquires leadership. |
| 20:18:19-20:22:32 | 18:18:19-18:22:32 | Operator repeatedly cannot read `database-2` status endpoint, but logs that the primary pod is still ready and requeues instead of failing over. |
| 20:22:32 | 18:22:32 | Operator begins waiting for the configured failover delay. |
| 20:22:48 | 18:22:48 | Operator decides the current primary is unhealthy and initiates failover to `database-1`. |
| 20:22:55 | 18:22:55 | `database-1` completes promotion and Postgres reports ready for connections. |
| 20:27:55 | 18:27:55 | Script finishes `dima` after Talos, Kubernetes, and Longhorn health waits. It starts `tc-prod-wk-lyuba`. |
| 20:28:05 | 18:28:05 | CNPG operator leader on `lyuba` shuts down and loses leadership. |
| 20:28:06-20:28:07 | 18:28:06-18:28:07 | `database-1`, now the primary, receives SIGTERM and starts smart shutdown. Pgbouncer drops server connections. |
| 20:28:07 | 18:28:07 | CNPG operator pod on `yuka` acquires leadership. |
| 20:28:23-20:32:49 | 18:28:23-18:32:49 | Operator repeatedly cannot read `database-1` status endpoint, but still treats the primary pod as ready and requeues. |
| 20:32:49 | 18:32:49 | Operator begins waiting for the configured failover delay. |
| 20:32:54 | 18:32:54 | Operator initiates failover back to `database-2`. |
| 20:33:00 | 18:33:00 | `database-2` completes promotion and Postgres reports ready for connections. |
| 20:33:03 | 18:33:03 | CNPG reports continuous archiving healthy on the new primary. |
| 20:50:45 | 18:50:45 | Script finishes `lyuba`, mostly delayed by Longhorn volume health checks. |
| 20:50:45 | 18:50:45 | Worker upgrade starts for `tc-prod-wk-yuka`; this node hosts `database-3`, a replica. |
| 20:57:23 | 18:57:23 | CNPG `database` cluster returns to Ready with all three instances reported healthy. |
| 21:02:41 | 19:02:41 | Script completes `yuka` and reports all nodes upgraded successfully. |

## Root Cause

### Primary cause: rebooting CNPG primaries with `--drain=false`

`scripts/upgrade-talos.sh` serializes node upgrades, but its Talos call uses
`--drain=false`:

```sh
talosctl ... upgrade ... --wait --timeout "${TALOS_TIMEOUT}" --drain=false
```

`talosctl upgrade --help` describes the default drain path as "cordon + evict
pods". That is the path CNPG's documented Kubernetes-maintenance behavior is
designed to participate in.

That option was added to avoid failed drains caused by Longhorn replicas having
nowhere to move in a three-node worker pool. The change was introduced in
commit `b2bfe0f` (`tune upgrade script`). For the local-path Postgres cluster,
though, skipping the drain also skipped the chance to use Kubernetes PDBs, pod
eviction, or an explicit CNPG switchover as a safety gate.

When `dima` rebooted, the active primary `database-2` shut down. CNPG eventually
promoted `database-1` on `lyuba`. The script then moved to `lyuba`, which
rebooted the freshly promoted primary and forced a second failover.

### Expected behavior during a real drain

CNPG's Kubernetes maintenance documentation says that, with PDBs enabled, if a
node is drained and contains a primary instance, CNPG performs a switchover
before the drain resumes. For clusters with three or more instances, it also
limits graceful replica shutdowns to one replica at a time during a drain.

That protection was present in the live cluster:

| PDB | Selector | `minAvailable` | `disruptionsAllowed` |
|---|---|---:|---:|
| `database-primary` | `cnpg.io/instanceRole=primary` | 1 | 0 |
| `database` | `cnpg.io/instanceRole=replica` | 1 | 1 |

So the answer is: yes, CNPG should have switched over before a normal Kubernetes
drain of `dima` or `lyuba`. It did not do that here because there was no drain
or eviction request for the PDBs to mediate. Talos was told to skip the drain
and reboot the node instead, so CNPG only entered the unplanned-failure path
after the primary was already shutting down.

### Contributing factor: role-unaware worker ordering

The script upgrades workers in the Kubernetes node order:

```text
tc-prod-wk-dima -> tc-prod-wk-lyuba -> tc-prod-wk-yuka
```

It does not inspect CNPG cluster roles before choosing the next node. The order
was unlucky because it selected the original primary first and the newly
promoted primary second.

### Contributing factor: health gate only covered Longhorn

After each node, the script waits for:

- Talos API availability.
- Kubernetes node Ready and expected Talos version.
- All Longhorn volumes to be healthy.

It does not wait for CNPG stability, the current primary node, `targetPrimary ==
currentPrimary`, all Postgres instances ready, or a minimum quiet period after a
failover. Because the toot.community database uses `local-path`, the Longhorn
wait was not a database safety check.

### Contributing factor: CNPG failover did not start immediately

The CNPG cluster has `failoverDelay: 15`, but the observed failover delay was
much longer. In both primary losses, the operator spent roughly four to five
minutes logging that it could not extract the primary status while also treating
the primary pod as ready and requeueing. Only after that did it start the
configured failover delay and promote a replica.

Observed behavior:

- First primary shutdown: 20:17:32 CEST.
- First failover-delay wait begins: 20:22:32 CEST.
- First promotion completes: 20:22:55 CEST.
- Second primary shutdown: 20:28:06-20:28:07 CEST.
- Second failover-delay wait begins: 20:32:49 CEST.
- Second promotion completes: 20:33:00 CEST.

This made the outage duration depend on CNPG's unhealthy-primary detection path,
not just the configured 15 second delay.

### Contributing factor: CNPG operator placement was also disrupted

The CNPG operator has two replicas, but the live deployment did not enforce
worker anti-affinity. One operator leader was on `dima` during the first primary
loss, and the next leader was on `lyuba` during the second primary loss.

Leader election recovered quickly in both cases, so this was not the main
five-minute delay. It did, however, add avoidable churn during the exact window
where the database needed fast control-plane decisions.

## Follow-up Drain Test (2026-06-10)

A controlled drain test was run against `tc-prod-wk-yuka`, which did not host
the toot.community primary. At the time of the test:

- `database-2` on `tc-prod-wk-dima` was the current primary.
- `database-3` on `tc-prod-wk-yuka` was a replica.
- `tc-prod-wk-yuka` hosted one known single-replica Longhorn volume,
  `toot-community/elasticsearch-es-default-1`.

The test command was:

```sh
kubectl drain tc-prod-wk-yuka --ignore-daemonsets --delete-emptydir-data --timeout=0
```

Results:

- Kubernetes cordoned `tc-prod-wk-yuka`.
- Eligible pods were evicted, including the toot.community replica
  `database-3`.
- CNPG kept the primary on `database-2`; the cluster degraded to `2/3` ready
  but did not fail over.
- The drain then blocked on Longhorn:

```text
longhorn-system/instance-manager-244af33ad445c0ba68089f32e79bdd35
Cannot evict pod as it would violate the pod's disruption budget.
```

The blocking PDB was Longhorn's per-node instance-manager PDB:

| PDB | Node | `minAvailable` | `currentHealthy` | `disruptionsAllowed` |
|---|---|---:|---:|---:|
| `instance-manager-244af33ad445c0ba68089f32e79bdd35` | `tc-prod-wk-yuka` | 1 | 1 | 0 |

The drain command was stopped and `tc-prod-wk-yuka` was uncordoned. Recovery
completed successfully: the node returned to schedulable Ready, toot.community
returned to `3/3` ready with `database-2` as primary, and Longhorn volumes were
healthy.

This confirms both sides of the maintenance problem:

- CNPG behaves correctly when it sees a real Kubernetes drain.
- The reason a normal drain cannot complete as-is is Longhorn's safety gate,
  specifically the per-node instance-manager PDB.

## What Went Well

- Nodes were upgraded serially, not concurrently.
- CNPG did fail over and preserve data consistency.
- The final promoted primary (`database-2`) is healthy, and all three instances
  are back on the expected worker spread.
- Longhorn health checks exposed unrelated degraded volumes instead of allowing
  the run to proceed blindly through storage issues.

## What Went Poorly

- `--drain=false` solved the Longhorn drain problem by bypassing the mechanism
  that would also have protected stateful workloads from unplanned pod
  termination.
- The script treated worker nodes as interchangeable even though local-path
  database roles made them materially different.
- The post-node health gate did not include the most important workload on the
  cluster.
- The first successful failover made the next node in the upgrade order more
  dangerous, because it became the new primary.
- The Longhorn volume warnings were easy to misread as the database cause even
  though Postgres itself was on local-path.

## Fixes / Action Items

- [ ] Change the worker upgrade flow to use an explicit Kubernetes drain before
      rebooting a worker, but only after proving that Longhorn will allow the
      drain to complete under the chosen maintenance policy. The safe sequence
      is:
      1. Preflight CNPG, PDBs, Longhorn settings, and Longhorn volume health.
      2. Run a maintenance dry run/probe for the target worker's drain blockers
         and resolve Longhorn last-replica or strict-local blockers before any
         reboot.
      3. If a CNPG primary is on the target worker, perform a planned
         `kubectl cnpg promote` to a replica on another worker and wait for
         `Ready=True`.
      4. Run `kubectl drain <node> --ignore-daemonsets --delete-emptydir-data`
         with a long or unlimited timeout, and do not use
         `--disable-eviction`.
      5. Only after the drain succeeds, run `talosctl upgrade ... --drain=false`
         so Talos does not try to drain a second time.
      6. Wait for Talos/Kubernetes Ready, uncordon the node, then wait for CNPG
         and Longhorn health before starting the next worker.
- [ ] Add a preflight step to `scripts/upgrade-talos.sh` that prints CNPG
      clusters, current primary pod, target primary, pod nodes, storage class,
      and PDB disruption state before worker upgrades.
- [ ] Refuse to reboot a worker unless its explicit Kubernetes drain has
      completed successfully.
- [ ] For `local-path` CNPG clusters, prefer a controlled CNPG switchover before
      draining the worker that hosts the primary. A normal drain should also
      trigger CNPG's PDB switchover path, but doing it explicitly makes the
      maintenance sequence observable and keeps the drain itself boring.
- [ ] Make worker ordering role-aware: upgrade workers that do not host CNPG
      primaries first, then switchover, then upgrade the former primary.
- [ ] Add a CNPG post-node gate: `Ready=True`, `readyInstances == instances`,
      `currentPrimary == targetPrimary`, archiving healthy, and a short quiet
      period after any switchover/failover.
- [ ] Keep the Longhorn health gate, but label it as a Longhorn-only gate in the
      script output so it is not mistaken for database readiness.
- [ ] Review Longhorn drain blockers before the next Talos upgrade. The live
      cluster currently uses `node-drain-policy=block-if-contains-last-replica`,
      the default `longhorn` StorageClass uses `numberOfReplicas: "3"`, and
      strict-local classes such as `longhorn-cnpg-volumes` and
      `longhorn-elastic-volumes` use `numberOfReplicas: "1"`. If one-replica
      strict-local volumes are expected to stop and return with the same worker,
      consider temporarily using Longhorn's `allow-if-replica-is-stopped` drain
      policy for the maintenance window. Do not use `always-allow` in
      production. If drains still cannot complete without unsafe Longhorn
      relaxation, add capacity first, for example with a fourth worker during
      maintenance.
- [ ] Treat Longhorn options as explicit risk tiers:
      - safest durable fix: add a fourth worker or remove single-replica
        strict-local Longhorn volumes from the worker pool so Longhorn has
        somewhere to move or rebuild safely during maintenance;
      - acceptable maintenance-window fix: temporarily switch
        `node-drain-policy` to `allow-if-replica-is-stopped`, drain one worker,
        run Talos, uncordon, wait for health, then restore
        `block-if-contains-last-replica`;
      - risky fallback: drain application pods until only Longhorn/DaemonSet
        pods remain, then run Talos with `--drain=false`, knowingly bypassing
        Longhorn's final PDB gate;
      - avoid: `always-allow`, deleting or patching Longhorn instance-manager
        PDBs, or using `kubectl drain --disable-eviction` from the start.
- [ ] Add anti-affinity or topology spread constraints for CNPG operator pods so
      both replicas do not share the same worker failure domain during
      maintenance.
- [ ] Consider adding a fourth worker, even temporarily during maintenance, if
      the goal is to let three-replica Longhorn volumes rebuild elsewhere
      instead of merely tolerating temporary degradation.
- [ ] Add an alert or dashboard panel for CNPG failover duration and write
      endpoint availability for `toot.community`.

## Commands Used

The initial incident investigation used read-only commands. The follow-up drain
test on 2026-06-10 intentionally changed live scheduling state by cordoning,
evicting eligible pods, and then uncordoning `tc-prod-wk-yuka`.

```sh
# Upgrade script and commit history
sed -n '1,240p' scripts/upgrade-talos.sh
git log --oneline -- scripts/upgrade-talos.sh
git show b2bfe0f -- scripts/upgrade-talos.sh

# Current cluster and Postgres placement
kubectl get nodes -o wide
kubectl -n toot-community get cluster,pooler,scheduledbackup -o wide
kubectl -n toot-community get pods -o wide
kubectl -n toot-community get pvc -o wide
kubectl -n toot-community get cluster database -o yaml
kubectl -n toot-community get pdb -o wide
kubectl -n toot-community get pdb -o yaml
sed -n '1,220p' manifests/applications/mastodon/base/database-cluster.yaml
sed -n '1,220p' manifests/applications/mastodon/overlays/toot.community/database-cluster.yaml
talosctl upgrade --help

# CNPG and Postgres logs around the incident
kubectl -n cnpg-system logs deploy/cloudnative-pg --since-time=2026-06-09T18:15:00Z
kubectl -n toot-community logs database-1 -c postgres --previous --since-time=2026-06-09T18:15:00Z
kubectl -n toot-community logs database-2 -c postgres --previous --since-time=2026-06-09T18:15:00Z
kubectl -n toot-community logs database-2 -c postgres --since-time=2026-06-09T18:15:00Z
kubectl -n toot-community logs database-pooler-rw-... --since-time=2026-06-09T18:15:00Z

# Longhorn context, to separate storage noise from the database cause
kubectl -n longhorn-system get volumes.longhorn.io -o json
kubectl get pvc -A -o json

# Follow-up drain test and recovery checks
kubectl drain tc-prod-wk-yuka --ignore-daemonsets --delete-emptydir-data --timeout=0
kubectl uncordon tc-prod-wk-yuka
kubectl -n toot-community wait pod/database-3 --for=condition=Ready --timeout=20m
kubectl -n longhorn-system get pdb -o wide
```

## References

- CNPG 1.29, "Kubernetes upgrade and maintenance":
  https://cloudnative-pg.io/docs/1.29/kubernetes_upgrade/
  Normal maintenance starts with `drain`, and CNPG performs a switchover before
  draining a node that contains the primary.
- CNPG 1.29, "Automated failover":
  https://cloudnative-pg.io/docs/1.29/failover/
  Unexpected primary failures trigger failover after the primary is detected
  unhealthy and after `.spec.failoverDelay`.
