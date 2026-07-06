# Talos Worker Storage Repartitioning Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans before implementing this plan. Steps use checkbox (`- [ ]`) syntax for tracking. This is a future maintenance-window plan; do not apply live changes unless the operator explicitly reopens scope.

**Goal:** Recycle the bare-metal Talos workers into a storage layout where Talos runtime writes, node-local persistent volumes, and Longhorn replica storage no longer all contend through `/var`.

**Architecture:** Keep Talos OS/runtime on the system disk, move Rancher local-path PVs to an explicit Talos user volume mounted at `/var/mnt/local-path`, keep Longhorn on `/var/mnt/longhorn`, and use stable disk identity instead of `/dev/nvme*` names. With the current two-NVMe servers, split the non-system disk between `u-local-path` and `u-longhorn`; with future three-device nodes, put local-path and Longhorn on separate physical devices.

**Tech Stack:** OpenTofu, Talos Linux v1.13, Kubernetes, Rancher local-path-provisioner, Longhorn, CloudNativePG, ECK Elasticsearch, Argo CD/Kustomize.

---

## Current Evidence

This plan is based on the read-only investigation captured under:

- `support/io-yuka-hardware-20260630T120333Z/deep-dive/partition-planning-20260701/PARTITION-PLANNING-REVIEW.md`
- `support/io-yuka-hardware-20260630T120333Z/deep-dive/partition-planning-20260701/talos-disk-mount-summary.tsv`
- `support/io-yuka-hardware-20260630T120333Z/deep-dive/partition-planning-20260701/local-path-by-node.tsv`
- `support/io-yuka-hardware-20260630T120333Z/deep-dive/partition-planning-20260701/pvc-storage-placement.tsv`

Important repo facts:

- `platform/terraform.auto.tfvars` currently sets every metal worker `install_disk` to `/dev/nvme0n1`.
- `platform/cluster.tf` applies `platform/talos/patches/worker-longhorn-volume.yaml` to every metal worker.
- `platform/talos/patches/worker-longhorn-volume.yaml` provisions `u-longhorn` on `!system_disk` with `minSize: 1500GB`.
- `manifests/applications/local-path-storage/kustomization.yaml` points local-path at `/var/local-path-provisioner`.
- Longhorn node manifests use `/var/mnt/longhorn` with `storageReserved: 0`.

Important live facts:

| Node | `/var` | Longhorn | local-path requested |
| --- | --- | --- | ---: |
| `tc-prod-wk-yuka` | `/dev/nvme0n1p5` | `/dev/nvme1n1p1` | 730 Gi |
| `tc-prod-wk-dima` | `/dev/nvme0n1p5` | `/dev/nvme1n1p1` | 730 Gi |
| `tc-prod-wk-lyuba` | `/dev/nvme1n1p5` | `/dev/nvme0n1p1` | 680 Gi |

The `lyuba` inversion proves that `/dev/nvme0n1` is not a stable storage-role identity.

## Talos Constraints To Preserve

Official Talos disk-management behavior relevant to this design:

- `EPHEMERAL` is the system volume mounted at `/var` and stores container data, downloaded images, logs, and other runtime state.
- `EPHEMERAL` defaults to the system disk and grows to available space unless capped with `maxSize` and `grow: false`.
- `UserVolumeConfig` creates user volumes mounted at `/var/mnt/<name>`.
- `UserVolumeConfig` supports `diskSelector`, `minSize`, and `maxSize`.
- Volume provisioning settings only apply when a volume has not already been provisioned, so this migration requires recycled or wiped nodes.

References checked while writing this plan:

- `https://docs.siderolabs.com/talos/v1.11/configure-your-talos-cluster/storage-and-disk-management/disk-management/layout`
- `https://docs.siderolabs.com/talos/v1.11/configure-your-talos-cluster/storage-and-disk-management/disk-management/system`
- `https://docs.siderolabs.com/talos/v1.11/configure-your-talos-cluster/storage-and-disk-management/disk-management/user`
- `https://docs.siderolabs.com/talos/v1.11/configure-your-talos-cluster/storage-and-disk-management/disk-management/common`

## Target Layout

### Best Physical Layout

Use this if recycled nodes can gain a third storage device, or if future hardware can be ordered differently.

| Physical device | Talos volume | Mount | Suggested size | Contents |
| --- | --- | --- | ---: | --- |
| System NVMe | `EPHEMERAL` | `/var` | 250-400 GiB, `grow: false` | Talos runtime, containerd, kubelet, logs, emptyDir/runtime churn |
| Local-data NVMe | `u-local-path` | `/var/mnt/local-path` | 1.2-1.6 TB, leave 10-20% spare | CNPG data/WAL PVCs, Elasticsearch local data, Vault raft/audit local PVs |
| Replicated-storage NVMe | `u-longhorn` | `/var/mnt/longhorn` | 1.2-1.6 TB, plus Longhorn reserve | Longhorn replica data |
| Optional WAL NVMe | `u-local-wal` | `/var/mnt/local-wal` | 150-300 GiB | Only if a separate WAL storage class/provisioner is created |

