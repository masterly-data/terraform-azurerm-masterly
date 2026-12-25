# ca-serve's own identity (identity.tf serve_identity, ADR 0120 §6): id-<prefix>-serve, with
# mode = "production" only, holding AcrPull on acr_id where the module grants its own identities
# pull, and nothing else in identity mode. ca-serve (main.tf module "serve") is the only app that runs as it, and
# exists only with mode = "production" and a known serve image; none of ca-api, ca-frontend,
# ca-workers or ca-edge attaches it: each one's identity list is pinned to a literal, so a change
# that adds the serve identity to an app has to change this file.
#
# ca-serve itself, from the "ca-serve" section below: absent without a serve image and in demo,
# never public, running as the serve identity, carrying its client id and ca-api's L1 trust, and in
# the token mode reading registry-password alone (owner's decision, option A, 2026-11-30) through
# kv_secrets_user_serve. With migrations = "job" on the starter server (this file's default) it also
# carries its two Postgres DSNs, read (masterly_serve) and audit (masterly_serve_audit), each read
# through a grant on that one secret, and on "entra" attaches id-<prefix>-serve-audit for the audit
# pool; on BYO-DB and with migrations = "start" it carries no database setting, as before. The runs
# above that section set no serve image, so they plan no ca-serve.
#
# Applies (mock state; nothing reaches Azure), as tests/workers_identity.tftest.hcl does, so the
# grants' principals and the apps' identity lists are known. Every identity is overridden with a
# distinct principal, so a grant on the wrong one fails. The serve identity is overridden in each run
# that needs its ids, not in the file, so the naming run below sees the module's own name; the serve
# audit identity in the file, and its name is read from the source.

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
  target  = module.migrate_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
}

override_module {
  target  = module.workers_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers", principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", client_id = "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers" }
}

override_module {
  target  = module.edge_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-edge", principal_id = "99999999-9999-9999-9999-999999999999", client_id = "99999999-9999-9999-9999-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-edge" }
}

override_module {
  target  = module.serve_audit_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve-audit", principal_id = "5a5a5a5a-5a5a-5a5a-5a5a-5a5a5a5a5a5a", client_id = "5a5a5a5a-5a5a-5a5a-5a5a-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve-audit" }
}

