# The install shapes on which ca-workers stays on the apps identity (workers.tf,
# workers_own_identity): an install without ca-workers (demo without the vault: the vault needs a
# workers process), and one without the vault whose pull grant would have to reach
# id-<prefix>-workers out of band first. tests/workers_identity.tftest.hcl covers the shapes where
# it moves. An install without the vault kept ca-workers on the apps identity through 0.26.0, and
# migrations = "start" with database_auth = "entra" on the starter server through 0.28.0; the
# no-vault runs here assert that it now moves on both, except with an out-of-band pull grant.
#
# Every expected value here is a literal, so this file states what those shapes plan, and a change
# that moves any of them has to change this file. Between them the runs compare the identities, the
# backend role assignments, the Redis policies, and ca-api's and ca-workers' identity, env and
# secrets.
#
# Applies, in their own file, for the reasons tests/workers_identity.tftest.hcl gives: the scopes are
# computed, and a separate file keeps this state away from the other files' runs.

mock_provider "azurerm" {
  source = "./tests/mocks/migrate"

  # Diagnostics parse the managed Redis database ID.
  override_resource {
    target = azurerm_managed_redis.this
    values = {
      id               = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.Cache/redisEnterprise/redis-masterly-test"
      default_database = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.Cache/redisEnterprise/redis-masterly-test/databases/default" }
    }
  }

  # The app secrets role gets an id of its own, so a grant of it differs from any other role's.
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

  # The delivery vault and its two roles get ids of their own, so a delivery grant differs from any
  # grant on the main vault and the writer from the reader.
  override_resource {
    target = azurerm_key_vault.delivery
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-test"
    }
  }

  override_resource {
    target = azurerm_role_definition.delivery_writer
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000005"
    }
  }

  override_resource {
    target = azurerm_role_definition.delivery_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000006"
    }
  }
}
mock_provider "random" {}
mock_provider "azapi" {}
mock_provider "time" {
  mock_resource "time_sleep" {
    defaults = {
      id = "2026-01-01T00:00:00Z"
    }
  }
}

# A distinct principal per identity: the shared mock gives every identity the apps identity's, so
# without these a grant on the wrong identity would compare equal.
override_module {
  target  = module.apps_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps", principal_id = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", client_id = "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-apps" }
}

override_module {
  target  = module.frontend_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend", principal_id = "ffffffff-ffff-ffff-ffff-ffffffffffff", client_id = "ffffffff-ffff-ffff-ffff-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-frontend" }
}

override_module {
  target  = module.workers_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers", principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", client_id = "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers" }
}

