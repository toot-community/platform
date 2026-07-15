#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmpdir=$(mktemp -d)
fake_bin="${tmpdir}/bin"
mkdir -p "${fake_bin}"
trap 'rm -rf "${tmpdir}"' EXIT

cat >"${fake_bin}/kubectl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

worker_json='{
  "metadata": {
    "name": "node-a",
    "annotations": {
      "extensions.talos.dev/schematic": "schematic-a"
    },
    "labels": {}
  },
  "spec": {},
  "status": {
    "addresses": [
      {"type": "InternalIP", "address": "10.0.0.1"}
    ],
    "conditions": [
      {"type": "Ready", "status": "True"}
    ],
    "nodeInfo": {
      "osImage": "Talos (v1.13.4)"
    }
  }
}'

control_plane_json='{
  "metadata": {
    "name": "node-cp",
    "labels": {
      "node-role.kubernetes.io/control-plane": ""
    }
  },
  "spec": {},
  "status": {
    "addresses": [
      {"type": "InternalIP", "address": "10.0.0.10"}
    ],
    "conditions": [
      {"type": "Ready", "status": "True"}
    ],
    "nodeInfo": {
      "osImage": "Talos (v1.13.4)"
    }
  }
}'

cnpg_clusters_json='{
  "items": [
    {
      "metadata": {"name": "database", "namespace": "test"},
      "spec": {"instances": 3},
      "status": {
        "readyInstances": 3,
        "phase": "Cluster in healthy state",
        "currentPrimary": "database-1",
        "targetPrimary": "database-1",
        "timelineID": 1,
        "conditions": [{"type": "Ready", "status": "True"}]
      }
    }
  ]
}'

cnpg_pods_json='{
  "items": [
    {
      "metadata": {
        "name": "database-1",
        "namespace": "test",
        "labels": {
          "cnpg.io/cluster": "database",
          "cnpg.io/instanceRole": "primary",
          "cnpg.io/podRole": "instance"
        }
      },
      "spec": {"nodeName": "node-cp"},
      "status": {"phase": "Running"}
    },
    {
      "metadata": {
        "name": "database-2",
        "namespace": "test",
        "labels": {
          "cnpg.io/cluster": "database",
          "cnpg.io/instanceRole": "replica",
          "cnpg.io/podRole": "instance"
        }
      },
      "spec": {"nodeName": "node-a"},
      "status": {"phase": "Running"}
    },
    {
      "metadata": {
        "name": "database-3",
        "namespace": "test",
        "labels": {
          "cnpg.io/cluster": "database",
          "cnpg.io/instanceRole": "replica",
          "cnpg.io/podRole": "instance"
        }
      },
      "spec": {"nodeName": "node-cp"},
      "status": {"phase": "Running"}
    }
  ]
}'

case "$*" in
  "get node node-a -o json")
    printf '%s\n' "${worker_json}"
    ;;
  "get nodes -o json")
    printf '{"items":[%s,%s]}\n' "${control_plane_json}" "${worker_json}"
    ;;
  "get clusters.postgresql.cnpg.io -A -o json")
    printf '%s\n' "${cnpg_clusters_json}"
    ;;
  "get pods -A -l cnpg.io/podRole=instance -o json")
    printf '%s\n' "${cnpg_pods_json}"
    ;;
  "exec -n test database-1 -c postgres -- psql"*)
    if [[ "${FAKE_CNPG_MODE:-healthy}" == "lagging" ]]; then
      printf 'database-2|streaming|0\ndatabase-3|catchup|70000000\n'
    else
      printf 'database-2|streaming|0\ndatabase-3|streaming|0\n'
    fi
    ;;
  "get pv -o json"|"get pvc -A -o json")
    printf '{"items":[]}\n'
    ;;
  "-n longhorn-system get volumes.longhorn.io -o json")
    printf '{"items":[]}\n'
    ;;
  *)
    printf 'unexpected kubectl args: %s\n' "$*" >&2
    exit 1
    ;;
esac
SH
chmod +x "${fake_bin}/kubectl"

cat >"${fake_bin}/talosctl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "-e 10.0.0.1 -n 10.0.0.1 get machineconfig -o json"|"-n 10.0.0.1 get machineconfig -o json")
    printf '{"spec":"machine:\n  install:\n    image: factory.talos.dev/hcloud-installer/schematic-a:v1.13.4\n"}\n'
    ;;
  *)
    printf 'unexpected talosctl args: %s\n' "$*" >&2
    exit 1
    ;;
esac
SH
chmod +x "${fake_bin}/talosctl"

cat >"${fake_bin}/yq" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
cat >/dev/null
printf 'factory.talos.dev/hcloud-installer/schematic-a:v1.13.4\n'
SH
chmod +x "${fake_bin}/yq"

output=$(
  PATH="${fake_bin}:$PATH" \
  PRESERVE_NODE_ORDER=true \
  "${repo_root}/scripts/upgrade-talos.sh" v1.13.5 node-a 2>&1
)

assert_contains() {
  local needle="$1"
  if [[ "${output}" != *"${needle}"* ]]; then
    printf 'expected output to contain:\n%s\n\nactual output:\n%s\n' "${needle}" "${output}" >&2
    exit 1
  fi
}

assert_contains "[dry-run] run_with_timeout 15m talosctl -e 10.0.0.1 -n 10.0.0.1 image pull --namespace system factory.talos.dev/hcloud-installer/schematic-a:v1.13.5"
assert_contains "[dry-run] run_with_timeout 75m talosctl -e 10.0.0.10 -n 10.0.0.1 upgrade --image factory.talos.dev/hcloud-installer/schematic-a:v1.13.5 --wait --timeout 30m --drain=true --drain-timeout 30m --progress plain"
assert_contains "test/database: 2/2 replicas streaming within 67108864 bytes"

if lagging_output=$(
  PATH="${fake_bin}:$PATH" \
  PRESERVE_NODE_ORDER=true \
  FAKE_CNPG_MODE=lagging \
  CNPG_TIMEOUT_SECONDS=1 \
  CHECK_INTERVAL_SECONDS=1 \
  "${repo_root}/scripts/upgrade-talos.sh" v1.13.5 node-a 2>&1
); then
  printf 'expected lagging CNPG replica to block the Talos upgrade\n' >&2
  exit 1
fi

if [[ "${lagging_output}" != *"database-3: state=catchup, replayLagBytes=70000000"* ]]; then
  printf 'expected lagging replica diagnostics, got:\n%s\n' "${lagging_output}" >&2
  exit 1
fi
