#!/usr/bin/env bash
set -euo pipefail

# Upgrades Talos nodes sequentially while waiting for node, Longhorn, and CNPG health.
# Usage:
#   TARGET_VERSION=<talosVersion> ./upgrade-talos.sh [--yes] [--even-if-newer] node1 node2
#   ./upgrade-talos.sh [--yes] [--even-if-newer] <talosVersion> node1 node2
# Environment:
#   TARGET_VERSION (optional if passed as first arg)
#   NODES                 space/comma separated list if not passed as args
#   FACTORY_BASE          base URL for talos factory (default: https://factory.talos.dev)
#   UPGRADE_TIMEOUT       timeout for talosctl upgrade (default: 30m)
#   NODE_READY_TIMEOUT_SECONDS  legacy fallback for Talos API and Kubernetes Ready waits (default: 3600)
#   TALOS_API_TIMEOUT_SECONDS   timeout waiting for Talos API after reboot (default: NODE_READY_TIMEOUT_SECONDS)
#   KUBE_READY_TIMEOUT_SECONDS  timeout waiting for Kubernetes Ready/version (default: NODE_READY_TIMEOUT_SECONDS)
#   LONGHORN_TIMEOUT_SECONDS    timeout waiting for Longhorn volumes (default: 3600)
#   CNPG_TIMEOUT_SECONDS        timeout waiting for CNPG clusters (default: 3600)
#   DRAIN_TIMEOUT               timeout passed to kubectl drain (default: 30m)
#   CHECK_INTERVAL_SECONDS      poll interval (default: 10)
#   PRESERVE_NODE_ORDER         keep input node order instead of sorting by CNPG primary count (default: false)

UPGRADE_TIMEOUT="${UPGRADE_TIMEOUT:-30m}"
NODE_READY_TIMEOUT_SECONDS="${NODE_READY_TIMEOUT_SECONDS:-3600}"
TALOS_API_TIMEOUT_SECONDS="${TALOS_API_TIMEOUT_SECONDS:-${NODE_READY_TIMEOUT_SECONDS}}"
KUBE_READY_TIMEOUT_SECONDS="${KUBE_READY_TIMEOUT_SECONDS:-${NODE_READY_TIMEOUT_SECONDS}}"
LONGHORN_TIMEOUT_SECONDS="${LONGHORN_TIMEOUT_SECONDS:-3600}"
CNPG_TIMEOUT_SECONDS="${CNPG_TIMEOUT_SECONDS:-3600}"
DRAIN_TIMEOUT="${DRAIN_TIMEOUT:-30m}"
CHECK_INTERVAL_SECONDS="${CHECK_INTERVAL_SECONDS:-10}"
FACTORY_BASE="${FACTORY_BASE:-https://factory.talos.dev}"
PRESERVE_NODE_ORDER="${PRESERVE_NODE_ORDER:-false}"

log() {
  local level="$1"; shift
  printf '[%s] [%s] %s\n' "$(date +%H:%M:%S)" "${level}" "$*"
}

fatal() {
  log "ERROR" "$@"
  exit 1
}