# The ACS resources' IDs are parsed by the provider; the role assignment needs only the scope.
override_module {
  target  = module.acs_email
  outputs = { communication_service_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly", endpoint = "https://acs-masterly.europe.communication.azure.com", sender_address = "DoNotReply@example.azurecomm.net" }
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
  redis_offering                 = "managed"
  redis_auth                     = "entra"
  enable_workers                 = true
  enable_service_bus             = true
  servicebus_sku                 = "Standard"
  email_acs_enabled              = true
  api_max_replicas               = 2
  postgres_sku_name              = "GP_Standard_D2ds_v5"
  postgres_zone_redundant_ha     = true
  postgres_backup_retention_days = 14
  migrations                     = "start"
  ingress_allowed_cidrs          = ["203.0.113.7/32"]
}

# migrations = "start" with database_auth = "entra" on the starter server, with the vault: through
# 0.28.0 ca-workers stayed on the apps identity here. It now moves, with exactly the grants it holds
# on "job", and the apps identity keeps ca-api's alone; every literal of the earlier run is stated
# again with the new owner of each grant.
run "start_on_entra_moves_ca_workers_on_managed_redis" {
  command = apply

  # migrations = "start" in production plans, with the check's warning (migrate.tf).
  expect_failures = [check.production_migrations_at_start, check.builtin_auth_opted_out_in_production]

  variables {
    database_auth = "entra"
    api_image     = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = toset([
      for ra in concat(
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers,
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
        azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
        azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password,
        values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
        values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
      ) : "${ra.principal_id}|${ra.scope}|${ra.role_definition_name}|${ra.role_definition_id}"
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${var.acr_id}|AcrPull|(assigned by name)",
      "ffffffff-ffff-ffff-ffff-ffffffffffff|${var.acr_id}|AcrPull|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${var.acr_id}|AcrPull|(assigned by name)",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${azurerm_servicebus_namespace.this[0].id}|Azure Service Bus Data Sender|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_servicebus_namespace.this[0].id}|Azure Service Bus Data Sender|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_servicebus_namespace.this[0].id}|Azure Service Bus Data Receiver|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_servicebus_queue.jobs[0].id}|Azure Service Bus Data Owner|(assigned by name)",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly|(assigned by id)|${azurerm_role_definition.acs_email_sender[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly|(assigned by id)|${azurerm_role_definition.acs_email_sender[0].role_definition_resource_id}",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${azurerm_key_vault.this[0].id}|(assigned by id)|${azurerm_role_definition.app_secrets[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_key_vault.this[0].id}|(assigned by id)|${azurerm_role_definition.app_secrets[0].role_definition_resource_id}",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${azurerm_key_vault.this[0].id}|(assigned by id)|${azurerm_role_definition.signing_key_reader[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_key_vault.this[0].id}|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}",
      "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee|${azurerm_key_vault.this[0].id}|Key Vault Secrets Officer|(assigned by name)",
      "ffffffff-ffff-ffff-ffff-ffffffffffff|${azurerm_key_vault_secret.install["bff-shared-secret"].resource_versionless_id}|Key Vault Secrets User|(assigned by name)",
      "ffffffff-ffff-ffff-ffff-ffffffffffff|${azurerm_key_vault_secret.install["oidc-client-secret"].resource_versionless_id}|Key Vault Secrets User|(assigned by name)",
    ])
    error_message = "On start with entra the apps identity must hand Service Bus Receiver, the queue's Data Owner and the signing keys role to id-<prefix>-workers, which must hold exactly its \"job\" grants."
  }

  # ca-workers runs delivery jobs as its own identity now, so the apps identity writes alone.
  assert {
    condition = toset([
      for ra in concat(azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers) :
      "${ra.principal_id}|${ra.scope}|${ra.role_definition_id}"
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-test|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000005",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-test|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000006",
    ])
    error_message = "With ca-workers on its own identity, the apps identity must hold the delivery writer alone and id-<prefix>-workers the reader."
  }

  assert {
    condition = (
      length(module.workers_identity) == 1 && length(module.migrate_identity) == 0 &&
      output.workers_identity_principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_managed_redis_access_policy_assignment.apps[0].object_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      length(azurerm_managed_redis_access_policy_assignment.apps) == 1 &&
      length(azurerm_managed_redis_access_policy_assignment.workers) == 1 &&
      azurerm_managed_redis_access_policy_assignment.workers[0].object_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      length(azurerm_redis_cache_access_policy_assignment.apps) + length(azurerm_redis_cache_access_policy_assignment.workers) == 0 &&
      length(azurerm_postgresql_flexible_server_active_directory_administrator.apps) == 1 &&
      azurerm_postgresql_flexible_server_active_directory_administrator.apps[0].object_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      length(azurerm_postgresql_flexible_server_active_directory_administrator.migrate) == 0
    )
    error_message = "On start with entra id-<prefix>-workers must exist with its own Redis policy, and the apps identity must stay the only Postgres administrator."
  }

  assert {
    condition = (
      module.api.user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      module.api.secret_ref_identity_ids == tolist([module.apps_identity.id]) &&
      length(local.api_vault_secret_refs) > 0 &&
      alltrue([for ref in values(local.api_vault_secret_refs) : ref.identity_id == module.apps_identity.id]) &&
      module.workers[0].user_assigned_identity_ids == tolist([module.workers_identity[0].id]) &&
      module.workers[0].secret_ref_identity_ids == tolist([module.workers_identity[0].id]) &&
      module.workers[0].registry.identity == module.workers_identity[0].id &&
      module.workers[0].scale.custom_scale_rules[0].identity_id == module.workers_identity[0].id &&
      local.api_env["AZURE_CLIENT_ID"] == "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc" &&
      local.workers_env["AZURE_CLIENT_ID"] == "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc" &&
      local.workers_env["MASTERLY_MIGRATIONS"] == "job" &&
      !contains(module.api.env_names, "MASTERLY_MIGRATIONS") &&
      contains(module.api.env_names, "MASTERLY_API_WORKERS_ROLE") &&
      !contains(module.workers[0].env_names, "MASTERLY_API_WORKERS_ROLE") &&
      local.backend_env_secret_refs["MASTERLY_DATABASE_URL"] == "workers-database-url" &&
      local.api_env_secret_refs["MASTERLY_DATABASE_URL"] == "database-url" &&
      module.api.vault_backed_secret_names == tolist(["bff-shared-secret", "database-url", "license-token", "redis-url", "session-secret"]) &&
      module.workers[0].vault_backed_secret_names == tolist(["license-token", "redis-url", "session-secret", "workers-database-url"]) &&
      length(module.postgres_connection_urls_api) == 0 &&
      length(module.postgres_connection_urls_workers) == 1 &&
      startswith(nonsensitive(local.database_url), "postgresql+asyncpg://id-masterly-apps@") &&
      can(regex("^postgresql\\+asyncpg://masterly_workers@[^:/@]+:5432/[^?]+\\?ssl=require$", nonsensitive(local.workers_database_url)))
    )
    error_message = "On start with entra ca-api must stay on the apps identity and the shared database-url, and ca-workers run as id-<prefix>-workers on workers-database-url (masterly_workers, no password) with MASTERLY_MIGRATIONS = job."
  }
}

