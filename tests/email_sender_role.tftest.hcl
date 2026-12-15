# The install's email sender role (email.tf, acs_email_sender): ca-api's identity, and ca-workers'
# own when it has one, send email through Azure Communication Services with a role this module
# defines, not with the built-in Communication and Email Service Owner, which also carries the
# service's access keys (listKeys), key rotation and delete.
#
# Applies, in their own file, for the reason app_secrets_role.tftest.hcl gives: the role's id is
# computed, so at plan it is unknown. Every identity is overridden with a distinct principal, so a
# grant on the wrong one fails.

mock_provider "azurerm" {
  source = "./tests/mocks/migrate"

  # The role gets an id of its own, so a grant of any other role definition, which keeps the mock's
  # shared id, does not count as a grant of it.
  override_resource {
    target = azurerm_role_definition.acs_email_sender
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000007"
    }
  }
}
# The ACS resources' IDs are parsed by the provider; the role assignments need only the scope.
override_module {
  target  = module.acs_email
  outputs = { communication_service_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly", endpoint = "https://acs-masterly.europe.communication.azure.com", sender_address = "DoNotReply@example.azurecomm.net" }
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

run "email_sender_role_sends_and_holds_no_keys" {
  command = apply

  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    email_acs_enabled = true
  }

  override_module {
    target  = module.apps_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps", principal_id = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", client_id = "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-apps" }
  }

  override_module {
    target  = module.workers_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers", principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", client_id = "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers" }
  }

  override_module {
    target  = module.frontend_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend", principal_id = "ffffffff-ffff-ffff-ffff-ffffffffffff", client_id = "ffffffff-ffff-ffff-ffff-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-frontend" }
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  # Threat: a wildcard, listKeys/action, regenerateKey/action or delete gives back what the
  # built-in owner role carried. The set is exact, so any extra action fails here.
  assert {
    condition = (
      length(azurerm_role_definition.acs_email_sender) == 1 &&
      length(azurerm_role_definition.acs_email_sender[0].permissions) == 1 &&
      toset(azurerm_role_definition.acs_email_sender[0].permissions[0].actions) == toset([
        "Microsoft.Communication/CommunicationServices/Read",
        "Microsoft.Communication/CommunicationServices/Write",
        "Microsoft.Communication/EmailServices/write",
      ]) &&
      length(azurerm_role_definition.acs_email_sender[0].permissions[0].actions) == 3 &&
      length(coalesce(azurerm_role_definition.acs_email_sender[0].permissions[0].data_actions, [])) == 0 &&
      alltrue([for a in azurerm_role_definition.acs_email_sender[0].permissions[0].actions :
        !strcontains(a, "*") && !strcontains(lower(a), "listkeys") && !strcontains(lower(a), "regeneratekey") && !strcontains(lower(a), "delete")
      ])
    )
    error_message = "The email sender role must hold exactly CommunicationServices Read and Write and EmailServices write: no wildcard, no listKeys, no regenerateKey, no delete and no data action."
  }

  # Threat: two installs in one tenant collide on the role's name, or the role is assignable beyond
  # the install's resource group.
  assert {
    condition = (
      azurerm_role_definition.acs_email_sender[0].name == "Masterly email sender (masterly-a1b2c3)" &&
      azurerm_role_definition.acs_email_sender[0].scope == azurerm_resource_group.aca.id &&
      azurerm_role_definition.acs_email_sender[0].assignable_scopes == tolist([azurerm_resource_group.aca.id])
    )
    error_message = "The email sender role's name must carry the install suffix, and it must be defined on and assignable only within the resource group the Communication Service lives in."
  }

  # Threat: an identity keeps the built-in owner role, or the role reaches an identity that does not
  # send email. ca-api and ca-workers send; the frontend and the migrate job do not.
  assert {
    condition = toset([
      for ra in concat(azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers) :
      "${ra.principal_id}|${ra.scope}|${ra.role_definition_id}"
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${module.acs_email[0].communication_service_id}|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000007",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${module.acs_email[0].communication_service_id}|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000007",
    ])
    error_message = "ca-api's and ca-workers' identities must each hold the email sender role on the Communication Service, by id, and no other identity a grant there."
  }
}

# Email off: no role is defined, so an install without ACS needs no right to define one for it.
run "email_sender_role_absent_without_email" {
  command = plan

  expect_failures = [check.builtin_auth_opted_out_in_production]

  assert {
    condition = (
      length(azurerm_role_definition.acs_email_sender) == 0 &&
      length(azurerm_role_assignment.acs_email_sender) == 0 &&
      length(azurerm_role_assignment.acs_email_sender_workers) == 0
    )
    error_message = "With email_acs_enabled = false the module must define no email sender role and grant none."
  }
}