# The ACS resources' IDs are parsed by the provider; the role assignment needs only the scope.
override_module {
  target  = module.acs_email
  outputs = { communication_service_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly", endpoint = "https://acs-masterly.europe.communication.azure.com", sender_address = "DoNotReply@example.azurecomm.net" }
}

variables {
  location   = "swedencentral"
  org_id     = "org_test"
  install_id = "test"
  # ca-serve with migrations = "job" on the starter server needs api v0.146.0 or later, the release
  # whose migrate job creates ca-serve's roles (identity.tf, api_image_floors).
  api_image      = "masterly.azurecr.io/release/api:v0.146.0"
  frontend_image = "masterly.azurecr.io/release/frontend:v0.0.0"
  acr_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-shared/providers/Microsoft.ContainerRegistry/registries/masterly"

  key_vault_deployer_ip_rules = ["203.0.113.7"]

  alert_email = "ops@example.com"

  # Authentication is not under test here; production records the choice and expects its warning.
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
  database_auth                  = "entra"
  enable_workers                 = true
  enable_service_bus             = true
  servicebus_sku                 = "Standard"
  email_acs_enabled              = true
  api_max_replicas               = 2
  postgres_sku_name              = "GP_Standard_D2ds_v5"
  postgres_zone_redundant_ha     = true
  postgres_backup_retention_days = 14
  migrations                     = "job"
  ingress_allowed_cidrs          = ["203.0.113.7/32"]
}

# --- The identity, by mode ---------------------------------------------------------------------

# Not overridden here: the name is the module's own. Renaming a user-assigned identity replaces it.
run "serve_identity_is_id_prefix_serve_in_production" {
  command = apply

  assert {
    condition = (
      length(module.serve_identity) == 1 &&
      module.serve_identity[0].name == "id-masterly-serve"
    )
    error_message = "With mode = \"production\" the module must create one identity for ca-serve, named id-<prefix>-serve."
  }

  # The submodule has no resource group output, so its input is read from the source.
  assert {
    condition     = strcontains(regex("(?s)module \"serve_identity\" \\{.*?\\n\\}", file("${path.module}/identity.tf")), "resource_group_name = azurerm_resource_group.aca.name")
    error_message = "id-<prefix>-serve must be created in the aca resource group, beside the other role identities."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

run "serve_identity_is_absent_in_demo" {
  command = apply

  # "start" on the file's "entra": ca-workers signs in as the role ca-api creates at start, which
  # needs api v0.147.0 or later (identity.tf, api_image_floor).
  variables {
    mode       = "demo"
    migrations = "start"
    api_image  = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = (
      length(module.serve_identity) == 0 &&
      length(azurerm_role_assignment.acr_pull_serve) == 0 &&
      output.serve_identity_principal_id == null &&
      output.serve_identity_client_id == null
    )
    error_message = "With mode = \"demo\" there must be no serve identity, no AcrPull grant for it, and both serve identity outputs null, even with acr_id set."
  }

  # The grant would be there if the identity were: the module grants its own identities pull.
  assert {
    condition     = length(azurerm_role_assignment.acr_pull) == 1
    error_message = "This run must be one where the module grants its own identities pull, or the absence above proves nothing."
  }
}

# --- The grant, by registry mode ---------------------------------------------------------------

# An identity mode, acr_id set, no registry_identity_id: one AcrPull grant on acr_id, to the serve
# principal, and no other role anywhere. The edge runs from a mirror on the install's registry, so
# acr_pull_edge is another AcrPull on the same scope for the serve principal not to be confused with.
run "serve_identity_holds_acr_pull_alone_and_no_app_attaches_it" {
  command = apply

  variables {
    edge = { image = "masterly.azurecr.io/mirror/envoy:v1.40.2@sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      length(module.serve_identity) == 1 &&
      length(azurerm_role_assignment.acr_pull_serve) == 1 &&
      azurerm_role_assignment.acr_pull_serve[0].scope == var.acr_id &&
      azurerm_role_assignment.acr_pull_serve[0].role_definition_name == "AcrPull" &&
      azurerm_role_assignment.acr_pull_serve[0].principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
    )
    error_message = "With an identity mode, acr_id set and registry_identity_id null, id-<prefix>-serve must hold one AcrPull grant on acr_id."
  }

  assert {
    condition = (
      output.serve_identity_principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e" &&
      output.serve_identity_client_id == "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc"
    )
    error_message = "serve_identity_principal_id and serve_identity_client_id must be the serve identity's ids in production."
  }

  # Threat, another role gains the serve identity: each app attaches exactly what it attached
  # before this identity existed, and none attaches id-<prefix>-serve.
  assert {
    condition = (
      tolist(module.api.user_assigned_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps"]) &&
      tolist(module.frontend.user_assigned_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend"]) &&
      tolist(module.workers[0].user_assigned_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers"]) &&
      length(azurerm_container_app.edge) == 1 &&
      toset(azurerm_container_app.edge[0].identity[0].identity_ids) == toset(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-edge"]) &&
      toset(azurerm_container_app_job.migrate[0].identity[0].identity_ids) == toset(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate"])
    )
    error_message = "ca-api, ca-frontend, ca-workers, ca-edge and caj-migrate must each attach their own identity alone."
  }

  assert {
    condition = alltrue([
      for ids in [
        module.api.user_assigned_identity_ids,
        module.frontend.user_assigned_identity_ids,
        module.workers[0].user_assigned_identity_ids,
        tolist(azurerm_container_app.edge[0].identity[0].identity_ids),
        tolist(azurerm_container_app_job.migrate[0].identity[0].identity_ids),
      ] : !contains(ids, "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve")
    ])
    error_message = "No app or job but ca-serve may attach id-<prefix>-serve, and this run, with no serve image, plans no ca-serve."
  }

  # The list below names every azurerm_role_assignment in the module, so a new one must be added.
  assert {
    condition     = length(regexall("resource \"azurerm_role_assignment\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 44
    error_message = "A role assignment was added or removed: name it in this file's grant list."
  }

  # Threat, the serve identity gains more than AcrPull: no role assignment but acr_pull_serve, no
  # Redis access policy and no Postgres administrator names its principal.
  assert {
    condition = (
      tolist([
        for ra in concat(
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
          azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password, azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password, values(azurerm_role_assignment.kv_secrets_user_serve_database),
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader), azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : ra.id if ra.principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
      ]) == tolist([azurerm_role_assignment.acr_pull_serve[0].id]) &&
      length([
        for a in concat(
          azurerm_managed_redis_access_policy_assignment.apps, azurerm_managed_redis_access_policy_assignment.workers,
          azurerm_redis_cache_access_policy_assignment.apps, azurerm_redis_cache_access_policy_assignment.workers,
          azurerm_postgresql_flexible_server_active_directory_administrator.apps, azurerm_postgresql_flexible_server_active_directory_administrator.migrate,
        ) : a if a.object_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
      ]) == 0
    )
    error_message = "id-<prefix>-serve must hold AcrPull through acr_pull_serve and nothing else: no other role assignment, Redis access policy or Postgres administrator."
  }

  # The edge's pull is on the same scope, so the comparison above tells two AcrPull grants apart.
  assert {
    condition     = length(azurerm_role_assignment.acr_pull_edge) == 1 && azurerm_role_assignment.acr_pull_edge[0].scope == var.acr_id
    error_message = "This run must give the edge its own AcrPull on acr_id, or the serve principal's comparison is weaker than it reads."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# The other identity mode: the customer's own registry, granted through its acr_id.
run "serve_identity_holds_acr_pull_in_the_customer_registry_mode" {
  command = apply

  variables {
    api_image                = null
    frontend_image           = null
    registry_location        = "acme.azurecr.io"
    registry_credential_mode = "customer_registry"
    acr_id                   = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-acme/providers/Microsoft.ContainerRegistry/registries/acme"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      output.image_references.registry_credential_mode == "customer_registry" &&
      length(azurerm_role_assignment.acr_pull_serve) == 1 &&
      azurerm_role_assignment.acr_pull_serve[0].scope == var.acr_id &&
      azurerm_role_assignment.acr_pull_serve[0].role_definition_name == "AcrPull" &&
      azurerm_role_assignment.acr_pull_serve[0].principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
    )
    error_message = "In the customer_registry mode, with acr_id set and registry_identity_id null, id-<prefix>-serve must hold one AcrPull grant on the customer's acr_id."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# The caller's pull identity: every app pulls as it, and the module grants pull to none of its own.
run "serve_identity_gets_no_acr_pull_with_registry_identity_id" {
  command = apply

  variables {
    registry_identity_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-pull/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-pull"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      length(module.serve_identity) == 1 &&
      length(azurerm_role_assignment.acr_pull_serve) == 0 &&
      length(azurerm_role_assignment.acr_pull) == 0 &&
      output.serve_identity_principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
    )
    error_message = "With registry_identity_id set the serve identity must exist and hold no AcrPull: the caller grants pull to its own identity."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# The token mode pulls with its credential, so no identity is granted pull.
run "serve_identity_gets_no_acr_pull_in_the_token_mode" {
  command = apply

  variables {
    registry_credential_mode = "token"
    registry_token = {
      username = "00000000-0000-0000-0000-000000000000"
      password = "sp-client-secret"
    }
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      output.image_references.registry_credential_mode == "token" &&
      length(module.serve_identity) == 1 &&
      length(azurerm_role_assignment.acr_pull_serve) == 0 &&
      length(azurerm_role_assignment.acr_pull) == 0
    )
    error_message = "In the token mode the serve identity must hold no AcrPull."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# acr_id null: the customer grants pull out of band, to serve_identity_principal_id among the rest.
run "serve_identity_gets_no_acr_pull_without_acr_id" {
  command = apply

  variables {
    acr_id                   = null
    registry_credential_mode = "managed_identity"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      length(module.serve_identity) == 1 &&
      length(azurerm_role_assignment.acr_pull_serve) == 0 &&
      output.serve_identity_principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e" &&
      output.serve_identity_client_id == "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc"
    )
    error_message = "With acr_id null the serve identity must hold no AcrPull, and its principal must be in serve_identity_principal_id for the out-of-band grant."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- ca-serve ----------------------------------------------------------------------------------

# No serve_image and no images.serve in the release (MANIFEST.json names none): no ca-serve and no
# grant for it, and ca-api, ca-frontend and ca-edge plan what they planned before ca-serve existed.
run "serve_app_is_absent_without_a_serve_image" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    edge = { image = "masterly.azurecr.io/mirror/envoy:v1.40.2@sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }

  # Its own client id, so the env check below would see it in another app's env.
  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      length(module.serve) == 0 &&
      length(azurerm_role_assignment.kv_secrets_user_serve) == 0 &&
      local.serve_image == null &&
      !local.serve_app &&
      length(local.serve_env) == 0 &&
      length(local.serve_vault_secret_refs) == 0
    )
    error_message = "With no serve_image and no images.serve in the release, there must be no ca-serve and no kv_secrets_user_serve."
  }

  # Threat, serve roles without ca-serve: none of ca-serve's Postgres wiring exists, and the api
  # image floor is not the serve roles'.
  assert {
    condition = (
      !local.migrate_serve_roles &&
      local.migrate_app_roles &&
      !anytrue([for k in keys(local.migrate_env) : startswith(k, "MASTERLY_MIGRATE_SERVE")]) &&
      !anytrue([for e in azurerm_container_app_job.migrate[0].template[0].container[0].env : startswith(e.name, "MASTERLY_MIGRATE_SERVE")]) &&
      length(module.serve_audit_identity) + length(random_password.migrate_serve_role) + length(random_password.migrate_serve_audit_role) +
      length(azurerm_key_vault_secret.migrate_serve_role_password) + length(azurerm_key_vault_secret.migrate_serve_audit_role_password) +
      length(azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password) + length(azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password) +
      length(azurerm_role_assignment.kv_secrets_user_serve_database) + length(module.postgres_connection_urls_serve) + length(module.postgres_connection_urls_serve_audit) == 0 &&
      !anytrue([for name in keys(azurerm_key_vault_secret.install) : startswith(name, "serve-")]) &&
      local.api_image_floor != "0.146.0"
    )
    error_message = "With no serve image there must be no MASTERLY_MIGRATE_SERVE_* key, serve role password, vault secret, grant or DSN secret, no id-<prefix>-serve-audit, and no serve roles floor."
  }

  # Each app's env is the local main planned before ca-serve existed, and the edge still routes
  # serve traffic to ca-api: ca-serve moves nothing until MAS-5680.
  assert {
    condition = (
      module.api.env_value_sha256 == tomap({ for k, v in local.api_env : k => sha256(v) }) &&
      module.frontend.env_value_sha256 == tomap({ for k, v in local.frontend_env : k => sha256(v) }) &&
      length(azurerm_container_app.edge) == 1 &&
      length(azurerm_container_app.edge[0].template[0].container[0].env) == 0 &&
      local.edge_serve_cluster == "ca-api" &&
      !anytrue([for d in concat(values(module.api.env_value_sha256), values(module.frontend.env_value_sha256)) : d == sha256("5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc")])
    )
    error_message = "Without ca-serve, ca-api's and ca-frontend's env must be their own locals, ca-edge must carry no env, and the edge's serve cluster must stay ca-api."
  }
}

# The token mode with no serve image: no ca-serve, so no read of registry-password for its identity.
run "serve_app_is_absent_in_the_token_mode_without_a_serve_image" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    registry_credential_mode = "token"
    registry_token = {
      username = "00000000-0000-0000-0000-000000000000"
      password = "sp-client-secret"
    }
  }

  assert {
    condition = (
      length(module.serve) == 0 &&
      length(azurerm_role_assignment.kv_secrets_user_serve) == 0 &&
      length(local.serve_vault_secret_refs) == 0
    )
    error_message = "In the token mode with no serve image, there must be no ca-serve and no kv_secrets_user_serve."
  }
}

# serve_image must name a serve repository: an api image there would run the api as ca-serve.
run "serve_image_refuses_a_reference_that_is_not_a_serve_image" {
  command = plan

  variables {
    serve_image = "masterly.azurecr.io/release/api:v0.138.0"
  }

  expect_failures = [var.serve_image, check.builtin_auth_opted_out_in_production]
}

# A serve image in demo: no serve identity, so no ca-serve.
run "serve_app_is_absent_in_demo" {
  command = apply

  # The api image at the floor of "start" on "entra" (identity.tf, api_image_floor).
  variables {
    mode        = "demo"
    migrations  = "start"
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
    api_image   = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = (
      local.serve_image == "masterly.azurecr.io/release/serve:v0.138.0" &&
      length(module.serve) == 0 &&
      length(azurerm_role_assignment.kv_secrets_user_serve) == 0 &&
      length(local.serve_env) == 0
    )
    error_message = "With mode = \"demo\" there must be no ca-serve, even with serve_image set."
  }
}

# A serve image in production: one ca-serve in ca-api's environment, sized and probed as ca-api.
run "serve_app_is_ca_serve_in_production" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      length(module.serve) == 1 &&
      module.serve[0].name == "ca-serve" &&
      module.serve[0].environment_id == local.api_environment_id &&
      module.serve[0].environment_id == module.api.environment_id &&
      module.serve[0].image == "masterly.azurecr.io/release/serve:v0.138.0"
    )
    error_message = "With mode = \"production\" and serve_image set there must be one ca-serve, in ca-api's environment, created with serve_image."
  }

  # ca-api's probe paths and all nine tolerances, until serving-api publishes its own (MAS-3191).
  assert {
    condition = (
      module.serve[0].readiness_probe.path == "/readyz" &&
      module.serve[0].liveness_probe.path == "/healthz" &&
      module.serve[0].readiness_probe == module.api.readiness_probe &&
      module.serve[0].liveness_probe == module.api.liveness_probe
    )
    error_message = "ca-serve's liveness and readiness probes, paths and tolerances, must equal ca-api's."
  }

  assert {
    condition = (
      module.serve[0].cpu == 0.5 &&
      module.serve[0].memory == "1Gi" &&
      module.serve[0].scale.min_replicas == module.api.scale.min_replicas &&
      module.serve[0].scale.max_replicas == module.api.scale.max_replicas
    )
    error_message = "ca-serve must run at 0.5 vCPU / 1Gi, with ca-api's replica bounds."
  }

  # Its pull and network edges, the vault reads of registry-password and its DSN secrets, and the
  # migrate job's start (the job creates the roles its DSNs name); no other data-plane edge, and no
  # environment move (ca-serve is new and never moves).
  assert {
    condition = alltrue(concat(
      [
        for dep in [
          "azurerm_private_endpoint.registry,", "azurerm_private_dns_zone_virtual_network_link.registry,",
          "azurerm_subnet_route_table_association.aca,", "azurerm_subnet_route_table_association.environment,",
          "azurerm_role_assignment.acr_pull_serve,", "azurerm_private_endpoint.key_vault,",
          "azurerm_private_dns_zone_virtual_network_link.key_vault,", "azurerm_role_assignment.kv_secrets_user_serve,",
          "azurerm_role_assignment.kv_secrets_user_serve_database,", "azapi_resource_action.migrate_start,",
        ] : strcontains(regex("(?s)\\nmodule \"serve\" \\{.*?\\n\\}", file("${path.module}/main.tf")), dep)
      ],
      [
        for dep in ["postgres", "redis", "servicebus", "sb_", "environment_move", "kv_app_secrets", "signing"] :
        !strcontains(regex("(?s)\\n  depends_on = \\[.*?\\n  \\]", regex("(?s)\\nmodule \"serve\" \\{.*?\\n\\}", file("${path.module}/main.tf"))), dep)
      ],
    ))
    error_message = "ca-serve must wait for the registry and Key Vault private paths, both route table associations, acr_pull_serve, kv_secrets_user_serve, kv_secrets_user_serve_database and the migrate job's start, and no Postgres, Redis, Service Bus or signing grant."
  }

  # The edge still routes serve traffic to ca-api, and the other apps' env is unchanged.
  assert {
    condition = (
      local.edge_serve_cluster == "ca-api" &&
      module.api.env_value_sha256 == tomap({ for k, v in local.api_env : k => sha256(v) }) &&
      module.frontend.env_value_sha256 == tomap({ for k, v in local.frontend_env : k => sha256(v) }) &&
      !anytrue([for d in concat(values(module.api.env_value_sha256), values(module.frontend.env_value_sha256)) : d == sha256("5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc")])
    )
    error_message = "ca-serve must not move the edge's serve cluster or add anything of the serve identity to ca-api's or ca-frontend's env."
  }
}

# Threat, an internet caller reaches ca-serve: in ca-api's own environment it is internal, even
# with api_ingress_external requested alongside edge.
run "serve_ingress_is_internal_with_edge_and_api_ingress_external" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production, check.api_ingress_external_is_ignored_with_edge]

  variables {
    serve_image          = "masterly.azurecr.io/release/serve:v0.138.0"
    edge                 = {}
    api_ingress_external = true
  }

  assert {
    condition = (
      module.api.ingress_external == false &&
      output.api_url == null &&
      module.serve[0].ingress_enabled == true &&
      module.serve[0].ingress_external == false &&
      module.serve[0].ingress_allow_insecure == true &&
      module.serve[0].ingress_allowed_ip_ranges == []
    )
    error_message = "With api_environment = \"aca\", ca-serve's ingress must be internal with allowInsecure true, even with api_ingress_external = true."
  }

  # The submodule has no port output, and the api's ingress inputs must never reach ca-serve, so
  # the block is read from the source.
  assert {
    condition = (
      strcontains(regex("(?s)\\nmodule \"serve\" \\{.*?\\n\\}", file("${path.module}/main.tf")), "ingress_target_port = 8001") &&
      !strcontains(regex("(?s)\\nmodule \"serve\" \\{.*?\\n\\}", file("${path.module}/main.tf")), "var.api_ingress_external") &&
      !strcontains(regex("(?s)\\nmodule \"serve\" \\{.*?\\n\\}", file("${path.module}/main.tf")), "ingress_allowed_ip_security_restrictions") &&
      !strcontains(regex("(?s)\\nmodule \"serve\" \\{.*?\\n\\}", file("${path.module}/main.tf")), "var.ingress_allowed_cidrs")
    )
    error_message = "ca-serve must listen on 8001 and read neither api_ingress_external nor an IP restriction list."
  }
}

# In the app environment, external means the VNet only, as for ca-api: HTTPS and no allowlist.
run "serve_ingress_is_vnet_only_https_in_the_app_environment" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image          = "masterly.azurecr.io/release/serve:v0.138.0"
    edge                 = {}
    frontend_environment = "front"
    edge_environment     = "front"
    api_environment      = "app"
  }

  assert {
    condition = (
      local.api_in_app_environment &&
      module.serve[0].environment_id == module.api.environment_id &&
      module.serve[0].ingress_external == true &&
      module.serve[0].ingress_allow_insecure == false &&
      module.serve[0].ingress_allowed_ip_ranges == []
    )
    error_message = "With api_environment = \"app\", ca-serve must be in ca-api's environment with VNet-only external ingress, allowInsecure false and no IP restriction list."
  }
}

# Threat, ca-serve runs with another role's rights: it attaches the serve identity and, on "entra"
# with its roles, the serve audit identity, and pulls as the former. The serve principal holds
# AcrPull and its two DSN reads alone; the audit principal holds no Azure role at all.
run "serve_app_runs_as_id_prefix_serve_and_its_audit_identity" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
    edge        = { image = "masterly.azurecr.io/mirror/envoy:v1.40.2@sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  # Threat, read and audit identities swapped: the read pool's token is the serve identity's
  # (AZURE_CLIENT_ID), the audit pool's the audit identity's, and ca-serve pulls as the former.
  assert {
    condition = (
      local.migrate_serve_roles &&
      tolist(module.serve[0].user_assigned_identity_ids) == tolist([
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve-audit",
      ]) &&
      module.serve[0].registry.identity == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve" &&
      module.serve[0].registry.username == null &&
      module.serve[0].env_value_sha256["AZURE_CLIENT_ID"] == sha256("5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc") &&
      module.serve[0].env_value_sha256["MASTERLY_SERVE_AUDIT_CLIENT_ID"] == sha256("5a5a5a5a-5a5a-5a5a-5a5a-cccccccccccc") &&
      module.serve[0].env_value_sha256["MASTERLY_DATABASE_AUTH"] == sha256("entra") &&
      tolist(module.serve[0].secret_ref_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"])
    )
    error_message = "On entra with its roles ca-serve must attach id-<prefix>-serve then id-<prefix>-serve-audit, pull and read its secrets as the former, name it in AZURE_CLIENT_ID, the audit identity in MASTERLY_SERVE_AUDIT_CLIENT_ID, and set MASTERLY_DATABASE_AUTH = entra."
  }

  # id-<prefix>-serve-audit is created only here, under the module's own name pattern (the file
  # overrides its outputs, so the name is read from the source), and only ca-serve attaches it.
  assert {
    condition = (
      length(module.serve_audit_identity) == 1 &&
      strcontains(regex("(?s)module \"serve_audit_identity\" \\{.*?\\n\\}", file("${path.module}/identity.tf")), "name                = \"id-$${var.name_prefix}-serve-audit\"") &&
      strcontains(regex("(?s)module \"serve_audit_identity\" \\{.*?\\n\\}", file("${path.module}/identity.tf")), "resource_group_name = azurerm_resource_group.aca.name") &&
      alltrue([
        for ids in [
          module.api.user_assigned_identity_ids,
          module.frontend.user_assigned_identity_ids,
          module.workers[0].user_assigned_identity_ids,
          tolist(azurerm_container_app.edge[0].identity[0].identity_ids),
          tolist(azurerm_container_app_job.migrate[0].identity[0].identity_ids),
        ] : !contains(ids, "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve-audit")
      ])
    )
    error_message = "id-<prefix>-serve-audit must be one identity named id-<prefix>-serve-audit in the aca resource group, attached by ca-serve alone."
  }

  assert {
    condition = alltrue([
      for id in [
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-edge",
      ] : !contains(module.serve[0].user_assigned_identity_ids, id) && !contains(module.serve[0].secret_ref_identity_ids, id)
    ])
    error_message = "ca-serve must attach no apps, frontend, workers, migrate or edge identity, nor read a secret as one."
  }

  # ca-serve runs as the serve identity; no other app or job attaches it.
  assert {
    condition = alltrue([
      for ids in [
        module.api.user_assigned_identity_ids,
        module.frontend.user_assigned_identity_ids,
        module.workers[0].user_assigned_identity_ids,
        tolist(azurerm_container_app.edge[0].identity[0].identity_ids),
        tolist(azurerm_container_app_job.migrate[0].identity[0].identity_ids),
      ] : !contains(ids, "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve")
    ])
    error_message = "No app or job but ca-serve may attach id-<prefix>-serve."
  }

  # Threat, vault over-read (identity mode): the serve principal holds acr_pull_serve and one Key
  # Vault Secrets User grant per DSN secret ca-serve carries, each scoped to that secret, never the
  # vault, never Officer; registry-password is not read outside the token mode.
  assert {
    condition = (
      length(azurerm_role_assignment.kv_secrets_user_serve) == 0 &&
      toset(keys(azurerm_role_assignment.kv_secrets_user_serve_database)) == toset(["serve-database-url", "serve-audit-database-url"]) &&
      toset(keys(azurerm_role_assignment.kv_secrets_user_serve_database)) == toset(keys(module.serve[0].secret_refs)) &&
      alltrue([
        for name, ra in azurerm_role_assignment.kv_secrets_user_serve_database :
        ra.role_definition_name == "Key Vault Secrets User" &&
        ra.principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e" &&
        ra.scope == azurerm_key_vault_secret.install[name].resource_versionless_id &&
        ra.scope != azurerm_key_vault.this[0].id
      ]) &&
      # The mock gives every secret one ARM id, so the scope expression is read from the source too.
      strcontains(regex("(?s)resource \"azurerm_role_assignment\" \"kv_secrets_user_serve_database\" \\{.*?\\n\\}", file("${path.module}/keyvault.tf")), "scope                = azurerm_key_vault_secret.install[each.key].resource_versionless_id") &&
      sort([
        for ra in concat(
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
          azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password, azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password, values(azurerm_role_assignment.kv_secrets_user_serve_database),
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader), azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : ra.id if ra.principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
      ]) == sort(concat([azurerm_role_assignment.acr_pull_serve[0].id], [for ra in values(azurerm_role_assignment.kv_secrets_user_serve_database) : ra.id]))
    )
    error_message = "With ca-serve's roles in an identity mode, id-<prefix>-serve must hold acr_pull_serve and one Key Vault Secrets User grant on each of its two DSN secrets alone, never at vault scope, and nothing else."
  }

  # Threat, the audit identity gains Azure rights: no role assignment, Redis access policy or
  # Postgres administrator in the plan names its principal.
  assert {
    condition = (
      length([
        for ra in concat(
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
          azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password, azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password, values(azurerm_role_assignment.kv_secrets_user_serve_database),
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader), azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : ra.id if ra.principal_id == "5a5a5a5a-5a5a-5a5a-5a5a-5a5a5a5a5a5a"
      ]) == 0 &&
      length([
        for a in concat(
          azurerm_managed_redis_access_policy_assignment.apps, azurerm_managed_redis_access_policy_assignment.workers,
          azurerm_redis_cache_access_policy_assignment.apps, azurerm_redis_cache_access_policy_assignment.workers,
          azurerm_postgresql_flexible_server_active_directory_administrator.apps, azurerm_postgresql_flexible_server_active_directory_administrator.migrate,
        ) : a if a.object_id == "5a5a5a5a-5a5a-5a5a-5a5a-5a5a5a5a5a5a"
      ]) == 0 &&
      # Nothing in the module grants it anything: its outputs appear in no role assignment block.
      alltrue(flatten([
        for f in fileset(path.module, "*.tf") : [
          for m in regexall("(?s)\\nresource \"azurerm_role_assignment\" \"[^\"]+\" \\{(.*?)\\n\\}", file("${path.module}/${f}")) :
          !strcontains(m[0], "serve_audit_identity")
        ]
      ]))
    )
    error_message = "id-<prefix>-serve-audit must hold no Azure role: no role assignment, Redis access policy or Postgres administrator may name its principal."
  }
}

# The caller's pull identity is attached after the serve identity, and ca-serve pulls as it.
run "serve_app_attaches_registry_identity_id_after_its_own" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image          = "masterly.azurecr.io/release/serve:v0.138.0"
    registry_identity_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-pull/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-pull"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      tolist(module.serve[0].user_assigned_identity_ids) == tolist([
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve-audit",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-pull/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-pull",
      ]) &&
      module.serve[0].registry.identity == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-pull/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-pull" &&
      module.serve[0].env_value_sha256["AZURE_CLIENT_ID"] == sha256("5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc") &&
      length(azurerm_role_assignment.acr_pull_serve) == 0 &&
      length(azurerm_role_assignment.kv_secrets_user_serve) == 0
    )
    error_message = "With registry_identity_id set, ca-serve must attach the serve identity, the serve audit identity, then the pull identity, pull as the latter, keep AZURE_CLIENT_ID on the serve identity, and hold no pull or registry-password grant of the module's."
  }
}

# Threat, ca-serve carries data-plane credentials: with migrations = "start" the migrate job makes no
# serve roles, so its env is its client id alone and it carries no secret, as before its roles: no
# Service Bus, signing-key, ACS, database or Redis setting reaches it, and none of the serve roles'
# wiring exists.
run "serve_env_is_its_client_id_alone_with_migrations_at_start" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production, check.production_migrations_at_start]

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
    migrations  = "start"
    # The api image at the floor of "start" on the file's "entra" (identity.tf, api_image_floor).
    api_image = "masterly.azurecr.io/release/api:v0.147.0"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      tolist(module.serve[0].env_names) == tolist(["AZURE_CLIENT_ID"]) &&
      length(module.serve[0].env_secret_refs) == 0 &&
      length(module.serve[0].value_secret_names) == 0 &&
      length(module.serve[0].vault_backed_secret_names) == 0 &&
      length(module.serve[0].secret_file_mounts) == 0
    )
    error_message = "Outside the token mode, ca-serve's env must be AZURE_CLIENT_ID alone, with no secret, secret env or mount."
  }

  assert {
    condition = alltrue([
      for k in concat(module.serve[0].env_names, keys(module.serve[0].env_secret_refs), module.serve[0].value_secret_names, module.serve[0].vault_backed_secret_names) :
      length(regexall("(?i)service_?bus|servicebus|signing|acs|email|database|redis|dsn|serve_audience", k)) == 0
    ])
    error_message = "ca-serve must carry no Service Bus, signing-key, ACS, database, Redis or MASTERLY_SERVE_AUDIENCE setting."
  }

  assert {
    condition = (
      length(module.serve) == 1 &&
      !local.migrate_job &&
      !local.migrate_serve_roles &&
      tolist(module.serve[0].user_assigned_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"]) &&
      length(module.serve_audit_identity) + length(random_password.migrate_serve_role) + length(random_password.migrate_serve_audit_role) +
      length(azurerm_key_vault_secret.migrate_serve_role_password) + length(azurerm_key_vault_secret.migrate_serve_audit_role_password) +
      length(azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password) + length(azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password) +
      length(azurerm_role_assignment.kv_secrets_user_serve_database) + length(module.postgres_connection_urls_serve) + length(module.postgres_connection_urls_serve_audit) == 0 &&
      !anytrue([for name in keys(azurerm_key_vault_secret.install) : startswith(name, "serve-")]) &&
      !anytrue([for k in keys(local.migrate_env) : startswith(k, "MASTERLY_MIGRATE_SERVE")]) &&
      local.api_image_floor != "0.146.0"
    )
    error_message = "With migrations = \"start\" ca-serve must attach its own identity alone, and there must be no MASTERLY_MIGRATE_SERVE_* key, serve role password, vault secret, grant or DSN secret, no id-<prefix>-serve-audit and no serve roles floor."
  }
}

