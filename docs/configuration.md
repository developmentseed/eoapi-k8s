---
title: "Configuration Options"
description: "Complete reference for Helm values, database types, ingress setup, and service configuration"
external_links:
  - name: "eoapi-k8s Repository"
    url: "https://github.com/developmentseed/eoapi-k8s"
  - name: "Helm Values Documentation"
    url: "https://helm.sh/docs/chart_best_practices/values/"
---

# Configuration Options

## Required Values

The required values to pass to `helm install` or `helm template` commands can be found in our schema validation:

```bash
{
  "required": [
    "service"
  ]
}
```

Most fields have sensible defaults. Deployment git SHA is injected at chart publish time, or falls back to chart version; override with `gitSha` if needed.

| **Values Key** | **Description** | **Default** | **Choices** |
|:--------------|:----------------|:------------|:------------|
| `service.port` | Port for all services (vector/raster/stac) | 8080 | any valid port |
| `gitSha` | Optional SHA override for deployment tracking | (auto) | any valid SHA |

## Database Configuration

`postgresql.type` has no default: set it to choose the database. The chart fails to render until it is set. This makes upgrades from the Crunchy operator stop instead of silently replacing the database.

### CloudNativePG Cluster (Recommended)

With `postgresql.type: "cloudnativepg"` the chart creates a [CloudNativePG](cloudnativepg.md) cluster. Install the CloudNativePG operator first.

