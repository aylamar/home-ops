---
name: add-app
description: Use when deploying a new application to the cluster. Scaffolds a Flux Kustomization plus an app-template HelmRelease under kubernetes/apps/ (new app, new service, "add X to the cluster"), with optional volsync backups, 1Password secrets, routes, homepage tile, NFS media and a Postgres database.
---

# Add a new application

Creates `kubernetes/apps/<namespace>/<app>/` following this repository's conventions (see `AGENTS.md`). The model
app is **`kubernetes/apps/media/sonarr`**. When something here doesn't cover a case, copy sonarr, not another repo
or `listenarr`.

| Need | Look at |
|---|---|
| Typical app: secrets, volsync, internal route, homepage widget | `kubernetes/apps/media/sonarr` |
| Public (external) route, probes, container hardening | `kubernetes/apps/default/echo-server` |
| Postgres database via `postgres-init` | `kubernetes/apps/media/immich` |

## Step 1: Gather details

Ask the user for anything not already given:

1. **App name** and **namespace**. Existing namespaces: `ls kubernetes/apps/`.
2. **Image** repository and tag: upstream's current release. Never take a version from memory.
3. **Port** the app listens on.
4. **Route:** none, internal (default) or external (public through the Cloudflare tunnel)? Which hostname
   (default `<app>`)?
5. **Homepage tile?** Group (`Downloads`, `Media`, `Games`, `Observability`), icon and description, plus a widget
   type if homepage supports the app.
6. **Persistence:** does it keep state (→ volsync)? How big (default 4Gi)? Which path inside the container?
7. **NFS media:** does it need `/media` from the NAS?
8. **Secrets:** env vars from 1Password? Get the item title **and its exact field names**. If the item doesn't exist
   yet, follow the `add-secret` skill.
9. **Database:** does it need Postgres?
10. **Dependencies:** other Flux Kustomizations it needs.

## Step 2: Create the files

```
kubernetes/apps/<namespace>/<app>/
├── ks.yaml
└── app/
    ├── kustomization.yaml
    ├── helmrelease.yaml
    └── externalsecret.yaml   # only with secrets
```

### ks.yaml

```yaml
---
# yaml-language-server: $schema=https://kubernetes-schemas.pages.dev/kustomize.toolkit.fluxcd.io/kustomization_v1.json
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: &app <app>
  namespace: &namespace <namespace>
spec:
  targetNamespace: *namespace
  dependsOn:
    - name: external-secrets-stores    # if it has an ExternalSecret or uses volsync
      namespace: external-secrets
    - name: rook-ceph-cluster           # if it uses volsync / Ceph storage
      namespace: rook-ceph
  components:
    - ../../../../components/volsync    # only with persistence
  path: ./kubernetes/apps/<namespace>/<app>/app
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system
    namespace: flux-system
  commonMetadata:
    labels:
      app.kubernetes.io/name: *app
  healthChecks:
    - apiVersion: helm.toolkit.fluxcd.io/v2
      kind: HelmRelease
      name: *app
      namespace: *namespace
  interval: 30m
  retryInterval: 1m
  timeout: 3m
  postBuild:                            # only with persistence
    substitute:
      APP: *app
```

- `healthChecks` use `apiVersion: helm.toolkit.fluxcd.io/v2`, the only HelmRelease version the cluster serves.
  `healthChecks.name` is the HelmRelease's name. It's usually `*app`, but for apps with several releases (immich), name
  the main one (`immich-server`).
