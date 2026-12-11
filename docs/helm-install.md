---
title: "Manual Helm Installation"
description: "Step-by-step Helm deployment process with custom configurations"
external_links:
  - name: "eoapi-k8s Repository"
    url: "https://github.com/developmentseed/eoapi-k8s"
  - name: "CloudNativePG Documentation"
    url: "https://cloudnative-pg.io/documentation/current/"
  - name: "Helm Charts Repository"
    url: "https://devseed.com/eoapi-k8s/"
---

# Manual Helm Install

0. `eoapi-k8s` creates its database with the [CloudNativePG](cloudnativepg.md) operator. Install that first:

   ```bash
   $ helm upgrade --install cnpg cloudnative-pg \
       --repo https://cloudnative-pg.github.io/charts \
       --namespace cnpg-system --create-namespace --wait
   ```

1. Add the eoapi repo from https://devseed.com/eoapi-k8s/:

    ```bash
    $ helm repo add eoapi https://devseed.com/eoapi-k8s/
    ```

2. List out the eoapi chart versions

   ```bash
   $ helm search repo eoapi --versions
   # Use latest stable version from output above
   ```

3. Override keys/values in the default `values.yaml` with a custom `config.yaml` like below. `postgresql.type` is required:

   ```bash
   $ cat config.yaml
   postgresql:
     type: cloudnativepg
   vector:
     enable: false
   pgstacBootstrap:
     settings:
       envVars:
         LOAD_FIXTURES: "0"
         RUN_FOREVER: "1"
   ```

4. Then `helm install` with those `config.yaml` values:

   ```bash
   # Replace VERSION with latest from `helm search repo eoapi`
   $ export CHART_VERSION=$(helm search repo eoapi/eoapi --versions | head -2 | tail -1 | awk '{print $2}')
   $ helm install -n eoapi --create-namespace eoapi eoapi/eoapi \
       --version $CHART_VERSION \
       -f config.yaml
   ```

5. or check out this repo and `helm install` from this repo's `charts/` folder:

    ```bash
      $ cd ./charts

      $ helm install \
          --namespace eoapi \
          --create-namespace \
          --set postgresql.type=cloudnativepg \
          eoapi \
          ./eoapi
    ```
