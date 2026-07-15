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
#   CNPG_MAX_REPLICATION_LAG_BYTES maximum replay lag allowed per CNPG replica (default: 67108864 / 64 MiB)
#   DRAIN_TIMEOUT               timeout passed to talosctl upgrade --drain-timeout (default: 30m)
#   TALOS_PRE_PULL_TIMEOUT      external timeout for installer image pre-pull (default: 15m)
#   TALOS_UPGRADE_COMMAND_TIMEOUT external timeout for the whole talosctl upgrade command (default: 75m)
#   CHECK_INTERVAL_SECONDS      poll interval (default: 10)
#   PRESERVE_NODE_ORDER         keep input node order instead of sorting by CNPG primary count (default: false)

UPGRADE_TIMEOUT="${UPGRADE_TIMEOUT:-30m}"
NODE_READY_TIMEOUT_SECONDS="${NODE_READY_TIMEOUT_SECONDS:-3600}"
TALOS_API_TIMEOUT_SECONDS="${TALOS_API_TIMEOUT_SECONDS:-${NODE_READY_TIMEOUT_SECONDS}}"
KUBE_READY_TIMEOUT_SECONDS="${KUBE_READY_TIMEOUT_SECONDS:-${NODE_READY_TIMEOUT_SECONDS}}"
LONGHORN_TIMEOUT_SECONDS="${LONGHORN_TIMEOUT_SECONDS:-3600}"
CNPG_TIMEOUT_SECONDS="${CNPG_TIMEOUT_SECONDS:-3600}"
CNPG_MAX_REPLICATION_LAG_BYTES="${CNPG_MAX_REPLICATION_LAG_BYTES:-67108864}"
DRAIN_TIMEOUT="${DRAIN_TIMEOUT:-30m}"
TALOS_PRE_PULL_TIMEOUT="${TALOS_PRE_PULL_TIMEOUT:-15m}"
TALOS_UPGRADE_COMMAND_TIMEOUT="${TALOS_UPGRADE_COMMAND_TIMEOUT:-75m}"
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
  CNPG_MAX_REPLICATION_LAG_BYTES maximum replay lag allowed per CNPG replica (default: 67108864 / 64 MiB)
  DRAIN_TIMEOUT                   timeout passed to talosctl upgrade --drain-timeout (default: 30m)
  TALOS_PRE_PULL_TIMEOUT          external timeout for installer image pre-pull (default: 15m)
  TALOS_UPGRADE_COMMAND_TIMEOUT   external timeout for the whole talosctl upgrade command (default: 75m)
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

if [[ ! "${CNPG_MAX_REPLICATION_LAG_BYTES}" =~ ^[0-9]+$ ]]; then
  fatal "CNPG_MAX_REPLICATION_LAG_BYTES must be a non-negative integer"
fi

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

duration_to_seconds() {
  local duration="$1"
  local number unit

  if [[ ! "${duration}" =~ ^([0-9]+)([smh]?)$ ]]; then
    echo "Invalid duration '${duration}' (use seconds, or suffix with s, m, h)" >&2
    return 1
  fi

  number="${BASH_REMATCH[1]}"
  unit="${BASH_REMATCH[2]}"

  if ((number <= 0)); then
    echo "Invalid duration '${duration}' (must be greater than zero)" >&2
    return 1
  fi

  case "${unit}" in
    ""|s)
      echo "${number}"
      ;;
    m)
      echo $((number * 60))
      ;;
    h)
      echo $((number * 3600))
      ;;
  esac
}

format_command() {
  local arg rendered
  rendered=""

  for arg in "$@"; do
    if [[ -z "${rendered}" ]]; then
      rendered="${arg}"
    else
      rendered+=" ${arg}"
    fi
  done

  printf '%s\n' "${rendered}"
}

