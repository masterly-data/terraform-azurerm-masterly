# app_settings (app-settings.tf, MAS-6407): extra settings per role, as plain values or references to
# secrets in the install's own Key Vault, merged after the module's own and never replacing them.
#
# Mock providers, no cloud access. The identities come from override_module, so the references'
# identities are known at plan. The vault's URI is computed by the mock provider: the runs that hold
# a reference to the install's vault against it come after a run that applies the vault alone with a
# fixed id and URI (mock state; nothing reaches Azure), so they plan against a known URI.

mock_provider "azurerm" {
  source = "./tests/mocks/install"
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

override_module {
  target  = module.apps_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps", principal_id = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", client_id = "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-apps" }
}

override_module {
  target  = module.frontend_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend", principal_id = "ffffffff-ffff-ffff-ffff-ffffffffffff", client_id = "ffffffff-ffff-ffff-ffff-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-frontend" }
}

override_module {
  target  = module.worker_pool_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-pool", principal_id = "99999999-9999-9999-9999-999999999999", client_id = "99999999-9999-9999-9999-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-pool" }
}

variables {
  location         = "swedencentral"
  org_id           = "org_test"
  install_id       = "test"
  api_image        = "masterly.azurecr.io/release/api:v0.138.0"
  frontend_image   = "masterly.azurecr.io/release/frontend:v0.0.0"
  acr_login_server = ""

  # Every production run needs one of the two deployer paths to the vault stated, the same
  # as a real production install (see key_vault_deployer_ip_rules). Set file-wide so the
  # runs that assert something else are not all about this; the guard has its own run in keyvault.tftest.hcl.
  key_vault_deployer_ip_rules = ["203.0.113.7"]

  # A production plan with no notification target is refused (alert_email's validation), so
  # every production run states one. Runs about the target override it; the refusal
  # has its own runs in diagnostics.tftest.hcl.
  alert_email = "ops@example.com"

  # Production needs builtin_auth or a recorded opt-out (no effect in demo). Production runs expect
  # its warning, check.builtin_auth_opted_out_in_production, except targeted ones and refusals.
  builtin_auth_opt_out = { reason = "Test install: the platform sign-in gate is not under test in this file." }

  ingress_allowed_cidrs = ["203.0.113.7/32"]
  mode                  = "demo"
  enable_key_vault      = true
  enable_workers        = true
}

# --- Unset: nothing changes ------------------------------------------------------------------

run "app_settings_unset_adds_nothing" {
  command = plan

  assert {
    condition = (
      length(azurerm_role_assignment.app_settings_secret_reader) == 0 &&
      length([for n in concat(module.api.env_names, module.frontend.env_names, module.workers[0].env_names) : n if startswith(n, "EXAMPLE_")]) == 0 &&
      length([for n in concat(keys(module.api.secret_refs), keys(module.frontend.secret_refs), keys(module.workers[0].secret_refs)) : n if startswith(n, "app-setting-")]) == 0
    )
    error_message = "With app_settings unset, no app may gain an env entry or a secret reference, and no grant may be planned."
  }
}

# --- Plain values -----------------------------------------------------------------------------

run "app_settings_values_reach_their_role_alone" {
  command = plan

  variables {
    app_settings = {
      api      = { values = { EXAMPLE_API_SETTING = "a" } }
      workers  = { values = { EXAMPLE_WORKERS_SETTING = "w" } }
      frontend = { values = { EXAMPLE_FRONTEND_SETTING = "f" } }
    }
  }

  assert {
    condition = (
      module.api.env_value_sha256["EXAMPLE_API_SETTING"] == sha256("a") &&
      module.workers[0].env_value_sha256["EXAMPLE_WORKERS_SETTING"] == sha256("w") &&
      module.frontend.env_value_sha256["EXAMPLE_FRONTEND_SETTING"] == sha256("f")
    )
    error_message = "Each role's values must reach that role's app, with the value as given."
  }

  assert {
    condition = (
      !contains(module.api.env_names, "EXAMPLE_WORKERS_SETTING") && !contains(module.api.env_names, "EXAMPLE_FRONTEND_SETTING") &&
      !contains(module.workers[0].env_names, "EXAMPLE_API_SETTING") && !contains(module.workers[0].env_names, "EXAMPLE_FRONTEND_SETTING") &&
      !contains(module.frontend.env_names, "EXAMPLE_API_SETTING") && !contains(module.frontend.env_names, "EXAMPLE_WORKERS_SETTING")
    )
    error_message = "A role's values must reach no other role's app."
  }

  assert {
    condition     = length(azurerm_role_assignment.app_settings_secret_reader) == 0
    error_message = "Plain values need no grant."
  }
}

