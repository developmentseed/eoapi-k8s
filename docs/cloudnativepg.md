---
title: "CloudNativePG"
description: "The eoAPI database on CloudNativePG, and migrating from the Crunchy PostgreSQL Operator"
external_links:
  - name: "eoapi-k8s Repository"
    url: "https://github.com/developmentseed/eoapi-k8s"
  - name: "CloudNativePG"
    url: "https://cloudnative-pg.io"
---

# CloudNativePG

With `postgresql.type: cloudnativepg` the chart creates its database with [CloudNativePG](https://cloudnative-pg.io) (CNPG), a CNCF project with an Apache-2.0 operator, Helm chart and container images. The Crunchy PostgreSQL Operator (PGO) is deprecated: its default images are under Crunchy's [Developer Program terms](https://www.crunchydata.com/developers/terms-of-use).

## Install

Install the operator once per Kubernetes cluster, then eoAPI:

```bash
helm upgrade --install cnpg cloudnative-pg \
  --repo https://cloudnative-pg.github.io/charts \
  --namespace cnpg-system --create-namespace --wait

helm upgrade --install eoapi eoapi/eoapi -n eoapi --create-namespace \
  --set postgresql.type=cloudnativepg
```

The chart creates a CloudNativePG `Cluster` named `<release>-db`. On first start it creates the `eoapi` database, owned by the `eoapi` user, with the extensions and pgstac roles pgstac needs. eoAPI reads its credentials from the `<release>-db-app` secret that the operator creates.

Size the cluster under `cloudnativepg` (see [Configuration Options](configuration.md#cloudnativepg-cluster-recommended)):

```yaml
cloudnativepg:
  instances: 2          # a primary and a replica
  storage:
    size: 50Gi
    storageClass: gp3
  resources:
    requests:
      memory: 4Gi
  parameters:
    max_connections: "200"
```

With one instance the chart turns off CloudNativePG's PodDisruptionBudget for the primary, so a node drain evicts the database (a short outage) instead of hanging. Run two or more instances to keep the database up during drains.

For backups, see the [CloudNativePG docs](https://cloudnative-pg.io/documentation/current/backup/).

If you enable the notifier, point it at the same secret: `eoapi-notifier.config.sources[0].config.connection.existingSecret.name: <release>-db-app`.

## Keeping the database

The chart annotates the `Cluster` with `helm.sh/resource-policy: keep` (in `cloudnativepg.annotations`). `helm rollback`, `helm uninstall` and an upgrade that no longer renders the `Cluster` then leave it and its data in place. The annotation does not stop Argo CD: a sync that prunes still deletes the `Cluster`.

After `helm uninstall`, the `Cluster` stays, with its pods, volumes, secrets and services. A new install with the same release name in the same namespace uses that database again, with its data. To delete it:

```bash
kubectl delete cluster.postgresql.cnpg.io <release>-db -n <namespace>
```

With the annotation set to `null`, `helm rollback` to a revision without the `Cluster` and `helm uninstall` delete the `Cluster` and its volumes. To turn the annotation off:

```yaml
cloudnativepg:
  annotations:
    helm.sh/resource-policy: null
```

## Upgrading an existing install

`postgresql.type` has no default, so an upgrade that doesn't set it fails with `postgresql.type is required`. That gives you the choice: keep the Crunchy operator for now, or migrate.

When the PGO CRD is installed, the upgrade check lists the PostgresClusters in the release namespace, so the account running `helm upgrade` needs `list` on `postgresclusters.postgres-operator.crunchydata.com` there.

## Keeping the Crunchy operator (PGO)

To stay on PGO for now, set:

```yaml
postgresql:
  type: postgrescluster
postgrescluster:
  enabled: true
```

If eoAPI's Ingress has class `nginx` today (`kubectl get ingress -n <namespace>`), also set `ingress.className: "nginx"`. 1.0 and its profiles set `traefik`, so put it in a values file passed after any profile (`-f profiles/production.yaml -f values.yaml`). Without it, the upgrade fails with `no matches for kind "Middleware"` or, if Traefik's CRDs are installed, moves the Ingress to the `traefik` class, and an ingress-nginx address returns 404 (see [Existing ingress-nginx clusters](unified-ingress.md#existing-ingress-nginx-clusters)).

If you deploy with one of the chart's profiles, also copy its `postgrescluster:` block from the [0.18.2 profiles](https://github.com/developmentseed/eoapi-k8s/tree/eoapi-0.18.2/charts/eoapi/profiles) into your values. The profiles no longer carry PGO settings, so without it PGO applies the chart defaults: replicas and resources change, and a different instance name (the minikube profile uses `postgres`) replaces the instance and its data.

The install notes then show a deprecation warning. PGO support will be removed in a future release.

## Migrating from the Crunchy operator (PGO)

The migration copies the `pgstac` schema into a new CloudNativePG cluster, using `pg_dump` and [`pgstac_restore`](https://github.com/stac-utils/pgstac/blob/v0.9.12/docs/src/pgstac.md#restoring-with-pgstac_restore). Don't use CloudNativePG's built-in import: it runs `pg_restore`, which fails on pgstac dumps.

Coming from chart 0.17.x, upgrade to 0.18.x on PGO first.

Plan a maintenance window. From step 4 until step 5 finishes, eoAPI serves the new, empty database, and writes made in that time are lost.

The PGO database stays untouched until step 7.

```bash
RELEASE=eoapi
NAMESPACE=eoapi
```

### 1. Install the CloudNativePG operator

See [Install](#install).

### 2. Keep the PGO cluster

Upgrading without `postgresql.type: postgrescluster` makes Helm delete the PostgresCluster, and PGO deletes its volumes with it. `helm upgrade` refuses to do that until the PostgresCluster is marked to be kept:

```bash
kubectl annotate postgrescluster "$RELEASE" -n "$NAMESPACE" helm.sh/resource-policy=keep
```

If you set `postgrescluster.name`, use that name instead of `$RELEASE` here and in step 7.

If PGO backs up to S3, GCS or Azure, the upgrade would also delete the `pgbackrest-secret` those backups use. Keep it too:

```bash
kubectl annotate secret "$RELEASE-pgbackrest-secret" -n "$NAMESPACE" helm.sh/resource-policy=keep
```

> **ArgoCD:** the chart can't check for the PostgresCluster when ArgoCD renders it, and `helm.sh/resource-policy=keep` doesn't stop ArgoCD from pruning it. Before switching, mark the PostgresCluster so ArgoCD never prunes it (or turn off pruning for the sync):
>
> ```bash
> kubectl annotate postgrescluster "$RELEASE" -n "$NAMESPACE" argocd.argoproj.io/sync-options=Prune=false
> # only with S3, GCS or Azure backups:
> kubectl annotate secret "$RELEASE-pgbackrest-secret" -n "$NAMESPACE" argocd.argoproj.io/sync-options=Prune=false
> ```
>
> `values/argocd.yaml` sets this annotation too, so an app that has already synced with this chart version on PGO carries it.

### 3. Update your values

- Set `postgresql.type: cloudnativepg` and remove `postgrescluster.enabled: true`.
- If eoAPI's Ingress has class `nginx` today, set `ingress.className: "nginx"`: 1.0 and its profiles set `traefik` (see [Keeping the Crunchy operator](#keeping-the-crunchy-operator-pgo)).
- Move your sizing from `postgrescluster` to `cloudnativepg`:

  | `postgrescluster` | `cloudnativepg` |
  |:------------------|:----------------|
  | `instances[0].replicas` | `instances` |
  | `instances[0].dataVolumeClaimSpec.resources.requests.storage` | `storage.size` |
  | `instances[0].dataVolumeClaimSpec.storageClassName` | `storage.storageClass` |
  | `instances[0].resources` | `resources` |
  | `patroni.dynamicConfiguration.postgresql.parameters` | `parameters` |

  CloudNativePG rejects parameters it manages itself, such as `shared_preload_libraries`, and values that are not strings: leave those out and quote the rest (`max_connections: "200"`).

- If you use the notifier, change its secret from `<release>-pguser-eoapi` to `<release>-db-app`.

### 4. Upgrade eoAPI

Stop writes to the catalog. Then dump the PGO database to a file outside the Kubernetes cluster. It is your way back if the new database is lost (see [Rolling back](#rolling-back)):

```bash
PRIMARY=$(kubectl get pod -n "$NAMESPACE" -l postgres-operator.crunchydata.com/role=master -o name)
kubectl exec -n "$NAMESPACE" "$PRIMARY" -c database -- pg_dump -Fc -d eoapi > eoapi-pre-cnpg.dump \
  && pg_restore -f /dev/null eoapi-pre-cnpg.dump && echo "dump OK"   # must print dump OK
```

The check reads the whole dump, so it fails if the dump was cut short. It needs `pg_restore` at least as new as the PGO PostgreSQL (16 by default). Without one, check with Docker: `docker run --rm -i ghcr.io/stac-utils/pgstac-pypgstac:v0.10.2 pg_restore -f /dev/null < eoapi-pre-cnpg.dump && echo "dump OK"`. Also save the output of the step 6 query on the PGO primary: after step 7 it is the only count to check a restore against.

Restore this dump only with `pgstac_restore`, not `pg_restore`. A pgBackRest manual backup is no substitute: its trigger annotation does nothing unless `spec.backups.pgbackrest.manual` is configured.

Then upgrade:

```bash
helm upgrade "$RELEASE" eoapi/eoapi -n "$NAMESPACE" -f values.yaml
kubectl wait cluster.postgresql.cnpg.io "$RELEASE-db" -n "$NAMESPACE" --for=condition=Ready --timeout=10m
```

### 5. Copy the data

`pgstac_restore` installs a temporary event trigger, so it needs a superuser. Turn on superuser access for the copy:

```bash
kubectl patch cluster.postgresql.cnpg.io "$RELEASE-db" -n "$NAMESPACE" --type merge \
  -p '{"spec":{"enableSuperuserAccess":true}}'
```

Then run the copy in a pod. It uses the same pypgstac image as the chart's pgstac jobs:

```bash
kubectl apply -n "$NAMESPACE" -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: pgstac-copy
spec:
  restartPolicy: Never
  containers:
    - name: pgstac-copy
      image: ghcr.io/stac-utils/pgstac-pypgstac:v0.10.2
      resources:
        requests:
          ephemeral-storage: 10Gi  # at least the size of the dump, see below
      command: ["/bin/sh", "-c"]
      args:
        - |
          set -e
          PGHOST=\$SRC_HOST PGPORT=\$SRC_PORT PGUSER=\$SRC_USER PGPASSWORD=\$SRC_PASSWORD \\
            pg_dump -Fc --schema=pgstac -f /tmp/pgstac.dump eoapi
          psql -v ON_ERROR_STOP=1 -c "DROP SCHEMA IF EXISTS pgstac CASCADE"
          pgstac_restore /tmp/pgstac.dump
          psql -v ON_ERROR_STOP=1 -c "ANALYZE"
      env:
        - {name: SRC_HOST, valueFrom: {secretKeyRef: {name: $RELEASE-pguser-postgres, key: host}}}
        - {name: SRC_PORT, valueFrom: {secretKeyRef: {name: $RELEASE-pguser-postgres, key: port}}}
        - {name: SRC_USER, valueFrom: {secretKeyRef: {name: $RELEASE-pguser-postgres, key: user}}}
        - {name: SRC_PASSWORD, valueFrom: {secretKeyRef: {name: $RELEASE-pguser-postgres, key: password}}}
        - {name: PGHOST, valueFrom: {secretKeyRef: {name: $RELEASE-db-superuser, key: host}}}
        - {name: PGPORT, valueFrom: {secretKeyRef: {name: $RELEASE-db-superuser, key: port}}}
        - {name: PGUSER, valueFrom: {secretKeyRef: {name: $RELEASE-db-superuser, key: username}}}
        - {name: PGPASSWORD, valueFrom: {secretKeyRef: {name: $RELEASE-db-superuser, key: password}}}
        - {name: PGDATABASE, value: eoapi}
EOF
```

Check the pod until the copy ends. Don't use `kubectl wait` for this: it does not stop when the pod fails.

```bash
kubectl get pod pgstac-copy -n "$NAMESPACE" -o jsonpath='{.status.phase}{"\n"}'   # Running, then Succeeded
```

The phase must end at `Succeeded`. `Failed` means the copy stopped: read `kubectl logs pgstac-copy -n "$NAMESPACE"`. When the phase is `Succeeded`, check the log:

```bash
kubectl logs pgstac-copy -n "$NAMESPACE" | grep -iE 'error:|fatal:' | grep -v transaction_timeout   # must print nothing
```

The dump is written inside the pod, so the pod requests ephemeral storage for it. Size the request from the database on the PGO primary, `SELECT pg_size_pretty(pg_database_size('eoapi'));`: the dump is compressed and usually smaller.

The `DROP SCHEMA` removes the empty pgstac schema that the upgrade created. A `transaction_timeout` error in the log is expected: the image's PostgreSQL 17 tools set it and PostgreSQL 16 ignores it. Any other error line (the `grep` above prints it) means the copy is incomplete, even though `pgstac_restore` ends with "Restore complete." and the pod reports Succeeded. If the pod fails, fix the cause, delete the pod and apply it again: it starts from a fresh dump each time. If it stopped during the restore, first drop the event trigger it leaves behind: `DROP EVENT TRIGGER IF EXISTS _pgstac_restore_fix_sp;`.

Then remove the pod and turn superuser access off again:

```bash
kubectl delete pod pgstac-copy -n "$NAMESPACE"
kubectl patch cluster.postgresql.cnpg.io "$RELEASE-db" -n "$NAMESPACE" --type merge \
  -p '{"spec":{"enableSuperuserAccess":false}}'
```

### 6. Restart and check

The API services still hold connections to the dropped schema. Restart them (list the services you run):

```bash
kubectl rollout restart deployment -n "$NAMESPACE" "$RELEASE-stac" "$RELEASE-raster" "$RELEASE-vector"
```

Compare the catalog on both databases. Run this on the PGO primary (`kubectl exec -it <pod> -c database -- psql -d eoapi`) and on the CloudNativePG primary (`kubectl exec -it $RELEASE-db-1 -c postgres -- psql -d eoapi`):

```sql
SELECT pgstac.get_version(),
  (SELECT count(*) FROM pgstac.collections) AS collections,
  (SELECT count(*) FROM pgstac.items) AS items;
```

### 7. Remove PGO

The copy covers only the `pgstac` schema. If you serve your own tables through `/vector`, copy them to CloudNativePG before this step.

When you are satisfied, delete the old cluster (this deletes its volumes) and, if nothing else uses it, the operator:

```bash
kubectl delete postgrescluster "$RELEASE" -n "$NAMESPACE"
kubectl delete secret "$RELEASE-pgbackrest-secret" -n "$NAMESPACE" --ignore-not-found
helm uninstall pgo
```

With ArgoCD, the app stays `OutOfSync` until the PostgresCluster is deleted.

## Rolling back

Don't use `helm rollback` once step 4 has run, not even to a 0.18.x revision.

**Before step 7**, go forward again: run step 4's `helm upgrade` and `kubectl wait` with your CloudNativePG values. Repeat steps 5 and 6 only if the copy had not finished: step 5 replaces the catalog on CloudNativePG with the one on PGO.

If you already ran `helm rollback`: it fails with `no PostgresCluster with the name ... found` after moving the APIs back to PGO. Going forward again brings back the CloudNativePG data, with the writes made on it before the rollback. Writes made on PGO after the rollback are not on CloudNativePG.

To return to PGO on purpose, upgrade with your PGO values (see [Keeping the Crunchy operator](#keeping-the-crunchy-operator-pgo)). The writes made on CloudNativePG are not in PGO, and the kept `Cluster` stays until you delete it (see [Keeping the database](#keeping-the-database)).

**After step 7**, `helm rollback` to a revision before the migration reports success and creates a new, empty PostgresCluster. With the keep annotation (see [Keeping the database](#keeping-the-database)), the `Cluster` and its data stay. To come back to a healthy 1.0, delete that PostgresCluster, then run step 4's `helm upgrade` with your CloudNativePG values. Helm takes the kept `Cluster` back. A `helm rollback` to the CloudNativePG revision fails with `no Cluster with the name "<release>-db" found`.

```bash
# after step 7 only: the empty PostgresCluster the rollback created (or your postgrescluster.name)
kubectl delete postgrescluster "$RELEASE" -n "$NAMESPACE"
helm upgrade "$RELEASE" eoapi/eoapi -n "$NAMESPACE" -f values.yaml
```

With the annotation turned off (`null`), the same rollback deletes the `Cluster`, its volumes and the data. Then only the step 4 dump can bring the catalog back:

1. Delete the PostgresCluster and run step 4's `helm upgrade` and `kubectl wait` again.
2. Turn superuser access on (step 5). Start a pod `pgstac-restore` with the image, the `PG*` variables and the ephemeral-storage request of the `pgstac-copy` pod, and `command: ["sleep", "infinity"]`. Then:

   ```bash
   kubectl exec -i pgstac-restore -n "$NAMESPACE" -- sh -c 'cat > /tmp/eoapi.dump' < eoapi-pre-cnpg.dump
   kubectl exec pgstac-restore -n "$NAMESPACE" -- psql -c 'DROP SCHEMA IF EXISTS pgstac CASCADE'
   kubectl exec pgstac-restore -n "$NAMESPACE" -- pgstac_restore /tmp/eoapi.dump
   kubectl exec pgstac-restore -n "$NAMESPACE" -- psql -c ANALYZE
   ```

   This dump holds the whole PGO database, so `pgstac_restore` prints about 12 `pg_restore: error` lines for objects that exist only on PGO, and about 5 more for the `my_data` table when the sample data is loaded (`pgstacBootstrap.settings.loadSamples`). The `pgstac` schema still restores: the step 6 query on CloudNativePG must match the output you saved in step 4.
3. Delete the pod, turn superuser access off and restart the APIs (steps 5 and 6). Writes made after the dump are lost.