| **Values Key** | **Description** | **Default** | **Choices** |
|:--------------|:----------------|:------------|:------------|
| `cloudnativepg.image` | PostGIS image: `name`, `tag` and optional `digest` (the tag stays required) | `ghcr.io/cloudnative-pg/postgis:16-3.7-standard-bookworm` | CloudNativePG PostGIS images |
| `cloudnativepg.instances` | Number of PostgreSQL instances (primary plus replicas); with 1 the primary has no PodDisruptionBudget | 1 | 1 or more |
| `cloudnativepg.storage` | `spec.storage` of the cluster, e.g. `size`, `storageClass` | `size: 10Gi` | |
| `cloudnativepg.resources` | CPU and memory of each instance | `{}` | |
| `cloudnativepg.parameters` | PostgreSQL parameters, e.g. `max_connections` | `{}` | |
| `cloudnativepg.annotations` | Annotations on the cluster resource, merged with yours. `keep` leaves the cluster and its data in place on `helm rollback` and `helm uninstall`; set it to `null` to turn it off (see [CloudNativePG](cloudnativepg.md#keeping-the-database)) | `helm.sh/resource-policy: keep` | |

### Crunchy PostgreSQL Operator (Deprecated)

`postgresql.type: "postgrescluster"` with `postgrescluster.enabled: true` still creates a cluster with the Crunchy PostgreSQL Operator (PGO), configured under `postgrescluster`. It is deprecated: see [CloudNativePG](cloudnativepg.md#migrating-from-the-crunchy-operator-pgo) to migrate.

### External Database

For external databases, set `postgresql.type` to either `external-plaintext` or `external-secret` and set `postgrescluster.enabled: false`.


1. Using plaintext credentials (`external-plaintext`):
```yaml
postgrescluster:
  enabled: false
postgresql:
  type: "external-plaintext"
  external:
    host: "your-host"
    port: "5432"
    database: "eoapi"
    credentials:
      username: "eoapi"
      password: "your-password"
```

2. Using Kubernetes secrets (`external-secret`):
```yaml
postgresql:
  type: "external-secret"
  external:
    existingSecret:
      name: "your-secret"
      keys:
        username: "username"
        password: "password"
    host: "your-host"  # can also be in secret
    port: "5432"       # can also be in secret
    database: "eoapi"  # can also be in secret
```

> **Shared external databases + autoscaling:** An external database removes the
> chart's implicit per-deployment database sizing. If the external database is shared by multiple
> eoAPI services and other services that use the same PostgreSQL, and you enable HPA, you **must**
> set explicit `WEB_CONCURRENCY` and `DB_MAX_CONN_SIZE` caps or risk exhausting `max_connections`.
> See [Autoscaling — External / shared PostgreSQL](autoscaling.md#external--shared-postgresql).

## PgSTAC Configuration

Control PgSTAC database behavior and performance tuning:

### Core Settings

Configure via `pgstacBootstrap.settings.pgstacSettings`:

| **Values Key** | **Description** | **Default** | **Format** |
|:--------------|:----------------|:------------|:-----------|
| `queue_timeout` | Timeout for queued queries | "10 minutes" | PostgreSQL interval |
| `use_queue` | Enable query queue mechanism | "false" | boolean string |
| `update_collection_extent` | Update extents on item writes, never, or via the maintenance CronJob | "true" | "true", "false", "scheduled" |

### Context Settings

Control search result count calculations:

| **Values Key** | **Description** | **Default** | **Format** |
|:--------------|:----------------|:------------|:-----------|
| `context` | Context mode | "off" | "on", "off", "auto" |
| `context_estimated_count` | Row threshold for estimates | "100000" | integer string |
| `context_estimated_cost` | Cost threshold for estimates | "100000" | integer string |
| `context_stats_ttl` | Stats cache duration | "1 day" | PostgreSQL interval |

STAC search can optionally return a `context` block with the total number of matching items.
Computing exact counts can be very expensive on large catalogs — pgSTAC defaults to `off`, and this
chart matches that. Use `auto` or `on` only if clients need match counts; `auto` may still run full
counts when estimates fall below the thresholds above.

### Automatic Maintenance Jobs

CronJobs are conditionally created based on PgSTAC settings:

**Queue Processor** (created when `use_queue: "true"`):
- `queueProcessor.schedule`: "0 * * * *" (hourly)
- Processes queries that exceeded timeout

**Maintenance** (created when `update_collection_extent: "scheduled"` or `analyze: "scheduled"`/`"both"`):
- `maintenance.schedule`: "0 2 * * *" (daily at 2 AM)
- Updates collection extents, then runs `ANALYZE`

`pgstacBootstrap.settings.analyze`: `"off"`, `"afterBootstrap"` (default), `"scheduled"` or `"both"`.

By default, no CronJobs are created (use_queue=false, update_collection_extent=true).

Both schedules are customizable using standard cron format. Both CronJobs also accept `activeDeadlineSeconds` and `resources`.

Example configuration:

```yaml
pgstacBootstrap:
  settings:
    pgstacSettings:
      # Performance tuning for large datasets
      queue_timeout: "20 minutes"
      use_queue: "true"
      update_collection_extent: "scheduled"

      # Opt in to match counts if clients need them (adds DB load)
      context: "auto"
      context_estimated_count: "50000"
      context_estimated_cost: "75000"
      context_stats_ttl: "12 hours"
```

#### Database-level `statement_timeout`

`pgstacBootstrap.settings.extraEnv` is added to the pgstac Jobs and CronJobs, not to the API services. Use it to lift a database-level timeout for maintenance only:

```yaml
pgstacBootstrap:
  settings:
    extraEnv:
      - name: PGOPTIONS
        value: "-c statement_timeout=0"
```

### Queryables Configuration

Configure custom queryables for STAC API search using `pypgstac load-queryables`. Queryables can be loaded from files in the chart or from external ConfigMaps.

#### Basic Configuration

Each queryable requires a `name` field and either a `file` (from chart) or `configMapRef` (external ConfigMap):

```yaml
pgstacBootstrap:
  settings:
    queryables:
      # File-based queryable from chart
      - name: "common-queryables.json"
        file: "data/initdb/queryables/test-queryables.json"

      # External ConfigMap reference
      - name: "custom-queryables.json"
        configMapRef:
          name: my-custom-queryables-configmap
          key: queryables.json
```

#### Configuration Parameters

| **Parameter** | **Description** | **Required** | **Example** |
|:--------------|:----------------|:-------------|:------------|
| `name` | Name for the queryables file | Yes | "common-queryables.json" |
| `file` | Path to queryables file in chart | No* | "data/initdb/queryables/test-queryables.json" |
| `configMapRef.name` | Name of external ConfigMap | No* | "my-queryables-cm" |
| `configMapRef.key` | Key in the ConfigMap | No* | "queryables.json" |
| `indexFields` | Fields to create indexes for | No | ["platform", "instruments"] |
| `deleteMissing` | Delete queryables not in this file | No | true |
| `collections` | Apply to specific collections | No | ["collection-1", "collection-2"] |

\* Either `file` or `configMapRef` must be provided

#### Advanced Example

Mix file-based and ConfigMap-based queryables with optional parameters:

```yaml
pgstacBootstrap:
  settings:
    queryables:
      # Standard queryables from chart with indexes
      - name: "common-queryables.json"
        file: "data/initdb/queryables/common-queryables.json"
        indexFields: ["platform", "instruments"]
        deleteMissing: true

      # Custom queryables from external ConfigMap
      - name: "sentinel-queryables.json"
        configMapRef:
          name: sentinel-queryables-cm
          key: queryables.json
        indexFields: ["sat:orbit_state", "sar:instrument_mode"]
        collections: ["sentinel-1-grd"]

      # Collection-specific queryables
      - name: "landsat-queryables.json"
        configMapRef:
          name: landsat-queryables-cm
          key: data.json
        collections: ["landsat-c2-l2"]
```

#### External ConfigMap Setup

When using `configMapRef`, create the ConfigMap separately:

```bash
# From a file
kubectl create configmap my-queryables-cm \
  --from-file=queryables.json=./my-queryables.json \
  -n eoapi

# From literal JSON
kubectl create configmap my-queryables-cm \
  --from-literal=queryables.json='{"$schema": "...", "properties": {...}}' \
  -n eoapi
```

The queryables will be automatically loaded during the PgSTAC bootstrap process.

### Upgrading from pgstac 0.9

The `pgstac-migrate` post-upgrade hook moves an existing 0.9.x database to the 0.10.x schema. The migration only goes forward:

- Back up the database first and check that you can restore it. The 0.9.x bootstrap jobs fail or rewrite queryables against a 0.10 database.
- Saved searches (`pgstac.searches`, used by titiler-pgstac mosaics) are re-checked against pgstac 0.10's stricter CQL2. Tile requests for a search whose filter 0.10 rejects return HTTP 500, so test them on a migrated copy first.
- Paging links issued before the upgrade return an error; clients restart from the first page.
- If the upgrade fails or times out, run `SELECT pgstac.get_version();` before rolling back. If it reports 0.10.x, restore the backup rather than rolling back.

For the full checklist (rehearsal, quiescing clients, verification, rollback by restore), see [Upgrading PgSTAC](pgstac-upgrade.md).

### ArgoCD Integration

For ArgoCD deployments, See the [ArgoCD Integration Guide](argocd.md) for detailed configuration and best practices.

## Cloud Storage Authentication

eoAPI services access COG files in cloud storage buckets. Use cloud-native authentication instead of long-lived credentials:

### AWS (IRSA)

```yaml
serviceAccount:
  create: true
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/eoapi-s3-access
```

The raster service automatically uses IRSA credentials via the AWS SDK credential chain.

### Azure (Workload Identity)

```yaml
serviceAccount:
  create: true
  annotations:
    azure.workload.identity/client-id: "your-client-id"
    azure.workload.identity/tenant-id: "your-tenant-id"
```

### GCP (Workload Identity)

```yaml
serviceAccount:
  create: true
  annotations:
    iam.gke.io/gcp-service-account: eoapi-gcs-sa@project.iam.gserviceaccount.com
```

All services using GDAL (raster API with titiler-pgstac) automatically use these credentials through their respective cloud SDKs. No environment variables or hardcoded credentials needed.

## Ingress Configuration

Unified ingress configuration supporting both NGINX and Traefik:

| **Values Key** | **Description** | **Default** | **Choices** |
|:--------------|:----------------|:------------|:------------|
| `ingress.enabled` | Enable ingress | true | true/false |
| `ingress.className` | Ingress controller | "traefik" | "traefik", "nginx" |
| `ingress.entrypoints` | Traefik router entrypoints (Traefik only) | "" (all entrypoints) | e.g. `"websecure"`, `"web,websecure"`, `"web"` |
| `ingress.host` | Ingress hostname | "" | valid hostname |
| `ingress.rootPath` | Doc server root path | "" | valid path |
| `docServer.redirectTo` | Redirect root `/` to this path instead of showing the landing page | "" | e.g. `/browser/` |
| `docServer.settings.extraVolumes` | Additional volumes for the doc server pod, e.g. writable `emptyDir`s when using `readOnlyRootFilesystem` | `[]` | Array of Kubernetes volumes |
| `docServer.settings.extraVolumeMounts` | Additional volume mounts for the doc server container | `[]` | Array of Kubernetes volume mounts |

See [Unified Ingress Configuration](unified-ingress.md) for detailed setup.

The doc server image is nginx-based. To run it with `settings.securityContext.readOnlyRootFilesystem: true`, give it writable `emptyDir`s for `/tmp` and `/var/cache/nginx`:

```yaml
docServer:
  settings:
    securityContext:
      readOnlyRootFilesystem: true
    extraVolumes:
      - {name: tmp, emptyDir: {}}
      - {name: nginx-cache, emptyDir: {}}
    extraVolumeMounts:
      - {name: tmp, mountPath: /tmp}
      - {name: nginx-cache, mountPath: /var/cache/nginx}
```

## Service Configuration

Each service (stac, raster, vector, multidim) supports:

| **Values Key** | **Description** | **Default** | **Choices** |
|:--------------|:----------------|:------------|:------------|
| `{service}.enabled` | Enable the service | varies | true/false |
| `{service}.image.name` | Container image | varies | valid image |
| `{service}.image.tag` | Image tag | varies | valid tag |
| `{service}.autoscaling.enabled` | Enable HPA | false | true/false |
| `{service}.autoscaling.type` | Scaling metric | "cpu" | "cpu", "requestRate", "both" |

Example service configuration:
```yaml
raster:
  enabled: true
  autoscaling:
    enabled: true
    minReplicas: 2
    maxReplicas: 10
    type: "cpu"
    targets:
      cpu: 75
  settings:
    resources:
      requests:
        cpu: "500m"
```

### Raster Alternate Assets

Some STAC catalogs publish cloud-optimized asset hrefs under an `alternate` key (see the [STAC Alternate Assets extension](https://github.com/stac-extensions/alternate-assets)) instead of, or in addition to, an asset's main `href` (e.g. a public HTTPS href alongside an `alternate.s3` href for direct/requester-pays S3 access). titiler-pgstac's underlying reader ([rio-tiler](https://github.com/cogeotiff/rio-tiler)) can be configured to prefer one of these alternate hrefs, when present, over the main href via the `RIO_TILER_STAC_ALTERNATE_KEY` environment variable, set through `raster.settings.envVars`:

```yaml
raster:
  settings:
    envVars:
      RIO_TILER_STAC_ALTERNATE_KEY: "s3"
```

Assets without a matching `alternate` entry keep using their main `href`.

### Raster Backend and Storage Credentials

`raster.backend` selects how the raster service finds items:

- `pgstac` (default): [titiler-pgstac](https://github.com/stac-utils/titiler-pgstac) reads items from the database.
- `stacapi`: [titiler-stacapi](https://github.com/developmentseed/titiler-stacapi) reads items through a STAC API. The raster pod gets no database credentials and no pgstac init container. If `stac-auth-proxy` is enabled, requests go through it, so the catalog's access rules also apply to raster.

```yaml
raster:
  backend: stacapi
  stacapi:
    stacApiUrl: ""  # default: stac-auth-proxy if enabled, otherwise the in-cluster stac service
    envVars:
      TITILER_STACAPI_API_CACHECONTROL: "private, no-store"  # tiles may be user-specific
```

Use `raster.stacapi.image` and `raster.stacapi.command` to run a custom titiler-stacapi app, for example one that forwards the caller's `Authorization` header. `raster.stacapi.envVars` overrides `raster.settings.envVars`. `raster.metrics.enabled` works with `stacapi` too (titiler-stacapi 2.3.0 or later).

Storage credentials for private buckets work with either backend. Mount a Secret as a whole volume, without `subPath`, so rotated keys reach running pods. Use `envSecrets` for credentials that the app reads from environment variables:

```yaml
raster:
  settings:
    envSecrets:
      - raster-oidc-client
    extraVolumes:
      - name: storage-credentials
        secret:
          secretName: raster-storage-credentials
    extraVolumeMounts:
      - name: storage-credentials
        mountPath: /etc/raster/credentials
        readOnly: true
```

Caveats:

- The mosaic `/searches` endpoints only exist with `pgstac`.
- `/multidim` reads any Zarr URL it is given and does not check access. Disable it if it must not expose private data.

### Multidim

`multidim` (off by default) serves `/multidim` with [titiler.xarray](https://github.com/developmentseed/titiler/tree/main/src/titiler/xarray), using the `ghcr.io/developmentseed/titiler` image. Chart 0.18.0 replaced `titiler-md-demo` with it, and the API changed:

- Only Zarr is supported. NetCDF (`.nc`) URLs return an error.
- Pick a time step with `sel=time=<value>`, or `sel=time=nearest::<value>` for the closest one. The old `datetime=` parameter is ignored without an error, and a request without `sel` returns every time step as a separate band.
- `/variables` is now `/dataset/keys`.

## STAC Browser

| **Values Key** | **Description** | **Default** | **Choices** |
|:--------------|:----------------|:------------|:------------|
| `browser.enabled` | Enable STAC browser | true | true/false |
| `browser.replicaCount` | Number of replicas | 1 | integer > 0 |
| `browser.ingress.enabled` | Enable browser ingress | true | true/false |
| `browser.catalogUrl` | Override STAC catalog URL for browser. Useful when using custom ingress solutions (e.g., APISIX) with `ingress.enabled=false` | "" (auto-constructed from `ingress.host` and `stac.ingress.path`) | Valid URL string |
| `browser.catalogTitle` | Custom catalog title | "" | string |
| `browser.catalogImage` | Custom catalog logo/image URL | "" | URL string |
| `browser.footerLinks` | Custom footer links | `[]` | Array of `{label, url}` objects |
| `browser.extraEnv` | Extra environment variables for the browser container, e.g. stac-browser `SB_*` config options not covered above (such as `SB_itemsPerPage`) | `[]` | Array of `{name, value}` objects |
| `browser.settings.extraVolumes` | Additional volumes for the browser pod, e.g. writable `emptyDir`s when using `readOnlyRootFilesystem` | `[]` | Array of Kubernetes volumes |
| `browser.settings.extraVolumeMounts` | Additional volume mounts for the browser container | `[]` | Array of Kubernetes volume mounts |

Example:

```yaml
browser:
  catalogTitle: "My Data Catalog"
  catalogImage: "https://example.com/logo.png"
  footerLinks:
    - label: "Home"
      url: "https://example.com/"
    - label: "Docs"
      url: "https://docs.example.com/"
```

`browser.settings.extraVolumes` and `extraVolumeMounts` take the same form. The browser entrypoint also writes its nginx config and runtime config at start, so it needs further writable paths. Check the image before enabling `readOnlyRootFilesystem` there.

## Deployment Architecture

When using default settings, the deployment looks like this:
![](./images/default_architecture.png)

The deployment includes:
- HA PostgreSQL database (via PostgreSQL Operator)
- Sample data fixtures
- Load balancer with path-based routing:
  - `/stac` → STAC API
  - `/raster` → Titiler
  - `/vector` → TiPG
  - `/browser` → STAC Browser
  - `/` → Documentation

### Health Monitoring

All services include health check endpoints with automatic liveness probes:

| **Service** | **Health Endpoint** | **Response** |
|:------------|:-------------------|:-------------|
| STAC API | `/stac/_mgmt/ping` | HTTP 200, no auth required |
| Raster API | `/raster/healthz` | HTTP 200, no auth required |
| Vector API | `/vector/healthz` | HTTP 200, no auth required |
| STAC Browser | browser path prefix, e.g. `/browser/` | HTTP 200 |
| Doc server | `/` | HTTP 200 |

The Kubernetes deployment templates automatically configure `livenessProbe` settings for regular health checks. See the [deployment template](https://github.com/developmentseed/eoapi-k8s/blob/main/charts/eoapi/templates/services/deployment.yaml) for probe configuration details.

## Advanced Configuration

### Autoscaling Behavior

Fine-tune scaling behavior:

```yaml
autoscaling:
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 60
    scaleUp:
      stabilizationWindowSeconds: 0
```

See [Kubernetes HPA documentation](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/#configurable-scaling-behavior) for details.

### Resource Requirements

Each service can have custom resource limits:

```yaml
settings:
  resources:
    limits:
      cpu: "768m"
      memory: "1024Mi"
    requests:
      cpu: "256m"
      memory: "512Mi"
```

### Additional Service Settings

Each service also supports:
```yaml
settings:
  labels: {}                # Additional pod labels
  extraEnvFrom: []         # Additional environment variables from references
  extraVolumeMounts: []    # Additional volume mounts
  extraVolumes: []         # Additional volumes
  envVars: {}             # Environment variables
```