- Drop `dependsOn` entries that don't apply. With no dependencies at all, remove `dependsOn`.
- Add `pg-cluster` (namespace `database`) to `dependsOn` for database apps.
- **Volsync knobs** go in `postBuild.substitute`, only when the defaults don't fit (see
  `kubernetes/components/volsync/`):
  - `VOLSYNC_CAPACITY` (default `4Gi`);
  - `VOLSYNC_PUID` / `VOLSYNC_PGID` (default `568`, must match the pod's user);
  - `VOLSYNC_CACHE_CAPACITY` (default `2Gi`);
  - `VOLSYNC_STORAGECLASS` (default `ceph-block`).
- The component creates a PVC named `${APP}` and restores it from the latest backup the first time it's created.

### app/kustomization.yaml

```yaml
---
# yaml-language-server: $schema=https://json.schemastore.org/kustomization
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ./externalsecret.yaml   # only with secrets
  - ./helmrelease.yaml
```

### app/helmrelease.yaml

```yaml
---
# yaml-language-server: $schema=https://raw.githubusercontent.com/bjw-s/helm-charts/common-5.0.0/charts/library/common/values.schema.json
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: &app <app>
spec:
  releaseName: *app
  interval: 30m
  chartRef:
    kind: OCIRepository
    name: app-template
    namespace: flux-system
  dependsOn:                      # with volsync / Ceph storage
    - name: rook-ceph-cluster
      namespace: rook-ceph
  maxHistory: 2
  install:
    remediation:
      retries: 3
  rollback:
    cleanupOnFail: true
  upgrade:
    force: true
    cleanupOnFail: true
    remediation:
      retries: 3
  uninstall:
    keepHistory: false
  values:
    defaultPodOptions:
      securityContext:
        runAsUser: 568
        runAsGroup: 568
        fsGroup: 568
        fsGroupChangePolicy: OnRootMismatch
    controllers:
      <app>:
        containers:
          app:
            image:
              repository: <image-repo>
              tag: <version>@sha256:<digest>
            env:
              TZ: America/Chicago
            resources:
              requests:
                cpu: 10m
                memory: <request>
              limits:
                memory: <limit>
    service:
      app:
        controller: *app
        ports:
          http:
            port: &port <port>
```

- **Don't add a chart version.** `app-template` is shared, and its version lives in
  `kubernetes/flux/meta/repositories/oci/app-template.yaml`.
- **Image digest:** resolve it, e.g. `crane digest <repo>:<tag>` or
  `docker buildx imagetools inspect <repo>:<tag>`. If you can't, use the plain tag and say so.
- **User:** keep `568` unless the image needs a specific UID. If it does, set `VOLSYNC_PUID`/`VOLSYNC_PGID` in
  `ks.yaml` to match.
- **Probes:** add them when the app has a health endpoint (copy echo-server's custom HTTP probe with a YAML anchor).
- **Hardening:** add `runAsNonRoot: true` and the container `securityContext` (`allowPrivilegeEscalation: false`,
  `capabilities: { drop: ["ALL"] }`) when the image allows it.
- **Config URL:** if the app needs its public URL, use `https://<app>.${SECRET_DOMAIN}`, as sonarr's
  `SONARR__APPLICATION_URL` does.

**Optional blocks under `values`:**

Route, internal (the default):

```yaml
    route:
      app:
        annotations:                                  # homepage tile, optional
          gethomepage.dev/enabled: "true"
          gethomepage.dev/group: <Downloads|Media|Games|Observability>
          gethomepage.dev/name: <App Name>
          gethomepage.dev/icon: <app>.svg
          gethomepage.dev/description: <short description>
        hostnames: ["<app>.${SECRET_DOMAIN}"]
        parentRefs:
          - name: internal
            namespace: network
            sectionName: https
        rules:
          - backendRefs:
              - identifier: app
                port: http
```

- **External (public) route:** use `parentRefs: [{name: external, namespace: network, sectionName: https}]` **and**
  add the annotation `external-dns.kubernetes.io/target: "external.${SECRET_DOMAIN}"`. Without that annotation, no
  public DNS record is created.
- **Homepage widget:** add `gethomepage.dev/widget.type`, `widget.url` (in-cluster:
  `http://<app>.<namespace>.svc.cluster.local:<port>`) and
  ``widget.key: "{{ `{{HOMEPAGE_VAR_<APP>_TOKEN}}` }}"``. The backticks stop Helm from templating it. Then add
  `HOMEPAGE_VAR_<APP>_TOKEN` to `kubernetes/apps/default/homepage/app/externalsecret.yaml`, mapped from the app's
  1Password item. sonarr is the example.
- **Never write the real domain.** Always use `${SECRET_DOMAIN}`.

Persistence (pairs with the volsync component):

```yaml
    persistence:
      config:
        enabled: true
        existingClaim: *app          # the volsync PVC is named after ${APP}
        globalMounts:                # without globalMounts, app-template mounts it at /<name>, i.e. /config (as sonarr does)
          - path: /config
      tmp:
        type: emptyDir
      media:                         # only if it needs NAS media
        type: nfs
        server: "192.168.10.42"
        path: /mnt/data/media
        globalMounts:
          - path: /media
```

Secrets: add this to the container, and create `externalsecret.yaml` (next section):

```yaml
            envFrom:
              - secretRef:
                  name: <app>-secret
```

Database: add an init container that creates the app's database and user, and depend on `pg-cluster`. Copy the
current `postgres-init` image tag from `kubernetes/apps/media/immich/app/server/helmrelease.yaml`, never from memory:

```yaml
        initContainers:
          01-init-db:
            image:
              repository: ghcr.io/home-operations/postgres-init
              tag: <copy from immich>
            envFrom:
              - secretRef:
                  name: <app>-secret
```

### app/externalsecret.yaml (only with secrets)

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
        <ENV_VAR>: "{{ .<FIELD_LABEL> }}"
  dataFrom:
    - extract:
        key: <1password-item-title>
```

- **Field labels must be the item's real labels.** A wrong label renders an empty value with no error. If you don't
  have them, write `<FIXME: 1Password field>` and call it out.
- **For a database**, also extract the shared `cloudnative-pg` item and map the `INIT_POSTGRES_*` variables, exactly
  as `kubernetes/apps/media/immich/app/externalsecret.yaml` does:
  - `INIT_POSTGRES_HOST` from `POSTGRES_HOSTNAME`, and `INIT_POSTGRES_SUPER_PASS` from `POSTGRES_SUPER_PASSWORD`;
  - `INIT_POSTGRES_DBNAME`, `INIT_POSTGRES_USER` and `INIT_POSTGRES_PASS` from the app's own fields.

## Step 3: Register it

Add `./<app>/ks.yaml` to `resources` in `kubernetes/apps/<namespace>/kustomization.yaml`, in alphabetical order.

**For a new namespace**, create `kubernetes/apps/<namespace>/kustomization.yaml`, copied from an existing one
(`namespace: <namespace>`, `components: [../../components/common]`, `resources: [...]`):
- The `common` component creates the Namespace and the `cluster-secrets` ExternalSecret that Flux needs for
  `${SECRET_DOMAIN}`.
- There's no list of namespaces to update anywhere else: Flux and `scripts/bootstrap-apps.sh` discover the directory.

## Step 4: Verify

```sh
kustomize build kubernetes/apps/<namespace>/<app>/app   # must render; ${APP}/${SECRET_DOMAIN} stay literal
kustomize build kubernetes/apps/<namespace>              # namespace kustomization still renders
flate test -p ./kubernetes/flux/cluster                  # what CI runs, if available
```

Then check that no literal domain or secret value crept in. Show the user the files, and tell them which 1Password
item and fields must exist **before** the commit reaches `master`: otherwise the ExternalSecret fails and the app
won't start. Commit style: `feat: add <app>`.

## Common mistakes

- **Copying `listenarr`, or a pattern from onedr0p/bjw-s:** per-app OCIRepositories, kopiur and `envoy-internal`
  gateway names don't exist here.
- **`v2beta1` in `healthChecks`** (from older examples elsewhere): the cluster only serves `v2`.
- **Writing the real domain** instead of `${SECRET_DOMAIN}`.
- **An external route without the `external-dns.kubernetes.io/target` annotation:** no DNS record gets created.
- **A volsync component without `postBuild.substitute.APP`,** or `existingClaim` not matching `${APP}`.
- **A non-568 image without matching `VOLSYNC_PUID`/`VOLSYNC_PGID`:** backups and restores get the wrong ownership.
- **Guessing 1Password field names,** or committing before the item exists.
- **Renaming an existing app:** the PVC and backups are keyed on the name. That's a data-migration task, not an
  edit.