This is the only layout that gives real physical I/O isolation between database local PVs and Longhorn replicas. Separate partitions on one SSD help capacity management, but they do not isolate latency when the physical device queue is saturated.

### Recommended Current Two-NVMe Layout

Use this if the current three workers keep two 1.92 TB NVMe drives each.

| Role | Talos volume | Mount | Suggested provisioning | Contents | Notes |
| --- | --- | --- | --- | --- | --- |
| OS/runtime | `EPHEMERAL` | `/var` | `minSize: 100GiB`, `maxSize: 300GiB`, `grow: false`, `diskSelector: system_disk` | containerd, kubelet, pod logs, runtime state | Do not place local persistent app data here. Unused capacity on the system SSD is intentional spare. |
| Local PVs | `u-local-path` | `/var/mnt/local-path` | `minSize: 1000GB`, `maxSize: 1100GB`, `grow: false`, selector for the storage disk | local-path PVCs | Sized from current 680-730 Gi requested per node plus headroom. |
| Longhorn | `u-longhorn` | `/var/mnt/longhorn` | `minSize: 600GB`, `maxSize: 650GB`, `grow: false`, same storage-disk selector | Longhorn replicas | Add Longhorn `storageReserved` and verify this still fits actual Longhorn usage. |
| Spare | unallocated | none | about 150GB+ | none | Wear/capacity buffer and emergency room. |

This removes the observed `/var` contention between container runtime bursts and database local PVs. It does not isolate local-path from Longhorn, because both still share the second physical SSD. If Longhorn contention remains material after this migration, the next fix is physical separation or node-role separation, not more partitioning.

## Stable Disk Identity

Do not use `/dev/nvme0n1` or `/dev/nvme1n1` as the long-term source of truth.

Use either Talos `machine.install.diskSelector` for installation or stable `/dev/disk/by-id` symlinks after validating them on the installer. Use Talos volume `diskSelector.match` expressions based on `disk.serial`, `disk.wwid`, or an exact stable symlink.

The captured 2026-07-01 disk identities are examples only; reconfirm before any recycle:

| Node IP | Device | Model | Serial | WWID |
| --- | --- | --- | --- | --- |
| `136.243.1.98` | `nvme0n1` | `SAMSUNG MZQLB1T9HAJR-00007` | `S439NC0R303802` | `eui.34333930523038020025384300000008` |
| `136.243.1.98` | `nvme1n1` | `SAMSUNG MZQLB1T9HAJR-00007` | `S439NC0R303804` | `eui.34333930523038040025384300000008` |
| `148.251.81.14` | `nvme0n1` | `KXD51RUE1T92 TOSHIBA` | `60DS107VT7RM` | `eui.00000000000000138ce38e02001afb9a` |
| `148.251.81.14` | `nvme1n1` | `KXD51RUE1T92 TOSHIBA` | `60DS102VT7RM` | `eui.00000000000000138ce38e02001af973` |
| `5.9.13.35` | `nvme0n1` | `SAMSUNG MZQLB1T9HAJR-00007` | `S439NA0N407833` | `eui.343339304e4078330025384100000007` |
| `5.9.13.35` | `nvme1n1` | `SAMSUNG MZQLB1T9HAJR-00007` | `S439NA0N407836` | `eui.343339304e4078360025384100000007` |

## Future File Changes

Create:

- `platform/talos/patches/worker-ephemeral-volume.yaml` or `.tftpl`
- `platform/talos/patches/worker-local-path-volume.yaml.tftpl`
- `platform/talos/patches/worker-longhorn-volume.yaml.tftpl` replacing the fixed YAML

Modify:

- `platform/variables.tf`
  - Extend `metal_nodes` with explicit disk-role identity:
    - `install_disk_selector`
    - `system_disk_match` if needed
    - `storage_disk_match`
    - optional per-node size overrides
- `platform/terraform.auto.tfvars`
  - Replace `/dev/nvme0n1` install disks with stable selectors.
  - Assign the intended system and storage disk per node.
- `platform/cluster.tf`
  - Render the new Talos volume templates per worker.
  - Use `machine.install.diskSelector` instead of a hardcoded device path where possible.
- `platform/talos/patches/worker-metal-install-configuration.yaml`
  - Convert to a template that can render `diskSelector`.
