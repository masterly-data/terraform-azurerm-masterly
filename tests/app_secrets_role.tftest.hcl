# The apps' role on the install vault (keyvault.tf, app_secrets): ca-api's identity, and
# ca-workers' own when it has one, read, write and delete secrets through a role defined by this
# module, not through Key Vault Secrets Officer, whose secrets/* also carries purge, backup,
# restore and recover.
#
# Applies, in their own file, for the reason workers_identity.tftest.hcl gives: the vault's id and
# the role's id are computed, so at plan they are unknown on Terraform 1.10. Every identity is
# overridden with a distinct principal, so a grant on the wrong one fails.

mock_provider "azurerm" {
  source = "./tests/mocks/migrate"

  # The role gets an id of its own, so a grant of any other role definition, which keeps the mock's
  # shared id, does not count as a grant of it.
  override_resource {
    target = azurerm_role_definition.app_secrets
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000001"
    }
  }

  override_resource {
    target = azurerm_role_definition.signing_key_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000002"
    }
  }

  override_resource {
    target = azurerm_role_definition.signing_keys
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000003"
    }
  }
}
mock_provider "random" {
  mock_resource "random_string" {
    defaults = { result = "a1b2c3" }
  }
}
mock_provider "azapi" {}
mock_provider "time" {
  mock_resource "time_sleep" {
    defaults = {
      id = "2026-01-01T00:00:00Z"
    }
  }
}

variables {
  location       = "swedencentral"
  org_id         = "org_test"
  install_id     = "test"
  api_image      = "masterly.azurecr.io/release/api:v0.138.0"
  frontend_image = "masterly.azurecr.io/release/frontend:v0.0.0"
  acr_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-shared/providers/Microsoft.ContainerRegistry/registries/masterly"

  key_vault_deployer_ip_rules = ["203.0.113.7"]

  alert_email = "ops@example.com"

  # Production needs builtin_auth or a recorded opt-out (no effect in demo). Production runs expect
  # its warning, check.builtin_auth_opted_out_in_production, except targeted ones and refusals.
  builtin_auth_opt_out = { reason = "Test install: the platform sign-in gate is not under test in this file." }

  mode                           = "production"
  identity_binding               = "oidc"
  oidc_allowed_issuers           = "https://login.microsoftonline.com/aaa/v2.0"
  oidc_audience                  = "api-client-id"
  oidc_jwks_uri                  = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
  oidc_client_id                 = "bff-client-id"
  oidc_client_secret             = "test-only"
  oidc_authority                 = "https://login.microsoftonline.com/organizations/v2.0"
  oidc_redirect_uri              = "https://app.example.com/api/auth/callback"
  license_token                  = "eyJ.fake.jwt"
  license_public_jwk             = jsonencode({ kty = "EC" })
  initial_owner_email            = "owner@example.com"
  enable_key_vault               = true
  enable_redis                   = true
  redis_offering                 = "cache"
  enable_workers                 = true
  enable_service_bus             = true
  servicebus_sku                 = "Standard"
  api_max_replicas               = 2
  postgres_sku_name              = "GP_Standard_D2ds_v5"
  postgres_zone_redundant_ha     = true
  postgres_backup_retention_days = 14
  ingress_allowed_cidrs          = ["203.0.113.7/32"]
  migrations                     = "job"
}

