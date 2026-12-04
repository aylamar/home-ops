#!/usr/bin/env bash
set -Eeuo pipefail

source "$(dirname "${0}")/lib/common.sh"

export LOG_LEVEL="debug"
export ROOT_DIR="$(git rev-parse --show-toplevel)"

# Talos requires the nodes to be 'Ready=False' before applying resources
function wait_for_nodes() {
    log debug "Waiting for nodes to be available"

    # Skip waiting if all nodes are 'Ready=True'
    if kubectl wait nodes --for=condition=Ready=True --all --timeout=10s &>/dev/null; then
        log info "Nodes are available and ready, skipping wait for nodes"
        return
    fi

    # Wait for all nodes to be 'Ready=False'
    until kubectl wait nodes --for=condition=Ready=False --all --timeout=10s &>/dev/null; do
        log info "Nodes are not available, waiting for nodes to be available. Retrying in 10 seconds..."
        sleep 10
    done
}

# The application namespaces are created before applying the resources
function apply_namespaces() {
    log debug "Applying namespaces"

    local -r apps_dir="${ROOT_DIR}/kubernetes/apps"

    if [[ ! -d "${apps_dir}" ]]; then
        log error "Directory does not exist" "directory=${apps_dir}"
    fi

    for app in "${apps_dir}"/*/; do
        namespace=$(basename "${app}")

        # Check if the namespace resources are up-to-date
        if kubectl get namespace "${namespace}" &>/dev/null; then
            log info "Namespace resource is up-to-date" "resource=${namespace}"
            continue
        fi

        # Apply the namespace resources
        if kubectl create namespace "${namespace}" --dry-run=client --output=yaml \
            | kubectl apply --server-side --filename - &>/dev/null;
        then
            log info "Namespace resource applied" "resource=${namespace}"
        else
            log error "Failed to apply namespace resource" "resource=${namespace}"
        fi
    done
}

# ConfigMaps to be applied before the helmfile charts are installed
function apply_configmaps() {
    log debug "Applying ConfigMaps"

    local -r configmaps=(
        "${ROOT_DIR}/kubernetes/components/common/cluster-settings.yaml"
    )

    for configmap in "${configmaps[@]}"; do
        if [ ! -f "${configmap}" ]; then
            log warn "File does not exist" file "${configmap}"
            continue
        fi

        # Check if the configmap resources are up-to-date
        if kubectl --namespace flux-system diff --filename "${configmap}" &>/dev/null; then
            log info "ConfigMap resource is up-to-date" "resource=$(basename "${configmap}" ".yaml")"
            continue
        fi

        # Apply configmap resources
        if kubectl --namespace flux-system apply --server-side --filename "${configmap}" &>/dev/null; then
            log info "ConfigMap resource applied successfully" "resource=$(basename "${configmap}" ".yaml")"
        else
            log error "Failed to apply ConfigMap resource" "resource=$(basename "${configmap}" ".yaml")"
        fi
    done
}

# Secrets rendered from 1Password with `op inject`, applied before the helmfile charts are installed.
# ESO takes them over once it is running; these only exist so Flux and ESO can start.
function apply_secrets() {
    log debug "Applying secrets"

    local -r secrets_dir="${ROOT_DIR}/bootstrap/secrets"
    local rendered

    # 1Password Connect credentials, needed before ESO can read anything from 1Password
    if ! rendered=$(op inject < "${secrets_dir}/onepassword-connect.yaml"); then
        log error "Failed to render secret from 1Password" "resource=onepassword-connect-secret"
    fi
    if kubectl apply --server-side --filename - <<<"${rendered}" &>/dev/null; then
        log info "Secret resource applied successfully" "resource=onepassword-connect-secret"
    else
        log error "Failed to apply secret resource" "resource=onepassword-connect-secret"
    fi

    # Flux postBuild substitution variables, needed in every namespace that holds Flux Kustomizations
    if ! rendered=$(op inject < "${secrets_dir}/cluster-secrets.yaml"); then
        log error "Failed to render secret from 1Password" "resource=cluster-secrets"
    fi
    for app in "${ROOT_DIR}/kubernetes/apps"/*/; do
        namespace=$(basename "${app}")
        if kubectl --namespace "${namespace}" apply --server-side --filename - <<<"${rendered}" &>/dev/null; then
            log info "Secret resource applied successfully" "resource=cluster-secrets" "namespace=${namespace}"
        else
            log error "Failed to apply secret resource" "resource=cluster-secrets" "namespace=${namespace}"
        fi
    done
}

# Apply Helm releases using helmfile
function apply_helm_releases() {
    log debug "Applying Helm releases with helmfile"

    local -r helmfile_file="${ROOT_DIR}/bootstrap/helmfile.yaml"

    if [[ ! -f "${helmfile_file}" ]]; then
        log error "File does not exist" "file=${helmfile_file}"
    fi

    if ! helmfile --file "${helmfile_file}" apply --hide-notes --skip-diff-on-install --suppress-diff --suppress-secrets; then
        log error "Failed to apply Helm releases"
    fi

    log info "Helm releases applied successfully"
}

function main() {
    check_cli helmfile kubectl kustomize op yq

    # Apply resources and Helm releases
    wait_for_nodes
    apply_namespaces
    apply_configmaps
    apply_secrets
    apply_helm_releases

    log info "Congrats! The cluster is bootstrapped and Flux is syncing the Git repository"
}

main "$@"
