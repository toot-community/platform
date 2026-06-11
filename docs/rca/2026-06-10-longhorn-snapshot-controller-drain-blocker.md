# Longhorn Snapshot Controller Drain Blocker on `tc-prod-wk-yuka`

Date: 2026-06-10

## Context

During the IPv6 PodCIDR canary work, we tried to drain `tc-prod-wk-yuka` so the Kubernetes Node object could later be deleted/re-registered and receive an IPv6 PodCIDR.

The drain was run normally, using Kubernetes eviction semantics:

```sh
kubectl drain tc-prod-wk-yuka --ignore-daemonsets --delete-emptydir-data --timeout=10m
```

The drain was intentionally paused when it became clear that Longhorn was blocked by snapshot-controller attachment tickets. The local drain client loop was killed. The cluster objects were not force-patched or force-deleted.

After the investigation, `tc-prod-wk-yuka` was uncordoned:

```sh
kubectl uncordon tc-prod-wk-yuka
kubectl get node tc-prod-wk-yuka -o wide
```

Verified result:

```text
tc-prod-wk-yuka   Ready   <none>   224d   v1.35.0   136.243.1.98   <none>   Talos (v1.13.4)   6.18.34-talos   containerd://2.2.4
```

## What Happened During Drain

Yuka cordoned successfully and regular workload evictions proceeded. The drain then repeatedly retried eviction of the Longhorn instance-manager pod:

```text
error when evicting pods/"instance-manager-244af33ad445c0ba68089f32e79bdd35" -n "longhorn-system" (will retry after 5s): Cannot evict pod as it would violate the pod's disruption budget.
```

Longhorn manager logs showed why the instance-manager PDB could not be removed:

```text
Node instance-manager-244af33ad445c0ba68089f32e79bdd35 is marked unschedulable but removing tc-prod-wk-yuka PDB is blocked: some volumes are still attached InstanceEngines count 4 ...
```

As the drain progressed, Longhorn detached two of the four engines. The blocker reduced to two remaining engines:

```text
InstanceEngines count 2
pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170-e-0
pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71-e-0
```

These mapped to:

```text
pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170   nextcloud/data-redis-ha-server-1
pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71   nextcloud/nextcloud-pg-1
```

## Important Longhorn Behavior

This was not primarily about whether three Longhorn replicas were healthy.

Longhorn `v1.12.0` checks the instance-manager PDB like this:

1. If the node is unschedulable, consider removing the instance-manager PDB.
2. For all-in-one instance managers, first require all volume engines to be removed from the node.
3. Only after all attached engines are gone does `node-drain-policy` get evaluated for replica safety.

Relevant source:

- https://github.com/longhorn/longhorn-manager/blob/v1.12.0/controller/instance_manager_controller.go#L1374-L1464
- https://github.com/longhorn/longhorn-manager/blob/v1.12.0/types/setting.go#L1029-L1049

The cluster setting at the time was:

```text
node-drain-policy = block-if-contains-last-replica
```

That setting was not the active blocker while volumes were still attached.

## Snapshot Controller Tickets

The two remaining attached volumes were not held by Kubernetes CSI `VolumeAttachment` objects. They were held by Longhorn `volumeattachments.longhorn.io` snapshot-controller tickets:

```text
pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170
snapshot-controller-hourly-v-705bdab9-bfcf-43af-ab49-201c2c7b7d6b
type: snapshot-controller
nodeID: tc-prod-wk-yuka
satisfied: true

pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71
snapshot-controller-hourly-v-ab404860-e263-4a0f-b479-7dd1d505bffc
type: snapshot-controller
nodeID: tc-prod-wk-yuka
satisfied: true
```

All other active Longhorn attachment tickets at that point were normal CSI tickets on other nodes, or empty for already-detached volumes.

## Stuck Snapshot CRs

The tickets correspond to old hourly snapshot CRs from `2026-06-09T12:00Z`. They were already marked for deletion on `2026-06-10T12:00:27Z`, but still had the Longhorn finalizer.

### `hourly-v-705bdab9-bfcf-43af-ab49-201c2c7b7d6b`

```yaml
volume: pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170
workload: nextcloud/data-redis-ha-server-1
creationTimestamp: "2026-06-09T12:00:21Z"
deletionTimestamp: "2026-06-10T12:00:27Z"
finalizers:
  - longhorn.io
status:
  creationTime: "2026-06-09T12:00:21Z"
  requestedTime: "2026-06-09T12:00:21Z"
  markRemoved: true
  readyToUse: false
  parent: ""
  children:
    hourly-v-413586e5-2da6-496f-93c0-678250cd5ce5: true
```

Engine snapshot graph:

```text
hourly-v-705bdab9...   removed=true   child=hourly-v-413586e5...
hourly-v-413586e5...   removed=false  parent=hourly-v-705bdab9...
hourly-v-b0f27bfe...   removed=false  child=volume-head
```

### `hourly-v-ab404860-e263-4a0f-b479-7dd1d505bffc`

```yaml
volume: pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71
workload: nextcloud/nextcloud-pg-1
creationTimestamp: "2026-06-09T12:00:06Z"
deletionTimestamp: "2026-06-10T12:00:27Z"
finalizers:
  - longhorn.io
status:
  creationTime: "2026-06-09T12:00:07Z"
  requestedTime: "2026-06-09T12:00:06Z"
  markRemoved: true
  readyToUse: false
  parent: ""
  children:
    hourly-v-5433dfe7-9e04-4cf2-baf3-ba843c993af5: true
```

Engine snapshot graph:

