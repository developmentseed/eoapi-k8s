# eoAPI Helm Chart

A Helm chart for deploying Earth Observation APIs with integrated STAC, raster, vector, and multidimensional services.

## Features

- STAC API for metadata discovery and search
- STAC Auth Proxy for authentication/authorization (optional)
- Raster tile services (TiTiler)
- Vector tile services (TIPG)
- Multidimensional data support
- Built-in STAC Browser interface
- Flexible database configuration
- Real-time PostgreSQL notifications for STAC item changes
- Unified ingress system
- Autoscaling
- Observability hooks (ServiceMonitors, Grafana dashboards) for your Prometheus & Grafana

## TL;DR

```bash
# Add the eoAPI repository
helm repo add eoapi https://devseed.com/eoapi-k8s/

# Install the CloudNativePG operator (required)
helm upgrade --install cnpg cloudnative-pg \
  --repo https://cloudnative-pg.github.io/charts \
  --namespace cnpg-system --create-namespace --wait

# Install KEDA (only needed if you enable autoscaling)
helm repo add kedacore https://kedacore.github.io/charts
helm install keda kedacore/keda -n keda --create-namespace

# Install eoAPI with core profile (stable services only)
helm install eoapi eoapi/eoapi -f profiles/core.yaml --set postgresql.type=cloudnativepg

# Or install with all features for development
helm install eoapi eoapi/eoapi -f profiles/experimental.yaml --set postgresql.type=cloudnativepg
```

## Prerequisites

