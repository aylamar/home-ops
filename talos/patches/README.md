# Talos Patching

Patches in this directory are applied by `talosctl gen config` when
[`scripts/render-talos-config.sh`](../../scripts/render-talos-config.sh) renders a node's machine config.

<https://docs.siderolabs.com/talos/v1.13/configure-your-talos-cluster/system-configuration/patching>

## Patch Directories

- `global/`: patches applied to every node
- `controller/`: patches applied to control plane nodes
- `worker/`: patches applied to worker nodes (optional, create it when adding the first worker)

Node-specific config (hostname, network, install disk) lives in [`../nodes/<node>.yaml`](../nodes/), not here.

## Variables

String values can reference any key in [`../cluster.yaml`](../cluster.yaml) as `${key}`, for example
`${prometheusOperatorVersion}`. Unknown keys fail the render. Keys are never substituted, so use Talos's
`$patch: delete` directive as-is.

## Checking a change

```sh
mise run talos:validate                    # render + validate every node with throwaway secrets
mise run talos:apply-node rhea-01 --dry-run  # show the diff against the running node
```