```text
hourly-v-ab404860...   removed=true   child=hourly-v-5433dfe7...
hourly-v-5433dfe7...   removed=false  parent=hourly-v-ab404860...
hourly-v-39648ea0...   removed=false  child=volume-head
```

## Recurring Job Context

The recurring snapshot job is:

```yaml
name: hourly-volume-snapshot
cron: "0 */6 * * *"
groups:
  - default
retain: 4
task: snapshot
concurrency: 3
```

The stuck snapshots are older than the latest `2026-06-10T12:00Z` snapshots:

```text
hourly-v-b0f27bfe-9a1a-40cf-8066-f5e98fac07ce   pvc-1c9d899c...   2026-06-10T12:00:22Z   readyToUse=true
hourly-v-39648ea0-8487-4cad-a406-f2a9269099c9   pvc-ca91dfa6...   2026-06-10T12:00:23Z   readyToUse=true
```

That makes the stuck tickets look like old cleanup state, not active snapshot work.

## Engine/Purge State Observed

For both remaining engines:

```text
currentState: running
currentImage: docker.io/longhornio/longhorn-engine:v1.11.2
snapshotPurgeStatus: null
purgeStatus:
  isPurging: false
  error: ""
```

No purge/delete errors for the two snapshot names were found in the last 30 minutes of Longhorn manager logs across all three `longhorn-manager` pods.

The volume owners were:

```text
pvc-1c9d899c...   ownerID=tc-prod-wk-yuka   currentNodeID=tc-prod-wk-yuka   attached healthy
pvc-ca91dfa6...   ownerID=tc-prod-wk-yuka   currentNodeID=tc-prod-wk-yuka   attached healthy
```

## Pending Pods While Yuka Was Cordoned

While yuka was left cordoned, replacements for several yuka-hosted pods remained pending because of anti-affinity, local-path affinity, or worker capacity constraints.

Observed pending set included:

```text
argocd/argocd-redis-ha-server-1
microblog-network/database-1
microblog-network/redis-ha-server-0
n8n/database-10
nextcloud/nextcloud-pg-1
nextcloud/redis-ha-haproxy-5599c5b547-8mrgl
nextcloud/redis-ha-server-1
toot-community/database-3
toot-community/elasticsearch-es-local-0
toot-community/redis-ha-haproxy-7747995786-hvn7k
toot-community/redis-ha-server-0
vault/vault-2
```

The services appeared to remain online because the important stateful sets/clusters still had other members.

## Working Hypothesis

The drain was blocked by stale Longhorn snapshot-controller attachment tickets for deleting snapshot CRs:

```text
Snapshot CR deleting + Longhorn finalizer still present
-> snapshot-controller attachment ticket remains
-> volume remains attached to yuka
-> engine remains in yuka instance-manager
-> Longhorn refuses to remove instance-manager PDB
-> kubectl drain cannot evict instance-manager
```

This is independent of the normal three-replica Longhorn safety check. It happens before `node-drain-policy` can decide whether remaining replicas are safe.

## Do Not Do Blindly

Do not blindly do any of these without a maintenance decision:

```text
kubectl drain --disable-eviction
kubectl delete pdb longhorn-system/instance-manager-...
kubectl delete pod longhorn-system/instance-manager-... --force
kubectl patch snapshots.longhorn.io ... -p '{"metadata":{"finalizers":[]}}'
kubectl patch volumeattachments.longhorn.io ... to remove tickets
```

Manual removal of snapshot-controller tickets may be the eventual fix, but only after confirming with Longhorn docs/source or UI that the marked-removed snapshots are safe and no purge is active.

## Suggested Next Investigation

Start read-only:

```sh
kubectl -n longhorn-system get snapshots.longhorn.io \
  hourly-v-705bdab9-bfcf-43af-ab49-201c2c7b7d6b \
  hourly-v-ab404860-e263-4a0f-b479-7dd1d505bffc \
  -o yaml

kubectl -n longhorn-system get volumeattachments.longhorn.io \
  pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170 \
  pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71 \
  -o yaml

kubectl -n longhorn-system get engines.longhorn.io \
  pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170-e-0 \
  pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71-e-0 \
  -o yaml
```

Check the Longhorn UI for those two volumes:

```text
nextcloud/data-redis-ha-server-1
nextcloud/nextcloud-pg-1
```

Look specifically for:

- snapshots stuck in deleting state;
- purge progress or purge errors;
- whether the two `2026-06-09T12:00Z` snapshots can be purged/deleted from UI;
- whether the snapshot-controller ticket disappears after purge/delete completes.

If the UI/source confirms the tickets are stale and no purge is active, the smallest possible live test is to remove only one snapshot-controller ticket for one volume and observe whether:

1. the Longhorn volume detaches from yuka;
2. the corresponding engine leaves the yuka instance-manager;
3. the Longhorn volume remains healthy;
4. the deleting Snapshot CR/finalizer state resolves or remains unchanged.

Do this only during an explicit maintenance window.

## Commands Used During Investigation

```sh
kubectl get instancemanagers.longhorn.io -n longhorn-system \
  instance-manager-244af33ad445c0ba68089f32e79bdd35 -o json

kubectl get volumeattachments.longhorn.io -n longhorn-system \
  pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170 \
  pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71 -o json

kubectl get snapshots.longhorn.io -n longhorn-system -o json

kubectl get engines.longhorn.io -n longhorn-system \
  pvc-1c9d899c-4da2-44b6-bfdd-d094149a8170-e-0 \
  pvc-ca91dfa6-3106-44c6-b08f-2bb7c9636c71-e-0 -o json

kubectl logs -n longhorn-system -l app=longhorn-manager --since=30m
```