# The same move on Azure Cache for Redis: the earlier run's literals, with the new owner of each
# grant and a Redis policy for each identity.
run "start_on_entra_moves_ca_workers_on_azure_cache_for_redis" {
  command = apply

  # migrations = "start" in production plans, with the check's warning (migrate.tf).
  expect_failures = [check.production_migrations_at_start, check.builtin_auth_opted_out_in_production]

  variables {
    database_auth  = "entra"
    redis_offering = "cache"
    api_image      = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = toset([
      for ra in concat(
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers,
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
        azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
      ) : "${ra.principal_id}|${ra.role_definition_name}|${ra.role_definition_id}"
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|AcrPull|(assigned by name)",
      "ffffffff-ffff-ffff-ffff-ffffffffffff|AcrPull|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|AcrPull|(assigned by name)",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|Azure Service Bus Data Sender|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|Azure Service Bus Data Sender|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|Azure Service Bus Data Receiver|(assigned by name)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|Azure Service Bus Data Owner|(assigned by name)",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.acs_email_sender[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)|${azurerm_role_definition.acs_email_sender[0].role_definition_resource_id}",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.app_secrets[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)|${azurerm_role_definition.app_secrets[0].role_definition_resource_id}",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.signing_key_reader[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}",
    ])
    error_message = "On start with entra on Azure Cache for Redis the apps identity must keep ca-api's backend grants alone, and id-<prefix>-workers hold exactly its \"job\" grants."
  }

  assert {
    condition = (
      length(module.workers_identity) == 1 &&
      length(azurerm_redis_cache_access_policy_assignment.apps) == 1 &&
      azurerm_redis_cache_access_policy_assignment.apps[0].object_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      length(azurerm_redis_cache_access_policy_assignment.workers) == 1 &&
      azurerm_redis_cache_access_policy_assignment.workers[0].object_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      length(azurerm_managed_redis_access_policy_assignment.apps) + length(azurerm_managed_redis_access_policy_assignment.workers) == 0 &&
      module.workers[0].user_assigned_identity_ids == tolist([module.workers_identity[0].id]) &&
      module.api.user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      length(local.api_vault_secret_refs) > 0 &&
      alltrue([for ref in values(local.api_vault_secret_refs) : ref.identity_id == module.apps_identity.id]) &&
      local.api_env["AZURE_CLIENT_ID"] == "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc" &&
      local.workers_env["AZURE_CLIENT_ID"] == "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc"
    )
    error_message = "On start with entra on Azure Cache for Redis, ca-workers must run as id-<prefix>-workers with its own Redis policy, and ca-api stay on the apps identity and its policy."
  }
}