- Kubernetes 1.32+
- Helm 3.0+
- PV provisioner support
- PostgreSQL operator
- [KEDA](https://keda.sh), only if autoscaling is enabled (see [Autoscaling](../../docs/autoscaling.md))

## STAC Auth Proxy (Optional)

The chart includes support for [stac-auth-proxy](https://github.com/developmentseed/stac-auth-proxy) to add authentication and authorization to your STAC API. This feature is disabled by default and can be enabled, and will need a valid OIDC discovery URL.

### Configuration

```yaml
stac-auth-proxy:
  enabled: true
  env:
    OIDC_DISCOVERY_URL: "https://your-auth-server/.well-known/openid-configuration"
  autoscaling:
    enabled: true
    minReplicas: 2
    maxReplicas: 10
    targetCPUUtilizationPercentage: 75
```

When enabled, the ingress will automatically route STAC API requests through the auth proxy instead of directly to the STAC service. Enable `stac-auth-proxy.autoscaling` when the proxy is the bottleneck; scaling STAC alone is not sufficient if traffic goes through the proxy. See [autoscaling documentation](../../docs/autoscaling.md#stac-auth-proxy).

## Quick Start with Profiles

Use pre-configured profiles for common deployment scenarios:

```bash
# Production deployment with stable services only
helm install eoapi eoapi/eoapi -f profiles/core.yaml --set postgresql.type=cloudnativepg

# Full production with autoscaling and observability
helm install eoapi eoapi/eoapi -f profiles/production.yaml --set postgresql.type=cloudnativepg

# Development with all features enabled
helm install eoapi eoapi/eoapi -f profiles/experimental.yaml --set postgresql.type=cloudnativepg

# Local k3s development
helm install eoapi eoapi/eoapi \
  -f profiles/experimental.yaml \
  -f profiles/local/k3s.yaml \
  --set postgresql.type=cloudnativepg

# Local minikube development
helm install eoapi eoapi/eoapi \
  -f profiles/experimental.yaml \
  -f profiles/local/minikube.yaml \
  --set postgresql.type=cloudnativepg
```

See [profiles/README.md](./profiles/README.md) for detailed profile documentation.

## Manual Configuration

For custom deployments, configure values directly:

```yaml
# Enable desired services
apiServices:
  - raster
  - stac
  - vector
  - stac-browser
  # - multidim  # Optional

# Configure ingress
ingress:
  enabled: true
  className: "traefik"  # or "nginx"
  host: "your-domain.com"  # Optional

# Database options
postgresql:
  type: "cloudnativepg"  # or "external-plaintext", "external-secret" or the deprecated "postgrescluster"

# Load sample data
pgstacBootstrap:
  enabled: true
  settings:
    loadSamples: true
```

## Configuration Options

### Service Profile Presets

| Profile | Use Case | Services | Features |
|---------|----------|----------|----------|
| `profiles/core.yaml` | Production | STAC, Raster, Vector | Stable, optimized resources |
| `profiles/production.yaml` | Production | STAC, Raster, Vector, Browser | HA, autoscaling, observability |
| `profiles/experimental.yaml` | Development/Testing | All services | Includes experimental features, monitoring |
| `profiles/local/k3s.yaml` | Local k3s | Inherits from experimental | k3s-specific settings |
| `profiles/local/minikube.yaml` | Local minikube | Inherits from experimental | Minikube-specific settings |

### Key Parameters

| Parameter | Description | Default |
|-----------|-------------|---------|
| `postgresql.type` | Database deployment type: `cloudnativepg`, `external-plaintext`, `external-secret` or the deprecated `postgrescluster`. Required | (none) |
| `cloudnativepg.instances` | Number of PostgreSQL instances in the CloudNativePG cluster | `1` |
| `cloudnativepg.storage.size` | Volume size of each instance | `10Gi` |
| `postgrescluster.enabled` | Deprecated Crunchy operator cluster. Only with `postgresql.type: postgrescluster` | `false` |
| `ingress.enabled` | Enable ingress | `true` |
| `ingress.className` | Ingress controller class | `traefik` |
| `browser.enabled` | Enable STAC Browser interface | `true` |
| `pgstacBootstrap.enabled` | Enable database initialization | `true` |
| `pgstacBootstrap.settings.analyze` | When to run `ANALYZE`: `off`, `afterBootstrap`, `scheduled` or `both` | `afterBootstrap` |
| `pgstacBootstrap.settings.extraEnv` | Extra env vars for pgstac Jobs/CronJobs, e.g. `PGOPTIONS` | `[]` |
| `notifications.sources.pgstac` | Enable PostgreSQL notification triggers for STAC item changes | `false` |

### Resource Configuration

This chart does not specify default resource limits/requests. Set resources based on your infrastructure and workload:

```yaml
# Example resource configuration in your values override
stac:
  settings:
    resources:
      requests:
        cpu: "1"
        memory: "2Gi"
      limits:
        cpu: "2"
        memory: "4Gi"

raster:
  settings:
    resources:
      requests:
        cpu: "2"
        memory: "4Gi"
      limits:
        cpu: "4"
        memory: "8Gi"
```

### Security Context

This chart defaults to `{}` for `securityContext` (container-level) and
`podSecurityContext` (pod-level) everywhere, so upgrading doesn't change
existing deployments. Set them per workload to run on CIS/PSA-hardened
clusters (non-root execution, `RuntimeDefault` seccomp, no privilege
escalation, dropped capabilities):

```yaml
# Example hardened configuration in your values override
stac:
  settings:
    podSecurityContext:
      runAsNonRoot: true
      runAsUser: 65534
      runAsGroup: 65534
      fsGroup: 65534
      seccompProfile:
        type: RuntimeDefault
    securityContext:
      allowPrivilegeEscalation: false
      # verify per image: some images need a writable path (e.g. via
      # extraVolumes/extraVolumeMounts) before enabling this
      readOnlyRootFilesystem: true
      capabilities:
        drop:
          - ALL
```

The same `securityContext`/`podSecurityContext` keys are available under
`raster.settings`, `vector.settings`, `multidim.settings`, `browser.settings`,
`docServer.settings`, `pgstacBootstrap.settings` (shared by all pgstac Jobs
and CronJobs: migrate, load-samples, load-queryables, analyze, superuser-init-db,
maintenance, queue-processor), `pgstacBootstrap.settings.initContainerSecurityContext`
(container-level only, for the `wait-for-pgstac-jobs` init container),
`knative.cloudEventsSink`, and `testing.mockOidcServer`
(test infrastructure only).

One container-level default is pre-populated (not empty) to preserve this
chart's historical behavior: `pgstacBootstrap.settings.initContainerSecurityContext`
defaults to `{runAsNonRoot: true, runAsUser: 65534, runAsGroup: 65534}`.

### Database Options

1. CloudNativePG cluster created by the chart (recommended, see [docs/cloudnativepg.md](https://github.com/developmentseed/eoapi-k8s/blob/main/docs/cloudnativepg.md)):
```yaml
postgresql:
  type: "cloudnativepg"
cloudnativepg:
  instances: 2
  storage:
    size: 50Gi
```

2. External Database:
```yaml
postgrescluster:
  enabled: false
postgresql:
  type: "external-plaintext"
  external:
    host: "your-db-host"
    port: "5432"
    database: "eoapi"
    credentials:
      username: "your-user"
      password: "your-password"
```

3. External Database with Secrets:
```yaml
postgrescluster:
  enabled: false
postgresql:
  type: "external-secret"
  external:
    existingSecret:
      name: "your-secret"
```

## Documentation

For detailed configuration and usage:

- [Configuration Guide](https://github.com/developmentseed/eoapi-k8s/blob/main/docs/configuration.md)
- [Data Management](https://github.com/developmentseed/eoapi-k8s/blob/main/docs/manage-data.md)
- [Autoscaling Guide](https://github.com/developmentseed/eoapi-k8s/blob/main/docs/autoscaling.md)

## Template Structure

The Helm templates are organized into logical modules:

```
templates/
├── core/           # ServiceAccount, RBAC, CloudEvents sink
├── database/       # PostgreSQL and pgstac bootstrap
├── networking/     # Ingress and middleware
├── monitoring/     # Grafana dashboards ConfigMap
├── services/       # API deployments (stac, raster, vector, multidim)
└── _helpers/       # Reusable template functions
```

Helper functions are organized by domain in `_helpers/`:
- `core.tpl` - Naming, labels, service account
- `database.tpl` - PostgreSQL configuration
- `services.tpl` - Service helpers and init containers
- `validation.tpl` - Chart validation
- `_resources.tpl` - Resource presets

## License

[MIT License](https://github.com/developmentseed/eoapi-k8s/blob/main/LICENSE)
