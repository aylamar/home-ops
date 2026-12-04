# Repository instructions

This file is the canonical, agent-independent source of repository policy. Task workflows live in
`.claude/skills/<name>/SKILL.md` (see [Task guidance](#task-guidance)). The human-facing runbook is
[`docs/deploy.md`](docs/deploy.md); read it before operational work.

## Repository map

- `kubernetes/apps/<namespace>/<app>/`: one directory per app: a Flux Kustomization (`ks.yaml`) plus `app/` (and
  sometimes `config/`, `tls/` or other sub-paths) with the HelmRelease and related manifests.
- `kubernetes/apps/<namespace>/kustomization.yaml`: sets `namespace:`, includes the `common` component, and lists
  each app's `ks.yaml`. There is no root `kubernetes/apps/kustomization.yaml`; Flux discovers namespace directories.
- `kubernetes/flux/cluster/ks.yaml`: Flux entry point. `cluster-meta` (repositories in `kubernetes/flux/meta/`) then
  `cluster-apps`, which patches every child Kustomization with `postBuild.substituteFrom` (`cluster-secrets`,
  `cluster-settings`).
- `kubernetes/flux/meta/repositories/`: shared chart sources: HelmRepositories (`helm/`), the shared `app-template`
  OCIRepository (`oci/`).
- `kubernetes/components/`: `common` (namespace + `cluster-secrets` ExternalSecret, applied to every namespace) and
  `volsync` (PVC + restic backup/restore, per app).
- `talos/`: `cluster.yaml` (versions, endpoint, installer image), `nodes/<node>.yaml`, `patches/{global,controller}`.
  Configs are rendered by `scripts/render-talos-config.sh`; nothing generated is committed.
- `bootstrap/`: `helmfile.yaml` (charts installed before Flux) and `secrets/` (`op://` templates for `op inject`).
- `.mise.toml` + `.mise/tasks/*.toml`: tools and tasks (`mise tasks` lists them). There is no Taskfile or justfile.
- `.github/workflows/ci.yaml`: CI runs `flate test -p ./kubernetes/flux/cluster` and zizmor.

## Cluster facts

- Three Talos control-plane nodes, all schedulable: `rhea-01`–`rhea-03` (`192.168.10.51`–`.53`), API VIP
  `192.168.10.100`. Each node runs etcd, a Ceph mon and one Ceph OSD, so only one node may be down at a time.
- Storage: Rook Ceph (`ceph-block` storage class, `csi-ceph-blockpool` snapshots); bulk media over NFS from
  `192.168.10.42` (`/mnt/data/media`).
- Ingress is Gateway API via Envoy Gateway: gateways `internal` and `external` in namespace `network`, listener
  `sectionName: https`. Public names go through the Cloudflare tunnel; external-dns (Cloudflare) and
  external-dns-unifi + k8s-gateway handle DNS.
- Postgres: CloudNativePG cluster `postgres` in `database` (Flux Kustomization `pg-cluster`). Apps create their own
  database with the `ghcr.io/home-operations/postgres-init` init container.

## Project conventions

- **Follow neighbouring apps, not other home-ops repos.** onedr0p and bjw-s use different layouts (per-app
  OCIRepositories, kopiur, justfiles). Check this tree before copying a pattern. `kubernetes/apps/media/sonarr` is
  the reference app for current style. Don't use `listenarr` as a model.
- **Flux Kustomizations (`ks.yaml`) set `metadata.namespace`** with the anchor `namespace: &namespace <ns>`, plus
  `metadata.name: &app <app>`, `spec.targetNamespace: *namespace`, and
  `commonMetadata.labels.app.kubernetes.io/name: *app`. HelmReleases and other app manifests omit
  `metadata.namespace`; `targetNamespace` supplies it.
- **App workloads use the shared `app-template` chart:** `chartRef: {kind: OCIRepository, name: app-template,
  namespace: flux-system}`. Its version is set once in `kubernetes/flux/meta/repositories/oci/app-template.yaml`, so a
  bump affects every app-template HelmRelease. Infrastructure charts use HelmRepositories from
  `kubernetes/flux/meta/repositories/helm/` or a per-app OCIRepository.
- **Use `helm.toolkit.fluxcd.io/v2`** for HelmReleases and in `healthChecks`. The cluster only serves `v2`, so
  never use `v2beta1`, even when copying from older examples elsewhere.
- **Container images:** `tag: <version>@sha256:<digest>` where the digest can be resolved. Renovate updates both.
- **App defaults:**
  - `defaultPodOptions.securityContext` sets `runAsUser`, `runAsGroup` and `fsGroup` to `568`, with
    `fsGroupChangePolicy: OnRootMismatch`. Use the image's own UID if it needs one.
  - `env.TZ: America/Chicago`.
  - Requests are set. Prefer also setting a memory limit.
  - Where the image allows it, add `runAsNonRoot: true` and container hardening (`allowPrivilegeEscalation: false`,
    `capabilities: { drop: ["ALL"] }`), as `default/echo-server` does.
- **Hostnames are always `<name>.${SECRET_DOMAIN}`.** Flux substitutes the real domain at apply time.
- **External routes** need both `parentRefs: [{name: external, namespace: network, sectionName: https}]` and the
  annotation `external-dns.kubernetes.io/target: "external.${SECRET_DOMAIN}"`. Internal is the default.
- **Homepage tiles** come from `gethomepage.dev/*` route annotations. The groups in use are `Downloads`, `Media`,
  `Games` and `Observability`.
- **YAML:** start documents with `---` and a `# yaml-language-server: $schema=…` line copied from a neighbouring file
  of the same kind. Keep the key order of neighbouring files, and avoid unrelated reformatting.
- **Commits:** conventional style: `feat: add <app>`, `fix(<app>): <change>`, `docs: …`, `chore: …`.

## Secrets and operational safety

- **Nothing secret is committed, encrypted or not.** There is no SOPS. Secrets live in the 1Password vault
  **Kubernetes** and reach the cluster through External Secrets (`ClusterSecretStore` `onepassword-connect`). Never
  put secret values in Helm values, ConfigMaps or commit messages.
- **Never write the real domain anywhere in the repo.** Always use `${SECRET_DOMAIN}`. The same goes for anything
  else that comes from `cluster-secrets`.
- **`op://` references are fine to commit**, since they're names, not values (`bootstrap/secrets/`). Output from
  `op inject`, `op read`, `talos:render` or `talos:gen-talosconfig` contains real secrets: don't print it, log it or
  commit it.
- **ExternalSecret convention for apps:**
  - `metadata.name: <app>-external-secret` and `target.name: <app>-secret`;
  - `template.engineVersion: v2`, and `dataFrom.extract.key: <1Password item title>`;
  - field labels are UPPER_SNAKE, usually prefixed with the app (`IMMICH_POSTGRES_PASSWORD`).
  - **Never guess a field name:** a wrong one renders an empty value without an error.
  - Infra ExternalSecrets added during the SOPS migration (`cert-manager`, `cloudflared`, `external-dns`,
    `github-webhook-token`, `onepassword-connect`, `cluster-secrets`) use the bare name; leave them as they are.
- **Repository edits do not authorize live changes.** Don't apply, reconcile, upgrade, reboot, reset, delete, or write
  to 1Password unless the user explicitly asks for that operation. Read-only `kubectl`/`talosctl`/`flux get` checks
  are fine.
- **Treat these as data-loss or availability risks:** renaming an app (the volsync PVC and backups are keyed on
  `${APP}`), changing `VOLSYNC_*` capacity or storage class, `prune`/`suspend` changes, deleting a `ks.yaml`, CNPG
  cluster settings, Ceph pool or storage-class changes, and the Talos `talos` document in 1Password (it can't be
  recreated for a running cluster). Spell out the impact before recommending any of these.
- **Node reboots** (Talos config changes that say "with a reboot", Talos upgrades) go one node at a time, following
  the `talos-node` skill.

## Validation

Run tools through mise (`mise run …`, or `mise exec -- <tool>`). Plain `talosctl`/`kubectl` only pick up the repo's
`TALOSCONFIG`/`KUBECONFIG` when mise is activated in the shell. The working environment is WSL; git in WSL needs
`safe.directory` for this repo (see `docs/deploy.md`).

- **Kubernetes manifests:** `kustomize build kubernetes/apps/<ns>/<app>/app` must render. `${VAR}` placeholders
  staying literal is expected, because Flux substitutes them. For anything under `kubernetes/`, also run CI's check
  when possible: `flate test -p ./kubernetes/flux/cluster`.
- **Talos:** `mise run talos:validate` (throwaway secrets, no 1Password needed), then
  `mise run talos:apply-node <node> --dry-run` to see the live diff.
- **Documentation:** check relative links and paths.

Report which checks ran and which didn't. Never claim an unavailable check passed. For Talos or Kubernetes version
changes, check the Talos support matrix for that specific Talos release (Renovate caps kubelet in `.renovaterc.json5`
for the same reason).

## Task guidance

Read the matching skill before doing these tasks:

| Task | Skill |
|---|---|
| Add an application to the cluster | `.claude/skills/add-app/SKILL.md` |
| Add or change a secret (1Password + ExternalSecret, or a bootstrap secret) | `.claude/skills/add-secret/SKILL.md` |
| Change Talos node config, upgrade Talos/Kubernetes, reboot a node | `.claude/skills/talos-node/SKILL.md` |
| Review a Renovate PR or dependency bump | `.claude/skills/renovate-review/SKILL.md` |

Skills describe how to do a task. They don't grant permission for live operations, and they don't override this file.

## Instruction ownership

- Shared policy lives here, task workflows live in `.claude/skills/`, and the operator runbook lives in
  `docs/deploy.md`. Don't duplicate policy into skills; link back here instead.
- `CLAUDE.md` only imports this file (`@AGENTS.md`). Skills live directly in `.claude/skills/` rather than behind
  symlinks, because this repository is checked out on Windows (`core.symlinks=false`), where symlinks become plain text
  files.
- Keep personal preferences, credentials and permissions in user-level config. `.claude/settings.local.json` is
  personal and gitignored.
