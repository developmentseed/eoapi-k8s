---
title: "Upgrading PgSTAC"
description: "Operator checklist for moving a live eoAPI database to a new PgSTAC version"
external_links:
  - name: "PgSTAC Documentation"
    url: "https://github.com/stac-utils/pgstac"
  - name: "PgSTAC releases"
    url: "https://github.com/stac-utils/pgstac/releases"
---

# Upgrading PgSTAC

A PgSTAC upgrade changes the database schema and only goes forward: there is no down-migration, so the way back is restoring a backup. For what changed between 0.9 and 0.10, see [Upgrading from pgstac 0.9](configuration.md#upgrading-from-pgstac-09).

## Checklist

1. **Read the path.** Check the current version with `SELECT pgstac.get_version();`, then read the release notes for every step to the target. `pypgstac migrate` (0.10.x) applies the chained migration files in a single transaction. Check that every client (stac-fastapi-pgstac, titiler-pgstac, tipg, pipelines calling `pypgstac`) supports both versions.
2. **Back up and prove the restore.** With the bundled PostgresCluster, take a full pgBackRest backup just before the upgrade. With `pg_dump`, restore with PgSTAC's `pgstac_restore`, not plain `pg_restore`. Restore once into a separate database: an untested backup is not a rollback plan.
3. **Rehearse on a restored copy** with the same image and arguments. Record the migration time, then compare a fixed set of search, item, queryables and saved-search requests before and after. The restore time is your rollback time.
4. **Stop writers and readers.** Suspend ingestion and, if the bootstrap is enabled, the `queue-processor` and `maintenance` CronJobs. Scale every database client to 0. During a 0.9 to 0.10 rehearsal, DDL deadlocked with concurrent `search()` calls and in-flight reads failed at commit. Check `pg_stat_activity` for other sessions, first identifying expected ones (pgbouncer, monitoring exporters) by `usename` and `application_name`.
5. **Run the migration** (below).
6. **Reload queryables** (below).
7. **Verify** before re-enabling writers: `get_version()` returns the target, item counts per collection match, the step 3 requests give the same results, and the API logs show no new 5xx other than old paging tokens. Paging tokens issued before the upgrade keep failing (HTTP 500 after 0.9 to 0.10): clients restart from the first page. `query_queue = 0` alone does not prove success: also check that `pgstac.query_queue_history` has no new rows with an error since the migration started, and that the migrate log has no "stale" partition-statistics error. A failed drain is logged but the migration still exits 0.
8. **Roll back by restore.** Remove the migrate Job or revert the image pin first, so the migration cannot run again, then restore to the point recorded before step 5. Writes since then are lost.

## Running the migration with the chart

With `pgstacBootstrap.enabled: true` (the default), `pgstac-migrate` is a `post-install,post-upgrade` hook (by default; the ArgoCD values use Sync hooks, see [argocd.md](argocd.md)). It migrates to the version bundled in `pgstacBootstrap.image`, then re-applies `pgstacSettings`. It has no target-version argument and `backoffLimit: 1`.

- Pin `pgstacBootstrap.image` (tag and digest), so the image bump is the migration change, on its own.
- The `wait-for-pgstac-jobs` init container selects Jobs by label only. With Helm or Flux, the previous release's Complete Job still exists when the Deployments roll, so it does not hold API pods during an upgrade migration, and the hook runs only after the Deployments are applied. Scale readers to 0 yourself. Pods (re)started during the migration wait, then exit at `waitConfig.timeout` and restart.
- Lock and statement timeouts can be set with `PGOPTIONS` in `pgstacBootstrap.settings.extraEnv`. They apply to every bootstrap Job and CronJob (including `load-queryables` and analyze), so remove them after the upgrade. They are not added to `pgstac-superuser-init-db`.
- 0.10.x queues partition maintenance during the migration and `pypgstac` drains the queue before and after. Size `statement_timeout` from the rehearsal, drain included.
- A failed hook can make Helm (`--atomic`) or a GitOps controller roll back or retry. A rollback restores the old chart, not the old schema: `helm rollback` brings back old API images against the new schema, and the old bootstrap Jobs run against it on the next upgrade. Check remediation settings first, and restore the database instead.

With `pgstacBootstrap.enabled: false`, no migrate Job or init container is rendered and nothing orders the API pods after your migration. Run a one-off Job that checks `get_version()` equals the expected source version and that no other client sessions exist, with `backoffLimit: 0`. Skip `activeDeadlineSeconds` and `ttlSecondsAfterFinished`: a deadline kill can interrupt post-commit work, and GitOps re-creates a TTL-deleted Job.

Before restarting API pods, compare live init containers with `helm get manifest`.

## Reloading queryables

- Dump `pgstac.queryables` first; the dump is your rollback for this step. With `settings.queryables` set, the `pgstac-load-queryables` hook does the reload.
- Every id in `--collection-ids` must exist in `pgstac.collections`, or the load fails with a foreign-key error.
- `--delete-missing` removes only the queryables whose collection scope exactly matches this load (global rows when no `--collection-ids` is given) and that the file does not name.
- Compare the index count before and after: `--index-fields` skips item columns such as `collection`. Index builds lock the items table ([#621](https://github.com/developmentseed/eoapi-k8s/issues/621)): run at low traffic.
