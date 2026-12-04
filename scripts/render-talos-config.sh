#!/usr/bin/env bash
# Render the Talos machine config for one node to stdout. Nothing is written to disk.
#
#   render-talos-config.sh <node> [secrets-file]
#
# Built with `talosctl gen config` from:
#   talos/cluster.yaml            cluster name, endpoint, versions, installer image
#   talos/patches/global/*        patches for every node
#   talos/patches/controller/*    patches for control plane nodes
#   talos/patches/worker/*        patches for worker nodes (if any)
#   talos/nodes/<node>.yaml       node-specific config (set `machine.type: worker` for workers)
# Any key in cluster.yaml can be referenced as ${key} in patches and node files.
#
# Secrets come from the 1Password document `talos` in the Kubernetes vault, unless a
# secrets file is given (e.g. a throwaway bundle from `talosctl gen secrets` for validation).
set -Eeuo pipefail

ROOT_DIR="${ROOT_DIR:-$(git rev-parse --show-toplevel)}"
TALOS_DIR="${ROOT_DIR}/talos"

node="${1:?usage: $(basename "$0") <node> [secrets-file]}"
secrets_file="${2:-}"
node_file="${TALOS_DIR}/nodes/${node}.yaml"

if [[ ! -f "${node_file}" ]]; then
    echo "Unknown node '${node}': ${node_file} does not exist" >&2
    exit 1
fi

# Export cluster.yaml keys for ${key} substitution
while IFS=$'\t' read -r key value; do
    export "${key}=${value}"
done < <(yq -r 'to_entries | .[] | .key + "\t" + .value' "${TALOS_DIR}/cluster.yaml")

# Substitute ${key} references in string values; fails on unknown keys
subst() {
    yq '(.. | select(tag == "!!str")) |= envsubst(nu)' "$1"
}

role="$(yq -r 'select(.machine.type != null) | .machine.type' "${node_file}" | head -n1)"
role="${role:-controlplane}"

patches=()
for f in "${TALOS_DIR}"/patches/global/*.yaml; do
    patches+=(--config-patch "$(subst "$f")")
done
if [[ "${role}" == "controlplane" ]]; then
    for f in "${TALOS_DIR}"/patches/controller/*.yaml; do
        patches+=(--config-patch-control-plane "$(subst "$f")")
    done
else
    for f in "${TALOS_DIR}"/patches/worker/*.yaml; do
        [[ -f "$f" ]] && patches+=(--config-patch-worker "$(subst "$f")")
    done
fi
patches+=(--config-patch "$(subst "${node_file}")")

generate() {
    # shellcheck disable=SC2154 # exported from cluster.yaml above
    talosctl gen config "${clusterName}" "${endpoint}" \
        --with-secrets "$1" \
        --talos-version "${talosVersion%.*}" \
        --kubernetes-version "${kubernetesVersion#v}" \
        --install-image "${installerImage}:${talosVersion}" \
        --with-docs=false \
        --with-examples=false \
        --output-types "${role}" \
        --output - \
        "${patches[@]}"
}

if [[ -n "${secrets_file}" ]]; then
    generate "${secrets_file}"
else
    generate <(op document get talos --vault Kubernetes)
fi
