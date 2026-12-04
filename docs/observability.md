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
metrics-server and prometheus-adapter are usually already running in a cluster, so
you install them yourself (or reuse the ones you have). The chart provides opt-in
hooks to plug eoAPI into them:

- **Scrape targets**: `prometheus.io/scrape` pod annotations and optional `ServiceMonitor`s (see [Application Metrics](#application-metrics))
- **Dashboards**: Grafana dashboards shipped as a ConfigMap for the Grafana sidecar (`observability.dashboards.enabled`)
- **Autoscaling**: HPAs that read CPU from metrics-server or request rates from prometheus-adapter (see [Autoscaling](autoscaling.md))

## Installing the Stack Alongside eoAPI

[`scripts/stack/`](../scripts/stack/) is the stack `eoapi-cli deployment run` installs for
testing: a small chart with Prometheus, prometheus-adapter, Grafana and the Knative operator
(versions in its `Chart.yaml`, values per tool in its `values.yaml`). Use it as a starting
point, or take a tool's block from `values.yaml` for your own release:

```bash
helm dependency build scripts/stack
helm upgrade --install eoapi-stack scripts/stack -n eoapi

helm upgrade --install eoapi eoapi/eoapi -n eoapi \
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

For metrics-server and prometheus-adapter, see [Autoscaling](autoscaling.md#prerequisites).

### PostgreSQL Monitoring

Enable PostgreSQL metrics collection:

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

When prometheus-adapter and nginx ingress are both enabled, these custom metrics become available:
- `nginx_ingress_controller_requests_rate_stac_eoapi`
- `nginx_ingress_controller_requests_rate_raster_eoapi`
- `nginx_ingress_controller_requests_rate_vector_eoapi`
- `nginx_ingress_controller_requests_rate_multidim_eoapi`

**Requirements**:
- nginx ingress controller with prometheus metrics enabled
- Ingress must use specific hostnames (not wildcard patterns)
- prometheus-adapter must be configured to expose these metrics

These metrics come from ingress-nginx. Traefik, including its Ingress NGINX provider, does not produce
them, so with Traefik use CPU autoscaling (see [Autoscaling](autoscaling.md)).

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

# List available custom metrics
kubectl get --raw "/apis/custom.metrics.k8s.io/v1beta1" | jq '.resources[].name'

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

Upgrading deletes the resources those subcharts created, including the Prometheus
and Grafana PVCs (and their data). The old release also owns cluster-wide objects
(such as the `v1beta1.custom.metrics.k8s.io` APIService), so install the replacements
after the upgrade:

1. To keep metrics and dashboards data, set the reclaim policy of the Prometheus and
   Grafana PersistentVolumes to `Retain` before upgrading, then point the new releases
   at them (`server.persistentVolume.existingClaim` / `persistence.existingClaim`
   with a new PVC bound to the old volume).
2. If you used the notifier's CloudEvents sink: the upgrade removes the bundled Knative
   operator, its CRDs and your `KnativeServing`/`KnativeEventing`, which tears Knative down.
   Reinstall it afterwards (for example the `knative-operator` in [`scripts/stack/`](../scripts/stack/)
   plus [`scripts/stack/knative.yaml`](../scripts/stack/knative.yaml)), then run `helm upgrade`
   on eoAPI again: the sink and SinkBinding are rendered only when the Knative CRDs exist.
3. Install the replacements (see [above](#installing-the-stack-alongside-eoapi)).
4. Replace `observability.grafana.enabled` with `observability.dashboards.enabled`.
   The dashboard label changed from `eoapi_dashboard: "1"` to `grafana_dashboard: "1"`;
   set `observability.dashboards.labels` to keep the old one.
5. For request-rate autoscaling, install prometheus-adapter with the rules from
   the `prometheus-adapter` block in [`scripts/stack/values.yaml`](../scripts/stack/values.yaml).

## Related Documentation

- For autoscaling configuration using these metrics: [autoscaling.md](autoscaling.md)
