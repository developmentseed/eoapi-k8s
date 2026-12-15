---
title: "Observability"
description: "Metrics collection, monitoring, and visualization for eoAPI deployments."
external_links:
  - name: "Prometheus Documentation"
    url: "https://prometheus.io/docs/"
  - name: "Grafana Documentation"
    url: "https://grafana.com/docs/"
---

# Observability & Monitoring

This guide covers metrics collection, monitoring, and visualization for eoAPI deployments.

## Overview

The chart does not install cluster-wide monitoring tools. Prometheus, Grafana,
metrics-server and KEDA are usually already running in a cluster, so
you install them yourself (or reuse the ones you have). The chart provides opt-in
hooks to plug eoAPI into them:

- **Scrape targets**: `prometheus.io/scrape` pod annotations and optional `ServiceMonitor`s (see [Application Metrics](#application-metrics))
- **Dashboards**: Grafana dashboards shipped as a ConfigMap for the Grafana sidecar (`observability.dashboards.enabled`)
- **Autoscaling**: KEDA ScaledObjects that read CPU from metrics-server or request rates from Prometheus (see [Autoscaling](autoscaling.md))

## Installing the Stack Alongside eoAPI

[`scripts/stack/`](../scripts/stack/) is the stack `eoapi-cli deployment run` installs for
testing: a small chart with Prometheus, KEDA, Grafana and the Knative operator
(versions in its `Chart.yaml`, values per tool in its `values.yaml`). Set `<tool>.enabled: false`
(`knative-operator`, `prometheus`, `keda`, `grafana`) to leave out one your cluster already runs.
Use it as a starting point, or take a tool's block from `values.yaml` for your own release.

The stack bundles KEDA. If KEDA runs as its own release (see [Autoscaling](autoscaling.md#prerequisites)),
add `--set keda.enabled=false` to every `eoapi-stack` install and upgrade below: a second KEDA install
fails on KEDA's CRDs. Don't add it to a stack that already runs KEDA: Helm then removes KEDA and its
CRDs, which breaks every ScaledObject in the cluster.

```bash
helm repo add knative https://knative.github.io/operator
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo add kedacore https://kedacore.github.io/charts
helm dependency build scripts/stack
helm upgrade --install eoapi-stack scripts/stack -n eoapi

helm upgrade --install eoapi eoapi/eoapi -n eoapi \
  --set postgresql.type=cloudnativepg \
  --set observability.dashboards.enabled=true \
  --set raster.metrics.enabled=true --set vector.metrics.enabled=true --set stac.metrics.enabled=true
```

For production, configure persistence and retention in your own values, for example:

```yaml
# prometheus values
server:
  persistentVolume:
    enabled: true
    size: 30Gi
  retention: "15d"
```

Clusters running [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack)
can skip all of this: enable the `ServiceMonitor`s and dashboards, and its Grafana picks up
the dashboards through the default `grafana_dashboard: "1"` label.

For metrics-server and KEDA, see [Autoscaling](autoscaling.md#prerequisites).

### PostgreSQL Monitoring

CloudNativePG instances expose PostgreSQL metrics on port `9187`. See the
[CloudNativePG monitoring docs](https://cloudnative-pg.io/documentation/current/monitoring/) to scrape them.

With the deprecated Crunchy operator (`postgresql.type: postgrescluster`):

```yaml
postgrescluster:
  monitoring: true  # Enables postgres_exporter sidecar
```

## Available Metrics

### Core Infrastructure Metrics
- **Container resources**: CPU, memory, network usage
- **Kubernetes state**: Pods, services, deployments status
- **Node metrics**: Hardware utilization, filesystem usage
- **PostgreSQL**: Database connections, query performance (when enabled)

### Custom Application Metrics

Request-rate autoscaling uses the ingress controller's request metrics,
`nginx_ingress_controller_requests` (ingress-nginx) or `traefik_service_requests_total` (Traefik).
KEDA queries them from Prometheus. The controller must expose Prometheus metrics and Prometheus must
scrape them. See [Autoscaling](autoscaling.md#request-rate-query).

### Application Metrics

The `raster` (titiler-pgstac), `vector` (tipg), and `stac` (stac-fastapi-pgstac)
services can natively expose a Prometheus metrics endpoint with request-count and
latency histograms broken down by a low-cardinality `operation` label (e.g.
`tiles`, `search`, `list_items`). This is opt-in
per service. Prometheus discovers the endpoint through the `prometheus.io/scrape`
pod annotations, or through a `ServiceMonitor` (see below):

```yaml
raster:
  metrics:
    enabled: true  # exposes titiler_pgstac_http_requests_total, titiler_pgstac_http_request_duration_seconds at /metrics
    # with backend: stacapi, the names are titiler_stacapi_http_requests_total, titiler_stacapi_http_request_duration_seconds

vector:
  metrics:
    enabled: true  # exposes tipg_http_requests_total, tipg_http_request_duration_seconds at /metrics

stac:
  metrics:
    enabled: true  # exposes generic http_requests_total, http_request_duration_seconds at /_mgmt/metrics
```

`stac`'s metrics require `stac-fastapi-pgstac>=7.0.0` (the chart's pinned tag);
unlike raster/vector, its metric names are unprefixed, matching
`stac-fastapi-api`'s shared implementation.

These services run several uvicorn workers. With `metrics.enabled`, the chart
sets `PROMETHEUS_MULTIPROC_DIR` on an `emptyDir` so a scrape sums all workers;
the `process_*` and `python_*` series are then dropped. Set
`metrics.multiprocess: false` to turn it off. If you set
`PROMETHEUS_MULTIPROC_DIR` in `settings.envVars`, provide the volume yourself
(setting it via `extraEnvFrom` or `envSecrets` is not detected).

`stac-auth-proxy` (when `stac-auth-proxy.enabled=true`) exposes its own
`/_mgmt/metrics` endpoint by default — no toggle needed — with generic
`http_requests_total` / `http_request_duration_seconds` metrics. The vendored
`stac-auth-proxy` subchart has no `prometheus.io/scrape` annotation hook, so scrape
it with `stac-auth-proxy.serviceMonitor` or an `extraScrapeConfigs` entry (see
the `prometheus` block in [`scripts/stack/values.yaml`](../scripts/stack/values.yaml)).

### Prometheus Operator (ServiceMonitor)

Clusters running [prometheus-operator](https://github.com/prometheus-operator/prometheus-operator)
don't discover targets via `prometheus.io/scrape` annotations — their `Prometheus`
custom resource only picks up `ServiceMonitor` objects matching its
`serviceMonitorSelector`. Each service above has a matching
`metrics.serviceMonitor` toggle (`stac-auth-proxy.serviceMonitor` for the proxy)
that creates one, gated on the `ServiceMonitor` CRD actually being installed:

```yaml
raster:
  metrics:
    enabled: true
    serviceMonitor:
      enabled: true
      interval: 30s
      # Match your Prometheus CR's serviceMonitorSelector, e.g. for kube-prometheus-stack:
      additionalLabels:
        release: prometheus
```

Without a matching label, most prometheus-operator installs will silently ignore
the `ServiceMonitor` — check your `Prometheus` CR's `spec.serviceMonitorSelector`
for the expected label. You can use either mechanism, or both. `helm template` and
`--dry-run` skip CRD-gated resources unless you pass
`--api-versions monitoring.coreos.com/v1/ServiceMonitor` (see [ArgoCD](argocd.md#crd-gated-resources)).

## Pre-built Dashboards

With `observability.dashboards.enabled=true` the chart creates a
`<release>-dashboards` ConfigMap. A Grafana dashboard sidecar picks it up when it
runs in the same namespace (or watches all namespaces) and matches its labels:

```yaml
observability:
  dashboards:
    enabled: true
    labels:
      grafana_dashboard: "1"  # default sidecar label of the grafana and kube-prometheus-stack charts
```

The dashboards expect a Prometheus datasource with uid `prometheus`.

### eoAPI Services Dashboards
Per-service dashboards (raster, vector, stac, stac-auth-proxy) backed by the
[application metrics](#application-metrics) above, when enabled:
- Request rates per service
- Response times and error rates
- Traffic patterns by operation

### Infrastructure Dashboard
- CPU usage rate by pod
- CPU throttling metrics
- Memory usage and limits
- Pod count tracking

### Container Resources Dashboard
- Resource consumption by container
- Resource quotas and limits
- Performance bottlenecks

### PostgreSQL Dashboard (when enabled)
- Database connections
- Query performance
- Storage utilization

## Operations

### Accessing Grafana

```bash
# Get Grafana admin username (usually 'admin')
kubectl get secret -n eoapi -l app.kubernetes.io/name=grafana \
  -o jsonpath="{.items[0].data.admin-user}" | base64 --decode

# Get Grafana admin password
kubectl get secret -n eoapi -l app.kubernetes.io/name=grafana \
  -o jsonpath="{.items[0].data.admin-password}" | base64 --decode

# Port-forward to access Grafana UI
kubectl port-forward -n eoapi svc/grafana 3000:80
# Access at http://localhost:3000
```

### Verification Commands

```bash
# Check Prometheus is running
kubectl get pods -n eoapi -l app.kubernetes.io/name=prometheus

# Verify metrics-server
kubectl get apiservice v1beta1.metrics.k8s.io

# Check the external metrics API served by KEDA
kubectl get --raw "/apis/external.metrics.k8s.io/v1beta1"

# Test metrics collection
kubectl port-forward svc/prometheus-server 9090:80 -n eoapi
# Visit http://localhost:9090/targets
```

### Monitoring Health

```bash
# Check Prometheus targets
curl -X GET 'http://localhost:9090/api/v1/query?query=up'

# Verify Grafana datasource connectivity
kubectl exec -it deployment/grafana -n eoapi -- \
  wget -O- http://prometheus-server/api/v1/label/__name__/values
```

## Advanced Features

Alertmanager, pushgateway and retention are configured in your Prometheus release;
see the [prometheus chart](https://github.com/prometheus-community/helm-charts/tree/main/charts/prometheus).

### Custom Dashboards

Add custom dashboards by creating ConfigMaps with the appropriate label:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: custom-dashboard
  namespace: eoapi
  labels:
    grafana_dashboard: "1"
data:
  custom.json: |
    {
      "dashboard": {
        "id": null,
        "title": "Custom eoAPI Dashboard",
        "tags": ["eoapi"],
        "panels": []
      }
    }
```

The ConfigMap must be in the same namespace as the Grafana deployment and include the label your Grafana sidecar watches.

## Troubleshooting

### Common Issues

**Missing Metrics**
1. Check Prometheus service discovery:
   ```bash
   kubectl port-forward svc/prometheus-server 9090:80 -n eoapi
   # Visit http://localhost:9090/service-discovery
   ```

2. Verify target endpoints:
   ```bash
   kubectl get endpoints -n eoapi
   ```

**Grafana Connection Issues**
1. Check datasource connectivity in Grafana UI → Configuration → Data Sources
2. Verify Prometheus URL accessibility from Grafana pod

**Resource Issues**
- Monitor current usage: `kubectl top pods -n eoapi`
- Check for OOMKilled containers: `kubectl describe pods -n eoapi | grep -A 5 "Last State"`
- Verify resource limits are appropriate for your workload size
- Consider increasing Prometheus retention settings if storage is full

## Security Considerations

- **Network Security**: Use `ClusterIP` services for Prometheus in production
- **Access Control**: Configure network policies to restrict metrics access
- **Authentication**: Enable authentication for Grafana (LDAP, OAuth, etc.)
- **Data Privacy**: Consider metrics data sensitivity and retention policies

## Migrating from the Bundled Stack

Chart versions before 1.0 could install Prometheus, prometheus-adapter,
metrics-server, Grafana and the Knative operator as subcharts. These keys are gone:
`monitoring.*`, `observability.grafana`, `prometheus`, `prometheus-adapter`,
`grafana`, `metrics-server`, `knative.enabled`, `knative.version`, `knative.jobs`
and `knative-operator`.

Upgrading deletes the resources those subcharts created: the Prometheus and Grafana
PVCs (and their data), the cluster-wide `v1beta1.metrics.k8s.io` and
`v1beta1.custom.metrics.k8s.io` APIServices (CPU autoscaling stops until
metrics-server is back) and the Knative operator with its CRDs, which
leaves `KnativeServing`/`KnativeEventing` stuck in `Terminating`. This also applies if you enabled the tools through the 0.x `production` or
`experimental` profile: the 1.0 profiles no longer set those keys. Before upgrading, with the
old release still installed (examples use release and namespace `eoapi`):

1. Keep the Prometheus and Grafana volumes, and the Grafana admin secret (Grafana keeps
   the admin password stored on its volume). Helm does not delete objects annotated
   `helm.sh/resource-policy=keep`, so the PVCs stay bound with their data. Annotate only
   the PVCs that exist (`kubectl get pvc -n eoapi`): the 0.x chart created `eoapi-grafana`
   only with the `production` profile. Leave the annotation on:

   ```bash
   kubectl annotate pvc -n eoapi eoapi-prometheus-server eoapi-grafana helm.sh/resource-policy=keep
   kubectl annotate secret -n eoapi eoapi-grafana helm.sh/resource-policy=keep
   ```

   Point the new releases at them. With the stack's provisioned data source, Grafana on its
   old volume kept restarting until the old data source was deleted. With [`scripts/stack/`](../scripts/stack/) (`stack-values.yaml`;
   without an `eoapi-grafana` PVC, drop `grafana.persistence` and `deleteDatasources`):

   ```yaml
   prometheus:
     server:
       persistentVolume:
         existingClaim: eoapi-prometheus-server
   grafana:
     persistence:
       enabled: true
       existingClaim: eoapi-grafana
     admin:
       existingSecret: eoapi-grafana
     datasources:
       datasources.yaml:
         deleteDatasources:
           - {name: Prometheus, orgId: 1}
   ```

2. If `knative.enabled` was on, do not delete `KnativeServing`/`KnativeEventing` (with the
   notifier's CloudEvents sink, the post-upgrade hooks then hang). Hand the running operator over to the release that will
   manage it instead. That release must be in the same namespace and use the same
   `knative-operator` chart version (`v1.24.0` in `scripts/stack/`); here it is `eoapi-stack`:

   ```bash
   kubectl annotate -n eoapi \
     serviceaccount,secret,configmap,role,rolebinding,service,deployment,clusterrole,clusterrolebinding,crd \
     -l app.kubernetes.io/name=knative-operator --overwrite \
     helm.sh/resource-policy=keep meta.helm.sh/release-name=eoapi-stack meta.helm.sh/release-namespace=eoapi
   ```

3. If autoscaling is enabled, install KEDA first (see
   [Upgrading from 0.x](autoscaling.md#upgrading-from-0x)). Unless your cluster already runs metrics-server, install it now with its APIService off
   (the old release still owns that name):

   ```bash
   helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/
   helm upgrade --install metrics-server metrics-server/metrics-server -n kube-system --set apiService.create=false
   ```

   If eoAPI's Ingress has class `nginx` today (`kubectl get ingress -n eoapi`), set
   `ingress.className: "nginx"` in `values.yaml`: 1.0 sets `traefik` (see
   [Upgrading from 0.x](autoscaling.md#upgrading-from-0x)).

   Then upgrade eoAPI, and straight after it turn the APIService on and install the other
   replacements (see [above](#installing-the-stack-alongside-eoapi)):

   ```bash
   helm upgrade eoapi eoapi/eoapi -n eoapi -f values.yaml   # without the removed keys listed above
   helm upgrade metrics-server metrics-server/metrics-server -n kube-system --reuse-values --set apiService.create=true
   helm upgrade --install eoapi-stack scripts/stack -n eoapi -f stack-values.yaml --set keda.enabled=false   # from step 1
   ```

   `keda.enabled=false` leaves out the stack's own KEDA: with autoscaling, KEDA runs as its own
   release, and a second KEDA install fails on KEDA's CRDs. Without autoscaling, no KEDA is needed.
   Keep the flag on every later upgrade of `eoapi-stack`.

   Once `eoapi-stack` has adopted the Knative operator, remove the `keep` annotation from it
   (the step 2 command with `helm.sh/resource-policy-` instead of the three annotations).
4. Replace `observability.grafana.enabled` with `observability.dashboards.enabled`.
   The dashboard label changed from `eoapi_dashboard: "1"` to `grafana_dashboard: "1"`;
   set `observability.dashboards.labels` to keep the old one.

## Related Documentation

- For autoscaling configuration using these metrics: [autoscaling.md](autoscaling.md)
