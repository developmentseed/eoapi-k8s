---
title: "STAC Auth Proxy"
description: "Service-specific ingress control for authenticated STAC access"
external_links:
  - name: "eoapi-k8s Repository"
    url: "https://github.com/developmentseed/eoapi-k8s"
  - name: "STAC Auth Proxy"
    url: "https://github.com/developmentseed/stac-auth-proxy"
---

# STAC Auth Proxy

## Overview

STAC Auth Proxy integration allows the STAC service to be accessible only through an authenticated proxy while other eoAPI services remain externally available.

To require a token on every eoAPI route instead, see [Private API with ForwardAuth](./private-api.md). To combine both, see [Behind the ForwardAuth gate](#behind-the-forwardauth-gate).

## Deployment

### 1. Configure eoAPI-K8S

Keep the STAC ingress enabled: with the proxy enabled, the chart routes `/stac` to the proxy instead of the STAC service.

```yaml
# values.yaml for eoapi-k8s
stac:
  enabled: true
  overrideRootPath: ""  # No --root-path argument (proxy handles prefix)
  ingress:
    enabled: true  # Default. false removes /stac from the Ingress

# Other services remain externally accessible
raster:
  enabled: true
vector:
  enabled: true
```

### 2. Deploy STAC Auth Proxy

Configure stac-auth-proxy subchart to point to the STAC service:

```yaml
# values.yaml
stac-auth-proxy:
  enabled: true
  env:
    UPSTREAM_URL: "http://eoapi-stac:8080"  # Replace 'eoapi' with your release name
    OIDC_DISCOVERY_URL: "https://your-auth-provider.com/.well-known/openid-configuration"
    # URL the proxy uses at startup and to verify tokens: set it to a discovery URL the pod can reach
    OIDC_DISCOVERY_INTERNAL_URL: "https://your-auth-provider.com/.well-known/openid-configuration"
    ALLOWED_JWT_AUDIENCES: "https://your-api-audience.com"  # Required when tokens carry an aud claim: without it, every request with a token gets 401
    ROOT_PATH: "/stac"
    ROOT_PATH_SKIP_PREFIXES: "/raster,/vector,/browser,/multidim"
```

For complete configuration options, see the [stac-auth-proxy configuration documentation](https://developmentseed.org/stac-auth-proxy/user-guide/configuration).

### Autoscaling and resources

The eoapi chart depends on stac-auth-proxy Helm, which includes an optional CPU-based HPA. Under production load, scale the proxy when it sits in front of STAC—STAC autoscaling alone may not help. See [Autoscaling — STAC Auth Proxy](./autoscaling.md#stac-auth-proxy).

```yaml
stac-auth-proxy:
  autoscaling:
    enabled: true
    minReplicas: 2
    maxReplicas: 10
    targetCPUUtilizationPercentage: 75
```

When autoscaling is enabled, `replicaCount` is ignored.

### 3. Authentication Policy

Control which endpoints require authentication:

```yaml
stac-auth-proxy:
  env:
    # Set a default policy: read operations (GET) are public, write operations (POST, PUT, PATCH, DELETE) require authentication
    DEFAULT_PUBLIC: "true" # This is "false" if not specified

    # Alternatively, you may set your custom policies (JSON objects)
    PRIVATE_ENDPOINTS: |
      {
        "^/collections$": ["POST"],
        "^/collections/([^/]+)$": ["PUT", "PATCH", "DELETE"],
        "^/collections/([^/]+)/items$": ["POST"],
        "^/collections/([^/]+)/items/([^/]+)$": ["PUT", "PATCH", "DELETE"]
      }

    PUBLIC_ENDPOINTS: |
      {
        "^/$": ["GET"],
        "^/conformance$": ["GET"],
        "^/healthz": ["GET"]
      }
```

 Or, you can also create more complex custom filters (see [upstream documentation](https://developmentseed.org/stac-auth-proxy/user-guide/record-level-auth/#custom-filter-factories)). For this you will need to add the extra file and configure **all three** requirements:

```yaml
stac-auth-proxy:
  # 1. Set filter class environment variables
  env:
    COLLECTIONS_FILTER_CLS: stac_auth_proxy.custom_filters:CollectionsFilter
    ITEMS_FILTER_CLS: stac_auth_proxy.custom_filters:ItemsFilter

  # 2. Specify custom filters file path
  customFiltersFile: "data/stac-auth-proxy/custom_filters.py"

  # 3. Configure volume mount
  extraVolumes:
    - name: filters
      configMap:
        name: stac-auth-proxy-filters
  extraVolumeMounts:
    - name: filters
      mountPath: /app/src/stac_auth_proxy/custom_filters.py
      subPath: custom_filters.py
      readOnly: true
```

**Note**: All three components are required. `customFiltersFile` creates the ConfigMap, `extraVolumes` references it, `extraVolumeMounts` loads it into the container.

## Behind the ForwardAuth gate

[Private API with ForwardAuth](./private-api.md) requires a token from an allowed group on every route, but lets every member write once STAC transactions are enabled. To also require a write scope on `/stac`, add these values to the same release, next to the gate's `ingress` values, and upgrade:

```yaml
# values.yaml for eoapi-k8s, with the gate's ingress values
stac:
  settings:
    envVars:
      ENABLE_TRANSACTIONS_EXTENSIONS: "true"   # STAC writes are off by default
stac-auth-proxy:
  enabled: true
  ingress:
    enabled: false   # Default: the gated main Ingress routes /stac to the proxy
  env:
    UPSTREAM_URL: "http://eoapi-stac:8080"
    OIDC_DISCOVERY_URL: "https://your-auth-provider.com/.well-known/openid-configuration"
    # The same document by an in-cluster address; the proxy verifies tokens with it (and fetches the signing keys over this hop: use https where your IdP serves it)
    OIDC_DISCOVERY_INTERNAL_URL: "http://your-idp.your-idp-namespace.svc.cluster.local/.well-known/openid-configuration"
    ALLOWED_JWT_AUDIENCES: "your-api-audience"   # oauth2-proxy's client-id
    DEFAULT_PUBLIC: "true"
    # Every write operation needs the eoapi:write scope.
    PRIVATE_ENDPOINTS: |
      {
        "^/collections$": [["POST", "eoapi:write"]],
        "^/collections/([^/]+)$": [["PUT", "eoapi:write"], ["PATCH", "eoapi:write"], ["DELETE", "eoapi:write"]],
        "^/collections/([^/]+)/items$": [["POST", "eoapi:write"]],
        "^/collections/([^/]+)/items/([^/]+)$": [["PUT", "eoapi:write"], ["PATCH", "eoapi:write"], ["DELETE", "eoapi:write"]],
        "^/collections/([^/]+)/bulk_items$": [["POST", "eoapi:write"]]
      }
```

The gate still answers first on every route; the proxy then checks the token again and the scope for each write. Settings that must hold across the two layers:

- `ALLOWED_JWT_AUDIENCES` equals oauth2-proxy's `client-id`. Without it, every `/stac` request that carries a token gets 401.
- Both discovery URLs report the same `issuer` as oauth2-proxy's `oidc-issuer-url`, or `OIDC_ISSUER` is set to it.
- `stac.ingress.enabled` stays `true` (the default): `false` removes `/stac` from the Ingress.
- Your IdP issues the write scope only to writers, for example a Keycloak client scope with a realm-role scope mapping. Only clients that may write should get tokens with both your API audience and the write scope.

A write without the scope gets 403 with `WWW-Authenticate: Bearer scope="eoapi:write"`. Reads stay open to every token the gate admits.

**Note:** Tested with eoapi-k8s `develop` at `7899ba6` (unreleased), STAC Auth Proxy v1.4.0 and Keycloak 26.8, behind the gate. Not tested with the gate's CORS middleware or with custom filters.

## Root Path Behavior

### Why `overrideRootPath: ""`

stac-auth-proxy manages the `/stac` prefix and forwards requests without it to the STAC service. Setting `overrideRootPath: ""` removes the `--root-path` argument so FastAPI responds as if running at root `/`.

**Request flow**:
```
Client: /stac/collections → Proxy: /collections → STAC service receives: /collections
```

### `ROOT_PATH_SKIP_PREFIXES`

When rewriting `links` in STAC JSON responses (items, collections, search, …), the proxy adds `/stac` to same-host hrefs. That also catches links to other apps on the same host (`/raster/...` → `/stac/raster/...`). List those apps' path prefixes here so their hrefs stay untouched.

This chart defaults to `/raster,/vector,/browser,/multidim`. Update if you change a service `ingress.path`. See [upstream docs](https://developmentseed.org/stac-auth-proxy/user-guide/configuration/#root_path_skip_prefixes).
