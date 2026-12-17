### Added

- `ca-serve` gets its own Postgres roles on the starter server with `migrations = "job"` (ADR 0120
  §2 and §6). The migrate job creates two login roles: `masterly_serve`, which only reads, and
  `masterly_serve_audit`, which may only `INSERT` into `audit_events`, `audit_event_scopes` and
  `dbu_events`. `ca-serve` reads its read URL from `MASTERLY_DATABASE_URL` (`serve-database-url`)
  and its audit URL from `MASTERLY_SERVE_AUDIT_DATABASE_URL` (`serve-audit-database-url`). It reads
  each vault secret through a Key Vault Secrets User grant on that one secret. On both auth modes,
  `ca-serve` needs the serve image from MAS-5674 to use the audit URL; an earlier serve image does
  not read it. Nothing routes to `ca-serve` until its gate is recorded.
  - On `database_auth = "entra"`, `masterly_serve` signs in as `id-<prefix>-serve` and
    `masterly_serve_audit` as a new identity, `id-<prefix>-serve-audit`. The new identity holds no
    Azure role. `ca-serve` attaches it and gets `MASTERLY_DATABASE_AUTH = "entra"` and
    `MASTERLY_SERVE_AUDIT_CLIENT_ID`. On `"entra"`, `ca-serve` also needs the MAS-5674 serve image
    to start; an earlier one refuses Entra sign-in to Postgres.
    A new output, `serve_audit_identity_principal_id`, names the audit identity's object id; it
    needs no grant.
  - On `"password"`, each role has its own generated password in its own vault secret
    (`install-migrate-serve-role-password`, `install-migrate-serve-audit-role-password`). Each
    secret has one grant of its own, for the migrate job's identity. Each password reaches
    `ca-serve` only inside its own URL secret.
  - Nothing changes on BYO-DB, with `migrations = "start"` or without a serve image.
  **On upgrade:** an install with a serve image, `"job"` and the starter server needs api v0.146.0
  or later. The plan refuses an older tagged `api_image`, because an older migrate job ignores
  `MASTERLY_MIGRATE_SERVE_*` and creates neither role. CD owns the job's running image, so roll a
  release at v0.146.0 or later through CD before `ca-serve` uses these URLs.
