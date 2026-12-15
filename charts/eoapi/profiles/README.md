# eoAPI Helm Chart Profiles

This directory contains pre-configured values profiles for common eoAPI deployment scenarios. These profiles simplify deployment by providing sensible defaults for different use cases.

## Overview

Profiles are pre-configured values files that override the default `values.yaml` settings. They help you quickly deploy eoAPI for different scenarios without manually configuring dozens of parameters.

## Available Profiles

### Core Profile (`core.yaml`)
**Use Case:** Minimal production deployment with stable services only.

**Includes:**
- PostgreSQL with PgSTAC
- STAC API
- Raster service (TiTiler)
- Vector service (TiPG)
- Documentation server

**Excludes:**
- Experimental features
- Development tools
- Grafana dashboards
- STAC Browser UI
- Autoscaling

**Resources:** Production-optimized with higher resource allocations.

### Production Profile (`production.yaml`)
**Use Case:** Full production deployment with autoscaling and observability.

**Includes:**
- All core services
- High availability PostgreSQL (2 replicas)
- Autoscaling for all API services
- Grafana dashboards ConfigMap
- STAC Browser UI

**Requires in the cluster:** KEDA and metrics-server; Prometheus only if you switch to request-rate scaling (see `docs/autoscaling.md`).

**Configuration:**
- Autoscaling enabled (CPU based; requires [KEDA](../../../docs/autoscaling.md#prerequisites))
- Production-optimized resource allocations
- TLS enabled by default

**Resources:** High resource allocations optimized for production workloads.

### Experimental Profile (`experimental.yaml`)
**Use Case:** Test fixture for `eoapi-cli` and CI. Not a supported user profile.

**Includes:**
- All core services
- Multidimensional service
- STAC Browser UI
- Notification system (eoapi-notifier)
- CloudEvents sink (when Knative is installed)
- Grafana dashboards ConfigMap

`eoapi-cli deployment run` installs Prometheus, KEDA, Grafana and Knative from `scripts/stack/` before the chart.
- Sample data loading
- Debug modes enabled

**Resources:** Balanced for development environments.

### Local Profiles

#### k3s Profile (`local/k3s.yaml`)
**Use Case:** Local development on k3s clusters.

**Requirements:** Must be used together with `experimental.yaml`

**Overrides:**
- Traefik ingress configuration
- Reduced PostgreSQL resources (1Gi storage, minimal CPU/memory)

#### Minikube Profile (`local/minikube.yaml`)
**Use Case:** Local development on Minikube.

**Requirements:** Must be used together with `experimental.yaml`

**Overrides:**
- Nginx ingress configuration with regex support
- Reduced PostgreSQL resources (1Gi storage, minimal CPU/memory)

## Usage

### Basic Usage

Deploy with a single profile:
```bash
# Minimal production deployment
helm install eoapi ./charts/eoapi -f profiles/core.yaml --set postgresql.type=cloudnativepg

# Full production with autoscaling and observability
helm install eoapi ./charts/eoapi -f profiles/production.yaml --set postgresql.type=cloudnativepg

# Development deployment with all experimental features
helm install eoapi ./charts/eoapi -f profiles/experimental.yaml --set postgresql.type=cloudnativepg
```

### Layered Profiles

Combine profiles for specific environments:
```bash
# k3s local development
helm install eoapi ./charts/eoapi \
  -f profiles/experimental.yaml \
  -f profiles/local/k3s.yaml \
  --set postgresql.type=cloudnativepg

# Minikube local development
helm install eoapi ./charts/eoapi \
  -f profiles/experimental.yaml \
  -f profiles/local/minikube.yaml \
  --set postgresql.type=cloudnativepg
```

### Custom Overrides

Add your own overrides on top of profiles:
```bash
# Use core profile with custom domain
helm install eoapi ./charts/eoapi \
  -f profiles/core.yaml \
  --set postgresql.type=cloudnativepg \
  --set ingress.host=api.example.com

# Use experimental profile with external database
helm install eoapi ./charts/eoapi \
  -f profiles/experimental.yaml \
  -f my-custom-values.yaml
```