# The same on BYO-DB with migrations = "job": the database is the customer's, so the migrate job
# makes no serve roles and ca-serve carries no DSN.
run "serve_env_is_its_client_id_alone_on_byo_database" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image           = "masterly.azurecr.io/release/serve:v0.138.0"
    database_auth         = "password"
    external_database_url = "postgresql+asyncpg://masterly:pw@pg.internal.example.com:5432/postgres?ssl=require"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      length(module.serve) == 1 &&
      local.migrate_job &&
      !local.migrate_app_roles &&
      !local.migrate_serve_roles &&
      tolist(module.serve[0].env_names) == tolist(["AZURE_CLIENT_ID"]) &&
      length(module.serve[0].env_secret_refs) == 0 &&
      length(module.serve[0].value_secret_names) == 0 &&
      length(module.serve[0].vault_backed_secret_names) == 0 &&
      tolist(module.serve[0].user_assigned_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"])
    )
    error_message = "On BYO-DB ca-serve's env must be AZURE_CLIENT_ID alone, with no secret, and it must attach its own identity alone, as before its roles."
  }

  assert {
    condition = (
      !anytrue([for k in keys(local.migrate_env) : startswith(k, "MASTERLY_MIGRATE_SERVE")]) &&
      !anytrue([for e in azurerm_container_app_job.migrate[0].template[0].container[0].env : startswith(e.name, "MASTERLY_MIGRATE_SERVE")]) &&
      length(module.serve_audit_identity) + length(random_password.migrate_serve_role) + length(random_password.migrate_serve_audit_role) +
      length(azurerm_key_vault_secret.migrate_serve_role_password) + length(azurerm_key_vault_secret.migrate_serve_audit_role_password) +
      length(azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password) + length(azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password) +
      length(azurerm_role_assignment.kv_secrets_user_serve_database) + length(module.postgres_connection_urls_serve) + length(module.postgres_connection_urls_serve_audit) == 0 &&
      !anytrue([for name in keys(azurerm_key_vault_secret.install) : startswith(name, "serve-")]) &&
      local.api_image_floor != "0.146.0"
    )
    error_message = "On BYO-DB there must be no MASTERLY_MIGRATE_SERVE_* key, serve role password, vault secret, grant or DSN secret, no id-<prefix>-serve-audit and no serve roles floor."
  }
}

