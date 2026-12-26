### Added

- **An erasure vault for the erasure names alone, so the signing roles reach only them (ADR 0120's
  erasure amendment).** A minor release under ADR 0062: new resources, one new role and one new
  output, no new input, nothing renamed or removed, and no existing grant changed. With
  `enable_key_vault` the module creates a fourth Key Vault, `kve-<prefix>-<suffix>`, for each
  Environment's erasure signing key, suppression key and mark (ADR 0081), with the audit vault's
  posture: RBAC, the main vault's soft-delete retention, purge protection and a private endpoint
  (`pe-<prefix>-kv-erasure`, in the Key Vault privatelink zone or the injected one; no new zone or
  VNet link) in production, public in demo with an outbound allowlist entry, `erasure-key-vault`,
  for `ca-api` and `ca-workers` only. `key_vault_deployer_ip_rules` does not open it, and its audit
  log goes to `AZKVAuditLogs` (`diag-<prefix>-kv-erasure`) beside the other vaults'. In production
  its purge protection is irreversible. The protection takes effect only once an application
  release reads `MASTERLY_ERASURE_KEYVAULT_URL` and moves the erasure names there. Until then, the
  erasure names remain in the main vault under its existing grants.
- Without `worker_pools`, three grants on the erasure vault and no others: `id-<prefix>-workers`
  holds `Masterly signing keys` (create, read and sign keys; get and set secrets), and
  `id-<prefix>-apps` holds `Masterly signing key reader` (`keys/read`) and a new role, `Masterly
  erasure secret reader` (`secrets/getSecret/action` alone), defined on and assignable within the
  data resource group and named with the install suffix. `ca-api`'s identity never holds the signing
  keys role there: with the vault `ca-workers` always runs as its own identity, and the plan refuses
  the vault without a workers process. With `worker_pools`, the core and integration pools hold a role there instead of
  `id-<prefix>-workers` (the entry on the worker pools' erasure vault grants). No other principal and
  no built-in role is granted there, and Terraform writes nothing into it.
- `MASTERLY_ERASURE_KEYVAULT_URL` on `ca-api`, `ca-workers` and the worker pools (`RUNTIME_ENV.json`
  lists it, and the diagnostic bundle copies its value), never on `ca-frontend` or `caj-migrate`,
  and the output `erasure_key_vault_uri` (null with the vault off).
- No existing grant changes: the signing keys and signing key reader grants on the main vault stay
  until an application release reads the erasure vault. Creating the new role needs
  `Microsoft.Authorization/roleDefinitions/write` on the data resource group, as the existing ones
  do. Migration: none; with `enable_key_vault` an install's plan adds the vault, its endpoint and
  diagnostic setting, the role and the grants. Moving the erasure keys and secrets of a live
  install into the new vault is a step for whoever operates it, once a supporting application
  release is out; back the new vault up as the main one ("Erasure keys belong in your secret
  backup" in the README).