# The workers role reaches every worker pool as well as ca-workers.
run "app_settings_workers_reach_every_pool" {
  command = plan

  variables {
    enable_workers = false
    worker_pools = {
      core        = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
      integration = { min_replicas = 1, max_replicas = 2, cpu = 1, memory = "2Gi" }
    }
    app_settings = { workers = { values = { EXAMPLE_WORKERS_SETTING = "w" } } }
  }

  assert {
    condition     = alltrue([for pool in ["core", "integration"] : module.worker_pool[pool].env_value_sha256["EXAMPLE_WORKERS_SETTING"] == sha256("w")])
    error_message = "app_settings.workers must reach each worker pool."
  }
}

# --- Refusals the plan makes from the input alone -----------------------------------------------

# Threat: the pass-through changing what the module decided, such as installing a bootstrap owner
# or break-glass account. A name the module sets on the role's app is refused, not overridden.
run "app_settings_refuses_a_name_the_module_sets" {
  command = plan

  variables {
    app_settings = { api = { values = { MASTERLY_INITIAL_OWNER_EMAIL = "someone@example.com" } } }
  }

  expect_failures = [var.app_settings]
}

run "app_settings_refuses_a_module_set_name_as_a_reference" {
  command = plan

  variables {
    app_settings = { workers = { key_vault_secrets = { MASTERLY_BREAKGLASS_SECRET_HASH = "https://kv-masterly-test.vault.azure.net/secrets/breakglass" } } }
  }

  expect_failures = [var.app_settings]
}

# A name the module sets on another role's app is the role's own business: frontend may not set the
# api's MASTERLY_ORG_ID, but the refusal is per app, so this tests the frontend's own set.
run "app_settings_refuses_a_frontend_name_the_module_sets" {
  command = plan

  variables {
    app_settings = { frontend = { values = { MASTERLY_BFF_SHARED_SECRET = "x" } } }
  }

  expect_failures = [var.app_settings]
}

# A settings loader that ignores case would read this as MASTERLY_INITIAL_OWNER_EMAIL.
run "app_settings_refuses_a_module_set_name_in_another_case" {
  command = plan

  variables {
    app_settings = { api = { values = { masterly_initial_owner_email = "someone@example.com" } } }
  }

  expect_failures = [var.app_settings]
}

run "app_settings_refuses_an_invalid_name" {
  command = plan

  variables {
    app_settings = { api = { values = { "1-NOT-A-NAME" = "x" } } }
  }

  expect_failures = [var.app_settings]
}

run "app_settings_refuses_a_name_in_values_and_references" {
  command = plan

  variables {
    app_settings = { api = {
      values            = { EXAMPLE_SETTING = "x" }
      key_vault_secrets = { EXAMPLE_SETTING = "https://kv-masterly-test.vault.azure.net/secrets/example" }
    } }
  }

  expect_failures = [var.app_settings]
}