# Threat, ca-serve gains write rights on served data or the read and audit sessions swap: on "entra"
# with migrations = "job" on the starter server, its secret env is exactly its two DSNs, each from
# its own vault secret, the read one as masterly_serve and the audit one as masterly_serve_audit,
# neither with a password. It carries no other app's DSN.
run "serve_app_carries_its_read_and_audit_dsns_alone_on_entra" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      module.serve[0].env_secret_refs == tomap({
        MASTERLY_DATABASE_URL             = "serve-database-url"
        MASTERLY_SERVE_AUDIT_DATABASE_URL = "serve-audit-database-url"
      }) &&
      tolist(module.serve[0].vault_backed_secret_names) == tolist(["serve-audit-database-url", "serve-database-url"]) &&
      toset(keys(module.serve[0].secret_refs)) == toset(["serve-database-url", "serve-audit-database-url"]) &&
      length(module.serve[0].value_secret_names) == 0 &&
      alltrue([
        for name, ref in module.serve[0].secret_refs :
        ref.kv_secret_id == azurerm_key_vault_secret.install[name].versionless_id &&
        ref.identity_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"
      ])
    )
    error_message = "On entra with its roles, ca-serve's env_secret_refs must be exactly MASTERLY_DATABASE_URL -> serve-database-url and MASTERLY_SERVE_AUDIT_DATABASE_URL -> serve-audit-database-url, both vault references read as id-<prefix>-serve, and it must carry no other secret."
  }

  # No other app's DSN: not the api's, the workers', the shared one, the migrate job's, nor any
  # direct form.
  assert {
    condition = !anytrue([
      for name in concat(keys(module.serve[0].secret_refs), values(module.serve[0].env_secret_refs), module.serve[0].value_secret_names) :
      contains(["api-database-url", "api-database-direct-url", "workers-database-url", "workers-database-direct-url", "database-url", "database-direct-url", "migrate-database-url", "migrate-database-direct-url"], name) || strcontains(name, "direct")
    ])
    error_message = "ca-serve must carry no DSN but its own two: never api-, workers-, the shared, the migrate job's or any direct database URL."
  }

  # Threat, read and audit sessions swapped: the read DSN signs in as masterly_serve, the audit DSN
  # as masterly_serve_audit, on the same pooler URL form as ca-api's, with no password on "entra".
  assert {
    condition = (
      startswith(nonsensitive(azurerm_key_vault_secret.install["serve-database-url"].value), "postgresql+asyncpg://masterly_serve@") &&
      startswith(nonsensitive(azurerm_key_vault_secret.install["serve-audit-database-url"].value), "postgresql+asyncpg://masterly_serve_audit@") &&
      nonsensitive(local.serve_database_url) == replace(nonsensitive(local.api_database_url), "://masterly_api@", "://masterly_serve@") &&
      nonsensitive(local.serve_audit_database_url) == replace(nonsensitive(local.api_database_url), "://masterly_api@", "://masterly_serve_audit@")
    )
    error_message = "On entra the read DSN must sign in as masterly_serve and the audit DSN as masterly_serve_audit, each in ca-api's pooler URL form with no password."
  }
}