usage() {
  cat <<'USAGE'
Upgrade Talos nodes sequentially.

Examples:
  TARGET_VERSION=v1.6.4 ./upgrade-talos.sh node1 node2
  ./upgrade-talos.sh v1.6.4 node1 node2
  ./upgrade-talos.sh --yes v1.6.4

Environment:
  TARGET_VERSION                  target Talos version (fallback to first argument)
  NODES                           space/comma separated node names (fallback to args)
  FACTORY_BASE                    base URL for talos factory (default: https://factory.talos.dev)
  UPGRADE_TIMEOUT                 timeout passed to talosctl upgrade (default: 30m)
  NODE_READY_TIMEOUT_SECONDS      legacy fallback for Talos API and Kubernetes Ready waits (default: 3600)
  TALOS_API_TIMEOUT_SECONDS       timeout waiting for Talos API after reboot (default: NODE_READY_TIMEOUT_SECONDS)
  KUBE_READY_TIMEOUT_SECONDS      timeout waiting for Kubernetes Ready + version (default: NODE_READY_TIMEOUT_SECONDS)
  LONGHORN_TIMEOUT_SECONDS        timeout waiting for Longhorn health (default: 3600)
  CNPG_TIMEOUT_SECONDS            timeout waiting for all CNPG clusters (default: 3600)
  DRAIN_TIMEOUT                   timeout passed to kubectl drain (default: 30m)
  CHECK_INTERVAL_SECONDS          polling interval (default: 10)
  PRESERVE_NODE_ORDER             keep input node order instead of sorting by CNPG primary count (default: false)

Flags:
  --yes                perform the upgrade (default is dry-run)
  --even-if-newer      do not skip nodes already on same/newer version
  -h, --help           show this help
USAGE
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fatal "Missing required command: $1"
}

is_true() {
  case "${1:-}" in
    1|true|TRUE|yes|YES|y|Y)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Resolve arguments and inputs
DRY_RUN=true
EVEN_IF_NEWER=false

POSITIONAL=()
while (($# > 0)); do
  case "$1" in
    --yes)
      DRY_RUN=false
      shift
      ;;
    --even-if-newer)
      EVEN_IF_NEWER=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      fatal "Unknown flag: $1"
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

set -- "${POSITIONAL[@]}" "$@"

TARGET_VERSION="${TARGET_VERSION:-}"
if [[ -z "${TARGET_VERSION}" ]]; then
  if (($# == 0)); then
    usage
    fatal "TARGET_VERSION is required (env or first argument)"
  fi
  TARGET_VERSION="$1"
  shift
fi

if (($# > 0)); then
  NODE_NAMES=("$@")
elif [[ -n "${NODES:-}" ]]; then
  IFS=', ' read -r -a NODE_NAMES <<<"${NODES//,/ }"
else
  NODE_NAMES=()
fi

TARGET_VERSION_NUM="${TARGET_VERSION#v}"

discover_nodes() {
  mapfile -t NODE_NAMES < <(kubectl get nodes -o json | jq -r '.items[].metadata.name' 2>/dev/null)
  if ((${#NODE_NAMES[@]} == 0)); then
    fatal "No nodes found via kubectl; provide node names or set NODES"
  fi
  log "INFO" "Discovered nodes from Kubernetes: ${NODE_NAMES[*]}"
}

require_cmd kubectl
require_cmd talosctl
require_cmd jq
require_cmd yq

factory_host="${FACTORY_BASE#*://}"
factory_host="${factory_host%/}"
if [[ -z "${factory_host}" ]]; then
  factory_host="factory.talos.dev"
fi

wait_for_condition() {
  local description="$1"
  local timeout_secs="$2"
  local interval_secs="$3"
  shift 3

  if (($# == 0)); then
    fatal "wait_for_condition: missing command for '${description}'"
  fi

  local cmd=("$@")
  local start end output
  start=$(date +%s)
  while true; do
    if output=$("${cmd[@]}" 2>&1); then
      [[ -n "${output}" ]] && log "INFO" "${output}"
      return 0
    fi
    end=$(date +%s)
    if (( end - start >= timeout_secs )); then
      log "ERROR" "Timed out waiting for ${description} after ${timeout_secs}s"
      [[ -n "${output:-}" ]] && log "ERROR" "${output}"
      return 1
    fi
    [[ -n "${output:-}" ]] && log "WARN" "${output}"
    log "INFO" "Waiting for ${description} (sleep ${interval_secs}s)"
    sleep "${interval_secs}"
  done
}

extract_node_ip() {
  jq -r '
    (.status.addresses // []) as $addrs
    | if ($addrs | type) == "array" then
        (
          $addrs
          | map(select(type=="object") | select(.type=="InternalIP") | .address)
          | first
        )
        // (
          $addrs
          | map(select(type=="object") | select(.type=="ExternalIP") | .address)
          | first
        )
      elif ($addrs | type) == "object" then
        $addrs.InternalIP // $addrs.ExternalIP
      else
        ""
      end
      // ""
  ' <<<"$1"
}

extract_schematic_id() {
  jq -r '
    .metadata.annotations["extensions.talos.dev/schematic"]
    // .metadata.labels["extensions.talos.dev/schematic"]
    // ""
  ' <<<"$1"
}

talos_api_ready() {
  local node_ip="$1"
  talosctl -n "${node_ip}" version >/dev/null
}

extract_version_number() {
  local raw="$1"
  local ver
  ver=$(grep -oE 'v?[0-9]+(\.[0-9]+){1,3}' <<<"${raw}" | head -n1 || true)
  echo "${ver#v}"
}

version_ge() {
  local a="$1" b="$2"
  [[ -z "${a}" || -z "${b}" ]] && return 1
  local max
  max=$(printf '%s\n%s\n' "${a}" "${b}" | sort -V | tail -n1)
  [[ "${max}" == "${a}" ]]
}

resolve_installer_image() {
  local node_ip="$1"
  local schematic_id="$2"

  local mc_image base_image
  mc_image=""
  # The machineconfig spec can be a JSON string or object; jq -r .spec normalizes both.
  # The config may contain multiple YAML documents; use yq ea to select the one with machine.install.image
  mc_image=$(talosctl -n "${node_ip}" get machineconfig -o json 2>/dev/null \
    | jq -r '.spec' 2>/dev/null \
    | yq ea 'select(.machine.install.image) | .machine.install.image' 2>/dev/null \
    || true)

  if [[ -n "${mc_image}" ]]; then
    base_image="${mc_image%%:*}"
    log "INFO" "Installer image base from machineconfig: ${base_image}" >&2
    echo "${base_image}:${TARGET_VERSION}"
    return 0
  fi

  log "ERROR" "Unable to determine installer image from machineconfig for ${node_ip}" >&2
  log "ERROR" "Cannot proceed without a valid installer image. Ensure the node's machineconfig contains machine.install.image" >&2
  return 1
}

node_ready_and_version() {
  local node_name="$1"
  local target_version="$2"
  local node_json
  if ! node_json=$(kubectl get node "${node_name}" -o json 2>/dev/null); then
    return 1
  fi
  local ready os_image
  ready=$(jq -r '[.status.conditions[]? | select(.type=="Ready").status][0] // ""' <<<"${node_json}")
  os_image=$(jq -r '.status.nodeInfo.osImage // ""' <<<"${node_json}")
  if [[ "${ready}" == "True" && "${os_image}" == *"${target_version}"* ]]; then
    return 0
  fi
  return 1
}

cnpg_primary_placements() {
  local clusters_json pods_json
  if ! clusters_json=$(kubectl get clusters.postgresql.cnpg.io -A -o json 2>/dev/null); then
    echo "Unable to query CNPG clusters" >&2
    return 1
  fi
  if ! pods_json=$(kubectl get pods -A -l cnpg.io/podRole=instance -o json 2>/dev/null); then
    echo "Unable to query CNPG instance pods" >&2
    return 1
  fi

  jq -n -r --argjson clusters "${clusters_json}" --argjson pods "${pods_json}" '
    ($pods.items
      | map({
          key: "\(.metadata.namespace)/\(.metadata.name)",
          value: {
            node: (.spec.nodeName // "unknown"),
            role: (.metadata.labels["cnpg.io/instanceRole"] // ""),
            phase: (.status.phase // "")
          }
        })
      | from_entries) as $podByName |
    $clusters.items[]? |
    .metadata.namespace as $namespace |
    .metadata.name as $cluster |
    (.spec.instances // 0) as $instances |
    (.status.readyInstances // 0) as $readyInstances |
    (.status.phase // "") as $phase |
    (.status.currentPrimary // "") as $currentPrimary |
    (.status.targetPrimary // "") as $targetPrimary |
    (.status.timelineID // "") as $timelineID |
    ($podByName["\($namespace)/\($currentPrimary)"] // {}) as $primaryPod |
    "\($primaryPod.node // "unknown")\t\($namespace)/\($cluster)\t\($currentPrimary)\t\($targetPrimary)\t\($readyInstances)/\($instances)\t\($phase)\t\($timelineID)"
  '
}

local_path_pvc_placements() {
  local pv_json
  if ! pv_json=$(kubectl get pv -o json 2>/dev/null); then
    echo "Unable to query persistent volumes" >&2
    return 1
  fi

  jq -r '
    .items[]? |
    select(.spec.storageClassName == "local-path") |
    (.spec.claimRef.namespace // "") as $namespace |
    (.spec.claimRef.name // "") as $claim |
    ([
      .spec.nodeAffinity.required.nodeSelectorTerms[]?.matchExpressions[]? |
      select(.key == "kubernetes.io/hostname") |
      .values[]?
    ][0] // "unknown") as $node |
    "\($node)\t\($namespace)/\($claim)\t\(.metadata.name)"
  ' <<<"${pv_json}"
}

longhorn_volume_summary() {
  local vols_json pvc_json
  if ! vols_json=$(kubectl -n longhorn-system get volumes.longhorn.io -o json 2>/dev/null); then
    echo "Unable to query Longhorn volumes" >&2
    return 1
  fi
  if ! pvc_json=$(kubectl get pvc -A -o json 2>/dev/null); then
    echo "Unable to query PVCs" >&2
    return 1
  fi

  jq -n -r --argjson vols "${vols_json}" --argjson pvcs "${pvc_json}" '
    ($pvcs.items
      | map({
          key: "\(.metadata.namespace)/\(.metadata.name)",
          value: (.spec.storageClassName // "unknown")
        })
      | from_entries) as $storageClassByPVC |
    [
      $vols.items[]? |
      (.status.kubernetesStatus.namespace // "") as $namespace |
      (.status.kubernetesStatus.pvcName // "") as $pvc |
      {
        owner: (.status.ownerID // .spec.nodeID // "unknown"),
        storageClass: ($storageClassByPVC["\($namespace)/\($pvc)"] // "unknown")
      }
    ] as $volumes |
    if ($volumes | length) == 0 then
      "none\tunknown\t0"
    else
      $volumes
      | sort_by([.owner, .storageClass])
      | group_by([.owner, .storageClass])[]
      | "\(.[0].owner)\t\(.[0].storageClass)\t\(length)"
    end
  '
}

longhorn_volumes_healthy() {
  local vols_json pvc_json
  if ! vols_json=$(kubectl -n longhorn-system get volumes.longhorn.io -o json 2>/dev/null); then
    echo "Unable to query Longhorn volumes" >&2
    return 1
  fi
  if ! pvc_json=$(kubectl get pvc -A -o json 2>/dev/null); then
    echo "Unable to query PVCs" >&2
    return 1
  fi

  local total
  total=$(jq -r '.items | length' <<<"${vols_json}")

  local unhealthy
  unhealthy=$(jq -n -r --argjson vols "${vols_json}" --argjson pvcs "${pvc_json}" '
    ($pvcs.items
      | map({
          key: "\(.metadata.namespace)/\(.metadata.name)",
          value: (.spec.storageClassName // "unknown")
        })
      | from_entries) as $storageClassByPVC |
    $vols.items[]? |
    (.status.kubernetesStatus.namespace // "") as $namespace |
    (.status.kubernetesStatus.pvcName // "") as $pvc |
    (.status.robustness // "") as $robustness |
    ([.status.conditions[]? | select(.type == "Scheduled") | .status][0] // "") as $scheduled |
    select((($robustness | ascii_downcase) != "healthy") or ($scheduled != "True")) |
    ([.status.kubernetesStatus.workloadsStatus[]? |
      "\(.workloadType)/\(.workloadName) pod=\(.podName) status=\(.podStatus)"
    ] | join(", ")) as $workloads |
    "\(.metadata.name): namespace=\($namespace), pvc=\($pvc), storageClass=\($storageClassByPVC["\($namespace)/\($pvc)"] // "unknown"), workload=\($workloads // "unknown"), robustness=\($robustness), state=\(.status.state // ""), scheduled=\($scheduled), owner=\(.status.ownerID // "unknown"), currentNode=\(.status.currentNodeID // "unknown"), desiredNode=\(.spec.nodeID // "unknown"), replicas=\(.spec.numberOfReplicas // "unknown"), frontend=\(.spec.frontend // "unknown"), frontendDisabled=\(.spec.disableFrontend // "unknown")"
  ')
  if [[ -n "${unhealthy}" ]]; then
    echo "Longhorn volumes not healthy:"
    echo "${unhealthy}"
    return 1
  fi
  echo "Longhorn volumes healthy: ${total} volumes"
  return 0
}

cnpg_clusters_healthy() {
  local clusters_json
  if ! clusters_json=$(kubectl get clusters.postgresql.cnpg.io -A -o json 2>/dev/null); then
    echo "Unable to query CNPG clusters" >&2
    return 1
  fi

  local count
  count=$(jq -r '.items | length' <<<"${clusters_json}")
  if ((count == 0)); then
    echo "No CNPG clusters found"
    return 0
  fi

  local unhealthy
  unhealthy=$(jq -r '
    .items[]? |
    .metadata.namespace as $namespace |
    .metadata.name as $name |
    (.spec.instances // 0) as $instances |
    (.status.readyInstances // 0) as $readyInstances |
    (.status.phase // "") as $phase |
    (.status.currentPrimary // "") as $currentPrimary |
    (.status.targetPrimary // "") as $targetPrimary |
    ([.status.conditions[]? | select(.type == "Ready") | .status][0] // "") as $readyCondition |
    select(
      ($instances == 0) or
      ($readyInstances != $instances) or
      ($readyCondition != "True") or
      (($phase | ascii_downcase | contains("healthy")) | not) or
      ($currentPrimary == "") or
      ($targetPrimary == "") or
      ($currentPrimary != $targetPrimary)
    ) |
    "\($namespace)/\($name): readyInstances=\($readyInstances)/\($instances), Ready=\($readyCondition), phase=\($phase), currentPrimary=\($currentPrimary), targetPrimary=\($targetPrimary)"
  ' <<<"${clusters_json}")

  if [[ -n "${unhealthy}" ]]; then
    echo "CNPG clusters not healthy:"
    echo "${unhealthy}"
    return 1
  fi

  echo "CNPG clusters healthy:"
  jq -r '
    .items[]? |
    "\(.metadata.namespace)/\(.metadata.name): readyInstances=\(.status.readyInstances // 0)/\(.spec.instances // 0), primary=\(.status.currentPrimary // "")"
  ' <<<"${clusters_json}"
  return 0
}

order_nodes_by_cnpg_primary_count() {
  if is_true "${PRESERVE_NODE_ORDER}"; then
    log "INFO" "Preserving requested node order"
    return 0
  fi

  local placements ordered
  if ! placements=$(cnpg_primary_placements); then
    fatal "Unable to compute CNPG primary placement for role-aware node ordering"
  fi

  ordered=$(
    for idx in "${!NODE_NAMES[@]}"; do
      local node count
      node="${NODE_NAMES[$idx]}"
      count=$(awk -F '\t' -v node="${node}" '$1 == node {count++} END {print count + 0}' <<<"${placements}")
      printf '%s\t%s\t%s\n' "${count}" "${idx}" "${node}"
    done | sort -n -k1,1 -n -k2,2 | cut -f3
  )

  mapfile -t NODE_NAMES <<<"${ordered}"
  log "INFO" "Role-aware node order: ${NODE_NAMES[*]}"
}

choose_next_node_by_cnpg_primary_count() {
  local nodes=("$@")
  if ((${#nodes[@]} == 0)); then
    fatal "choose_next_node_by_cnpg_primary_count: no nodes provided"
  fi

  if is_true "${PRESERVE_NODE_ORDER}"; then
    printf '%s\n' "${nodes[0]}"
    return 0
  fi

  local placements ordered
  if ! placements=$(cnpg_primary_placements); then
    fatal "Unable to compute CNPG primary placement for next-node selection"
  fi

  ordered=$(
    for idx in "${!nodes[@]}"; do
      local node count
      node="${nodes[$idx]}"
      count=$(awk -F '\t' -v node="${node}" '$1 == node {count++} END {print count + 0}' <<<"${placements}")
      printf '%s\t%s\t%s\n' "${count}" "${idx}" "${node}"
    done | sort -n -k1,1 -n -k2,2 | cut -f3 | head -n1
  )

  printf '%s\n' "${ordered}"
}

cnpg_node_drain_prereqs() {
  local node_name="$1"

  local clusters_json pods_json pdbs_json
  if ! clusters_json=$(kubectl get clusters.postgresql.cnpg.io -A -o json 2>/dev/null); then
    echo "Unable to query CNPG clusters" >&2
    return 1
  fi
  if ! pods_json=$(kubectl get pods -A -l cnpg.io/podRole=instance -o json 2>/dev/null); then
    echo "Unable to query CNPG instance pods" >&2
    return 1
  fi
  if ! pdbs_json=$(kubectl get pdb -A -o json 2>/dev/null); then
    echo "Unable to query PodDisruptionBudgets" >&2
    return 1
  fi

  local checks
  checks=$(jq -n -r --arg node "${node_name}" --argjson clusters "${clusters_json}" --argjson pods "${pods_json}" --argjson pdbs "${pdbs_json}" '
    def pod_ready:
      ((.status.phase // "") == "Running")
      and ((.metadata.deletionTimestamp // "") == "")
      and (([.status.conditions[]? | select(.type == "Ready").status][0] // "") == "True")
      and (((.status.containerStatuses // []) | length) > 0)
      and (((.status.containerStatuses // []) | all(.ready == true)));

    def selector_matches($selector; $labels):
      (($selector.matchLabels // {}) | to_entries | all(. as $label | ($labels[$label.key] // null) == $label.value))
      and
      (($selector.matchExpressions // []) | all(
        . as $expr |
        if $expr.operator == "In" then
          (($labels[$expr.key] // null) as $value | ($value != null and (($expr.values // []) | index($value) != null)))
        elif $expr.operator == "NotIn" then
          (($labels[$expr.key] // null) as $value | ($value == null or (($expr.values // []) | index($value) == null)))
        elif $expr.operator == "Exists" then
          ($labels | has($expr.key))
        elif $expr.operator == "DoesNotExist" then
          (($labels | has($expr.key)) | not)
        else
          false
        end
      ));

    ($pods.items
      | map({
          key: "\(.metadata.namespace)/\(.metadata.name)",
          value: {
            name: (.metadata.name // "unknown"),
            node: (.spec.nodeName // "unknown"),
            role: (.metadata.labels["cnpg.io/instanceRole"] // ""),
            labels: (.metadata.labels // {}),
            ready: (pod_ready),
            phase: (.status.phase // "")
          }
        })
      | from_entries) as $podByName |
    ($pdbs.items
      | map({
          key: "\(.metadata.namespace)/\(.metadata.name)",
          value: {
            generation: (.metadata.generation // -1),
            disruptionsAllowed: (.status.disruptionsAllowed // -1),
            currentHealthy: (.status.currentHealthy // -1),
            desiredHealthy: (.status.desiredHealthy // -1),
            expectedPods: (.status.expectedPods // -1),
            observedGeneration: (.status.observedGeneration // -1),
            selector: (.spec.selector // {})
          }
        })
      | from_entries) as $pdbByName |
    $clusters.items[]? |
    .metadata.namespace as $namespace |
    .metadata.name as $cluster |
    (.spec.instances // 0) as $instances |
    (.status.readyInstances // 0) as $readyInstances |
    (.status.currentPrimary // "") as $currentPrimary |
    (.status.targetPrimary // "") as $targetPrimary |
    ($podByName["\($namespace)/\($currentPrimary)"] // {}) as $primaryPod |
    select(($primaryPod.node // "") == $node) |
    ([ $pods.items[]? |
      select(.metadata.namespace == $namespace) |
      select((.metadata.labels["cnpg.io/cluster"] // "") == $cluster) |
      select((.metadata.labels["cnpg.io/instanceRole"] // "") == "replica") |
      select((.spec.nodeName // "") != $node) |
      select(pod_ready) |
      "\(.metadata.name)@\(.spec.nodeName // "unknown")"
    ]) as $readyReplicasElsewhere |
    ($pdbByName["\($namespace)/\($cluster)-primary"] // null) as $primaryPdb |
    (if $primaryPdb == null then false else selector_matches($primaryPdb.selector; ($primaryPod.labels // {})) end) as $primaryPdbMatchesPrimary |
    ([
      if $instances < 2 then "instances<2" else empty end,
      if $readyInstances != $instances then "readyInstances=\($readyInstances)/\($instances)" else empty end,
      if $currentPrimary == "" then "missing currentPrimary" else empty end,
      if $currentPrimary != $targetPrimary then "currentPrimary!=targetPrimary" else empty end,
      if (($primaryPod.role // "") != "primary") then "current primary pod label cnpg.io/instanceRole=\($primaryPod.role // "missing"), expected primary" else empty end,
      if (($primaryPod.ready // false) != true) then "current primary pod \($currentPrimary) is not Ready/Running or is terminating" else empty end,
      if $primaryPdb == null then "missing primary PDB \($cluster)-primary" else empty end,
      if ($primaryPdb != null and ($primaryPdb.observedGeneration != $primaryPdb.generation)) then "primaryPDB observedGeneration=\($primaryPdb.observedGeneration), generation=\($primaryPdb.generation)" else empty end,
      if ($primaryPdb != null and ($primaryPdb.disruptionsAllowed != 0 or $primaryPdb.currentHealthy != 1 or $primaryPdb.desiredHealthy != 1 or $primaryPdb.expectedPods != 1)) then "primaryPDB status disruptionsAllowed=\($primaryPdb.disruptionsAllowed), currentHealthy=\($primaryPdb.currentHealthy), desiredHealthy=\($primaryPdb.desiredHealthy), expectedPods=\($primaryPdb.expectedPods); expected 0,1,1,1 before drain" else empty end,
      if ($primaryPdb != null and ($primaryPdbMatchesPrimary | not)) then "primaryPDB selector does not match current primary pod \($currentPrimary)" else empty end,
      if (($readyReplicasElsewhere | length) == 0) then "no ready replica on another node" else empty end
    ]) as $failures |
    [
      if (($failures | length) == 0) then "ok" else "fail" end,
      "\($namespace)/\($cluster): primary=\($currentPrimary) on \($node); primaryPDB=\($namespace)/\($cluster)-primary disruptionsAllowed=\(if $primaryPdb == null then "missing" else ($primaryPdb.disruptionsAllowed | tostring) end) healthy=\(if $primaryPdb == null then "missing" else "\($primaryPdb.currentHealthy)/\($primaryPdb.expectedPods)" end) desiredHealthy=\(if $primaryPdb == null then "missing" else ($primaryPdb.desiredHealthy | tostring) end) observedGeneration=\(if $primaryPdb == null then "missing" else "\($primaryPdb.observedGeneration)/\($primaryPdb.generation)" end) selectorMatchesPrimary=\($primaryPdbMatchesPrimary); readyReplicaElsewhere=\($readyReplicasElsewhere | length) [\($readyReplicasElsewhere | join(", "))]\(if ($failures | length) > 0 then "; failures=\($failures | join(", "))" else "" end)"
    ] | @tsv
  ')

  if [[ -z "${checks}" ]]; then
    echo "CNPG drain check for ${node_name}: no CNPG primaries currently on target node"
    return 0
  fi

  local failed status message
  failed=false
  while IFS=$'\t' read -r status message; do
    [[ -z "${status}" ]] && continue
    if [[ "${status}" == "ok" ]]; then
      echo "CNPG drain check OK: ${message}"
    else
      echo "CNPG drain check failed: ${message}"
      failed=true
    fi
  done <<<"${checks}"

  if [[ "${failed}" == "true" ]]; then
    return 1
  fi

  return 0
}

format_command() {
  local formatted
  printf -v formatted '%q ' "$@"
  printf '%s' "${formatted% }"
}

ensure_node_schedulable() {
  local node_name="$1"
  local context="$2"

  local node_json unschedulable
  if ! node_json=$(kubectl get node "${node_name}" -o json 2>/dev/null); then
    echo "Unable to fetch node ${node_name} from Kubernetes" >&2
    return 1
  fi
  unschedulable=$(jq -r '.spec.unschedulable // false' <<<"${node_json}")
  if [[ "${unschedulable}" == "true" ]]; then
    log "ERROR" "${node_name} is cordoned ${context}"
    return 1
  fi

  log "INFO" "${node_name} is schedulable ${context}"
  return 0
}

cordon_node() {
  local node_name="$1"
  local cmd=(kubectl cordon "${node_name}")

  log "INFO" "Cordoning ${node_name}"
  if [[ "${DRY_RUN}" == "true" ]]; then
    log "INFO" "[dry-run] $(format_command "${cmd[@]}")"
    return 0
  fi

  local output
  if ! output=$("${cmd[@]}" 2>&1); then
    [[ -n "${output}" ]] && log "ERROR" "${output}"
    return 1
  fi
  [[ -n "${output}" ]] && log "INFO" "${output}"
  if grep -qi 'already cordoned' <<<"${output}"; then
    log "ERROR" "${node_name} became cordoned before this script could own the cordon"
    return 1
  fi
}

drain_node() {
  local node_name="$1"
  local cmd=(kubectl drain "${node_name}" --ignore-daemonsets --delete-emptydir-data --timeout="${DRAIN_TIMEOUT}")

  log "INFO" "Draining ${node_name} before Talos upgrade"
  if [[ "${DRY_RUN}" == "true" ]]; then
    log "INFO" "[dry-run] $(format_command "${cmd[@]}")"
    return 0
  fi

  "${cmd[@]}"
}

uncordon_node() {
  local node_name="$1"
  local cmd=(kubectl uncordon "${node_name}")

  log "INFO" "Uncordoning ${node_name}"
  if [[ "${DRY_RUN}" == "true" ]]; then
    log "INFO" "[dry-run] $(format_command "${cmd[@]}")"
    return 0
  fi

  "${cmd[@]}"
}

assert_all_target_nodes_schedulable() {
  local node failed
  failed=false

  for node in "${NODE_NAMES[@]}"; do
    if ! ensure_node_schedulable "${node}" "before starting the upgrade run"; then
      failed=true
    fi
  done

  if [[ "${failed}" == "true" ]]; then
    fatal "One or more target nodes are already cordoned; refusing to start so this script does not clear external maintenance state"
  fi
}

print_upgrade_plan() {
  local nodes_json placements local_pvcs longhorn_summary
  if ! nodes_json=$(kubectl get nodes -o json 2>/dev/null); then
    fatal "Unable to query nodes for upgrade plan"
  fi
  if ! placements=$(cnpg_primary_placements); then
    fatal "Unable to query CNPG primary placement for upgrade plan"
  fi
  if ! local_pvcs=$(local_path_pvc_placements); then
    fatal "Unable to query local-path PVC placement for upgrade plan"
  fi
  if ! longhorn_summary=$(longhorn_volume_summary); then
    fatal "Unable to query Longhorn volume summary for upgrade plan"
  fi

  log "INFO" "Upgrade plan"
  log "INFO" "Target Talos version: ${TARGET_VERSION}"
  log "INFO" "Dry-run mode: ${DRY_RUN}"
  log "INFO" "Drain mode: explicit kubectl drain before Talos reboot, then talosctl upgrade --drain=false"
  if ! is_true "${PRESERVE_NODE_ORDER}"; then
    log "INFO" "Node order is recalculated from current CNPG primary placement between upgrades"
  fi
  log "INFO" "Node order:"

  for idx in "${!NODE_NAMES[@]}"; do
    local node node_info primary_count primary_list local_count longhorn_count
    node="${NODE_NAMES[$idx]}"
    node_info=$(jq -r --arg node "${node}" '
      .items[]? |
      select(.metadata.name == $node) |
      (.status.addresses // []) as $addresses |
      ([.status.conditions[]? | select(.type == "Ready") | .status][0] // "unknown") as $ready |
      ([ $addresses[]? | select(.type == "InternalIP") | .address ][0] // "unknown") as $ip |
      "\($ip)\t\(.status.nodeInfo.osImage // "unknown")\tReady=\($ready)\tSchedulable=\((.spec.unschedulable // false) | not)"
    ' <<<"${nodes_json}")
    if [[ -z "${node_info}" ]]; then
      node_info="unknown	unknown	Ready=unknown	Schedulable=unknown"
    fi

    primary_count=$(awk -F '\t' -v node="${node}" '$1 == node {count++} END {print count + 0}' <<<"${placements}")
    primary_list=$(awk -F '\t' -v node="${node}" '$1 == node {printf "%s primary=%s; ", $2, $3}' <<<"${placements}")
    [[ -z "${primary_list}" ]] && primary_list="none"
    local_count=$(awk -F '\t' -v node="${node}" '$1 == node {count++} END {print count + 0}' <<<"${local_pvcs}")
    longhorn_count=$(awk -F '\t' -v node="${node}" '$1 == node {count += $3} END {print count + 0}' <<<"${longhorn_summary}")

    log "INFO" "  $((idx + 1)). ${node}: ${node_info}; cnpgPrimaries=${primary_count} (${primary_list}); localPathPVCs=${local_count}; longhornVolumes=${longhorn_count}"
  done

  log "INFO" "CNPG primary placement:"
  if [[ -n "${placements}" ]]; then
    awk -F '\t' '{printf "  - node=%s cluster=%s primary=%s target=%s ready=%s phase=%s timeline=%s\n", $1, $2, $3, $4, $5, $6, $7}' <<<"${placements}"
  else
    log "INFO" "  none"
  fi

  log "INFO" "local-path PVC placement:"
  if [[ -n "${local_pvcs}" ]]; then
    awk -F '\t' '{printf "  - node=%s claim=%s pv=%s\n", $1, $2, $3}' <<<"${local_pvcs}"
  else
    log "INFO" "  none"
  fi

  log "INFO" "Longhorn volume counts by owner node/storage class:"
  if [[ -n "${longhorn_summary}" ]]; then
    awk -F '\t' '{printf "  - owner=%s storageClass=%s volumes=%s\n", $1, $2, $3}' <<<"${longhorn_summary}"
  else
    log "INFO" "  none"
  fi
}

upgrade_node() {
  local node_name="$1"

  log "INFO" "Starting upgrade for ${node_name}"

  local node_json
  if ! node_json=$(kubectl get node "${node_name}" -o json 2>/dev/null); then
    fatal "Unable to fetch node ${node_name} from Kubernetes"
  fi

  local node_ip schematic_id
  node_ip=$(extract_node_ip "${node_json}") || fatal "Failed to extract IP for ${node_name}"
  if [[ -z "${node_ip}" ]]; then
    fatal "No IP found for node ${node_name}"
  fi

  local initially_unschedulable
  initially_unschedulable=$(jq -r '.spec.unschedulable // false' <<<"${node_json}")
  if [[ "${initially_unschedulable}" == "true" ]]; then
    fatal "${node_name} is already cordoned before the upgrade starts; refusing to continue so this script does not clear external maintenance state"
  fi

  local current_version
  current_version=$(extract_version_number "$(jq -r '.status.nodeInfo.osImage // ""' <<<"${node_json}")")
  if [[ -n "${current_version}" && "${EVEN_IF_NEWER}" != "true" ]] && version_ge "${current_version}" "${TARGET_VERSION_NUM}"; then
    log "INFO" "Skipping ${node_name}: current version ${current_version} >= target ${TARGET_VERSION_NUM} (use --even-if-newer to force)"
    return 0
  fi

  log "INFO" "Node ${node_name} IP: ${node_ip}"

  schematic_id=$(extract_schematic_id "${node_json}") || fatal "Failed to extract schematic id for ${node_name}"
  if [[ -z "${schematic_id}" ]]; then
    fatal "No schematic id found for node ${node_name}"
  fi

  local factory_url installer_image
  factory_url="${FACTORY_BASE%/}/schematics/${schematic_id}"
  if ! installer_image=$(resolve_installer_image "${node_ip}" "${schematic_id}"); then
    fatal "Failed to resolve installer image for ${node_name}"
  fi

  log "INFO" "Schematic ID: ${schematic_id}"
  log "INFO" "Factory URL: ${factory_url}"
  log "INFO" "Installer image: ${installer_image}"

  log "INFO" "Waiting for Longhorn volumes to be healthy before draining ${node_name}"
  wait_for_condition "Longhorn volumes healthy before ${node_name}" "${LONGHORN_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" longhorn_volumes_healthy

  log "INFO" "Waiting for all CNPG clusters to be healthy before draining ${node_name}"
  wait_for_condition "CNPG clusters healthy before ${node_name}" "${CNPG_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" cnpg_clusters_healthy

  log "INFO" "Waiting for CNPG drain prerequisites before draining ${node_name}"
  wait_for_condition "CNPG drain prerequisites for ${node_name}" "${CNPG_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" cnpg_node_drain_prereqs "${node_name}"

  ensure_node_schedulable "${node_name}" "immediately before drain" || fatal "${node_name} is not schedulable immediately before drain; refusing to continue"
  cordon_node "${node_name}"

  if ! longhorn_volumes_healthy; then
    log "ERROR" "Longhorn became unhealthy after cordoning ${node_name}; Talos upgrade was not started"
    log "WARN" "Uncordoning ${node_name} after failed final pre-drain Longhorn check"
    uncordon_node "${node_name}" || log "WARN" "Unable to uncordon ${node_name}; inspect manually"
    return 1
  fi
  if ! cnpg_clusters_healthy; then
    log "ERROR" "CNPG became unhealthy after cordoning ${node_name}; Talos upgrade was not started"
    log "WARN" "Uncordoning ${node_name} after failed final pre-drain CNPG check"
    uncordon_node "${node_name}" || log "WARN" "Unable to uncordon ${node_name}; inspect manually"
    return 1
  fi
  if ! cnpg_node_drain_prereqs "${node_name}"; then
    log "ERROR" "CNPG drain prerequisites changed after cordoning ${node_name}; Talos upgrade was not started"
    log "WARN" "Uncordoning ${node_name} after failed final CNPG drain prerequisite check"
    uncordon_node "${node_name}" || log "WARN" "Unable to uncordon ${node_name}; inspect manually"
    return 1
  fi

  if ! drain_node "${node_name}"; then
    log "ERROR" "Kubernetes drain failed for ${node_name}; Talos upgrade was not started"
    log "WARN" "Uncordoning ${node_name} after failed drain"
    uncordon_node "${node_name}" || log "WARN" "Unable to uncordon ${node_name}; inspect manually"
    log "INFO" "Waiting for Longhorn and CNPG recovery after failed drain"
    wait_for_condition "Longhorn volumes healthy after failed drain on ${node_name}" "${LONGHORN_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" longhorn_volumes_healthy || log "WARN" "Longhorn did not recover before timeout after failed drain on ${node_name}"
    wait_for_condition "CNPG clusters healthy after failed drain on ${node_name}" "${CNPG_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" cnpg_clusters_healthy || log "WARN" "CNPG did not recover before timeout after failed drain on ${node_name}"
    return 1
  fi

  log "INFO" "Running talosctl upgrade on ${node_name}"
  if [[ "${DRY_RUN}" == "true" ]]; then
    log "INFO" "[dry-run] talosctl -n ${node_ip} upgrade --image ${installer_image} --wait --timeout ${UPGRADE_TIMEOUT} --drain=false"
    uncordon_node "${node_name}"
    log "INFO" "[dry-run] Skipping Talos upgrade and post-upgrade waits for ${node_name}"
    return 0
  else
    if ! talosctl -n "${node_ip}" upgrade --image "${installer_image}" --wait --timeout "${UPGRADE_TIMEOUT}" --drain=false; then
      log "ERROR" "Talos upgrade failed for ${node_name} after a successful Kubernetes drain"
      log "ERROR" "Leaving ${node_name} cordoned for inspection; uncordon manually only after confirming node and workload state"
      return 1
    fi
  fi

  log "INFO" "Waiting for Talos API on ${node_name}"
  if ! wait_for_condition "Talos API for ${node_name}" "${TALOS_API_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" talos_api_ready "${node_ip}"; then
    log "ERROR" "Leaving ${node_name} cordoned because Talos API did not recover in time"
    return 1
  fi

  log "INFO" "Waiting for Kubernetes Ready and version ${TARGET_VERSION} on ${node_name}"
  if ! wait_for_condition "Kubernetes Ready + version on ${node_name}" "${KUBE_READY_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" node_ready_and_version "${node_name}" "${TARGET_VERSION}"; then
    log "ERROR" "Leaving ${node_name} cordoned because Kubernetes Ready/version did not recover in time"
    return 1
  fi

  if ! uncordon_node "${node_name}"; then
    log "ERROR" "Unable to uncordon ${node_name}; inspect manually before continuing"
    return 1
  fi

  log "INFO" "Waiting for Longhorn volumes to be healthy before proceeding"
  wait_for_condition "Longhorn volumes healthy" "${LONGHORN_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" longhorn_volumes_healthy

  log "INFO" "Waiting for all CNPG clusters to be healthy before proceeding"
  wait_for_condition "CNPG clusters healthy" "${CNPG_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" cnpg_clusters_healthy

  log "INFO" "Completed upgrade for ${node_name}"
}

if ((${#NODE_NAMES[@]} == 0)); then
  discover_nodes
fi

order_nodes_by_cnpg_primary_count

log "INFO" "Target version: ${TARGET_VERSION}"
log "INFO" "Mode: $([[ "${DRY_RUN}" == "true" ]] && echo "dry-run" || echo "apply")"
log "INFO" "Nodes: ${NODE_NAMES[*]}"

print_upgrade_plan
assert_all_target_nodes_schedulable

remaining_nodes=("${NODE_NAMES[@]}")
while ((${#remaining_nodes[@]} > 0)); do
  node=$(choose_next_node_by_cnpg_primary_count "${remaining_nodes[@]}")
  if ! is_true "${PRESERVE_NODE_ORDER}"; then
    log "INFO" "Selected next node from current CNPG primary placement: ${node}"
  fi

  upgrade_node "${node}"

  next_remaining=()
  removed=false
  for candidate in "${remaining_nodes[@]}"; do
    if [[ "${candidate}" == "${node}" && "${removed}" == "false" ]]; then
      removed=true
      continue
    fi
    next_remaining+=("${candidate}")
  done
  remaining_nodes=("${next_remaining[@]}")
done

log "INFO" "All nodes upgraded successfully"