- `manifests/applications/local-path-storage/kustomization.yaml`
  - Change local-path default from `/var/local-path-provisioner` to `/var/mnt/local-path`.
- `manifests/applications/longhorn/nodes/tc-prod-wk-*.yaml`
  - Keep `path: /var/mnt/longhorn`.
  - Set non-zero `storageReserved` after calculating actual Longhorn usage. Start with 10-15% of the Longhorn volume capacity unless the preflight sizing says otherwise.

Example Talos documents to template later:

```yaml
apiVersion: v1alpha1
kind: VolumeConfig
name: EPHEMERAL
provisioning:
  diskSelector:
    match: system_disk
  minSize: 100GiB
  maxSize: 300GiB
  grow: false
```

```yaml
apiVersion: v1alpha1
kind: UserVolumeConfig
name: local-path
provisioning:
  diskSelector:
    match: ${storage_disk_match}
  minSize: 1000GB
  maxSize: 1100GB
  grow: false
```

```yaml
apiVersion: v1alpha1
kind: UserVolumeConfig
name: longhorn
provisioning:
  diskSelector:
    match: ${storage_disk_match}
  minSize: 600GB
  maxSize: 650GB
  grow: false
```

## Non-Negotiable Migration Rules

- Recycle one worker at a time.
- Do not recycle a node hosting the active `toot-community/database` primary until CNPG has switched primary elsewhere and caught up.
- Do not treat local-path PVs as movable storage. Existing PVs contain an absolute node-local path and must be rebuilt or restored through their owning operator.
- Do not manually edit PV `.spec.local.path` to pretend data moved.
- Do not wipe any node until CNPG backups, Vault raft health, Elasticsearch shard health, and Longhorn replica health are explicitly recorded.
- Do not rely on Argo applying the local-path path change to migrate old PVs. It only affects future local-path provisioning.
- Keep old evidence and command output in a new dated support folder for the maintenance window.

## Implementation Phases

### Phase 0: Final Preflight

- [ ] Pick the maintenance window and freeze unrelated infrastructure changes.
- [ ] Create a fresh branch named `codex/talos-worker-storage-repartitioning`.
- [ ] Capture current repo status with `git -c core.fsmonitor=false status --short`.
- [ ] Capture current PVC/PV placement:
  - `kubectl get pvc -A -o json`
  - `kubectl get pv -o json`
- [ ] Capture current Talos storage state for every worker:
  - `talosctl -n <ip> get disks -o yaml`
  - `talosctl -n <ip> get discoveredvolumes -o yaml`
  - `talosctl -n <ip> get volumestatus -o yaml`
  - `talosctl -n <ip> get mountstatus -o yaml`
- [ ] Capture Longhorn node disk usage and replica distribution.
- [ ] Confirm Longhorn actual usage fits the proposed 600-650GB per-node volume, including snapshot and rebuild headroom.
- [ ] Confirm all CNPG clusters using local-path have recent, successful backups and healthy replication.
- [ ] Confirm Elasticsearch cluster health is green and has enough replicas to lose one local data path.
- [ ] Confirm Vault raft has quorum, fresh raft snapshots, and an explicit rejoin/removal procedure.

### Phase 1: Git-Only Configuration Work

- [ ] Add Talos `EPHEMERAL` cap patch for workers.
- [ ] Add Talos `local-path` user volume patch.
- [ ] Convert the Longhorn Talos user volume patch to a template with `maxSize` and stable disk selector.
- [ ] Convert metal worker install configuration to stable install disk selection.
- [ ] Update `metal_nodes` variable schema and tfvars.
- [ ] Change local-path provisioner default path to `/var/mnt/local-path`.
- [ ] Add non-zero Longhorn `storageReserved` after the Phase 0 sizing check.
- [ ] Document the exact selected disk roles per node in `platform/README.md` or a small storage-layout note.

### Phase 2: Render And Validate

- [ ] Run OpenTofu formatting:
  - `tofu -chdir=platform fmt -check -diff`
- [ ] Run backend-free OpenTofu validation:
  - `TF_DATA_DIR=/tmp/tc-platform-tfdata-storage tofu -chdir=platform init -backend=false -input=false`
  - `TF_DATA_DIR=/tmp/tc-platform-tfdata-storage tofu -chdir=platform validate`
- [ ] Render local-path:
  - `kubectl kustomize --enable-helm manifests/applications/local-path-storage`
- [ ] Render Longhorn:
  - `kubectl kustomize --enable-helm manifests/applications/longhorn`
- [ ] Render or inspect the Talos worker patch set and confirm each worker has:
  - `VolumeConfig/EPHEMERAL`
  - `UserVolumeConfig/local-path`
  - `UserVolumeConfig/longhorn`
  - stable install disk selection