# No ca-workers: the api runs the loop in-process, which only demo without the vault allows
# (workers.tf: the vault needs a workers process, and production needs ca-workers or the pools).
run "no_workers_is_unchanged_on_password" {
  command = apply

  variables {
    mode             = "demo"
    enable_key_vault = false
    enable_workers   = false
    api_max_replicas = 1
    database_auth    = "password"
  }

  assert {
    condition = toset([
      for ra in concat(
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers,
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
        azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
      ) : "${ra.principal_id}|${ra.role_definition_name}|${ra.role_definition_id}"
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|AcrPull|(assigned by name)",
      "ffffffff-ffff-ffff-ffff-ffffffffffff|AcrPull|(assigned by name)",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|Azure Service Bus Data Sender|(assigned by name)",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|Azure Service Bus Data Receiver|(assigned by name)",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.acs_email_sender[0].role_definition_resource_id}",
    ])
    error_message = "Without ca-workers the apps identity must keep Sender, Receiver and every other backend grant, with no queue Data Owner and no workers grant."
  }

  # Without the vault there is no delivery vault, so no identity holds a delivery role.
  assert {
    condition     = length(azurerm_role_assignment.delivery_kv_writer) + length(azurerm_role_assignment.delivery_kv_reader) + length(azurerm_role_assignment.delivery_kv_reader_workers) == 0
    error_message = "Without the vault no delivery vault role may be granted."
  }

  assert {
    condition = (
      length(module.workers) + length(module.workers_identity) + length(module.postgres_connection_urls_workers) == 0 &&
      output.workers_identity_principal_id == null &&
      length(azurerm_managed_redis_access_policy_assignment.apps) == 1 &&
      length(azurerm_managed_redis_access_policy_assignment.workers) + length(azurerm_redis_cache_access_policy_assignment.workers) == 0 &&
      module.api.user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      length(module.api.secret_ref_identity_ids) == 0 &&
      local.api_env["AZURE_CLIENT_ID"] == "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc" &&
      local.workers_env == local.api_env &&
      local.api_env_secret_refs["MASTERLY_DATABASE_URL"] == "database-url" &&
      length(module.api.vault_backed_secret_names) == 0 &&
      sort(module.api.value_secret_names) == tolist(["bff-shared-secret", "database-url", "license-token", "redis-url", "session-secret"])
    )
    error_message = "Without ca-workers on password there must be no workers identity or DSN, and ca-api must stay on the apps identity and database-url."
  }
}

