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

case "$*" in
  "get node node-a -o json")
    printf '%s\n' "${worker_json}"
    ;;
  "get nodes -o json")
    printf '{"items":[%s,%s]}\n' "${control_plane_json}" "${worker_json}"
    ;;
  "get clusters.postgresql.cnpg.io -A -o json"|"get pods -A -l cnpg.io/podRole=instance -o json"|"get pv -o json"|"get pvc -A -o json")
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
