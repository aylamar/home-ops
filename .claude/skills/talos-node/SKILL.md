---
name: talos-node
description: Use for Talos work on rhea-01..03. Changing machine config (patches, node files, cluster.yaml), applying it, upgrading Talos or Kubernetes, adding a node, or any operation that reboots a node. Includes the safe one-node-at-a-time reboot procedure for this cluster's etcd + Rook Ceph layout.
---

# Talos node changes

Talos config is rendered by `scripts/render-talos-config.sh` (`talosctl gen config` with the patches and node files),
using the secrets bundle from the 1Password `talos` document. Nothing generated is committed. Runbook:
`docs/deploy.md`. Every node is a control plane with etcd, a Ceph mon and the only OSD on that node, so **never take
down more than one node at a time.**

Applying, upgrading and rebooting are live operations. Do them only when the user explicitly asks (see `AGENTS.md`).
Editing files and running `--dry-run`/`validate` is fine.

## Where things live

| Change | File |
|---|---|
| Talos or Kubernetes version, installer image (schematic), endpoint | `talos/cluster.yaml` |
| Per-node hostname, NIC (by MAC), IP, VIP, install disk | `talos/nodes/<node>.yaml` |
| Settings for every node / control planes only | `talos/patches/global/*.yaml` / `talos/patches/controller/*.yaml` |
| Pinned `talosctl` | `.mise.toml` (keep it at the cluster's Talos minor or one ahead) |

Patches and node files can use any key from `cluster.yaml` as `${key}` in string values. Keys are never substituted,
so Talos's `$patch: delete` is written as-is.

## Change config

1. Edit the files.
2. `mise run talos:validate`: renders every node with throwaway secrets and runs `talosctl validate`. The
   `.machine.files is deprecated` warning is known.
3. `mise run talos:apply-node <node> --dry-run`: shows the diff against the running node, and whether it needs a
   reboot. Read the diff, and explain each change to the user.
4. Apply, when asked:
   - **without a reboot:** `mise run talos:apply-node <node>`;
   - **with a reboot:** follow the reboot procedure below, one node at a time.
5. Confirm with another dry run: `No changes.`

`talos:render <node>` prints the full config, including real secrets. Don't print or save its output.

## Reboot procedure

Use it for any apply that says "with a reboot", for `talos:upgrade-node`, and for manual reboots.

1. **Pre-flight.** Stop if any check fails.

    ```sh
    kubectl get nodes                                                      # all Ready
    talosctl --nodes 192.168.10.51,192.168.10.52,192.168.10.53 etcd status # same raft index, ERRORS column empty, LEARNER false
    kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph status        # 3 mons in quorum, 3 OSDs up/in, all PGs active+clean
    talosctl --nodes 192.168.10.51,192.168.10.52,192.168.10.53 get addresses | grep 192.168.10.100   # who holds the VIP
    ```

    - Ceph's `HEALTH_ERR` about insecure auth key types is a known, separate issue. Judge readiness by mons, OSDs and
      PGs, not by the health string.
    - When checking etcd from a script, the table header contains `ERRORS`, so don't grep for "error". Look for
      `error from node` lines or a non-empty ERRORS column.
2. **Keep Ceph from rebalancing:** `kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph osd set noout`.
3. **Apply or upgrade the one node.**
4. **Wait for a real reboot.**
    - `talosctl --nodes <ip> read /proc/uptime` must drop to a few seconds. Talos starts the reboot a little after the
      apply returns, so a `Ready` node or an immediate `kubectl wait --for=condition=Ready=false` result can be stale.
    - Then wait for `kubectl wait --for=condition=Ready node/<node>` and for all PGs to be `active+clean` again
      (usually under a minute).
5. **Clean up:**

    ```sh
    kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph osd unset noout
    kubectl get pods -A --field-selector spec.nodeName=<node>,status.phase=Failed   # pre-reboot pods marked Terminated
    kubectl delete pods -A --field-selector spec.nodeName=<node>,status.phase=Failed # only after confirming replacements are Ready
    mise run talos:apply-node <node> --dry-run                                       # "No changes."
    ```

6. **Report to the user, then move on.** Only start the next node after this one is fully healthy.

**Expected while a node reboots:**
- if it holds the VIP, the API drops for a few seconds;
- if it's the etcd leader, leadership moves;
- degraded PGs recover quickly;
- Rook may run a `rook-ceph-mon-*-canary` pod, which is a scheduling probe, not a monitor failover.

## Upgrades

- **Talos:**
  1. Bump `talosVersion` in `talos/cluster.yaml`. If needed, bump `talosctl` in `.mise.toml` first.
  2. Run `mise run talos:upgrade-node <node>` per node, using the reboot procedure.
- **Kubernetes:**
  1. Bump `kubernetesVersion`. **Check the specific Talos release's support matrix** first. A Renovate rule in
     `.renovaterc.json5` caps kubelet for the current Talos minor; update that rule after a Talos minor upgrade.
  2. Run `mise run talos:upgrade-k8s`.
- **prometheus-operator CRDs** (`cluster.extraManifests`) are only applied at bootstrap and by `talos:upgrade-k8s`.
  After bumping `prometheusOperatorVersion` and applying the config, run `talos:upgrade-k8s`, even at the same
  Kubernetes version.

## Add a node

1. Copy a file in `talos/nodes/` and update the hostname, MAC, IP and install disk. Find the MAC and disk with
   `talosctl get links --insecure -n <ip>` and `talosctl get disks --insecure -n <ip>`.
2. For a worker, add `machine: { type: worker }` to the node file and create `talos/patches/worker/`.
3. `mise run talos:validate`.
4. Apply to the maintenance-mode node with `mise run talos:apply-node <node> --insecure`, then run
   `mise run talos:gen-talosconfig`.

## Don't

- Run `talos:gen-secrets` or replace the 1Password `talos` document for this cluster. It can't be recreated, and the
  nodes would stop trusting the config.
- Reset (`talos:reset`), or reboot more than one node, unless the user explicitly asks.
- Run `talos:gen-talosconfig` with a temporary `TALOSCONFIG` to "test" it. mise's `[env]` overrides it, and the run
  overwrites the real `talos/clusterconfig/talosconfig`.