# The same on "password": each DSN carries its own role and its own role's password, ca-serve
# attaches its own identity alone, and neither MASTERLY_DATABASE_AUTH nor
# MASTERLY_SERVE_AUDIT_CLIENT_ID is set.
run "serve_app_carries_its_read_and_audit_dsns_alone_on_password" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image   = "masterly.azurecr.io/release/serve:v0.138.0"
    database_auth = "password"
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      local.migrate_serve_roles &&
      module.serve[0].env_secret_refs == tomap({
        MASTERLY_DATABASE_URL             = "serve-database-url"
        MASTERLY_SERVE_AUDIT_DATABASE_URL = "serve-audit-database-url"
      }) &&
      tolist(module.serve[0].vault_backed_secret_names) == tolist(["serve-audit-database-url", "serve-database-url"]) &&
      length(module.serve[0].value_secret_names) == 0 &&
      tolist(module.serve[0].user_assigned_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"]) &&
      length(module.serve_audit_identity) == 0 &&
      !contains(module.serve[0].env_names, "MASTERLY_DATABASE_AUTH") &&
      !contains(module.serve[0].env_names, "MASTERLY_SERVE_AUDIT_CLIENT_ID") &&
      module.serve[0].env_value_sha256["AZURE_CLIENT_ID"] == sha256("5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc")
    )
    error_message = "On password ca-serve must read exactly its two DSN secrets, attach its own identity alone, and set neither MASTERLY_DATABASE_AUTH nor MASTERLY_SERVE_AUDIT_CLIENT_ID; there must be no id-<prefix>-serve-audit."
  }

  assert {
    condition = (
      startswith(nonsensitive(azurerm_key_vault_secret.install["serve-database-url"].value), "postgresql+asyncpg://masterly_serve:${nonsensitive(random_password.migrate_serve_role[0].result)}@") &&
      startswith(nonsensitive(azurerm_key_vault_secret.install["serve-audit-database-url"].value), "postgresql+asyncpg://masterly_serve_audit:${nonsensitive(random_password.migrate_serve_audit_role[0].result)}@") &&
      random_password.migrate_serve_role[0].result != random_password.migrate_serve_audit_role[0].result
    )
    error_message = "On password the read DSN must sign in as masterly_serve with its own password and the audit DSN as masterly_serve_audit with its own, distinct one."
  }

  # Each grant reads one DSN secret ca-serve carries, as on "entra".
  assert {
    condition = (
      toset(keys(azurerm_role_assignment.kv_secrets_user_serve_database)) == toset(keys(module.serve[0].secret_refs)) &&
      alltrue([
        for name, ra in azurerm_role_assignment.kv_secrets_user_serve_database :
        ra.role_definition_name == "Key Vault Secrets User" && ra.principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e" &&
        ra.scope == azurerm_key_vault_secret.install[name].resource_versionless_id && ra.scope != azurerm_key_vault.this[0].id
      ])
    )
    error_message = "On password id-<prefix>-serve must read each of its two DSN secrets through a Key Vault Secrets User grant on that secret alone."
  }
}