- [ ] Stop if any rendered worker can select the same physical disk for system and app-data roles unintentionally.

### Phase 3: Per-Node Recycle Procedure

Repeat this phase for one worker at a time. Start with the lowest-risk worker at the time of the window, not with a hardcoded node name.

- [ ] Verify the node is not hosting the active `toot-community/database` primary.
- [ ] Move or rebuild local-path workloads away from the node by workload type:
  - CNPG: switchover primary away if needed, ensure a healthy replica elsewhere, then use CNPG-supported instance/PVC replacement or restore.
  - Elasticsearch: verify green health, remove one local data copy, and let ECK/shard allocation rebuild.
  - Vault: keep raft quorum, remove/rejoin one member at a time, and preserve the snapshot trail.
  - Smaller CNPG users such as `n8n` and `microblog-network`: use the same CNPG backup/replica gate before deleting any local PV.
- [ ] Disable Longhorn scheduling on the node and evict replicas if required.
- [ ] Wait until Longhorn volumes are healthy and replica count is acceptable without this node.
- [ ] Cordon and drain the node only after local PV consumers have a safe migration path:
  - `kubectl cordon <node>`
  - `kubectl drain <node> --ignore-daemonsets --delete-emptydir-data`
- [ ] Reinstall or reset the Talos worker with the new rendered machine configuration.
- [ ] On first boot, verify Talos volumes:
  - `EPHEMERAL` mounted at `/var` with the intended capped size.
  - `u-local-path` mounted at `/var/mnt/local-path`.
  - `u-longhorn` mounted at `/var/mnt/longhorn`.
- [ ] Verify the local-path provisioner can create a new test PVC on `/var/mnt/local-path`.
- [ ] Re-enable Longhorn scheduling and confirm replicas rebuild.
- [ ] Recreate or restore the local-path workload instances for this node.
- [ ] Wait for application health, CNPG replication, Elasticsearch shard recovery, Vault quorum, and Longhorn health before moving to the next node.

### Phase 4: Post-Migration Proof

- [ ] Confirm no new local-path PVs are provisioned under `/var/local-path-provisioner`.
- [ ] Confirm all rebuilt local-path PVs use `/var/mnt/local-path`.
- [ ] Confirm `talosctl get mountstatus` on every worker shows:
  - `/var` from `EPHEMERAL`
  - `/var/mnt/local-path` from `u-local-path`
  - `/var/mnt/longhorn` from `u-longhorn`
- [ ] Confirm Longhorn usable capacity and reserved capacity match the plan.
- [ ] Capture Prometheus evidence for at least one normal workload day:
  - device write latency for the system disk and storage disk
  - weighted I/O time
  - write IOPS and throughput
  - node iowait
  - PostgreSQL checkpoint/write latency if available
- [ ] Repeat the previously used fio-style proof only during an approved maintenance window.
- [ ] Compare post-migration `/var` latency against the support-case baseline.

## Rollback Strategy

Before any node is wiped:

- Revert the Git changes or stop the rollout.
- No persistent data should have been changed yet except newly created test PVCs.

After one node is recycled:

- Stop the rollout.
- Keep the remaining nodes on the old layout.
- Either reinstall the recycled node back to the old layout or continue with the new layout only after application health is proven.
- Restore local-path data only from the operator-supported source: CNPG replica/backup, Elasticsearch shard replicas, Vault raft snapshot/member rejoin, or application backup. Do not attempt to recover by editing local PV paths.

After two or more nodes are recycled:

- Treat rollback as a restore project, not a simple config revert.
- Preserve all evidence and decide whether to finish the migration or restore from backups.

## Open Decisions Before Execution

- [ ] Confirm whether future hardware can have three storage devices. If yes, choose the three-device layout and avoid splitting local-path and Longhorn on one SSD.
- [ ] Confirm Longhorn capacity requirements with actual used bytes, snapshots, and replica policy before accepting a 600-650GB volume.
- [ ] Decide whether to keep Vault on local-path or move it to a layout with clearer recovery semantics.
- [ ] Decide whether Elasticsearch should remain on local-path or move to Longhorn after the `/var` contention is removed.
- [ ] Decide whether a separate WAL storage class is worth the operational complexity. It only helps if backed by a separate physical device.

## Success Criteria

- Talos runtime churn under `/var` no longer shares the same filesystem or block partition as local-path PVs.
- New local-path PVs land under `/var/mnt/local-path`.
- Longhorn uses `/var/mnt/longhorn` with explicit capacity reservation.
- Install and volume placement use stable disk identity, not `/dev/nvme*` order.
- Normal workload periods no longer show the previous `/var` write-latency spikes from container runtime bursts overlapping database local PV I/O.
