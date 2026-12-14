### Security

- With `migrations = "job"` and `database_auth = "entra"`, `caj-migrate` holds its database URLs
  (`migrate-database-url`, and `migrate-database-direct-url` with `postgres_pgbouncer`) as secret
  values of its own instead of references to the install's Key Vault. The URLs carry no password,
  but they name the host the migrate identity, the starter server's only Microsoft Entra
  administrator, presents its token to, and `ca-api` and `ca-workers` can write secrets in that
  vault; the host is now set by this module alone. On `"password"` and on BYO-DB nothing changes:
  those URLs carry a password and stay in the vault, and `external_database_admin_url` stays the
  job secret it already was.
- Migration: no customer step is needed. On an install with `migrations = "job"` and
  `database_auth = "entra"`, the first plan after the upgrade updates `caj-migrate` in place and
  destroys the vault secrets `install-migrate-database-url` (and `install-migrate-database-direct-url`
  with `postgres_pgbouncer`) with the migrate identity's Key Vault Secrets User grant on each; the
  job is updated before they are deleted. `vault_backed_secret_names` no longer lists them. A
  principal that can list the job's secrets (Contributor on the apps resource group can) now reads
  the two URLs: the server's host name and the migrate role's name, and no credential.
