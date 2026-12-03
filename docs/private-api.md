---
title: "Private API with ForwardAuth"
description: "Require a bearer token on every eoAPI route with Traefik ForwardAuth and oauth2-proxy"
external_links:
  - name: "eoapi-k8s Repository"
    url: "https://github.com/developmentseed/eoapi-k8s"
  - name: "Traefik ForwardAuth"
    url: "https://doc.traefik.io/traefik/middlewares/http/forwardauth/"
  - name: "oauth2-proxy"
    url: "https://oauth2-proxy.github.io/oauth2-proxy/"
---

# Private API with ForwardAuth

## Overview

This setup requires a bearer token from an allowed group on every chart route: `/stac`, `/raster`, `/vector`, `/browser` and the doc server at `/`. Traefik checks each request through a [ForwardAuth](https://doc.traefik.io/traefik/middlewares/http/forwardauth/) middleware that asks [oauth2-proxy](https://oauth2-proxy.github.io/oauth2-proxy/), in bearer-only mode.

**Default chart**: only `/stac` can go through [STAC Auth Proxy](./stac-auth-proxy.md); other routes reach their service directly.

```mermaid
flowchart LR
  C[Client] --> T[Traefik]
  T -->|/stac| P["stac-auth-proxy (if enabled)"] --> S[STAC API]
  T -->|/raster| R[Raster API]
  T -->|/vector| V[Vector API]
  T -->|/browser| B[STAC Browser]
  T -->|/| D[Doc server]
```

**With this setup** (the gate): every route passes the same token check first.

```mermaid
flowchart LR
  C[Client] --> T[Traefik]
  T --> A{"auth middleware: oauth2-proxy checks the bearer token"}
  A -->|"missing or invalid"| X["401 / 403"]
  A -->|valid| E["edge (+ strip-prefix for the APIs)"]
  E -->|/stac| P["stac-auth-proxy (if enabled)"] --> S[STAC API]
  E -->|/raster| R[Raster API]
  E -->|/vector| V[Vector API]
  E -->|/browser| B[STAC Browser]
  E -->|/| D[Doc server]
```

## Gate or STAC Auth Proxy?

The gate answers yes or no on every route. STAC Auth Proxy, when enabled, sits in the data path of `/stac` only; every other request goes from Traefik straight to its service.

```mermaid
sequenceDiagram
  participant Client
  participant Traefik
  participant O as oauth2-proxy
  participant P as stac-auth-proxy (if enabled)
  participant S as STAC API
  Client->>Traefik: POST /stac/collections, Bearer token
  Traefik->>O: /oauth2/auth, Authorization header only
  O-->>Traefik: 202 (401/403 ends the request)
  Note over Traefik,O: Side call on every route, without the body
  Traefik->>P: same request, token unchanged
  Note over P: /stac only. Token, then scope per route and method
  P->>S: request
  S-->>P: response
  P-->>Traefik: response
  Traefik-->>Client: response
```

| You need | Use |
|---|---|
| A token from the allowed group, every route | The gate |
| A scope to write on `/stac` (set per route and method) | STAC Auth Proxy [behind the gate](./stac-auth-proxy.md#behind-the-forwardauth-gate) |
| Per-record filtering on `/stac` | STAC Auth Proxy filters (not tested here) |
| Public reads, protected STAC writes | [STAC Auth Proxy](./stac-auth-proxy.md) alone |

**With the gate alone and STAC transactions enabled, every allowed-group member can write, through any IdP client whose tokens carry your API audience.**

## Prerequisites

- Traefik v3 installed from its [Helm chart](https://github.com/traefik/traefik-helm-chart) in namespace `traefik`, with the Kubernetes Ingress and CRD providers enabled and `safeNaming` off (chart defaults)
- The PostgreSQL operator in namespace `pgo`: add `-n pgo --create-namespace` to the [Quick Start](./quick-start.md) command
- An OIDC provider, reachable from the cluster, issuing JWT access tokens with `iss` equal to `oidc-issuer-url` exactly (a trailing slash counts), `aud` set to your API audience, and a `groups` claim
- A public hostname for eoAPI on the default ports (443, or 80); other ports are not supported

## Deployment

Examples use namespaces `eoapi` (release) and `auth` (oauth2-proxy). For other names, change each `metadata.namespace`, the ForwardAuth address and the `<namespace>-<name>@kubernetescrd` references.

### 1. Deploy oauth2-proxy

`client-id` **must** equal the API audience: oauth2-proxy always accepts its own client ID as an audience. The client secret is unused (no login flow).

```bash
kubectl create namespace auth
kubectl -n auth create secret generic oauth2-proxy-creds \
  --from-literal=client-id="your-api-audience" \
  --from-literal=client-secret=unused-no-login-flow \
  --from-literal=cookie-secret="$(openssl rand -base64 32 | head -c 32)"
```

```yaml
# oauth2-proxy-values.yaml
image:
  tag: v7.15.6
config:
  existingSecret: oauth2-proxy-creds
extraArgs:
  provider: oidc
  oidc-issuer-url: https://your-auth-provider.com
  skip-jwt-bearer-tokens: true          # Verify bearer JWTs against the issuer's JWKS
  bearer-token-login-fallback: false    # No login flow: 401 or 403 instead of a redirect
  oidc-groups-claim: groups
  allowed-group: your-group             # Only members of this group get access
```

```bash
helm upgrade --install oauth2-proxy oauth2-proxy \
  --repo https://oauth2-proxy.github.io/manifests \
  --version 10.7.4 \
  -n auth \
  -f oauth2-proxy-values.yaml \
  --wait
```

### 2. Create the gate Middlewares

Apply these **before** installing the chart: a router referencing a missing Middleware answers 404.

```yaml
# gate.yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata: {name: auth, namespace: eoapi}
spec:
  forwardAuth:
    address: http://oauth2-proxy.auth.svc.cluster.local/oauth2/auth
    trustForwardHeader: false
    authRequestHeaders: [Authorization]   # Only the bearer reaches the auth decision
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata: {name: edge, namespace: eoapi}
spec:
  headers:
    customRequestHeaders: {Forwarded: ""}            # STAC builds response links from this header
    customResponseHeaders: {Cache-Control: private}  # Keep authorised responses out of shared caches
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata: {name: refuse, namespace: eoapi}
spec:
  ipAllowList: {sourceRange: ["192.0.2.1/32"]}   # TEST-NET-1: matches no client, always 403
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata: {name: refuse-basic, namespace: eoapi}
spec:
  routes:
    # Host must equal ingress.host
    - match: Host(`eoapi.example.com`) && HeaderRegexp(`Authorization`, `(?i)^basic\s`)
      priority: 100000
      middlewares: [{name: refuse}]
      services: [{name: noop@internal, kind: TraefikService}]
```

```bash
kubectl create namespace eoapi
kubectl apply -f gate.yaml
```

`refuse-basic` answers 403 to `Authorization: Basic` for the eoAPI host only: oauth2-proxy v7.15.6 also reads tokens from Basic credentials.

### 3. Install eoAPI

The chart applies `ingress.annotations` to every Ingress it renders, then its own strip-prefix middleware.

```yaml
# values.yaml for eoapi-k8s
ingress:
  className: traefik
  host: eoapi.example.com   # Required: the only Host the routes answer to
  annotations:              # Required on every install and upgrade
    traefik.ingress.kubernetes.io/router.middlewares: eoapi-auth@kubernetescrd,eoapi-edge@kubernetescrd
```

```bash
helm repo add eoapi https://devseed.com/eoapi-k8s/
helm upgrade --install eoapi eoapi/eoapi --version 0.18.1 -n eoapi -f values.yaml --timeout 15m
kubectl -n eoapi wait --for=condition=Available deploy --all --timeout=10m
```

Do not add `--wait`: the services wait for pgstac hook Jobs that Helm starts only after its own wait.

### 4. Restrict in-cluster access

This NetworkPolicy admits traffic to the release namespace only from itself, Traefik and the PostgreSQL operator:

```yaml
# netpol.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny-ingress, namespace: eoapi}
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-traefik-same-ns-pgo, namespace: eoapi}
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {}
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: traefik}}  # Namespace of your Traefik
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: pgo}}      # Namespace of the PostgreSQL operator
```

```bash
kubectl apply -f netpol.yaml
```

> **Warning:** NetworkPolicy needs a CNI that enforces it, and does not filter traffic from nodes or `hostNetwork` pods. A Prometheus in another namespace needs its own `from` rule.

### Browser Clients on Another Origin (Optional)

Browsers send CORS preflights without credentials, which get 401. To allow listed origins, have Traefik answer preflights before `auth`:

```yaml
# cors.yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata: {name: cors, namespace: eoapi}
spec:
  headers:
    accessControlAllowOriginList: ["https://app.example.com"]
    accessControlAllowMethods: [GET, POST, OPTIONS]
    accessControlAllowHeaders: [Authorization, Content-Type]
    accessControlMaxAge: 600
    addVaryHeader: true
```

Apply it, then put `eoapi-cors` first in the step 3 annotation (keep the other `ingress` values) and upgrade:

```yaml
ingress:
  annotations:
    traefik.ingress.kubernetes.io/router.middlewares: eoapi-cors@kubernetescrd,eoapi-auth@kubernetescrd,eoapi-edge@kubernetescrd
```

```bash
kubectl apply -f cors.yaml
helm upgrade eoapi eoapi/eoapi --version 0.18.1 -n eoapi -f values.yaml --timeout 15m
```

Also restrict each service's own CORS settings to the same origins.

## Production Hardening

- **HTTPS only.** Serve the routes on the TLS entrypoint only (plain HTTP gets 404):

  ```yaml
  ingress:
    entrypoints: websecure
    tls:
      enabled: true
      secretName: eoapi-tls
  ```

  Then re-run the Basic check in [Verify](#verify) over HTTPS: `refuse-basic` relies on the Traefik chart default `ports.websecure.http.tls.enabled: true`. Certificates: see [Unified Ingress](./unified-ingress.md#setting-up-tls-with-cert-manager).
- **Two oauth2-proxy replicas.** Set `replicaCount: 2` in the oauth2-proxy values, so one restarting replica does not stop all traffic.
- **Grafana.** With observability on, set `grafana.service.type: ClusterIP`.

> **Warning:** The annotation gates only the chart's Ingresses. On a shared Traefik, restrict who can create Ingress and IngressRoute resources, or the namespaces Traefik watches.

On a Traefik dedicated to eoAPI, also gate the entrypoints, so every router is gated:

```yaml
# Traefik Helm values
ports:
  web: {http: {middlewares: [eoapi-auth@kubernetescrd, eoapi-edge@kubernetescrd]}}
  websecure: {http: {middlewares: [eoapi-auth@kubernetescrd, eoapi-edge@kubernetescrd]}}
```

Entrypoint middlewares run before each router's own: with the [CORS middleware](#browser-clients-on-another-origin-optional), put `eoapi-cors@kubernetescrd` first in both lists. They also gate cert-manager HTTP-01 challenges: use DNS-01, or leave `web` ungated. Re-run [Verify](#verify) afterwards.

## Verify

```bash
HOST=https://eoapi.example.com   # http://... until a trusted certificate is in place
TOKEN="..."  # Access token from your IdP, for a member of the allowed group

# Anonymous: expect 401 on every path
for p in / /stac/collections /raster/healthz /vector/collections /browser/; do
  curl -s -o /dev/null -w "%{http_code} $p\n" "$HOST$p"
done

# Bearer token: expect 200
curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" "$HOST/stac/collections"

# Token sent as Basic credentials: expect 403
curl -s -o /dev/null -w '%{http_code}\n' \
  -H "Authorization: Basic $(printf '%s:' "$TOKEN" | base64 | tr -d '\n')" "$HOST/stac/collections"
```

`000` means curl could not connect or did not trust the certificate.

Before going live, check that the gate fails closed (this stops all traffic):

```bash
N=$(kubectl -n auth get deploy/oauth2-proxy -o jsonpath='{.spec.replicas}')
kubectl -n auth scale deploy/oauth2-proxy --replicas=0
kubectl -n auth wait --for=delete pod -l app.kubernetes.io/name=oauth2-proxy --timeout=60s
# Expect 500, or 000 after 10 s (timeout); never 2xx
curl -s --max-time 10 -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" "$HOST/stac/collections"
kubectl -n auth scale deploy/oauth2-proxy --replicas="$N"
kubectl -n auth rollout status deploy/oauth2-proxy
```

## Limitations

- Only a Bearer token in the `Authorization` header is accepted; tokens in query strings, cookies or other headers get 401.
- 401: no token, or no `groups` entry equal to `allowed-group` (not Keycloak's `/name` form). 403: expired (refresh it), invalid, wrong audience or `email_verified: false`; a 403 naming a `scope` comes from STAC Auth Proxy.
- STAC Browser and the doc server require a token too; browser login is not covered here.
- Not tested: a publicly trusted certificate (a self-signed one was), an IdP outage with two replicas, several `ingress.hosts`, `multidim` behind the gate, HTTP-01 with gated entrypoints, Ingress-creation limits on a shared Traefik, CNIs other than kindnet, and IdPs other than Keycloak and a minimal OIDC issuer.

**Note:** Tested with eoapi-k8s 0.18.1, Traefik v3.8.0 (chart 43.0.0), oauth2-proxy v7.15.6 (chart 10.7.4), STAC Auth Proxy v1.4.0, Keycloak 26.8 and PGO 5.8.6 or 6.0.3.
