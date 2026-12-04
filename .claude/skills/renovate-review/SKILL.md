---
name: renovate-review
description: Use when reviewing a Renovate PR or any dependency bump in this repo, whether container image or digest, Helm chart (HelmRepository or OCI), the shared app-template chart, Talos/Kubernetes versions, GitHub Actions, or mise tools. Works out what changes on deploy and whether this repo depends on the old behaviour before recommending a merge.
---

# Review a Renovate update

Flux deploys `master` shortly after merge, so the question is **what changes in the running cluster, and does
anything here rely on the old behaviour?** `AGENTS.md` takes precedence over this skill. Reviewing is read-only:
don't merge, push or reconcile unless asked.

## 1. Identify the update and its footprint

List every dependency in the PR with its old and new versions; groups (Rook-Ceph, Flux Operator, Immich) bump
several at once. Then classify each one:

| Type | Where it lives | Footprint |
|---|---|---|
| Container image or digest | `image.tag` in a HelmRelease | that app only |
| **`app-template` chart** | `kubernetes/flux/meta/repositories/oci/app-template.yaml` | **every app-template HelmRelease (29)**: check its release notes for changed defaults |
| Helm chart (HelmRepository) | `chart.spec.version` in a HelmRelease | that release, plus anything consuming its CRDs or services |
| Per-app OCI chart | the OCIRepository `ref.tag` next to the app | that release |
| Bootstrap chart | `bootstrap/helmfile.yaml` | only used on rebuild, but should track the Flux HelmRelease's version |
| Talos (`ghcr.io/siderolabs/installer`) | `talos/cluster.yaml` `talosVersion` | node reboots, done by hand via the `talos-node` skill; merging doesn't upgrade nodes |
| Kubernetes (`ghcr.io/siderolabs/kubelet`) | `talos/cluster.yaml` `kubernetesVersion` | applied by hand with `talos:upgrade-k8s` |
| prometheus-operator CRDs | `talos/cluster.yaml` `prometheusOperatorVersion` | applied by `talos:upgrade-k8s`, not by merging |
| `talosctl` | `.mise.toml` (the only pinned tool) | your workstation; keep it at the cluster's Talos minor or one ahead |
| GitHub Actions | `.github/workflows/*.yaml` (digest-pinned) | CI only |

OCI chart tags are pinned by tag, not by `@sha256`. That isn't a finding. Most mise tools are `latest` on purpose,
so Renovate won't propose them.

## 2. Check the rendered impact

The git diff often hides the real change: a chart bump can change every manifest it renders.

```sh
flate test -p ./kubernetes/flux/cluster                     # what CI runs
flate diff all --path ./kubernetes/flux/cluster --base master   # rendered diff, if available
```

Check the PR's CI result too. If you couldn't render it, say the impact is **unverified**, never "safe".

Look closely for:
- changed resource names, labels, selectors or ports;
- Service and route changes;
- CRDs and API versions;
- PVC, storage-class and StatefulSet field changes (immutable fields, possible data loss);
- probes and RBAC;
- `prune` or `suspend` changes.

## 3. Verify upstream

Use real upstream evidence, not just the PR's summary. That's required for majors, 0.x minors, multi-version jumps,
and anything storage, network or secret related.

- **Images:** the project's release notes or compare view. `ghcr.io/home-operations/*` images are built in
  `home-operations/containers`; check the app's own release notes too. A digest-only refresh of the same tag usually
  needs only a consistency check.
- **Charts:** the chart's changelog or templates between the two versions. If the chart's `appVersion` changes,
  also check the app's release notes.
- **app-template:** `bjw-s-labs/helm-charts` release notes for `app-template` and the `common` library. Look for
  changed defaults or renamed values that the HelmReleases here rely on (`route`, `persistence`,
  `defaultPodOptions`, `serviceMonitor`).
- **Talos and Kubernetes:** confirm the target Kubernetes version is supported by **the specific Talos version the
  nodes run** (`kubectl get nodes -o wide`, or `talosVersion` once it's applied), and cite the Talos support matrix.
  `.renovaterc.json5` has a rule capping kubelet for the current Talos minor: a PR that gets past it, or a Talos
  minor bump that should lift it, both need calling out.
- **Infra components** need extra care: Cilium, Envoy Gateway, cert-manager, external-secrets, 1Password Connect,
  Rook/Ceph, CloudNativePG, volsync and Flux.

If you can't verify something, say exactly what is unverified.

## 4. Search for exposure in this repo

Search for what the update removes or renames, not just whether this repo sets the new value. Places to check:
- `values` in HelmReleases;
- `ks.yaml` `dependsOn` and `healthChecks`. A renamed HelmRelease breaks the health check that names it, and a
  chart that becomes unhealthy now fails its Kustomization;
- ServiceMonitors, PrometheusRules and Grafana dashboards;
- HTTPRoutes, Gateway listeners and policies;
- `kubernetes/components/` (`common`, `volsync`), which every app using them inherits;
- the bootstrap path: `bootstrap/helmfile.yaml` versions and `scripts/bootstrap-apps.sh`.

A documented convention in `AGENTS.md` is not a finding.

## 5. Verdict

- **Recommendation:** merge, merge with follow-up, or hold.
- **What changes when it deploys,** with evidence: rendered diff, CI, upstream links.
- **Any follow-up step that merging won't do,** for example:
  - Talos and Kubernetes upgrades and CRD syncs (`talos-node` skill);
  - keeping `bootstrap/helmfile.yaml` in sync with the Flux release;
  - lifting the kubelet cap rule.
- **Blockers only when concrete:** the changed line, the affected consumer, the failure mode, and the evidence.
  "Unknown / needs verification" beats a guessed failure or a guessed pass.

For a same-tag digest refresh, keep it short: the recommendation, what changed, and any caveat.
