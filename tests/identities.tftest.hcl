# The identities output (outputs-identity.tf): every role identity the module creates, keyed by
# role, each the id, name, principal id and client id of its module.<role>_identity, or null where
# the module creates no such identity.
#
# One of the per-concern plan files (MAS-4478): add a run to the file of the concern it asserts
# on. The worker pools' entry is asserted in worker_pools.tftest.hcl, where the pools plan.
#
# Every plan file starts with the same two parts: the shared azurerm mock data in tests/mocks/install,
# and the same variables block below. Copy both into a new file, and change a value in every plan
# file at once (tests/README.md). A run's own `variables` block overrides the file's.
#
# An identity's id, principal id and client id are computed, so at plan they are unknown and an
# equality asserts nothing; `override_module` pins each identity to known, distinct values.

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
}

override_module {
  target = module.apps_identity
  outputs = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps"
    principal_id = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    client_id    = "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc"
    tenant_id    = "00000000-0000-0000-0000-000000000000"
    name         = "id-masterly-apps"
  }
}

override_module {
  target = module.frontend_identity
  outputs = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend"
    principal_id = "ffffffff-ffff-ffff-ffff-ffffffffffff"
    client_id    = "ffffffff-ffff-ffff-ffff-cccccccccccc"
    tenant_id    = "00000000-0000-0000-0000-000000000000"
    name         = "id-masterly-frontend"
  }
}

override_module {
  target = module.migrate_identity
  outputs = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate"
    principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd"
    client_id    = "dddddddd-dddd-dddd-dddd-cccccccccccc"
    tenant_id    = "00000000-0000-0000-0000-000000000000"
    name         = "id-masterly-migrate"
  }
}

override_module {
  target = module.workers_identity
  outputs = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers"
    principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
    client_id    = "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc"
    tenant_id    = "00000000-0000-0000-0000-000000000000"
    name         = "id-masterly-workers"
  }
}

override_module {
  target = module.serve_identity
  outputs = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"
    principal_id = "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"
    client_id    = "eeeeeeee-eeee-eeee-eeee-cccccccccccc"
    tenant_id    = "00000000-0000-0000-0000-000000000000"
    name         = "id-masterly-serve"
  }
}

override_module {
  target = module.edge_identity
  outputs = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-edge"
    principal_id = "99999999-9999-9999-9999-999999999999"
    client_id    = "99999999-9999-9999-9999-cccccccccccc"
    tenant_id    = "00000000-0000-0000-0000-000000000000"
    name         = "id-masterly-edge"
  }
}

# The default demo install: ca-api's and the frontend's identities, and none of the others.
# migrations is "start", mode is "demo", edge is unset and there are no worker pools.
run "identities_on_the_default_install" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
  }

  assert {
    condition     = toset(keys(output.identities)) == toset(["apps", "frontend", "migrate", "workers", "serve", "edge", "worker_pools"])
    error_message = "identities must be keyed apps, frontend, migrate, workers, serve, edge and worker_pools."
  }

  assert {
    condition = (
      output.identities.apps.id == module.apps_identity.id &&
      output.identities.apps.name == module.apps_identity.name &&
      output.identities.apps.principal_id == module.apps_identity.principal_id &&
      output.identities.apps.client_id == module.apps_identity.client_id &&
      output.identities.apps.principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      output.identities.apps.principal_id == output.apps_identity_principal_id &&
      output.identities.apps.client_id == output.apps_identity_client_id
    )
    error_message = "identities.apps must be module.apps_identity's id, name, principal id and client id."
  }

  assert {
    condition = (
      output.identities.frontend.id == module.frontend_identity.id &&
      output.identities.frontend.name == module.frontend_identity.name &&
      output.identities.frontend.principal_id == module.frontend_identity.principal_id &&
      output.identities.frontend.client_id == module.frontend_identity.client_id &&
      output.identities.frontend.principal_id == "ffffffff-ffff-ffff-ffff-ffffffffffff" &&
      output.identities.frontend.principal_id == output.frontend_identity_principal_id
    )
    error_message = "identities.frontend must be module.frontend_identity's id, name, principal id and client id."
  }

  assert {
    condition = (
      var.mode != "production" && length(module.serve_identity) == 0 && output.identities.serve == null &&
      length(module.migrate_identity) == 0 && output.identities.migrate == null &&
      var.edge == null && length(module.edge_identity) == 0 && output.identities.edge == null &&
      length(module.workers_identity) == 0 && output.identities.workers == null &&
      length(output.identities.worker_pools) == 0
    )
    error_message = "Without migrations = \"job\", mode = \"production\", edge and worker_pools, identities.migrate, serve, edge and workers must be null and identities.worker_pools empty."
  }

  assert {
    condition     = !issensitive(output.identities)
    error_message = "identities carries identifiers only: it must not be sensitive."
  }
}