# Threat: a reference pinned to a version, or to something that is not a secret's id at all.
run "app_settings_refuses_a_versioned_reference" {
  command = plan

  variables {
    app_settings = { api = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/example/0123456789abcdef0123456789abcdef" } } }
  }

  expect_failures = [var.app_settings]
}

run "app_settings_refuses_a_bare_secret_name" {
  command = plan

  variables {
    app_settings = { api = { key_vault_secrets = { EXAMPLE_SECRET = "example" } } }
  }

  expect_failures = [var.app_settings]
}

run "app_settings_references_need_the_vault" {
  command = plan

  variables {
    enable_key_vault = false
    enable_workers   = false
    app_settings     = { api = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/example" } } }
  }

  expect_failures = [var.app_settings]
}

run "app_settings_workers_need_a_workers_app" {
  command = plan

  variables {
    enable_key_vault = false
    enable_workers   = false
    app_settings     = { workers = { values = { EXAMPLE_WORKERS_SETTING = "w" } } }
  }

  expect_failures = [var.app_settings]
}

run "app_settings_migrate_needs_the_migrate_job" {
  command = plan

  variables {
    app_settings = { migrate = { values = { EXAMPLE_MIGRATE_SETTING = "m" } } }
  }

  expect_failures = [var.app_settings]
}

# --- References to the install's own vault ------------------------------------------------------

run "app_settings_vault_applied" {
  command = apply

  plan_options {
    target = [azurerm_key_vault.this]
  }

  # Applying the vault applies the data resource group it sits in: an id of the real form, as the
  # later plans read it as a role-definition scope.
  override_resource {
    target = azurerm_resource_group.data
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data" }
  }

  override_resource {
    target = azurerm_key_vault.this
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-test"
      vault_uri = "https://kv-masterly-test.vault.azure.net/"
    }
  }

  assert {
    condition     = azurerm_key_vault.this[0].vault_uri == "https://kv-masterly-test.vault.azure.net/"
    error_message = "The vault must be applied with a known URI for the later runs."
  }
}

# A reference becomes a Key Vault reference on the role's app, resolved as its own identity, and
# that identity gets Key Vault Secrets User on that one secret, under the install's own vault.
run "app_settings_reference_reaches_the_app_with_one_grant" {
  command = plan

  variables {
    app_settings = {
      frontend = { key_vault_secrets = { EXAMPLE_SESSION_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/example-session" } }
    }
  }

  assert {
    condition = (
      module.frontend.env_secret_refs["EXAMPLE_SESSION_SECRET"] == "app-setting-example-session-secret" &&
      module.frontend.secret_refs["app-setting-example-session-secret"] == {
        kv_secret_id = "https://kv-masterly-test.vault.azure.net/secrets/example-session"
        identity_id  = module.frontend_identity.id
      } &&
      !contains(module.frontend.env_names, "EXAMPLE_SESSION_SECRET")
    )
    error_message = "A key_vault_secrets entry must reach the frontend as a Key Vault reference resolved by the frontend's own identity, never as a plain value."
  }

  assert {
    condition = (
      keys(azurerm_role_assignment.app_settings_secret_reader) == ["frontend|https://kv-masterly-test.vault.azure.net/secrets/example-session"] &&
      azurerm_role_assignment.app_settings_secret_reader["frontend|https://kv-masterly-test.vault.azure.net/secrets/example-session"].scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-test/secrets/example-session" &&
      azurerm_role_assignment.app_settings_secret_reader["frontend|https://kv-masterly-test.vault.azure.net/secrets/example-session"].role_definition_name == "Key Vault Secrets User" &&
      azurerm_role_assignment.app_settings_secret_reader["frontend|https://kv-masterly-test.vault.azure.net/secrets/example-session"].principal_id == module.frontend_identity.principal_id
    )
    error_message = "The frontend's identity alone must get Key Vault Secrets User on that one secret, under the install's vault."
  }

  assert {
    condition     = !contains(keys(module.api.secret_refs), "app-setting-example-session-secret")
    error_message = "A frontend reference must reach no other app."
  }
}

# One secret named by two roles that run as one identity (ca-workers on the apps identity) is
# granted once; the pools each get their own grant.
run "app_settings_shared_secret_granted_once_per_identity" {
  command = plan

  variables {
    enable_workers = false
    worker_pools = {
      core = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    }
    app_settings = {
      api     = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/shared" } }
      workers = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/shared" } }
    }
  }

  assert {
    condition = (
      toset(keys(azurerm_role_assignment.app_settings_secret_reader)) == toset(["apps|https://kv-masterly-test.vault.azure.net/secrets/shared", "pool-core|https://kv-masterly-test.vault.azure.net/secrets/shared"]) &&
      azurerm_role_assignment.app_settings_secret_reader["pool-core|https://kv-masterly-test.vault.azure.net/secrets/shared"].principal_id == module.worker_pool_identity["core"].principal_id &&
      module.worker_pool["core"].secret_refs["app-setting-example-secret"].identity_id == module.worker_pool_identity["core"].id
    )
    error_message = "The apps identity must get one grant for the api's reference, and the pool its own grant, resolving the reference as the pool's identity."
  }
}

# The migrate job takes its role's values and references in its own env and secret blocks, and its
# identity alone is granted read on the referenced secret.
run "app_settings_migrate_reaches_the_job" {
  command = plan

  variables {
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
    enable_redis                   = true
    redis_offering                 = "managed"
    redis_auth                     = "entra"
    enable_service_bus             = true
    servicebus_sku                 = "Standard"
    api_max_replicas               = 2
    postgres_sku_name              = "GP_Standard_D2ds_v5"
    postgres_zone_redundant_ha     = true
    postgres_backup_retention_days = 14
    migrations                     = "job"
    app_settings = {
      migrate = {
        values            = { EXAMPLE_MIGRATE_SETTING = "m" }
        key_vault_secrets = { EXAMPLE_MIGRATE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/example-migrate" }
      }
    }
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  assert {
    condition = (
      contains([for e in nonsensitive(azurerm_container_app_job.migrate[0].template[0].container[0].env) : e.value if e.name == "EXAMPLE_MIGRATE_SETTING"], "m") &&
      contains([for e in nonsensitive(azurerm_container_app_job.migrate[0].template[0].container[0].env) : e.secret_name if e.name == "EXAMPLE_MIGRATE_SECRET"], "app-setting-example-migrate-secret") &&
      contains([for sec in nonsensitive(azurerm_container_app_job.migrate[0].secret) : sec.key_vault_secret_id if sec.name == "app-setting-example-migrate-secret"], "https://kv-masterly-test.vault.azure.net/secrets/example-migrate") &&
      contains([for sec in nonsensitive(azurerm_container_app_job.migrate[0].secret) : sec.identity if sec.name == "app-setting-example-migrate-secret"], module.migrate_identity[0].id)
    )
    error_message = "app_settings.migrate must reach caj-migrate: the value in its env, and the reference as a Key Vault secret resolved by the job's own identity."
  }

  assert {
    condition = (
      keys(azurerm_role_assignment.app_settings_secret_reader) == ["migrate|https://kv-masterly-test.vault.azure.net/secrets/example-migrate"] &&
      azurerm_role_assignment.app_settings_secret_reader["migrate|https://kv-masterly-test.vault.azure.net/secrets/example-migrate"].principal_id == module.migrate_identity[0].principal_id
    )
    error_message = "The migrate job's identity alone must be granted read on the migrate role's secret."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# Threat: a role granted read on a secret outside the install, in a vault the module does not own.
run "app_settings_refuses_another_vault" {
  command = plan

  variables {
    app_settings = { api = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-someone-else.vault.azure.net/secrets/example" } } }
  }

  expect_failures = [azurerm_role_assignment.app_settings_secret_reader]
}

# Threat: a role given another role's credentials, such as the frontend reading the api's database
# URL, through a reference to a secret the module keeps in the vault. The module stores its secrets
# as install-<name>, so that is the name a reference would use.
run "app_settings_refuses_a_module_secret" {
  command = plan

  variables {
    app_settings = { frontend = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/install-database-url" } } }
  }

  expect_failures = [var.app_settings]
}

# Key Vault names are case-insensitive: a case variant names the same secret.
run "app_settings_refuses_a_module_secret_in_any_case" {
  command = plan

  variables {
    app_settings = { frontend = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/Install-Bff-Shared-Secret" } } }
  }

  expect_failures = [var.app_settings]
}

# The application's own sealed secrets, <slug>-<ULID>, are other roles' credentials too.
run "app_settings_refuses_an_application_sealed_secret" {
  command = plan

  variables {
    app_settings = { frontend = { key_vault_secrets = { EXAMPLE_SECRET = "https://kv-masterly-test.vault.azure.net/secrets/source-credential-01JF8Z3Q4R5S6T7V8W9X0Y1Z2A" } } }
  }

  expect_failures = [var.app_settings]
}

# Threat: two references with one secret name, one in the install's vault and one elsewhere. Each is
# its own grant, so the reference into the other vault is held to the precondition too.
run "app_settings_refuses_another_vault_beside_a_same_named_own_secret" {
  command = plan

  variables {
    app_settings = { api = { key_vault_secrets = {
      EXAMPLE_OWN   = "https://kv-masterly-test.vault.azure.net/secrets/token"
      EXAMPLE_OTHER = "https://kv-someone-else.vault.azure.net/secrets/token"
    } } }
  }

  expect_failures = [azurerm_role_assignment.app_settings_secret_reader]
}

# Case variants of one secret are one grant, not two assignments at one scope; a trailing
# underscore in the name leaves no hyphen at the end of the Container App secret's name.
run "app_settings_case_variants_are_one_grant" {
  command = plan

  variables {
    app_settings = { api = { key_vault_secrets = {
      EXAMPLE_TOKEN_ = "https://kv-masterly-test.vault.azure.net/secrets/Example-Token"
      EXAMPLE_COPY   = "https://kv-masterly-test.vault.azure.net/secrets/example-token"
    } } }
  }

  assert {
    condition = (
      keys(azurerm_role_assignment.app_settings_secret_reader) == ["apps|https://kv-masterly-test.vault.azure.net/secrets/example-token"] &&
      endswith(azurerm_role_assignment.app_settings_secret_reader["apps|https://kv-masterly-test.vault.azure.net/secrets/example-token"].scope, "/secrets/example-token") &&
      module.api.env_secret_refs["EXAMPLE_TOKEN_"] == "app-setting-example-token"
    )
    error_message = "Two case variants of one secret must be one grant on the lowercased secret, and EXAMPLE_TOKEN_ must map to app-setting-example-token."
  }
}