run_with_timeout() {
  local timeout="$1"
  shift

  local timeout_seconds marker cmd_pid watchdog_pid status
  if ! timeout_seconds=$(duration_to_seconds "${timeout}"); then
    return 2
  fi

  marker=$(mktemp "${TMPDIR:-/tmp}/upgrade-talos-timeout.XXXXXX")
  rm -f "${marker}"

  "$@" &
  cmd_pid=$!

  (
    sleep "${timeout_seconds}"
    if kill -0 "${cmd_pid}" 2>/dev/null; then
      printf 'Command timed out after %s: %s\n' "${timeout}" "$(format_command "$@")" >&2
      : >"${marker}"
      kill -TERM "${cmd_pid}" 2>/dev/null || true
      sleep 5
      kill -KILL "${cmd_pid}" 2>/dev/null || true
    fi
  ) &
  watchdog_pid=$!

  set +e
  wait "${cmd_pid}"
  status=$?
  set -e

  kill "${watchdog_pid}" 2>/dev/null || true
  wait "${watchdog_pid}" 2>/dev/null || true

  if [[ -e "${marker}" ]]; then
    rm -f "${marker}"
    return 124
  fi

  rm -f "${marker}"
  return "${status}"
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

node_is_control_plane() {
  jq -e '
    (.metadata.labels // {}) as $labels |
    ($labels | has("node-role.kubernetes.io/control-plane")) or
    ($labels | has("node-role.kubernetes.io/master"))
  ' <<<"$1" >/dev/null
}

control_plane_endpoint_from_nodes_json() {
  local require_ready="$1"
  local nodes_json="$2"

  jq -r --arg require_ready "${require_ready}" '
    def is_control_plane:
      (.metadata.labels // {}) as $labels
      | (($labels | has("node-role.kubernetes.io/control-plane")) or ($labels | has("node-role.kubernetes.io/master")));

    def node_ip:
      (.status.addresses // []) as $addrs
      | if ($addrs | type) == "array" then
          (
            [$addrs[]? | select(type=="object") | select(.type=="InternalIP") | .address][0]
            // [$addrs[]? | select(type=="object") | select(.type=="ExternalIP") | .address][0]
          )
        elif ($addrs | type) == "object" then
          $addrs.InternalIP // $addrs.ExternalIP
        else
          ""
        end
        // "";

    [
      .items[]?
      | select(is_control_plane)
      | if $require_ready == "true" then
          select(([.status.conditions[]? | select(.type=="Ready") | .status][0] // "") == "True")
        else
          .
        end
      | node_ip
      | select(. != "")
    ][0] // ""
  ' <<<"${nodes_json}"
}

select_talos_upgrade_endpoint() {
  local node_name="$1"
  local node_ip="$2"
  local node_json="$3"

  if node_is_control_plane "${node_json}"; then
    printf '%s\n' "${node_ip}"
    return 0
  fi

  local nodes_json endpoint
  if ! nodes_json=$(kubectl get nodes -o json 2>/dev/null); then
    echo "Unable to query nodes to select a control-plane Talos endpoint for worker ${node_name}" >&2
    return 1
  fi

  endpoint=$(control_plane_endpoint_from_nodes_json "true" "${nodes_json}")
  if [[ -z "${endpoint}" ]]; then
    endpoint=$(control_plane_endpoint_from_nodes_json "false" "${nodes_json}")
  fi

  if [[ -z "${endpoint}" ]]; then
    echo "Unable to find a control-plane node IP for worker ${node_name}; talosctl upgrade --drain needs kubeconfig from a control-plane endpoint" >&2
    return 1
  fi

  printf '%s\n' "${endpoint}"
}

talos_api_ready() {
  local node_ip="$1"
  talosctl -e "${node_ip}" -n "${node_ip}" version >/dev/null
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
  mc_image=$(talosctl -e "${node_ip}" -n "${node_ip}" get machineconfig -o json 2>/dev/null \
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
  local clusters_json pods_json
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
  if ! pods_json=$(kubectl get pods -A -l cnpg.io/podRole=instance -o json 2>/dev/null); then
    echo "Unable to query CNPG instance pods" >&2
    return 1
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

  local replication_unhealthy=""
  local replication_healthy=""
  local namespace name instances primary expected_replicas replication_rows
  while IFS=$'\t' read -r namespace name instances primary; do
    expected_replicas=$((instances - 1))
    if ((expected_replicas <= 0)); then
      replication_healthy+="${namespace}/${name}: single instance, no replicas to verify"$'\n'
      continue
    fi

    local -a replica_names=()
    mapfile -t replica_names < <(
      jq -r --arg namespace "${namespace}" --arg cluster "${name}" '
        .items[]? |
        select(
          .metadata.namespace == $namespace and
          .metadata.labels["cnpg.io/cluster"] == $cluster and
          .metadata.labels["cnpg.io/instanceRole"] == "replica"
        ) |
        .metadata.name
      ' <<<"${pods_json}"
    )

    if ((${#replica_names[@]} != expected_replicas)); then
      replication_unhealthy+="${namespace}/${name}: expected ${expected_replicas} replica pods, found ${#replica_names[@]}"$'\n'
      continue
    fi

    if ! replication_rows=$(kubectl exec -n "${namespace}" "${primary}" -c postgres -- \
      psql -X -A -t -F '|' -v ON_ERROR_STOP=1 -U postgres -d postgres \
      -c "SELECT application_name, state, COALESCE(pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn)::bigint, -1) FROM pg_stat_replication ORDER BY application_name" 2>/dev/null); then
      replication_unhealthy+="${namespace}/${name}: unable to query pg_stat_replication on primary ${primary}"$'\n'
      continue
    fi

    local replica row application_name state lag_bytes
    local cluster_unhealthy=false
    for replica in "${replica_names[@]}"; do
      row=""
      while IFS='|' read -r application_name state lag_bytes; do
        if [[ "${application_name}" == "${replica}" ]]; then
          row="${state}|${lag_bytes}"
          break
        fi
      done <<<"${replication_rows}"

      if [[ -z "${row}" ]]; then
        replication_unhealthy+="${namespace}/${name}/${replica}: missing from primary pg_stat_replication"$'\n'
        cluster_unhealthy=true
        continue
      fi

      state="${row%%|*}"
      lag_bytes="${row#*|}"
      if [[ ! "${lag_bytes}" =~ ^[0-9]+$ ]]; then
        replication_unhealthy+="${namespace}/${name}/${replica}: invalid replay lag '${lag_bytes}'"$'\n'
        cluster_unhealthy=true
      elif [[ "${state}" != "streaming" ]] || ((lag_bytes > CNPG_MAX_REPLICATION_LAG_BYTES)); then
        replication_unhealthy+="${namespace}/${name}/${replica}: state=${state}, replayLagBytes=${lag_bytes}, maximum=${CNPG_MAX_REPLICATION_LAG_BYTES}"$'\n'
        cluster_unhealthy=true
      fi
    done

    if [[ "${cluster_unhealthy}" == "false" ]]; then
      replication_healthy+="${namespace}/${name}: ${expected_replicas}/${expected_replicas} replicas streaming within ${CNPG_MAX_REPLICATION_LAG_BYTES} bytes"$'\n'
    fi
  done < <(
    jq -r '
      .items[]? |
      "\(.metadata.namespace)\t\(.metadata.name)\t\(.spec.instances // 0)\t\(.status.currentPrimary // "")"
    ' <<<"${clusters_json}"
  )

  if [[ -n "${replication_unhealthy}" ]]; then
    echo "CNPG replication not healthy:"
    printf '%s' "${replication_unhealthy}"
    return 1
  fi

  echo "CNPG clusters healthy:"
  jq -r '
    .items[]? |
    "\(.metadata.namespace)/\(.metadata.name): readyInstances=\(.status.readyInstances // 0)/\(.spec.instances // 0), primary=\(.status.currentPrimary // "")"
  ' <<<"${clusters_json}"
  echo "CNPG replication healthy:"
  printf '%s' "${replication_healthy}"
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
  log "INFO" "Drain mode: talosctl upgrade drains the Kubernetes node before reboot"
  log "INFO" "Talos endpoint mode: direct for control-plane targets; control-plane endpoint for worker drain"
  log "INFO" "Installer pre-pull timeout: ${TALOS_PRE_PULL_TIMEOUT}"
  log "INFO" "talosctl upgrade command timeout: ${TALOS_UPGRADE_COMMAND_TIMEOUT}"
  log "INFO" "CNPG replication gate: every expected replica streaming with <= ${CNPG_MAX_REPLICATION_LAG_BYTES} bytes replay lag"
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

  local upgrade_endpoint
  if ! upgrade_endpoint=$(select_talos_upgrade_endpoint "${node_name}" "${node_ip}" "${node_json}"); then
    fatal "Failed to select Talos endpoint for ${node_name}"
  fi

  local -a pre_pull_cmd upgrade_cmd
  pre_pull_cmd=(talosctl -e "${node_ip}" -n "${node_ip}" image pull --namespace system "${installer_image}")
  upgrade_cmd=(talosctl -e "${upgrade_endpoint}" -n "${node_ip}" upgrade --image "${installer_image}" --wait --timeout "${UPGRADE_TIMEOUT}" --drain=true --drain-timeout "${DRAIN_TIMEOUT}" --progress plain)

  log "INFO" "Pre-pulling installer image on ${node_name} using direct Talos endpoint ${node_ip}"
  if [[ "${DRY_RUN}" == "true" ]]; then
    log "INFO" "[dry-run] run_with_timeout ${TALOS_PRE_PULL_TIMEOUT} $(format_command "${pre_pull_cmd[@]}")"
  else
    if ! run_with_timeout "${TALOS_PRE_PULL_TIMEOUT}" "${pre_pull_cmd[@]}"; then
      log "ERROR" "Installer image pre-pull failed for ${node_name}"
      return 1
    fi
  fi

  log "INFO" "Waiting for Longhorn volumes to be healthy before upgrading ${node_name}"
  wait_for_condition "Longhorn volumes healthy before ${node_name}" "${LONGHORN_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" longhorn_volumes_healthy

  log "INFO" "Waiting for all CNPG clusters to be healthy before upgrading ${node_name}"
  wait_for_condition "CNPG clusters healthy before ${node_name}" "${CNPG_TIMEOUT_SECONDS}" "${CHECK_INTERVAL_SECONDS}" cnpg_clusters_healthy

  ensure_node_schedulable "${node_name}" "immediately before talosctl upgrade" || fatal "${node_name} is not schedulable immediately before talosctl upgrade; refusing to continue"

  if [[ "${upgrade_endpoint}" == "${node_ip}" ]]; then
    log "INFO" "Running talosctl upgrade on ${node_name} using direct Talos endpoint ${upgrade_endpoint}"
  else
    log "INFO" "Running talosctl upgrade on ${node_name} using control-plane Talos endpoint ${upgrade_endpoint}"
  fi

  if [[ "${DRY_RUN}" == "true" ]]; then
    log "INFO" "[dry-run] run_with_timeout ${TALOS_UPGRADE_COMMAND_TIMEOUT} $(format_command "${upgrade_cmd[@]}")"
    log "INFO" "[dry-run] Skipping Talos upgrade and post-upgrade waits for ${node_name}"
    return 0
  else
    if ! run_with_timeout "${TALOS_UPGRADE_COMMAND_TIMEOUT}" "${upgrade_cmd[@]}"; then
      log "ERROR" "Talos upgrade failed for ${node_name}"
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
