### Security

- `ca-workers`' own identity and the worker pools' identities hold their Key Vault grants on the
  whole main vault, because the application seals secrets there under names it makes at runtime.
  Each of those grants now carries a role assignment condition (Azure ABAC for Key Vault). The
  identity can read only its own `install-*` secrets, and cannot write or delete any `install-*`
  secret. It can no longer read `ca-frontend`'s, `ca-api`'s or the migrate job's secrets.
  `ca-workers-integration` can no longer read `install-telemetry-client-secret` either. Nothing
  else the application reads or writes is affected: it reads no `install-*` name itself, and it
  seals its own material under `<slug>-<ulid>`.
  **On upgrade:** the first apply updates the conditioned role assignments (`kv_app_secrets_workers`,
  `kv_signing_keys_workers` and each pool's vault grants). Azure ABAC for Key Vault is in preview.
  The conditions use only the secret-name attribute it supports, and lower-case names.