# With ca-api's gate on, ca-serve verifies the L1 token against the same trust ca-api does.
run "serve_env_carries_ca_api_s_workload_trust_with_builtin_auth_api" {
  command = apply

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
    builtin_auth = {
      tenant_id = "00000000-0000-0000-0000-000000000000"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_api           = true
    builtin_auth_opt_out       = null
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      length([for k in module.api.env_names : k if startswith(k, "MASTERLY_WORKLOAD_") || k == "MASTERLY_L1_TOKEN_REQUIRED"]) == 7 &&
      # Its own client id and, on "entra" with its roles, its audit pool's two keys (asserted in
      # serve_app_runs_as_id_prefix_serve_and_its_audit_identity).
      tolist(module.serve[0].env_names) == tolist(sort(concat(["AZURE_CLIENT_ID", "MASTERLY_DATABASE_AUTH", "MASTERLY_SERVE_AUDIT_CLIENT_ID"], [for k in module.api.env_names : k if startswith(k, "MASTERLY_WORKLOAD_") || k == "MASTERLY_L1_TOKEN_REQUIRED"]))) &&
      alltrue([
        for k in module.api.env_names : module.serve[0].env_value_sha256[k] == module.api.env_value_sha256[k]
        if startswith(k, "MASTERLY_WORKLOAD_") || k == "MASTERLY_L1_TOKEN_REQUIRED"
      ]) &&
      module.serve[0].env_value_sha256["AZURE_CLIENT_ID"] == sha256("5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc") &&
      !contains(module.serve[0].env_names, "MASTERLY_SERVE_AUDIENCE")
    )
    error_message = "With builtin_auth_api = true, ca-serve's env must be AZURE_CLIENT_ID, its audit pool's two keys, and every MASTERLY_WORKLOAD_* key and MASTERLY_L1_TOKEN_REQUIRED, each equal to ca-api's, and no MASTERLY_SERVE_AUDIENCE."
  }
}

