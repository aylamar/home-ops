# 🚀 Deploying and Operating the Cluster

How to build, rebuild and maintain this cluster: three Talos Linux control plane nodes (`rhea-01`–`rhea-03`)
managed by [Flux](https://github.com/fluxcd/flux2), with every secret stored in 1Password.

- **Talos config** is rendered by `talosctl` from [`talos/`](../talos/). There is no talhelper and no generated config in git.
- **Secrets** live in the 1Password **Kubernetes** vault. Nothing secret is committed, not even encrypted.
  In the cluster, [External Secrets](https://external-secrets.io) reads them through 1Password Connect.
- **Tasks** are [mise](https://mise.jdx.dev) tasks. Run `mise tasks` to list them.

## 🗺️ How it fits together

| Path | What it holds |
|---|---|
| [`talos/cluster.yaml`](../talos/cluster.yaml) | Cluster name, API endpoint, installer image, Talos/Kubernetes versions |
| [`talos/nodes/`](../talos/nodes/) | One file per node: install disk, hostname, NIC (by MAC), static IP, VIP |
| [`talos/patches/`](../talos/patches/) | Machine config patches for all nodes (`global/`) and control planes (`controller/`) |
| [`scripts/render-talos-config.sh`](../scripts/render-talos-config.sh) | Renders a node's machine config with `talosctl gen config` |
| [`bootstrap/`](../bootstrap/) | Helmfile for the core charts, and `op://` Secret templates seeded before Flux starts |
| [`kubernetes/`](../kubernetes/) | Everything Flux manages |
| [`.mise/tasks/`](../.mise/tasks/) | `talos:*` and `bootstrap:*` tasks |

### Secrets in 1Password

Every item lives in the **Kubernetes** vault. ExternalSecrets read items by title, and each field label becomes a key.

| Item | Used for |
|---|---|
| `talos` (Document) | Talos secrets bundle (cluster CA, etcd CA, tokens, …). Required to render or apply any node config. |
| `1password` | `OP_CONNECT_CREDENTIALS_JSON`, `OP_CONNECT_TOKEN`: lets 1Password Connect and ESO reach the vault |
| `cluster` | `SECRET_DOMAIN`, substituted into manifests by Flux as `${SECRET_DOMAIN}` |
| `cloudflare` | Tunnel ID and credentials, plus API tokens for cert-manager and external-dns |
| `flux` | `FLUX_GITHUB_WEBHOOK_TOKEN` |
| one item per app | App secrets, e.g. `immich`, `cloudnative-pg` |

During bootstrap, `op inject` seeds the 1Password Connect credentials and `cluster-secrets` from
[`bootstrap/secrets/`](../bootstrap/secrets/), because Flux and ESO need them before ESO is running.
After that, ESO takes over those Secrets like any other.

> [!IMPORTANT]
> The `talos` document is the one secret you can't recreate. Without it you can't manage the running nodes.
> Keep an offline copy, e.g. a 1Password emergency kit plus an export of that document.

## 💻 Workstation

These steps assume Linux, macOS or WSL. On Windows, use WSL.

1. Install and activate [mise](https://mise.jdx.dev/getting-started.html) (e.g. `brew install mise`, then add
   `eval "$(mise activate zsh)"` to your shell rc).
2. Install the [1Password CLI](https://developer.1password.com/docs/cli/get-started/) and sign in (`op whoami` should work).
   - **WSL:** use the Windows CLI so it unlocks through the desktop app:
     `ln -s "/mnt/c/Users/<you>/AppData/Local/Microsoft/WinGet/Packages/AgileBits.1Password.CLI_Microsoft.Winget.Source_8wekyb3d8bbwe/op.exe" ~/.local/bin/op`
3. Install the tools:

    ```sh
    mise trust && mise install && mise run deps
    ```

    Only `talosctl` is pinned in [`.mise.toml`](../.mise.toml), since it renders and applies the machine config.
    Everything else tracks `latest`.

4. Write a `talosconfig` (it goes to `talos/clusterconfig/talosconfig`, which is gitignored):

    ```sh
    mise run talos:gen-talosconfig
    ```

mise sets `KUBECONFIG` and `TALOSCONFIG` to the repository's files. `mise run …` tasks always get them. Plain
`talosctl`, `kubectl` and `flux` only get them when mise is activated in your shell and you're inside the repository.
Otherwise `talosctl` falls back to `~/.talos/config` and fails with `failed to determine endpoints`. For a one-off
without activation, use `mise exec -- talosctl …`.

> [!TIP]
> **WSL:** the repository lives on the Windows drive, so git in WSL refuses it ("dubious ownership") until you allow it:
> `git config --global --add safe.directory /mnt/d/Documents/Projects/home-ops`

## 🏗️ Building the cluster

Use this both for a brand-new cluster and for rebuilding this one. For a rebuild, the 1Password items already
exist, so skip the steps marked **new cluster only**.

### 1. Prepare the machines

1. In the [Talos Image Factory](https://factory.talos.dev), build a schematic with only the system extensions you need.
   Put the installer image (`factory.talos.dev/installer/<schematic-id>`) in `installerImage` in
   [`talos/cluster.yaml`](../talos/cluster.yaml).
2. Download the ISO for the `talosVersion` in `cluster.yaml`, flash it, and boot each node from it. Nodes then wait
   in maintenance mode.
3. Check that the nodes are reachable on the Talos API port:

    ```sh
    nmap -Pn -n -p 50000 192.168.10.0/24 -vv | grep 'Discovered'
    ```

4. For each node, make sure [`talos/nodes/<node>.yaml`](../talos/nodes/) has the right MAC address, IP and install disk.
   To find them on a node in maintenance mode:

    ```sh
    talosctl get links --insecure --nodes <ip>
    talosctl get disks --insecure --nodes <ip>
    ```

### 2. Cloudflare (new cluster only)

1. Create an API token from the **Edit zone DNS** template, adding `Account - Cloudflare Tunnel - Read`. cert-manager
   and external-dns each have their own token field in the `cloudflare` item, so you can create two scoped tokens.
2. Create the tunnel:

    ```sh
    cloudflared tunnel login
    cloudflared tunnel create --credentials-file cloudflare-tunnel.json kubernetes
    ```

3. Fill in the `cloudflare` item: `CLOUDFLARE_TUNNEL_ID`, `CLOUDFLARE_TUNNEL_CREDENTIALS_JSON` (the contents of
   `cloudflare-tunnel.json`), `CLOUDFLARE_CERT_MANAGER_API_TOKEN` and `CLOUDFLARE_EXTERNAL_DNS_API_TOKEN`. Then delete
   `cloudflare-tunnel.json`.

### 3. 1Password (new cluster only)

1. Create the `1password`, `cluster` and `flux` items described [above](#secrets-in-1password). The Connect
   credentials file and token come from a [1Password Connect server](https://developer.1password.com/docs/connect/get-started/)
   created with access to the Kubernetes vault.
2. Create the Talos secrets bundle:

    ```sh
    mise run talos:gen-secrets
    ```

    This refuses to run if a `talos` document already exists. **Never replace it for a running cluster.**

### 4. Bootstrap Talos

```sh
mise run bootstrap:talos
```

This applies the rendered config to every node (`--insecure`, skipping nodes that are already configured), bootstraps
etcd on the first node, and writes `kubeconfig` to the repository root. It can take several minutes. Nodes report
`Ready=False` until the CNI is installed in the next step, and that's expected.

### 5. Bootstrap apps

```sh
mise run bootstrap:apps
```

This creates the namespaces and seeds the 1Password Connect and `cluster-secrets` Secrets with `op inject`. It then
installs cilium → coredns → cert-manager → external-secrets → flux-operator → flux-instance with
[`bootstrap/helmfile.yaml`](../bootstrap/helmfile.yaml), and Flux takes over from there. Watch the rollout:

```sh
kubectl get pods --all-namespaces --watch
flux get ks -A
```

Errors such as "couldn't get current server API group list" and "no matching resources found" are normal while things
come up, as are short failures in Kustomizations that wait on `external-secrets-stores`. If bootstrap gets interrupted,
re-run the same task, since every step is safe to repeat.

## 🛠️ Day-2 operations

### Changing node configuration

Edit [`talos/patches/`](../talos/patches/), [`talos/nodes/`](../talos/nodes/) or
[`talos/cluster.yaml`](../talos/cluster.yaml), then:

```sh
mise run talos:validate                        # render + validate all nodes with throwaway secrets
mise run talos:apply-node rhea-01 --dry-run    # diff against the running node, changes nothing
mise run talos:apply-node rhea-01              # apply; the dry run tells you if it will reboot
```

- Apply one node at a time, and wait for it to be `Ready` before moving on to the next. If the dry run says
  **with a reboot**, follow [Rebooting a node safely](#rebooting-a-node-safely).
- `talos:render <node>` prints the full config.
- `talos:apply-cluster` applies to all nodes in order, and accepts the same flags (e.g. `--dry-run`).
- Extra arguments go straight to `talosctl apply-config`, e.g. `--mode=no-reboot` or `--mode=staged`.

> [!NOTE]
> `cluster.extraManifests`, the prometheus-operator CRDs, are only applied at bootstrap and by `talos:upgrade-k8s`.
> After changing `prometheusOperatorVersion`, run `mise run talos:upgrade-k8s`, even at the same Kubernetes version,
> to sync them.

### Rebooting a node safely

Every node runs a control plane, an etcd member, a Ceph monitor and the only Ceph OSD on that node. A reboot from a
config change or an upgrade is safe one node at a time, as long as the other two are healthy.

1. Check that the cluster is healthy:

    ```sh
    kubectl get nodes                                                          # all Ready
    talosctl --nodes 192.168.10.51,192.168.10.52,192.168.10.53 etcd status     # same raft index, no errors
    kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph status            # 3 mons in quorum, 3 OSDs up, all PGs active+clean
    ```

2. Stop Ceph from rebalancing data while the node's OSD is down:

    ```sh
    kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph osd set noout
    ```

3. Apply the change, or run the upgrade, for that one node.
4. Wait for the node to come back. Talos takes a moment to start the reboot after the apply returns, and the node can
   still show `Ready` in between. So confirm the reboot happened first: the uptime from
   `talosctl --nodes <ip> read /proc/uptime` drops to a few seconds. Then wait for `Ready` and all PGs `active+clean`.
5. Clear the flag and the records of pods the shutdown terminated (their replacements are already running), then
   confirm the node has no remaining diff:

    ```sh
    kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph osd unset noout
    kubectl delete pods -A --field-selector spec.nodeName=<node>,status.phase=Failed
    mise run talos:apply-node <node> --dry-run                                 # "No changes."
    ```

Expected while it reboots:
- If the node holds the VIP (`192.168.10.100`), the API drops for a few seconds.
- If the node is the etcd leader, leadership moves to another node.
- Ceph shows degraded PGs and catches up in under a minute.
- Rook may briefly start a `rook-ceph-mon-*-canary` pod. It's a scheduling probe, not a monitor failover.

### Upgrading Talos

1. Bump `talosVersion` in [`talos/cluster.yaml`](../talos/cluster.yaml). Renovate opens PRs for this.
2. Keep the pinned `talosctl` in [`.mise.toml`](../.mise.toml) at the same minor or one ahead.
3. Upgrade one node at a time, following [Rebooting a node safely](#rebooting-a-node-safely):

    ```sh
    mise run talos:upgrade-node rhea-01
    ```

### Upgrading Kubernetes

1. Bump `kubernetesVersion` in [`talos/cluster.yaml`](../talos/cluster.yaml), staying within what the running Talos
   version supports. A Renovate rule in [`.renovaterc.json5`](../.renovaterc.json5) caps it for that reason.
2. Run:

    ```sh
    mise run talos:upgrade-k8s
    ```

### Adding a node

1. Copy one of the files in [`talos/nodes/`](../talos/nodes/), named after the new node, and update its hostname, MAC
   and IP. For a worker, add `machine: { type: worker }` to its first document and create `talos/patches/worker/`.
2. Boot the node from the ISO, then:

    ```sh
    mise run talos:apply-node <node> --insecure
    mise run talos:gen-talosconfig    # adds the node to talosconfig
    ```

### Adding a secret for an app

1. Create an item in the Kubernetes vault named after the app, with one field per key.
2. Add an `ExternalSecret` next to the app's HelmRelease. See
   [`kubernetes/apps/media/immich/app/externalsecret.yaml`](../kubernetes/apps/media/immich/app/externalsecret.yaml)
   for an example. Then add `external-secrets-stores` to `dependsOn` in the app's `ks.yaml`.

## 🌐 Networking and DNS

- **Gateways:** [Envoy Gateway](../kubernetes/apps/network/envoy-gateway/) serves an `external` gateway (published
  through the Cloudflare tunnel) and an `internal` one. To expose an app, attach an `HTTPRoute` to the matching
  gateway in the `network` namespace.
- **Public DNS:** [external-dns](../kubernetes/apps/network/external/external-dns/) creates Cloudflare records for
  routes on the `external` gateway.
- **Home DNS:** [external-dns-unifi](../kubernetes/apps/network/internal/external-dns-unifi/) and
  [k8s-gateway](../kubernetes/apps/network/internal/k8s-gateway/) serve names for the `internal` gateway on the LAN.

## 📜 Certificates

cert-manager issues the wildcard certificate with a DNS-01 challenge through Cloudflare. Both
[staging and production](../kubernetes/apps/cert-manager/cert-manager/tls/) certificates are defined, and the
gateways use production. Check their status with:

```sh
kubectl -n cert-manager get certificates
kubectl -n cert-manager describe certificate <name>
```

## 🪝 GitHub webhook

Flux reconciles on push through a webhook at `flux-webhook.${SECRET_DOMAIN}`. To set it up:

1. Get the webhook path:

    ```sh
    kubectl -n flux-system get receiver github-webhook --output=jsonpath='{.status.webhookPath}'
    ```

2. In the GitHub repository settings, add a webhook with these settings:
   - URL: `https://flux-webhook.<your domain>` followed by the path from step 1
   - Content type: `application/json`
   - Secret: the `FLUX_GITHUB_WEBHOOK_TOKEN` field of the `flux` item
   - Events: just the `push` event

## 💥 Reset

To wipe every node back to maintenance mode. This destroys the cluster.

```sh
mise run talos:reset
```

The 1Password items are untouched, so you can rebuild by following **Building the cluster** above.

## 🐛 Debugging

```sh
mise run reconcile                                  # force Flux to pull the latest commit
flux get sources git -A                             # is the repo synced?
flux get ks -A                                      # are Kustomizations ready?
flux get hr -A                                      # are HelmReleases ready?
kubectl get externalsecrets -A                      # are secrets syncing from 1Password?
kubectl -n <namespace> get pods -o wide
kubectl -n <namespace> logs <pod> -f
kubectl -n <namespace> describe <resource> <name>
kubectl -n <namespace> get events --sort-by='.metadata.creationTimestamp'
talosctl --nodes <ip> dmesg                         # node-level problems
talosctl --nodes <ip> get machinestatus
```

If an ExternalSecret isn't syncing, check that its 1Password item exists in the Kubernetes vault with the expected
title and field labels. Then check `kubectl get clustersecretstore onepassword-connect`.
