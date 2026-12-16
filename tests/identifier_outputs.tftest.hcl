# The identifier outputs a root builds on (MAS-6408): key_vault_id, virtual_network_id and
# identities. Each must equal the resource or module it names, be null where the module creates no
# such thing, and carry identifiers only: no output here is sensitive, and none reads a secret.
#
# Mock providers, no cloud access. The identities come from override_module, which makes their
# outputs known at plan; the vault's and the VNet's ids are computed by the mock provider, so the
# run that reads them applies those two resources alone, with fixed ids (nothing reaches Azure).
# That applying run is last in the file (tests/README.md). The injected network's VNet id is
# asserted in network.tftest.hcl, beside the derivation it reads.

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

# A distinct id, name, principal and client id for each identity, so an output wired to the wrong
# identity fails. The worker pools' identities are not overridden: their names are known at plan and
# differ per pool, so a pool wired to another pool's identity fails on its name.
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

override_module {
  target  = module.serve_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
}

override_module {
  target  = module.edge_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-edge", principal_id = "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee", client_id = "eeeeeeee-eeee-eeee-eeee-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-edge" }
}

# The ACS resources' IDs are parsed by the provider; the role assignment needs only the scope.
override_module {
  target  = module.acs_email
  outputs = { communication_service_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly", endpoint = "https://acs-masterly.europe.communication.azure.com", sender_address = "DoNotReply@example.azurecomm.net" }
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
}

# Every role identity present: production with the migrate job, ca-workers and ca-edge.
run "identities_names_every_role_identity" {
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
    enable_key_vault               = true
    enable_redis                   = true
    redis_offering                 = "managed"
    redis_auth                     = "entra"
    enable_workers                 = true
    enable_service_bus             = true
    servicebus_sku                 = "Standard"
    api_max_replicas               = 2
    postgres_sku_name              = "GP_Standard_D2ds_v5"
    postgres_zone_redundant_ha     = true
    postgres_backup_retention_days = 14
    migrations                     = "job"
    edge                           = {}
  }

  assert {
    condition = (
      keys(output.identities) == ["apps", "edge", "frontend", "migrate", "serve", "worker_pools", "workers"] &&
      output.identities.apps == { id = module.apps_identity.id, name = module.apps_identity.name, principal_id = module.apps_identity.principal_id, client_id = module.apps_identity.client_id } &&
      output.identities.frontend == { id = module.frontend_identity.id, name = module.frontend_identity.name, principal_id = module.frontend_identity.principal_id, client_id = module.frontend_identity.client_id } &&
      output.identities.migrate == { id = module.migrate_identity[0].id, name = module.migrate_identity[0].name, principal_id = module.migrate_identity[0].principal_id, client_id = module.migrate_identity[0].client_id } &&
      output.identities.workers == { id = module.workers_identity[0].id, name = module.workers_identity[0].name, principal_id = module.workers_identity[0].principal_id, client_id = module.workers_identity[0].client_id } &&
      output.identities.serve == { id = module.serve_identity[0].id, name = module.serve_identity[0].name, principal_id = module.serve_identity[0].principal_id, client_id = module.serve_identity[0].client_id } &&
      output.identities.edge == { id = module.edge_identity[0].id, name = module.edge_identity[0].name, principal_id = module.edge_identity[0].principal_id, client_id = module.edge_identity[0].client_id } &&
      length(output.identities.worker_pools) == 0
    )
    error_message = "identities must hold apps, frontend, migrate, workers, serve and edge, each equal to its own identity module's id, name, principal_id and client_id, and an empty worker_pools without pools."
  }

  # Each role's identity is its own: no two roles share an id.
  assert {
    condition     = length(distinct([for k, v in output.identities : v.id if k != "worker_pools"])) == 6
    error_message = "Each role in identities must name a different identity."
  }

  # The existing outputs are unchanged beside it.
  assert {
    condition = (
      output.apps_identity_principal_id == output.identities.apps.principal_id &&
      output.apps_identity_client_id == output.identities.apps.client_id &&
      output.serve_identity_client_id == output.identities.serve.client_id &&
      output.edge_identity_principal_id == output.identities.edge.principal_id
    )
    error_message = "The existing *_identity_principal_id and *_identity_client_id outputs must agree with identities."
  }

  # Threat: an identifier output carrying, or marked as carrying, a secret. key_vault_id and
  # virtual_network_id are checked in the applying run below, where their values are known.
  assert {
    condition     = !issensitive(output.identities)
    error_message = "identities carries identifiers only and must not be sensitive."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# The roles the install does not run have a null identity, and worker_pools one entry per pool.
run "identities_null_where_the_module_creates_none" {
  command = plan

  variables {
    mode             = "demo"
    migrations       = "start"
    enable_key_vault = true
    enable_workers   = false
    worker_pools = {
      core        = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
      integration = { min_replicas = 1, max_replicas = 2, cpu = 1, memory = "2Gi" }
    }
  }

  assert {
    condition = (
      output.identities.migrate == null &&
      output.identities.serve == null &&
      output.identities.edge == null &&
      output.identities.workers == null &&
      output.identities.apps != null &&
      output.identities.frontend != null
    )
    error_message = "In demo without the migrate job, ca-workers and edge, identities.migrate, .workers, .serve and .edge must be null, and .apps and .frontend set."
  }

  assert {
    condition = (
      keys(output.identities.worker_pools) == ["core", "integration"] &&
      output.identities.worker_pools.core.name == "id-masterly-workers-core" &&
      output.identities.worker_pools.integration.name == "id-masterly-workers-integration"
    )
    error_message = "identities.worker_pools must have one entry per pool, keyed by pool name, each that pool's own identity."
  }
}

# The workers identity exists for the migrate job's database role while ca-workers does not run:
# identities.workers is null, since no grant to it would reach ca-workers.
run "identities_workers_null_where_ca_workers_does_not_run_as_it" {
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
    enable_key_vault               = true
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
    enable_workers                 = false
    database_auth                  = "password"
    worker_pools = {
      core = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    }
  }

  assert {
    condition     = length(module.workers_identity) == 1 && output.identities.workers == null
    error_message = "With id-<prefix>-workers created for the migrate job alone, identities.workers must be null: ca-workers does not run as it."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# ca-workers on its own identity: identities.workers is that identity, the one ca-workers runs as.
run "identities_workers_is_what_ca_workers_runs_as" {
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
    enable_key_vault               = true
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
    enable_workers                 = true
  }

  assert {
    condition = (
      output.identities.workers == { id = module.workers_identity[0].id, name = module.workers_identity[0].name, principal_id = module.workers_identity[0].principal_id, client_id = module.workers_identity[0].client_id } &&
      contains(module.workers[0].user_assigned_identity_ids, output.identities.workers.id) &&
      !contains(module.workers[0].user_assigned_identity_ids, module.apps_identity.id)
    )
    error_message = "identities.workers must be the identity ca-workers runs as."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

run "key_vault_id_null_without_the_vault" {
  command = plan

  variables {
    mode             = "demo"
    enable_key_vault = false
    enable_workers   = false
  }

  assert {
    condition     = output.key_vault_id == null && output.key_vault_uri == null
    error_message = "Without enable_key_vault, key_vault_id must be null, as key_vault_uri is."
  }
}

# The vault and the VNet applied alone, with fixed ids (mock state; nothing reaches Azure), so the
# outputs that read them are known.
run "key_vault_id_and_virtual_network_id_name_the_resources" {
  command = apply

  variables {
    mode             = "demo"
    enable_key_vault = true
    enable_workers   = true
  }

  plan_options {
    target = [azurerm_key_vault.this, azurerm_virtual_network.this]
  }

  # Applying the vault applies the data resource group it sits in. Its id must have the real form:
  # the teardown's destroy plan reads it as the scope of the vault's role definitions, which the
  # provider refuses unless it starts with /subscriptions/.
  override_resource {
    target = azurerm_resource_group.data
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data" }
  }

  override_resource {
    target = azurerm_key_vault.this
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-test" }
  }

  override_resource {
    target = azurerm_virtual_network.this
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-network/providers/Microsoft.Network/virtualNetworks/vnet-masterly" }
  }

  assert {
    condition     = output.key_vault_id == azurerm_key_vault.this[0].id && output.key_vault_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-test"
    error_message = "key_vault_id must be the install's main Key Vault's resource id."
  }

  assert {
    condition     = output.virtual_network_id == azurerm_virtual_network.this[0].id && output.virtual_network_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-network/providers/Microsoft.Network/virtualNetworks/vnet-masterly"
    error_message = "virtual_network_id must be the id of the VNet the module creates."
  }

  # Threat: an identifier output carrying, or marked as carrying, a secret.
  assert {
    condition     = !issensitive(output.key_vault_id) && !issensitive(output.virtual_network_id)
    error_message = "key_vault_id and virtual_network_id carry identifiers only and must not be sensitive."
  }
}