# builtin_auth set but ca-api's gate off: ca-serve gets none of the trust.
run "serve_env_carries_no_workload_trust_with_the_gate_off" {
  command = apply

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
    builtin_auth = {
      tenant_id = "00000000-0000-0000-0000-000000000000"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_opt_out       = null
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      tolist(module.serve[0].env_names) == tolist(["AZURE_CLIENT_ID", "MASTERLY_DATABASE_AUTH", "MASTERLY_SERVE_AUDIT_CLIENT_ID"]) &&
      length([for k in module.api.env_names : k if startswith(k, "MASTERLY_WORKLOAD_") || k == "MASTERLY_L1_TOKEN_REQUIRED"]) == 0
    )
    error_message = "With builtin_auth_api unset, ca-serve's env must be AZURE_CLIENT_ID and its audit pool's two keys alone, with no MASTERLY_WORKLOAD_* key or MASTERLY_L1_TOKEN_REQUIRED."
  }
}

# The token mode, owner's decision A (2026-11-30): ca-serve pulls with registry-password, a vault
# reference it reads as its own identity, through one Secrets User grant on that secret alone. With
# its roles it reads its two DSN secrets the same way, and nothing else.
run "serve_app_reads_registry_password_and_its_dsns_alone_in_the_token_mode" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image              = "masterly.azurecr.io/release/serve:v0.138.0"
    registry_credential_mode = "token"
    registry_token = {
      username = "00000000-0000-0000-0000-000000000000"
      password = "sp-client-secret"
    }
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  assert {
    condition = (
      module.serve[0].registry.username == "00000000-0000-0000-0000-000000000000" &&
      module.serve[0].registry.password_secret_name == "registry-password" &&
      module.serve[0].registry.identity == null &&
      tolist(module.serve[0].user_assigned_identity_ids) == tolist([
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve",
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve-audit",
      ])
    )
    error_message = "In the token mode, ca-serve must pull with the token's username and the registry-password secret, and attach the serve identity and, on entra with its roles, the serve audit identity alone."
  }

  # Threat, ca-serve gains write rights on served data: its secrets are registry-password and its
  # two DSNs, and its secret env is exactly the two DSNs; no env reads registry-password.
  assert {
    condition = (
      length(module.serve[0].value_secret_names) == 0 &&
      tolist(module.serve[0].vault_backed_secret_names) == tolist(["registry-password", "serve-audit-database-url", "serve-database-url"]) &&
      alltrue([
        for name, ref in module.serve[0].secret_refs :
        ref.kv_secret_id == azurerm_key_vault_secret.install[name].versionless_id &&
        ref.identity_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"
      ]) &&
      tolist(module.serve[0].secret_ref_identity_ids) == tolist(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve"]) &&
      module.serve[0].env_secret_refs == tomap({
        MASTERLY_DATABASE_URL             = "serve-database-url"
        MASTERLY_SERVE_AUDIT_DATABASE_URL = "serve-audit-database-url"
      }) &&
      tolist(module.serve[0].env_names) == tolist(["AZURE_CLIENT_ID", "MASTERLY_DATABASE_AUTH", "MASTERLY_SERVE_AUDIT_CLIENT_ID"])
    )
    error_message = "In the token mode, ca-serve's secrets must be registry-password and its two DSNs, vault references read as the serve identity; its secret env must be exactly its two DSNs."
  }

  assert {
    condition = (
      length(azurerm_role_assignment.kv_secrets_user_serve) == 1 &&
      azurerm_role_assignment.kv_secrets_user_serve[0].role_definition_name == "Key Vault Secrets User" &&
      azurerm_role_assignment.kv_secrets_user_serve[0].scope == azurerm_key_vault_secret.install["registry-password"].resource_versionless_id &&
      azurerm_role_assignment.kv_secrets_user_serve[0].principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
    )
    error_message = "In the token mode with ca-serve, kv_secrets_user_serve must be one Key Vault Secrets User grant on registry-password alone, to the serve principal."
  }

  # Threat, the token-mode grant widens the serve identity: it holds that one grant and nothing else.
  assert {
    condition = (
      length(azurerm_role_assignment.acr_pull_serve) == 0 &&
      sort([
        for ra in concat(
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers,
          azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers, azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password, azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password, values(azurerm_role_assignment.kv_secrets_user_serve_database),
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader), azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : ra.id if ra.principal_id == "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e"
      ]) == sort(concat([azurerm_role_assignment.kv_secrets_user_serve[0].id], [for ra in values(azurerm_role_assignment.kv_secrets_user_serve_database) : ra.id])) &&
      toset(concat(["registry-password"], keys(azurerm_role_assignment.kv_secrets_user_serve_database))) == toset(keys(module.serve[0].secret_refs)) &&
      alltrue([
        for name, ra in azurerm_role_assignment.kv_secrets_user_serve_database :
        ra.role_definition_name == "Key Vault Secrets User" && ra.scope == azurerm_key_vault_secret.install[name].resource_versionless_id && ra.scope != azurerm_key_vault.this[0].id
      ])
    )
    error_message = "In the token mode, id-<prefix>-serve must hold kv_secrets_user_serve and one Secrets User grant per DSN secret it carries, each on that secret alone, and nothing else: no AcrPull and no other role assignment."
  }
}

