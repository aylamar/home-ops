---
name: add-secret
description: Use when adding, changing or wiring up a secret: a new 1Password item or field, an ExternalSecret for an app, a value Flux substitutes (like ${SECRET_DOMAIN}), or a secret needed during bootstrap. Covers where secrets live in this repo and how they reach the cluster.
---

# Add or change a secret

Secrets never go in git, encrypted or not (there is no SOPS). They live in the 1Password vault **Kubernetes** and
reach the cluster in one of three ways. Pick the right one first:

| What it's for | Mechanism | Example |
|---|---|---|
| An app's env vars or files | `ExternalSecret` next to the app's HelmRelease | `kubernetes/apps/media/sonarr/app/externalsecret.yaml` |
| A value used in manifests as `${VAR}` | `cluster-secrets`, built by `kubernetes/components/common/externalsecret.yaml` | `SECRET_DOMAIN` |
| Needed **before** External Secrets runs | `op://` template in `bootstrap/secrets/`, applied with `op inject` | 1Password Connect credentials |

Writing to 1Password and pushing changes that consume new fields are live operations. Do them only when the user asks
(see `AGENTS.md`).

## 1Password items

- **One item per app**, titled after the app (`immich`, `sonarr`). Shared infra items are `1password`, `cluster`,
  `cloudflare`, `flux`, `cloudnative-pg`, `volsync-bucket`, `volsync-minio-template`, and the `talos` document.
- **Field labels are UPPER_SNAKE,** usually prefixed with the app: `SONARR_API_KEY`, `IMMICH_POSTGRES_PASSWORD`.
- Recent infra items are Secure Notes with concealed fields. Older app items are Password items. ESO reads custom
  fields the same way from either.
- To list an item's field labels without printing values:

  ```sh
  op item get <item> --vault Kubernetes --format json | jq -r '.fields[].label'
  ```

  Never print values with `--reveal` or `op read` into a log or chat.
- To create an item from values you already hold, pipe a JSON template to `op item create --vault Kubernetes` (the
  SOPS migration did this). Never put values on the command line, where they end up in shell history.

## App secret (ExternalSecret)

```yaml
---
# yaml-language-server: $schema=https://kubernetes-schemas.pages.dev/external-secrets.io/externalsecret_v1.json
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: <app>-external-secret
spec:
  secretStoreRef:
    kind: ClusterSecretStore
    name: onepassword-connect
  target:
    name: <app>-secret
    template:
      engineVersion: v2
      data:
        <ENV_VAR_OR_FILENAME>: "{{ .<FIELD_LABEL> }}"
  dataFrom:
    - extract:
        key: <item-title>
    # - extract:            # more items can be merged in, e.g. the shared cloudnative-pg item
    #     key: cloudnative-pg
```

1. **Add it to the app's resources:** list `./externalsecret.yaml` in `app/kustomization.yaml`.
2. **Use it in the HelmRelease:** `envFrom: [{secretRef: {name: <app>-secret}}]`, or mount it as a file.
3. **Order it after the store:** add `external-secrets-stores` (namespace `external-secrets`) to the app's `ks.yaml`
   `dependsOn`.
4. **Write templates correctly:**
   - Every `{{ .FIELD }}` must be a real field label of an extracted item. An unknown label renders empty without an
     error.
   - When merging several items, labels must be unique across them.
   - Multi-line values (JSON credentials) work as-is.
5. **Name it by convention:** `<app>-external-secret` → `<app>-secret`. The infra ExternalSecrets from the SOPS
   migration use bare names; leave those alone.

## Flux substitution variable (`cluster-secrets`)

For a non-app value that manifests reference as `${VAR}`, e.g. a second domain:

1. Add a field to the 1Password `cluster` item (or the relevant infra item).
2. Map it in `kubernetes/components/common/externalsecret.yaml` under `target.template.data`.
3. **Also add it to `bootstrap/secrets/cluster-secrets.yaml`** as an `op://Kubernetes/<item>/<FIELD>` reference.
   Otherwise a rebuild can't render manifests that use it.
4. Use it as `${VAR}` in manifests. Keep in mind:
   - Every Flux Kustomization depends on `cluster-secrets` existing (`optional: false`), so a broken mapping can stall
     reconciliation everywhere.
   - Variables that aren't secret belong in a ConfigMap, not here.

## Bootstrap secret

Only for something that has to exist before ESO can run. Today that's just the 1Password Connect credentials and
`cluster-secrets`.

1. Add a Secret with `op://Kubernetes/<item>/<FIELD>` values to `bootstrap/secrets/`.
2. Apply it in `apply_secrets()` in `scripts/bootstrap-apps.sh` with `op inject < file`. Use stdin: in WSL, `op` is
   the Windows `op.exe`, which can't read Linux paths.
3. Add a matching ExternalSecret in the cluster so ESO takes the Secret over after bootstrap.

## Verify

- `kustomize build` the affected directory.
- Search the repo for any literal secret value or the real domain: nothing should match.
- Once it's live (only if the user asks you to check):
  - `kubectl get externalsecret -n <ns> <name>` shows `SecretSynced`;
  - `kubectl get secret -n <ns> <app>-secret -o jsonpath='{.data}' | jq 'keys'` lists the expected keys. Don't decode
    the values.
