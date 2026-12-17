# The Organization binding (organization-binding.tf, MAS-6409): org_id names the install's one
# Organization, or is null on an install that takes the Organization from each request, where every
# backend role that runs must be given MASTERLY_ORG_BINDING = "request" through app_settings.
#
# Mock providers, no cloud access; every run is a plan.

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

# --- org_id set: the install's one Organization, as before ------------------------------------

run "org_id_set_plans_as_before" {
  command = plan

  assert {
    condition     = module.api.env_value_sha256["MASTERLY_ORG_ID"] == sha256("org_test") && module.workers[0].env_value_sha256["MASTERLY_ORG_ID"] == sha256("org_test")
    error_message = "With org_id set, ca-api and ca-workers must carry it as MASTERLY_ORG_ID."
  }

  assert {
    condition     = azurerm_resource_group.aca.tags["org-id"] == "org_test" && output.org_id == "org_test"
    error_message = "With org_id set, resources must carry the org-id tag and the org_id output must be it."
  }

  assert {
    condition     = !contains(module.api.env_names, "MASTERLY_ORG_BINDING")
    error_message = "The module itself must never set the binding: it comes only through app_settings."
  }
}

run "org_id_set_refuses_the_per_request_binding" {
  command = plan

  variables {
    app_settings = { api = { values = { MASTERLY_ORG_BINDING = "request" } } }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_set_refuses_the_per_request_binding_in_another_case" {
  command = plan

  variables {
    app_settings = { workers = { values = { masterly_org_binding = "request" } } }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_set_accepts_the_install_binding" {
  command = plan

  variables {
    app_settings = { api = { values = { MASTERLY_ORG_BINDING = "install" } } }
  }

  assert {
    condition     = module.api.env_value_sha256["MASTERLY_ORG_BINDING"] == sha256("install") && module.api.env_value_sha256["MASTERLY_ORG_ID"] == sha256("org_test")
    error_message = "With org_id set, the install binding (the application's default) must pass through beside MASTERLY_ORG_ID."
  }
}

run "org_id_must_still_be_well_formed" {
  command = plan

  variables {
    org_id = "Org Test"
  }

  expect_failures = [var.org_id]
}

# --- org_id = null: the Organization comes from each request -------------------------------------

run "org_id_null_with_the_binding_on_every_running_role_plans" {
  command = plan

  variables {
    org_id = null
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  assert {
    condition     = !contains(module.api.env_names, "MASTERLY_ORG_ID") && !contains(module.workers[0].env_names, "MASTERLY_ORG_ID")
    error_message = "With org_id = null, no app may carry MASTERLY_ORG_ID."
  }

  assert {
    condition     = module.api.env_value_sha256["MASTERLY_ORG_BINDING"] == sha256("request") && module.workers[0].env_value_sha256["MASTERLY_ORG_BINDING"] == sha256("request")
    error_message = "The per-request binding must reach ca-api and ca-workers as given."
  }

  assert {
    condition     = !contains(keys(azurerm_resource_group.aca.tags), "org-id") && azurerm_resource_group.aca.tags["install-id"] == "test" && output.org_id == null
    error_message = "With org_id = null, no resource may carry an org-id tag, the install-id tag stays, and the org_id output is null."
  }
}

run "org_id_null_without_the_binding_is_refused" {
  command = plan

  variables {
    org_id = null
  }

  expect_failures = [azurerm_resource_group.aca]
}

# Threat: ca-workers starts with neither an Organization nor the binding.
run "org_id_null_with_the_binding_on_api_alone_is_refused" {
  command = plan

  variables {
    org_id       = null
    app_settings = { api = { values = { MASTERLY_ORG_BINDING = "request" } } }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_null_with_the_install_binding_is_refused" {
  command = plan

  variables {
    org_id = null
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "install" } }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

# The application compares the value exactly, so the plan does too.
run "org_id_null_with_the_value_in_another_case_is_refused" {
  command = plan

  variables {
    org_id = null
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "Request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_null_with_the_binding_twice_in_one_role_is_refused" {
  command = plan

  variables {
    org_id = null
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request", masterly_org_binding = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_null_binding_in_another_case_counts" {
  command = plan

  variables {
    org_id = null
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { masterly_org_binding = "request" } }
    }
  }
}

run "org_id_null_needs_no_binding_on_a_role_that_does_not_run" {
  command = plan

  variables {
    org_id           = null
    enable_workers   = false
    enable_key_vault = false
    app_settings     = { api = { values = { MASTERLY_ORG_BINDING = "request" } } }
  }

  assert {
    condition     = length(module.workers) == 0 && !contains(module.api.env_names, "MASTERLY_ORG_ID")
    error_message = "Without ca-workers, the binding on ca-api alone must plan."
  }
}

run "org_id_null_needs_the_binding_on_worker_pools" {
  command = plan

  variables {
    org_id         = null
    enable_workers = false
    database_auth  = "password"
    worker_pools   = { core = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" } }
    app_settings   = { api = { values = { MASTERLY_ORG_BINDING = "request" } } }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "the_binding_is_refused_as_a_key_vault_reference" {
  command = plan

  variables {
    org_id = null
    app_settings = {
      api     = { key_vault_secrets = { MASTERLY_ORG_BINDING = "https://kv-masterly-test.vault.azure.net/secrets/org-binding" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  expect_failures = [var.app_settings]
}

# Threat: the bootstrap owner or break-glass acting across every Organization on the install.
run "org_id_null_refuses_the_initial_owner" {
  command = plan

  variables {
    org_id              = null
    initial_owner_email = "owner@example.com"
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_null_refuses_break_glass" {
  command = plan

  variables {
    org_id                 = null
    breakglass_owner_email = "owner@example.com"
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_null_refuses_the_break_glass_hash" {
  command = plan

  variables {
    org_id                 = null
    breakglass_secret_hash = "$argon2id$v=19$m=65536,t=3,p=4$c2FsdHNhbHQ$aGFzaGhhc2hoYXNoaGFzaA"
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

run "org_id_null_refuses_org_name" {
  command = plan

  variables {
    org_id   = null
    org_name = "Acme"
    app_settings = {
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

# --- Production, with the migrate job ------------------------------------------------------------

run "production_org_id_null_needs_the_binding_on_the_migrate_job" {
  command = plan

  variables {
    org_id                         = null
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
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  expect_failures = [azurerm_resource_group.aca, check.builtin_auth_opted_out_in_production]
}

run "production_org_id_null_with_the_binding_everywhere_plans_without_an_initial_owner" {
  command = plan

  variables {
    org_id                         = null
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
      api     = { values = { MASTERLY_ORG_BINDING = "request" } }
      workers = { values = { MASTERLY_ORG_BINDING = "request" } }
      migrate = { values = { MASTERLY_ORG_BINDING = "request" } }
    }
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  assert {
    condition = (
      length([for e in azurerm_container_app_job.migrate[0].template[0].container[0].env : e if e.name == "MASTERLY_ORG_ID"]) == 0 &&
      contains([for e in nonsensitive(azurerm_container_app_job.migrate[0].template[0].container[0].env) : e.value if e.name == "MASTERLY_ORG_BINDING"], "request")
    )
    error_message = "With org_id = null, caj-migrate must carry the binding and no MASTERLY_ORG_ID."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

run "production_org_id_set_still_needs_an_initial_owner" {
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
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  expect_failures = [var.mode]
}
