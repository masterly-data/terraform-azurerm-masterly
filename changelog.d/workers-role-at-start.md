### Changed

- With `migrations = "start"` and `database_auth = "entra"` on the starter server, `ca-workers` now
  runs as its own identity, `id-<prefix>-workers`, not as `id-<prefix>-apps`, the server's Entra
  administrator. It was the last production shape where two apps shared an identity (ADR 0120 §6).
  `ca-workers` holds the same grants there as on `migrations = "job"`, and signs in to Postgres as
  `masterly_workers`, a DML-only role that `ca-api` creates at each start as an Entra principal for
  `id-<prefix>-workers`' object id and grants on the control plane and on every Environment's
  database. `ca-api` gets `MASTERLY_API_WORKERS_ROLE` and `MASTERLY_API_WORKERS_ROLE_OBJECT_ID`
  and still migrates at start as the server's administrator; `ca-workers` reads its own DSN
  secrets, `workers-database-url` (and `workers-database-direct-url` with `postgres_pgbouncer`),
  which carry no password, and runs with `MASTERLY_MIGRATIONS=job`. `ca-workers` is now updated
  after `ca-api` on every shape. The `production_migrations_at_start` warning no longer says that
  `ca-workers` runs as the apps identity: `ca-api` remains the server's Entra administrator there.
  **Upgrade note** for an install on this shape: the plan refuses an `api_image` tagged below
  v0.147.0, the first backend release that grants the role on every Environment's database; set
  `api_image` to it or later, or use a module release whose channel image is. An image with no tag
  the plan can read warns instead (the check `api_image_version_is_known_for_the_workers_role`).
  The first apply
  creates `id-<prefix>-workers` and its grants, writes `workers-database-url` to the vault, moves
  `ca-workers` to the new identity and DSN, and then removes the grants `id-<prefix>-apps` held only
  for `ca-workers` (Service Bus Data Receiver, the jobs queue's Data Owner, the signing keys roles
  on the main and audit vaults and the delivery vault's reader role). `masterly_workers` exists only once `ca-api`'s new revision
  has started once, so a `ca-workers` replica that starts before then restarts until it can sign
  in. With `acr_id` null and no `registry_identity_id`, apply `-target=module.workers_identity`
  first and grant AcrPull to `workers_identity_principal_id`, as in 0.24.0, then apply in full.
  Other shapes plan as before (MAS-4510).