# The role itself, whatever the identities: exactly four secret data actions, no control plane,
# an install-unique name, and assignable within the data resource group alone.
run "app_secrets_role_reads_writes_and_deletes_secrets_and_nothing_more" {
  command = apply

  # migrations = "start" in production plans, with the check's warning (migrate.tf).
  expect_failures = [check.production_migrations_at_start, check.builtin_auth_opted_out_in_production]

  # "start" on "entra" (production's default database_auth), where ca-workers runs as its own
  # identity and signs in as the role ca-api creates at start, so the api image is at that floor.
  variables {
    migrations    = "start"
    database_auth = "entra"
    api_image     = "masterly.azurecr.io/release/api:v0.147.0"
  }

  override_module {
    target  = module.apps_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps", principal_id = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", client_id = "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-apps" }
  }

  override_module {
    target  = module.frontend_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend", principal_id = "ffffffff-ffff-ffff-ffff-ffffffffffff", client_id = "ffffffff-ffff-ffff-ffff-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-frontend" }
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  override_module {
    target  = module.workers_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers", principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", client_id = "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers" }
  }

  # Threat: a wildcard, deletedSecrets/*, keys/* or secrets/update/action silently gives back what
  # Secrets Officer carried. The set is exact, so any extra action fails here.
  assert {
    condition = (
      length(azurerm_role_definition.app_secrets) == 1 &&
      length(azurerm_role_definition.app_secrets[0].permissions) == 1 &&
      toset(azurerm_role_definition.app_secrets[0].permissions[0].data_actions) == toset([
        "Microsoft.KeyVault/vaults/secrets/getSecret/action",
        "Microsoft.KeyVault/vaults/secrets/setSecret/action",
        "Microsoft.KeyVault/vaults/secrets/delete",
        "Microsoft.KeyVault/vaults/secrets/readMetadata/action",
      ]) &&
      length(azurerm_role_definition.app_secrets[0].permissions[0].data_actions) == 4 &&
      length(coalesce(azurerm_role_definition.app_secrets[0].permissions[0].actions, [])) == 0 &&
      length(coalesce(azurerm_role_definition.app_secrets[0].permissions[0].not_data_actions, [])) == 0 &&
      alltrue([for a in azurerm_role_definition.app_secrets[0].permissions[0].data_actions : !strcontains(a, "*") && !strcontains(a, "deletedSecrets") && !strcontains(a, "/keys/")])
    )
    error_message = "The app secrets role must hold exactly getSecret, setSecret, delete and readMetadata on secrets: no wildcard, no deletedSecrets, no keys, no update and no control-plane action."
  }

  # Threat: two installs in one tenant collide on the role's name, or the role is assignable beyond
  # the install.
  assert {
    condition = (
      strcontains(azurerm_role_definition.app_secrets[0].name, random_string.install.result) &&
      azurerm_role_definition.app_secrets[0].scope == azurerm_resource_group.data.id &&
      tolist(azurerm_role_definition.app_secrets[0].assignable_scopes) == tolist([azurerm_resource_group.data.id])
    )
    error_message = "The app secrets role's name must carry the install suffix, and it must be defined on and assignable only within the data resource group."
  }

  # ca-workers on its own identity on "start" with "entra": each identity holds the role on the vault,
  # and each app's vault references resolve as its own identity, as on "job" (the next run).
  assert {
    condition = (
      local.workers_own_identity &&
      length(azurerm_role_assignment.kv_app_secrets) == 1 &&
      length(azurerm_role_assignment.kv_app_secrets_workers) == 1 &&
      azurerm_role_assignment.kv_app_secrets[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_app_secrets[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      azurerm_role_assignment.kv_app_secrets_workers[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_app_secrets_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      endswith(azurerm_role_definition.app_secrets[0].role_definition_resource_id, "/a99a5ec1-0000-4000-8000-000000000001") &&
      azurerm_role_assignment.kv_app_secrets[0].role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_app_secrets_workers[0].role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id &&
      alltrue([for ref in values(local.api_vault_secret_refs) : ref.identity_id == module.apps_identity.id]) &&
      alltrue([for ref in values(local.backend_vault_secret_refs) : ref.identity_id == module.workers_identity[0].id]) &&
      length(local.api_vault_secret_refs) > 0 && length(local.backend_vault_secret_refs) > 0
    )
    error_message = "On start with entra, ca-api's and ca-workers' identities must each hold the app secrets role on the vault, and each app's vault references must resolve as its own identity."
  }

  # Threat: the move widens ca-workers' Azure rights. id-<prefix>-workers holds exactly the grants it
  # holds on "job": AcrPull, Service Bus Sender and Receiver on the namespace, Data Owner on the jobs
  # queue, and the app secrets and signing keys roles on the vault, with its Azure Cache for Redis
  # policy. The apps identity keeps none of the grants it held only for ca-workers.
  assert {
    condition = (
      toset([
        for ra in concat(
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
          azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader), azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader,
        ) : "${ra.scope}|${ra.role_definition_name}|${ra.role_definition_id}" if ra.principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        ]) == toset([
        "${var.acr_id}|AcrPull|(assigned by name)",
        "${azurerm_servicebus_namespace.this[0].id}|Azure Service Bus Data Sender|(assigned by name)",
        "${azurerm_servicebus_namespace.this[0].id}|Azure Service Bus Data Receiver|(assigned by name)",
        "${azurerm_servicebus_queue.jobs[0].id}|Azure Service Bus Data Owner|(assigned by name)",
        "${azurerm_key_vault.this[0].id}|(assigned by id)|${azurerm_role_definition.app_secrets[0].role_definition_resource_id}",
        "${azurerm_key_vault.this[0].id}|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}",
      ]) &&
      length(azurerm_redis_cache_access_policy_assignment.workers) == 1 &&
      azurerm_redis_cache_access_policy_assignment.workers[0].object_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      length(azurerm_managed_redis_access_policy_assignment.workers) == 0 &&
      length(azurerm_role_assignment.sb_receiver) + length(azurerm_role_assignment.sb_scaler) + length(azurerm_role_assignment.kv_signing_keys) == 0
    )
    error_message = "On start with entra, id-<prefix>-workers must hold exactly the grants and Redis policy it holds on \"job\", and the apps identity none of those it gave up."
  }

  # Threat: the role reaches the public front door or the schema owner, or Secrets Officer is still
  # granted to an app identity on the vault, by name or by its built-in id, among the vault grants.
  assert {
    condition = (
      length([
        for ra in concat(
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_app_secrets_workers,
          azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers,
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        ) : ra if ra.role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id
      ]) == 2 &&
      length([
        for ra in concat(
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_app_secrets_workers,
          azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_signing_keys_workers,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        ) : ra if(ra.role_definition_name == "Key Vault Secrets Officer" || endswith(lower(ra.role_definition_id), "/b86a8fe4-44ce-4948-aee5-eccb2c155cd7")) && contains(["aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", "ffffffff-ffff-ffff-ffff-ffffffffffff", "dddddddd-dddd-dddd-dddd-dddddddddddd"], ra.principal_id)
      ]) == 0
    )
    error_message = "Only ca-api's and ca-workers' identities may hold the app secrets role, and no app identity may hold Key Vault Secrets Officer on the vault."
  }

  # Beside it, the signing roles, by id: key read for ca-api, create and sign for ca-workers' own
  # identity alone, as on "job"; never Crypto Officer.
  assert {
    condition = (
      azurerm_role_assignment.kv_signing_key_reader[0].role_definition_id == azurerm_role_definition.signing_key_reader[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_key_reader[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_signing_key_reader[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      length(azurerm_role_assignment.kv_signing_keys) == 0 &&
      azurerm_role_assignment.kv_signing_keys_workers[0].role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
    )
    error_message = "On start with entra, ca-api's identity must hold the signing key reader role and ca-workers' own the signing keys role, and the apps identity no signing keys role."
  }
}

# ca-workers' own identity (migrations = "job" on the starter server): it holds the role too, and
# ca-workers' references resolve as it. Neither app identity holds Secrets Officer, and the
# frontend and migrate identities hold no grant of the role.
run "app_secrets_role_on_ca_workers_own_identity" {
  command = apply

  variables {
    migrations    = "job"
    database_auth = "password"
  }

  override_module {
    target  = module.apps_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps", principal_id = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", client_id = "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-apps" }
  }

  override_module {
    target  = module.frontend_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend", principal_id = "ffffffff-ffff-ffff-ffff-ffffffffffff", client_id = "ffffffff-ffff-ffff-ffff-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-frontend" }
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  override_module {
    target  = module.workers_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers", principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", client_id = "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers" }
  }

  assert {
    condition = (
      local.workers_own_identity &&
      length(azurerm_role_definition.app_secrets) == 1 &&
      azurerm_role_assignment.kv_app_secrets[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_app_secrets[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      azurerm_role_assignment.kv_app_secrets[0].role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id &&
      length(azurerm_role_assignment.kv_app_secrets_workers) == 1 &&
      azurerm_role_assignment.kv_app_secrets_workers[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_app_secrets_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_role_assignment.kv_app_secrets_workers[0].role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id &&
      alltrue([for ref in values(local.api_vault_secret_refs) : ref.identity_id == module.apps_identity.id]) &&
      alltrue([for ref in values(local.backend_vault_secret_refs) : ref.identity_id == module.workers_identity[0].id]) &&
      length(local.api_vault_secret_refs) > 0 && length(local.backend_vault_secret_refs) > 0
    )
    error_message = "With ca-workers on its own identity, both ca-api's and ca-workers' identities must hold the app secrets role on the vault, and each app's vault references must resolve as its own identity."
  }

  # Threat: the role reaches the public front door or the schema owner, or Secrets Officer is
  # still granted to an app identity on the vault.
  assert {
    condition = (
      length([
        for ra in concat(
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_app_secrets_workers,
          azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers,
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        ) : ra if ra.role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id
      ]) == 2 &&
      length([
        for ra in concat(
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_app_secrets_workers,
          azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_signing_keys_workers,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        ) : ra if(ra.role_definition_name == "Key Vault Secrets Officer" || endswith(lower(ra.role_definition_id), "/b86a8fe4-44ce-4948-aee5-eccb2c155cd7")) && contains(["aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", "ffffffff-ffff-ffff-ffff-ffffffffffff", "dddddddd-dddd-dddd-dddd-dddddddddddd"], ra.principal_id)
      ]) == 0
    )
    error_message = "Only ca-api's and ca-workers' identities may hold the app secrets role, and no app identity may hold Key Vault Secrets Officer on the vault."
  }

  # The signing roles split by role: key read for ca-api, create and sign for ca-workers alone.
  assert {
    condition = (
      azurerm_role_assignment.kv_signing_key_reader[0].role_definition_id == azurerm_role_definition.signing_key_reader[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_key_reader[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      length(azurerm_role_assignment.kv_signing_keys) == 0 &&
      azurerm_role_assignment.kv_signing_keys_workers[0].role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
    )
    error_message = "ca-api's identity must hold the signing key reader role and ca-workers' own the signing keys role, and neither Crypto Officer."
  }

  # Threat: ca-workers' vault-scope grants reach another identity's install-* secret: ca-frontend's
  # OIDC client secret, BFF shared secret or DPoP keys, ca-api's, or the migrate job's DSNs and the
  # app roles' passwords. Each grant's condition names exactly ca-workers' own install-* secrets for
  # getSecret, refuses setSecret on any install-* name, and the app secrets role's refuses delete.
  assert {
    condition = alltrue([
      for ra in [azurerm_role_assignment.kv_app_secrets_workers[0], azurerm_role_assignment.kv_signing_keys_workers[0]] :
      ra.condition_version == "2.0" &&
      sort(flatten(regexall("StringEquals 'install-([a-z0-9-]+)'", ra.condition))) == sort(local.backend_secret_names) &&
      strcontains(ra.condition, "@Resource[Microsoft.KeyVault/vaults/secrets:name] StringNotStartsWith 'install-'") &&
      strcontains(ra.condition, "!(ActionMatches{'Microsoft.KeyVault/vaults/secrets/setSecret/action'})\n OR\n @Request[Microsoft.KeyVault/vaults/secrets:name] StringNotStartsWith 'install-'")
    ])
    error_message = "ca-workers' vault grants must each carry a version 2.0 condition that reads only ca-workers' own install-* secrets and writes no install-* secret."
  }

  assert {
    condition = (
      strcontains(azurerm_role_assignment.kv_app_secrets_workers[0].condition, "!(ActionMatches{'Microsoft.KeyVault/vaults/secrets/delete'})\n OR\n @Resource[Microsoft.KeyVault/vaults/secrets:name] StringNotStartsWith 'install-'") &&
      !strcontains(azurerm_role_assignment.kv_signing_keys_workers[0].condition, "secrets/delete") &&
      length(setintersection(
        toset(flatten(regexall("StringEquals 'install-([a-z0-9-]+)'", azurerm_role_assignment.kv_app_secrets_workers[0].condition))),
        toset(concat(local.frontend_secret_names, ["bff-shared-secret", "migrate-database-url", "migrate-database-direct-url", "api-database-url", "api-database-direct-url", "migrate-api-role-password", "migrate-workers-role-password"])),
      )) == length(setintersection(toset(local.backend_secret_names), toset(local.frontend_secret_names))) &&
      azurerm_role_assignment.kv_app_secrets[0].condition == null
    )
    error_message = "The app secrets role's condition on ca-workers must refuse delete on install-* names and admit none of ca-frontend's, ca-api's or the migrate job's secrets; the signing keys role, which holds no delete, must name none; ca-api's grant carries no condition."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# Without the vault there is no role to define.
run "no_app_secrets_role_without_the_vault" {
  command = plan

  variables {
    mode             = "demo"
    enable_key_vault = false
    migrations       = null
  }

  assert {
    condition     = length(azurerm_role_definition.app_secrets) == 0 && length(azurerm_role_assignment.kv_app_secrets) == 0 && length(azurerm_role_assignment.kv_app_secrets_workers) == 0
    error_message = "With enable_key_vault = false the module must plan no app secrets role and no grant of it."
  }
}

# Threat: an upgrade leaves an app without its grant. Both grants keep the address the Secrets
# Officer grant had (moved), so an upgrade replaces each grant at one address rather than adding a
# new grant beside a removed block, whose orphaned destroy nothing would order. Both apps depend on
# those addresses, so neither is updated before its new grant exists. create_before_destroy is not
# used: on these grants it puts the app modules in a dependency cycle.
run "app_secrets_grants_keep_their_addresses_and_the_apps_depend_on_them" {
  command = plan

  variables {
    mode             = "demo"
    enable_key_vault = false
    migrations       = null
  }

  assert {
    condition = (
      can(regex("moved \\{\\s*from = azurerm_role_assignment\\.kv_secrets_officer\\s+to   = azurerm_role_assignment\\.kv_app_secrets\\s*\\}", file("${path.module}/keyvault.tf"))) &&
      can(regex("moved \\{\\s*from = azurerm_role_assignment\\.kv_secrets_officer_workers\\s+to   = azurerm_role_assignment\\.kv_app_secrets_workers\\s*\\}", file("${path.module}/keyvault.tf"))) &&
      !can(regex("resource \"azurerm_role_assignment\" \"kv_secrets_officer(_workers)?\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) &&
      strcontains(regex("(?s)\\nmodule \"api\" \\{.*?\\n\\}\\n", file("${path.module}/main.tf")), "azurerm_role_assignment.kv_app_secrets,") &&
      strcontains(regex("(?s)\\nmodule \"workers\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")), "azurerm_role_assignment.kv_app_secrets,") &&
      strcontains(regex("(?s)\\nmodule \"workers\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")), "azurerm_role_assignment.kv_app_secrets_workers,")
    )
    error_message = "kv_app_secrets and kv_app_secrets_workers must be moved from the Secrets Officer grants' addresses, with no block left at the old addresses, and module.api and module.workers must depend on them."
  }
}