run "no_workers_is_unchanged_on_entra" {
  command = apply

  variables {
    mode             = "demo"
    enable_key_vault = false
    enable_workers   = false
    api_max_replicas = 1
    database_auth    = "entra"
  }

  assert {
    condition = (
      length(module.workers) + length(module.workers_identity) + length(module.postgres_connection_urls_workers) == 0 &&
      length(azurerm_role_assignment.sb_receiver) == 1 &&
      azurerm_role_assignment.sb_receiver[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      length(azurerm_role_assignment.sb_scaler) == 0 &&
      length(azurerm_role_assignment.acr_pull_workers) + length(azurerm_role_assignment.kv_app_secrets_workers) +
      length(azurerm_role_assignment.kv_signing_keys_workers) + length(azurerm_role_assignment.sb_sender_workers) +
      length(azurerm_role_assignment.sb_receiver_workers) + length(azurerm_role_assignment.sb_scaler_workers) +
      length(azurerm_role_assignment.acs_email_sender_workers) + length(azurerm_managed_redis_access_policy_assignment.workers) +
      length(azurerm_redis_cache_access_policy_assignment.workers) == 0 &&
      length(azurerm_postgresql_flexible_server_active_directory_administrator.apps) == 1 &&
      module.api.user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      local.api_env["AZURE_CLIENT_ID"] == "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc"
    )
    error_message = "Without ca-workers on entra the apps identity must keep its grants and its administrator, with no workers identity or grant."
  }
}

run "no_workers_is_unchanged_on_byo_database" {
  command = apply

  variables {
    mode                  = "demo"
    enable_key_vault      = false
    enable_workers        = false
    api_max_replicas      = 1
    external_database_url = "postgresql+asyncpg://masterly:pw@pg.example.com:5432/postgres?ssl=require"
  }

  assert {
    condition = (
      length(module.workers) + length(module.workers_identity) + length(module.postgres_connection_urls_workers) == 0 &&
      length(azurerm_role_assignment.sb_receiver) == 1 &&
      azurerm_role_assignment.sb_receiver[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      length(azurerm_role_assignment.sb_scaler) == 0 &&
      length(azurerm_role_assignment.acr_pull_workers) + length(azurerm_role_assignment.kv_app_secrets_workers) +
      length(azurerm_role_assignment.kv_signing_keys_workers) + length(azurerm_role_assignment.sb_sender_workers) +
      length(azurerm_role_assignment.sb_receiver_workers) + length(azurerm_role_assignment.sb_scaler_workers) +
      length(azurerm_role_assignment.acs_email_sender_workers) + length(azurerm_managed_redis_access_policy_assignment.workers) +
      length(azurerm_redis_cache_access_policy_assignment.workers) == 0 &&
      module.api.user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      local.api_env_secret_refs["MASTERLY_DATABASE_URL"] == "database-url"
    )
    error_message = "Without ca-workers on BYO-DB the apps identity must keep its grants and the shared database-url, with no workers identity or grant."
  }
}

# No vault: every app carries its secrets as values. Through 0.26.0 ca-workers stayed on the apps
# identity here; now it runs as its own, and takes Service Bus receive and the queue's Data Owner
# with it. Only demo runs without the vault, and it has no signing role to hold.
run "no_vault_moves_ca_workers_on_password" {
  command = apply

  variables {
    mode             = "demo"
    enable_key_vault = false
    api_max_replicas = 1
    database_auth    = "password"
  }

  assert {
    condition = toset([
      for ra in concat(
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers,
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
        azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
      ) : "${ra.principal_id}|${ra.role_definition_name}"
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|AcrPull",
      "ffffffff-ffff-ffff-ffff-ffffffffffff|AcrPull",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|AcrPull",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|Azure Service Bus Data Sender",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|Azure Service Bus Data Sender",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|Azure Service Bus Data Receiver",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|Azure Service Bus Data Owner",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)",
    ])
    error_message = "Without the vault ca-workers' own identity must hold its pull, Service Bus send and receive, the queue's Data Owner and ACS, and ca-api's identity Sender alone among the queue roles."
  }

  # The two grants by id are the email sender role (email.tf), and no other.
  assert {
    condition = toset([
      for ra in concat(azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers) : "${ra.principal_id}|${ra.role_definition_id}"
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${azurerm_role_definition.acs_email_sender[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_role_definition.acs_email_sender[0].role_definition_resource_id}",
    ])
    error_message = "Without the vault ca-api's and ca-workers' identities must each send email with the install's email sender role."
  }

  assert {
    condition = (
      local.workers_own_identity &&
      output.workers_identity_principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      length(module.postgres_connection_urls_workers) == 0 &&
      length(azurerm_managed_redis_access_policy_assignment.apps) == 1 &&
      azurerm_managed_redis_access_policy_assignment.workers[0].object_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      module.api.user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      module.workers[0].user_assigned_identity_ids == tolist([module.workers_identity[0].id]) &&
      module.workers[0].registry.identity == module.workers_identity[0].id &&
      module.workers[0].scale.custom_scale_rules[0].identity_id == module.workers_identity[0].id &&
      local.api_env["AZURE_CLIENT_ID"] == "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc" &&
      local.workers_env["AZURE_CLIENT_ID"] == "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc" &&
      module.workers[0].env_names == module.api.env_names &&
      local.backend_env_secret_refs["MASTERLY_DATABASE_URL"] == "database-url" &&
      length(module.workers[0].vault_backed_secret_names) + length(module.api.vault_backed_secret_names) == 0 &&
      sort(module.workers[0].value_secret_names) == tolist(["database-url", "license-token", "redis-url", "session-secret"]) &&
      sort(module.api.value_secret_names) == tolist(["bff-shared-secret", "database-url", "license-token", "redis-url", "session-secret"])
    )
    error_message = "Without the vault on password ca-workers must run, pull and scale as its own identity with its own AZURE_CLIENT_ID, keep the shared database-url as a value secret, and ca-api stay on the apps identity."
  }
}

# "start" on "entra" on the starter server kept ca-workers on the apps identity through 0.28.0, with
# or without the vault. Without the vault, with acr_id set, it now moves as with the vault: its own
# identity, the role ca-api creates at start and its own DSN, with value secrets.
run "no_vault_on_start_with_entra_moves_ca_workers" {
  command = apply

  variables {
    mode             = "demo"
    enable_key_vault = false
    api_max_replicas = 1
    database_auth    = "entra"
    api_image        = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = (
      local.workers_own_identity && local.workers_role_at_start &&
      length(module.workers_identity) == 1 &&
      length(module.postgres_connection_urls_workers) == 1 &&
      length(azurerm_role_assignment.sb_receiver) + length(azurerm_role_assignment.sb_scaler) == 0 &&
      azurerm_role_assignment.sb_receiver_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      length(azurerm_postgresql_flexible_server_active_directory_administrator.apps) == 1 &&
      azurerm_postgresql_flexible_server_active_directory_administrator.apps[0].object_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      module.workers[0].user_assigned_identity_ids == tolist([module.workers_identity[0].id]) &&
      local.workers_env["AZURE_CLIENT_ID"] == "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc" &&
      local.workers_env["MASTERLY_MIGRATIONS"] == "job" &&
      !contains(keys(local.workers_env), "MASTERLY_API_WORKERS_ROLE") &&
      contains(module.api.env_names, "MASTERLY_API_WORKERS_ROLE_OBJECT_ID") &&
      local.backend_env_secret_refs["MASTERLY_DATABASE_URL"] == "workers-database-url" &&
      contains(module.workers[0].value_secret_names, "workers-database-url") &&
      !contains(module.workers[0].value_secret_names, "database-url") &&
      can(regex("^postgresql\\+asyncpg://masterly_workers@[^:/@]+:5432/[^?]+\\?ssl=require$", nonsensitive(local.workers_database_url)))
    )
    error_message = "Without the vault on start with entra and acr_id set, ca-workers must run as id-<prefix>-workers and sign in as masterly_workers, with ca-api still the server's administrator."
  }
}

# The one start-on-entra shape that keeps ca-workers on the apps identity: without the vault, with
# an out-of-band pull grant (acr_id null), where its own identity could not pull in the apply that
# creates it. It then signs in as the apps identity, the server's administrator, as before: no
# workers role, DSN or role settings, and no floor for them.
run "no_vault_on_start_with_entra_with_an_out_of_band_pull_grant_is_unchanged" {
  command = apply

  variables {
    mode                     = "demo"
    enable_key_vault         = false
    api_max_replicas         = 1
    database_auth            = "entra"
    acr_id                   = null
    registry_credential_mode = "managed_identity"
  }

  assert {
    condition = (
      local.workers_pull_needs_a_manual_grant &&
      !local.workers_own_identity && !local.workers_role_at_start &&
      length(module.workers_identity) + length(module.postgres_connection_urls_workers) == 0 &&
      length(azurerm_role_assignment.sb_receiver) + length(azurerm_role_assignment.sb_scaler) == 2 &&
      length(azurerm_postgresql_flexible_server_active_directory_administrator.apps) == 1 &&
      module.workers[0].user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      local.workers_env == local.api_env &&
      length(local.api_workers_role_env) == 0 &&
      local.backend_env_secret_refs["MASTERLY_DATABASE_URL"] == "database-url" &&
      local.api_image_floor == null
    )
    error_message = "Without the vault on start with entra and an out-of-band pull grant, both apps must stay on the apps identity, its grants and its administrator, with no workers role."
  }
}

run "no_vault_moves_ca_workers_on_byo_database" {
  command = apply

  variables {
    mode                  = "demo"
    enable_key_vault      = false
    api_max_replicas      = 1
    external_database_url = "postgresql+asyncpg://masterly:pw@pg.example.com:5432/postgres?ssl=require"
  }

  assert {
    condition = (
      local.workers_own_identity &&
      length(module.postgres_connection_urls_workers) == 0 &&
      length(azurerm_role_assignment.sb_receiver) + length(azurerm_role_assignment.sb_scaler) == 0 &&
      azurerm_role_assignment.sb_receiver_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_role_assignment.sb_scaler_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      length(azurerm_role_assignment.kv_app_secrets_workers) + length(azurerm_role_assignment.kv_signing_keys_workers) == 0 &&
      module.api.user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      module.workers[0].user_assigned_identity_ids == tolist([module.workers_identity[0].id]) &&
      local.backend_env_secret_refs["MASTERLY_DATABASE_URL"] == "database-url"
    )
    error_message = "Without the vault on BYO-DB ca-workers must run as its own identity with the queue grants, and keep the shared database-url."
  }
}

# Without the vault, pulling from a registry as the identities with acr_id null (AcrPull granted out
# of band): id-<prefix>-workers would be created in the apply that moves ca-workers to it, before
# anyone could grant it AcrPull, so ca-workers stays on the apps identity there. Its own identity
# would not exist, and the apps identity keeps the queue grants.
run "no_vault_with_an_out_of_band_pull_grant_is_unchanged" {
  command = apply

  variables {
    mode                     = "demo"
    enable_key_vault         = false
    api_max_replicas         = 1
    database_auth            = "password"
    acr_id                   = null
    registry_credential_mode = "managed_identity"
  }

  assert {
    condition = (
      local.workers_pull_needs_a_manual_grant &&
      !local.workers_own_identity &&
      length(module.workers_identity) == 0 &&
      output.workers_identity_principal_id == null &&
      module.workers[0].user_assigned_identity_ids == tolist([module.apps_identity.id]) &&
      module.workers[0].registry.identity == module.apps_identity.id &&
      length(azurerm_role_assignment.sb_receiver) + length(azurerm_role_assignment.sb_scaler) == 2 &&
      length(azurerm_role_assignment.sb_receiver_workers) + length(azurerm_role_assignment.acr_pull_workers) == 0
    )
    error_message = "Without the vault and with acr_id null on an identity pull, ca-workers must stay on the apps identity, which keeps the queue grants: its own identity could not pull in the apply that creates it."
  }
}

# The same install with acr_id set: the module grants the new identity AcrPull in the same apply,
# so ca-workers moves.
run "no_vault_with_acr_id_moves_ca_workers" {
  command = apply

  variables {
    mode                     = "demo"
    enable_key_vault         = false
    api_max_replicas         = 1
    database_auth            = "password"
    registry_credential_mode = "managed_identity"
  }

  assert {
    condition = (
      !local.workers_pull_needs_a_manual_grant &&
      local.workers_own_identity &&
      module.workers[0].registry.identity == module.workers_identity[0].id &&
      azurerm_role_assignment.acr_pull_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
    )
    error_message = "With acr_id set the module grants ca-workers' own identity AcrPull, so ca-workers must move to it."
  }
}