# Production with the migrate job on the starter server: the migrate job, ca-workers and ca-serve
# run as their own identities, and each is published. edge is still unset.
run "identities_in_production_with_the_migrate_job" {
  command = plan

  variables {
    ingress_allowed_cidrs          = ["203.0.113.7/32"]
    acr_id                         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-shared/providers/Microsoft.ContainerRegistry/registries/masterly"
    migrations                     = "job"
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
    enable_workers                 = true
    api_max_replicas               = 2
    postgres_sku_name              = "GP_Standard_D2ds_v5"
    postgres_zone_redundant_ha     = true
    postgres_backup_retention_days = 14
    database_auth                  = "password"
  }

  assert {
    condition = (
      length(module.migrate_identity) == 1 &&
      output.identities.migrate.id == module.migrate_identity[0].id &&
      output.identities.migrate.name == module.migrate_identity[0].name &&
      output.identities.migrate.principal_id == module.migrate_identity[0].principal_id &&
      output.identities.migrate.client_id == module.migrate_identity[0].client_id &&
      output.identities.migrate.principal_id == "dddddddd-dddd-dddd-dddd-dddddddddddd" &&
      output.identities.migrate.principal_id == output.migrate_identity_principal_id
    )
    error_message = "With migrations = \"job\", identities.migrate must be module.migrate_identity's id, name, principal id and client id."
  }

  assert {
    condition = (
      length(module.workers_identity) == 1 &&
      output.identities.workers.id == module.workers_identity[0].id &&
      output.identities.workers.name == module.workers_identity[0].name &&
      output.identities.workers.principal_id == module.workers_identity[0].principal_id &&
      output.identities.workers.client_id == module.workers_identity[0].client_id &&
      output.identities.workers.principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      output.identities.workers.principal_id == output.workers_identity_principal_id
    )
    error_message = "Where ca-workers has its own identity, identities.workers must be module.workers_identity's id, name, principal id and client id."
  }

  assert {
    condition = (
      length(module.serve_identity) == 1 &&
      output.identities.serve.id == module.serve_identity[0].id &&
      output.identities.serve.name == module.serve_identity[0].name &&
      output.identities.serve.principal_id == module.serve_identity[0].principal_id &&
      output.identities.serve.client_id == module.serve_identity[0].client_id &&
      output.identities.serve.principal_id == "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee" &&
      output.identities.serve.principal_id == output.serve_identity_principal_id &&
      output.identities.serve.client_id == output.serve_identity_client_id
    )
    error_message = "With mode = \"production\", identities.serve must be module.serve_identity's id, name, principal id and client id."
  }

  assert {
    condition = (
      output.identities.apps.principal_id == module.apps_identity.principal_id &&
      output.identities.frontend.principal_id == module.frontend_identity.principal_id &&
      output.identities.edge == null &&
      length(output.identities.worker_pools) == 0
    )
    error_message = "Without edge and worker_pools, identities.edge must be null and identities.worker_pools empty, beside apps and frontend."
  }

  assert {
    condition     = !issensitive(output.identities)
    error_message = "identities carries identifiers only: it must not be sensitive."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# edge set: ca-edge's identity is published. Still demo, migrations "start", so migrate and serve
# stay null.
run "identities_with_edge" {
  command = plan

  variables {
    edge                  = {}
    ingress_allowed_cidrs = ["203.0.113.7/32"]
  }

  assert {
    condition = (
      length(module.edge_identity) == 1 &&
      output.identities.edge.id == module.edge_identity[0].id &&
      output.identities.edge.name == module.edge_identity[0].name &&
      output.identities.edge.principal_id == module.edge_identity[0].principal_id &&
      output.identities.edge.client_id == module.edge_identity[0].client_id &&
      output.identities.edge.principal_id == "99999999-9999-9999-9999-999999999999" &&
      output.identities.edge.principal_id == output.edge_identity_principal_id
    )
    error_message = "With edge set, identities.edge must be module.edge_identity's id, name, principal id and client id."
  }

  assert {
    condition     = output.identities.migrate == null && output.identities.serve == null
    error_message = "In demo with migrations = \"start\", identities.migrate and identities.serve must be null."
  }
}