# --- The serve gate ------------------------------------------------------------------------------
#
# local.serve_gate_recorded (identity.tf): true only when ca-serve runs and the serve image's own
# source records that it passed its gate (ADR 0124 D7). ca-edge reads it to send its serve routes
# to ca-serve (edge.tf; asserted in edge.tftest.hcl's "ca-serve switch" runs). The runs that need a
# release recording the gate override module.release_channel, because the shipped MANIFEST.json
# records it on no release.

# Threat, an operator claims the gate for an image the release chose: serve_gate_passed without
# serve_image is refused.
run "serve_gate_passed_is_refused_without_serve_image" {
  command = plan

  variables {
    serve_gate_passed = true
  }

  expect_failures = [var.serve_gate_passed, check.builtin_auth_opted_out_in_production]
}

# Any non-null value is refused without serve_image, false included.
run "serve_gate_passed_false_is_refused_without_serve_image" {
  command = plan

  variables {
    serve_gate_passed = false
  }

  expect_failures = [var.serve_gate_passed, check.builtin_auth_opted_out_in_production]
}

# A release recording the gate for its own images.serve, in production: recorded.
run "serve_gate_is_recorded_for_a_gated_release_in_production" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  override_module {
    target  = module.release_channel
    outputs = { version = "9.9.9", images = { api = "masterly.azurecr.io/release/api:v0.138.0", frontend = "masterly.azurecr.io/release/frontend:v0.0.0", serve = "masterly.azurecr.io/release/serve@sha256:8888888888888888888888888888888888888888888888888888888888888888" }, serve_gate_passed = true }
  }

  assert {
    condition     = local.serve_app && local.serve_gate_recorded == true
    error_message = "With mode = \"production\" and a release recording serve_gate_passed for its images.serve, local.serve_gate_recorded must be true."
  }
}

# An explicit serve_image with serve_gate_passed = true, in production: recorded.
run "serve_gate_is_recorded_for_serve_image_with_the_input_true" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image       = "masterly.azurecr.io/release/serve:v0.138.0"
    serve_gate_passed = true
  }

  assert {
    condition     = local.serve_app && local.serve_gate_recorded == true
    error_message = "With serve_image and serve_gate_passed = true in production, local.serve_gate_recorded must be true."
  }
}

# No serve image at all: no ca-serve, no gate.
run "serve_gate_is_not_recorded_without_a_serve_image" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  assert {
    condition     = !local.serve_app && local.serve_gate_recorded == false
    error_message = "With no serve image, local.serve_gate_recorded must be false."
  }
}

# Threat, a gate leaks onto the wrong image: serve_image with the input unset records no gate.
run "serve_gate_is_not_recorded_for_serve_image_with_the_input_unset" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
  }

  assert {
    condition     = local.serve_app && local.serve_gate_recorded == false
    error_message = "With serve_image set and serve_gate_passed unset, local.serve_gate_recorded must be false."
  }
}

# Threat, demo mode claims the gate: a gated release in demo records none, because there is no
# ca-serve.
run "serve_gate_is_not_recorded_in_demo_with_a_gated_release" {
  command = plan

  # The api image at the floor of "start" on "entra" (identity.tf, api_image_floor).
  variables {
    mode       = "demo"
    migrations = "start"
    api_image  = "masterly.azurecr.io/release/api:v0.147.0"
  }

  override_module {
    target  = module.release_channel
    outputs = { version = "9.9.9", images = { api = "masterly.azurecr.io/release/api:v0.138.0", frontend = "masterly.azurecr.io/release/frontend:v0.0.0", serve = "masterly.azurecr.io/release/serve@sha256:8888888888888888888888888888888888888888888888888888888888888888" }, serve_gate_passed = true }
  }

  assert {
    condition     = !local.serve_app && local.serve_gate_recorded == false
    error_message = "With mode = \"demo\", local.serve_gate_recorded must be false, even for a release recording serve_gate_passed."
  }
}

# Threat, a release's gate leaks onto an explicit image: with serve_image set, the root reads
# serve_gate_passed alone, even if the channel were to report the release's gate as true.
run "serve_gate_is_not_recorded_for_serve_image_over_a_gated_release" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    serve_image = "masterly.azurecr.io/release/serve:v0.138.0"
  }

  override_module {
    target  = module.release_channel
    outputs = { version = "9.9.9", images = { api = "masterly.azurecr.io/release/api:v0.138.0", frontend = "masterly.azurecr.io/release/frontend:v0.0.0", serve = "masterly.azurecr.io/release/serve:v0.138.0" }, serve_gate_passed = true }
  }

  assert {
    condition     = local.serve_app && local.serve_gate_recorded == false
    error_message = "With serve_image set and serve_gate_passed unset, a release's recorded gate must not make local.serve_gate_recorded true."
  }
}
