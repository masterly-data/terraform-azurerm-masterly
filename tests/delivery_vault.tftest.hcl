# The delivery vault (keyvault.tf, azurerm_key_vault.delivery; ADR 0120 §6): a third vault
# reserved for delivery-target secrets, its private endpoint and diagnostic setting, the writer and
# reader roles defined for it and to whom each is granted, MASTERLY_DELIVERY_KEYVAULT_URL on ca-api
# and ca-workers alone, its outbound allowlist entry, the apps' ordering after its grants, and the
# delivery_key_vault_uri output. The worker pools' shape (the integration pool reads, the core pool
# gets nothing) is asserted in worker_pools.tftest.hcl, where the pools' identities are overridden.
#
# Applies, in its own file, for the reason workers_identity.tftest.hcl gives: the grants' scopes
# are the vaults' ids, computed, so at plan they are unknown on Terraform 1.10. The three vaults get
# distinct ids here (the shared mock gives every vault the same one), each role definition its own
# id, and every identity a distinct principal, so a grant on the wrong vault, of the wrong role or
# to the wrong identity fails.

mock_provider "azurerm" {
  source = "./tests/mocks/migrate"

  override_resource {
    target = azurerm_key_vault.this
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-a1b2c3"
      vault_uri = "https://kv-masterly-a1b2c3.vault.azure.net/"
    }
  }

  override_resource {
    target = azurerm_key_vault.audit
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kva-masterly-a1b2c3"
      vault_uri = "https://kva-masterly-a1b2c3.vault.azure.net/"
    }
  }

  override_resource {
    target = azurerm_key_vault.delivery
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3"
      vault_uri = "https://kvd-masterly-a1b2c3.vault.azure.net/"
    }
  }

  # Each role the module defines gets an id of its own, so a grant names which one it is.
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

  override_resource {
    target = azurerm_role_definition.audit_head_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000004"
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

  # The no-other-principal run binds certificates; these ids are parsed by the provider
  # (custom_domain.tftest.hcl).
  override_resource {
    target = module.aca_env[0].azurerm_container_app_environment.this
    values = {
      id                            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/managedEnvironments/aca-masterly"
      custom_domain_verification_id = "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"
    }
  }

  override_resource {
    target = module.frontend.azurerm_container_app.this
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
    }
  }

  override_resource {
    target = azurerm_container_app_environment_certificate.frontend
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/managedEnvironments/aca-masterly/certificates/cert-masterly-frontend"
    }
  }

  override_resource {
    target = azurerm_container_app_custom_domain.frontend
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend/customDomainName/masterly.example.com"
    }
  }

  override_resource {
    target = azurerm_container_app.edge
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-edge"
    }
  }

  override_resource {
    target = azurerm_container_app_environment_certificate.edge
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/managedEnvironments/aca-masterly/certificates/cert-masterly-edge"
    }
  }

  override_resource {
    target = azurerm_container_app_custom_domain.edge
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-edge/customDomainName/api.masterly.example.com"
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

# Distinct principals: apps aaaa, workers bbbb, frontend ffff, migrate dddd, edge 9999, serve 5e5e,
# the certificate identities cccc and 1212; the default deployer is the mock's eeee.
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

override_module {
  target  = module.edge_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-edge", principal_id = "99999999-9999-9999-9999-999999999999", client_id = "99999999-9999-9999-9999-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-edge" }
}

override_module {
  target  = module.serve_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
}

override_module {
  target  = module.frontend_certificate_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend-cert", principal_id = "cccccccc-cccc-cccc-cccc-cccccccccccc", client_id = "cccccccc-cccc-cccc-cccc-dddddddddddd", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-frontend-cert" }
}

override_module {
  target  = module.edge_certificate_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-edge-cert", principal_id = "12121212-1212-1212-1212-121212121212", client_id = "12121212-1212-1212-1212-dddddddddddd", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-edge-cert" }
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
  # its warning, check.builtin_auth_opted_out_in_production.
  builtin_auth_opt_out = { reason = "Test install: the platform sign-in gate is not under test in this file." }

  mode                           = "production"
  identity_binding               = "oidc"
  oidc_tenant_id                 = "11111111-2222-3333-4444-555555555555"
  oidc_client_id                 = "bff-client-id"
  oidc_client_secret             = "test-only"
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
  ingress_allowed_cidrs          = ["203.0.113.7/32", "198.51.100.0/24"]
  migrations                     = "job"
}

# --- Application release prerequisite ------------------------------------------------------------

run "delivery_vault_documentation_requires_application_release_support" {
  command = plan

  variables {
    mode             = "demo"
    migrations       = "start"
    enable_key_vault = false
  }

  # The delivery vault's own paragraph in docs/identity.md, and the changelog after release folding.
  assert {
    condition = alltrue([
      for section in [
        try(regex("(?s)\\*\\*Delivery target vault\\.\\*\\*(.*?)\n\n\\*\\*The signing keys need", file("${path.module}/docs/identity.md"))[0], ""),
        join("\n", concat([file("${path.module}/CHANGELOG.md")], [for fragment in fileset(path.module, "changelog.d/*.md") : file("${path.module}/${fragment}")]))
        ] : alltrue([
          for qualifier in [
            "only once an application release reads `MASTERLY_DELIVERY_KEYVAULT_URL`",
            "MAS-5815",
            "Until then, delivery-target secrets remain in the main vault under its existing grants."
          ] : strcontains(replace(section, "/\\s+/", " "), qualifier)
      ])
    ])
    error_message = "Delivery-vault documentation must state that protection requires an application release reading MASTERLY_DELIVERY_KEYVAULT_URL (MAS-5815) and that until then delivery-target secrets remain in the main vault under its existing grants."
  }
}

# --- The vault off -------------------------------------------------------------------------------

run "delivery_vault_off_plans_nothing" {
  command = plan

  variables {
    mode             = "demo"
    migrations       = "start"
    enable_key_vault = false
  }

  assert {
    condition = (
      length(azurerm_key_vault.delivery) == 0 &&
      length(azurerm_private_endpoint.key_vault_delivery) == 0 &&
      length(azurerm_monitor_diagnostic_setting.key_vault_delivery) == 0 &&
      length(azurerm_role_definition.delivery_writer) + length(azurerm_role_definition.delivery_reader) == 0 &&
      length(azurerm_role_assignment.delivery_kv_writer) + length(azurerm_role_assignment.delivery_kv_reader) + length(azurerm_role_assignment.delivery_kv_reader_workers) == 0 &&
      output.delivery_key_vault_uri == null &&
      !contains(keys(local.api_env), "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      !contains(keys(local.workers_env), "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      alltrue([for w, m in local.outbound_workload_entries : !contains(keys(m), "delivery-key-vault")])
    )
    error_message = "With enable_key_vault off the module must plan no delivery vault, endpoint, diagnostic setting, role or grant, no delivery-key-vault allowlist entry, set no MASTERLY_DELIVERY_KEYVAULT_URL, and output null."
  }
}

# --- Production, ca-workers on its own identity --------------------------------------------------

run "delivery_vault_production_with_workers_own_identity" {
  command = apply

  # The vault: RBAC, the main vault's retention, purge protection and closed network posture.
  assert {
    condition = (
      length(azurerm_key_vault.delivery) == 1 &&
      azurerm_key_vault.delivery[0].resource_group_name == azurerm_resource_group.data.name &&
      azurerm_key_vault.delivery[0].rbac_authorization_enabled &&
      azurerm_key_vault.delivery[0].soft_delete_retention_days == var.key_vault_soft_delete_retention_days &&
      azurerm_key_vault.delivery[0].purge_protection_enabled &&
      azurerm_key_vault.delivery[0].network_acls[0].default_action == "Deny" &&
      azurerm_key_vault.delivery[0].name == "kvd-masterly-a1b2c3" &&
      azurerm_key_vault.delivery[0].name != azurerm_key_vault.this[0].name &&
      azurerm_key_vault.delivery[0].name != azurerm_key_vault.audit[0].name
    )
    error_message = "In production the delivery vault must be RBAC, keep the main vault's soft-delete retention, arm purge protection and default-deny, under a name of its own."
  }

  # key_vault_deployer_ip_rules is set in this file and opens the main vault's public endpoint to
  # that address; the delivery vault, which Terraform writes nothing into, keeps its endpoint off.
  assert {
    condition = (
      azurerm_key_vault.this[0].public_network_access_enabled &&
      tolist(azurerm_key_vault.this[0].network_acls[0].ip_rules) == tolist(["203.0.113.7"]) &&
      !azurerm_key_vault.delivery[0].public_network_access_enabled &&
      length(azurerm_key_vault.delivery[0].network_acls[0].ip_rules) == 0
    )
    error_message = "In production the delivery vault's public endpoint must stay off and list no IP rule, whatever key_vault_deployer_ip_rules opens on the main vault."
  }

  # Its private endpoint, in the main vault's privatelink zone, on the same subnet.
  assert {
    condition = (
      length(azurerm_private_endpoint.key_vault_delivery) == 1 &&
      azurerm_private_endpoint.key_vault_delivery[0].name == "pe-masterly-kv-delivery" &&
      azurerm_private_endpoint.key_vault_delivery[0].private_service_connection[0].private_connection_resource_id == azurerm_key_vault.delivery[0].id &&
      tolist(azurerm_private_endpoint.key_vault_delivery[0].private_service_connection[0].subresource_names) == tolist(["vault"]) &&
      azurerm_private_endpoint.key_vault_delivery[0].subnet_id == azurerm_private_endpoint.key_vault[0].subnet_id &&
      tolist(azurerm_private_endpoint.key_vault_delivery[0].private_dns_zone_group[0].private_dns_zone_ids) == tolist([azurerm_private_dns_zone.key_vault[0].id]) &&
      length(azurerm_private_dns_zone.key_vault) == 1
    )
    error_message = "In production the delivery vault must have a private endpoint pe-<prefix>-kv-delivery (subresource vault) on the private endpoints subnet, in the module's Key Vault privatelink zone."
  }

  # Its audit log, wherever the main vault's is sent.
  assert {
    condition = (
      length(azurerm_monitor_diagnostic_setting.key_vault_delivery) == 1 &&
      azurerm_monitor_diagnostic_setting.key_vault_delivery[0].name == "diag-masterly-kv-delivery" &&
      azurerm_monitor_diagnostic_setting.key_vault_delivery[0].target_resource_id == azurerm_key_vault.delivery[0].id &&
      azurerm_monitor_diagnostic_setting.key_vault_delivery[0].log_analytics_workspace_id == azurerm_monitor_diagnostic_setting.key_vault[0].log_analytics_workspace_id &&
      azurerm_monitor_diagnostic_setting.key_vault_delivery[0].log_analytics_destination_type == "Dedicated" &&
      [for l in azurerm_monitor_diagnostic_setting.key_vault_delivery[0].enabled_log : l.category] == ["AuditEvent"] &&
      [for m in azurerm_monitor_diagnostic_setting.key_vault_delivery[0].enabled_metric : m.category] == ["AllMetrics"]
    )
    error_message = "The delivery vault must send AuditEvent and AllMetrics to the main vault's workspace (AZKVAuditLogs) wherever the main vault does."
  }

  # The two roles: defined on the data resource group with the install suffix, no control-plane
  # action, and exactly these data actions. The writer has no readMetadata, purge, backup or restore.
  assert {
    condition = (
      toset(azurerm_role_definition.delivery_writer[0].permissions[0].data_actions) == toset(["Microsoft.KeyVault/vaults/secrets/setSecret/action", "Microsoft.KeyVault/vaults/secrets/delete"]) &&
      toset(azurerm_role_definition.delivery_reader[0].permissions[0].data_actions) == toset(["Microsoft.KeyVault/vaults/secrets/getSecret/action"]) &&
      length(azurerm_role_definition.delivery_writer[0].permissions[0].actions) == 0 &&
      length(azurerm_role_definition.delivery_reader[0].permissions[0].actions) == 0 &&
      azurerm_role_definition.delivery_writer[0].scope == azurerm_resource_group.data.id &&
      azurerm_role_definition.delivery_reader[0].scope == azurerm_resource_group.data.id &&
      tolist(azurerm_role_definition.delivery_writer[0].assignable_scopes) == tolist([azurerm_resource_group.data.id]) &&
      tolist(azurerm_role_definition.delivery_reader[0].assignable_scopes) == tolist([azurerm_resource_group.data.id]) &&
      azurerm_role_definition.delivery_writer[0].name == "Masterly delivery secrets writer (masterly-a1b2c3)" &&
      azurerm_role_definition.delivery_reader[0].name == "Masterly delivery secrets reader (masterly-a1b2c3)"
    )
    error_message = "The delivery writer must carry exactly setSecret and delete, the reader exactly getSecret, neither any control-plane action, both defined and assignable on the data resource group alone and named with the install suffix."
  }

  # Threat, the internet-facing api reads delivery credentials: with ca-workers on its own identity,
  # ca-api runs no job loop, so every grant its identity holds on the delivery vault, in the whole
  # module, is the writer role, once.
  assert {
    condition = (
      local.workers_own_identity &&
      [
        for ra in concat(
          azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve,
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : "${ra.scope}|${ra.role_definition_name}|${ra.role_definition_id}"
        if ra.principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" && (ra.scope == azurerm_key_vault.delivery[0].id || startswith(ra.scope, "${azurerm_key_vault.delivery[0].id}/"))
      ] == ["${azurerm_key_vault.delivery[0].id}|(assigned by id)|${azurerm_role_definition.delivery_writer[0].role_definition_resource_id}"] &&
      length(azurerm_role_assignment.delivery_kv_reader) == 0
    )
    error_message = "With ca-workers on its own identity, id-<prefix>-apps must hold only the delivery writer role on the delivery vault, and no reader grant."
  }

  # ca-workers' own identity runs the delivery jobs: the reader role on the delivery vault, alone.
  assert {
    condition = (
      length(azurerm_role_assignment.delivery_kv_reader_workers) == 1 &&
      azurerm_role_assignment.delivery_kv_reader_workers[0].scope == azurerm_key_vault.delivery[0].id &&
      azurerm_role_assignment.delivery_kv_reader_workers[0].role_definition_id == azurerm_role_definition.delivery_reader[0].role_definition_resource_id &&
      azurerm_role_assignment.delivery_kv_reader_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      [
        for ra in concat(azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers) :
        ra.role_definition_id if ra.principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
      ] == [azurerm_role_definition.delivery_reader[0].role_definition_resource_id]
    )
    error_message = "With workers_own_identity, id-<prefix>-workers must hold the delivery reader role on the delivery vault, and no writer."
  }

  # The upgrade adds only: the main and audit vaults' grants keep their scope, role and principal.
  assert {
    condition = (
      azurerm_role_assignment.kv_app_secrets[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_app_secrets[0].role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_key_reader[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_app_secrets_workers[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_role_assignment.audit_kv_signing_keys_workers[0].scope == azurerm_key_vault.audit[0].id &&
      azurerm_role_assignment.audit_kv_signing_keys_workers[0].role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id &&
      azurerm_role_assignment.audit_kv_signing_keys_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_role_assignment.audit_kv_head_reader[0].scope == azurerm_key_vault.audit[0].id &&
      azurerm_role_assignment.audit_kv_head_reader[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    )
    error_message = "The main and audit vaults' grants must keep their scope, role and principal beside the delivery vault's."
  }

  # MASTERLY_DELIVERY_KEYVAULT_URL on ca-api and ca-workers, never on ca-frontend or caj-migrate.
  assert {
    condition = (
      local.api_env["MASTERLY_DELIVERY_KEYVAULT_URL"] == azurerm_key_vault.delivery[0].vault_uri &&
      local.workers_env["MASTERLY_DELIVERY_KEYVAULT_URL"] == azurerm_key_vault.delivery[0].vault_uri &&
      local.api_env["MASTERLY_KEYVAULT_URL"] == azurerm_key_vault.this[0].vault_uri &&
      local.api_env["MASTERLY_AUDIT_KEYVAULT_URL"] == azurerm_key_vault.audit[0].vault_uri &&
      contains(module.api.env_names, "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      contains(module.workers[0].env_names, "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      !contains(module.frontend.env_names, "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      !contains(keys(local.frontend_env), "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      !contains(keys(local.migrate_env), "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      length(azurerm_container_app_job.migrate) == 1 &&
      !contains([for e in azurerm_container_app_job.migrate[0].template[0].container[0].env : e.name], "MASTERLY_DELIVERY_KEYVAULT_URL")
    )
    error_message = "MASTERLY_DELIVERY_KEYVAULT_URL must be the delivery vault's URI on ca-api and ca-workers, and absent from ca-frontend and caj-migrate."
  }

  # In production the vault is reached over its private endpoint: no allowlist entry, and the front
  # subnet's NSG exception does not name it.
  assert {
    condition = (
      alltrue([for w, m in local.outbound_workload_entries : !contains(keys(m), "delivery-key-vault")]) &&
      !strcontains(file("${path.module}/network.tf"), "azurerm_private_endpoint.key_vault_delivery")
    )
    error_message = "In production no workload may list the delivery vault, and the front subnet's NSG rule must not target its private endpoint."
  }

  # ca-api, ca-workers and the pools are updated only after the delivery vault's endpoint and their
  # grants on it exist. The lists are read from the source, with comments stripped.
  assert {
    condition = (
      alltrue([
        for a in ["azurerm_role_assignment.delivery_kv_writer", "azurerm_role_assignment.delivery_kv_reader", "azurerm_private_endpoint.key_vault_delivery"] :
        strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nmodule \"api\" \\{.*?\\n\\}\\n", file("${path.module}/main.tf")))[0], "/#[^\\n]*/", ""), "${a},")
      ]) &&
      alltrue([
        for a in ["azurerm_role_assignment.delivery_kv_reader", "azurerm_role_assignment.delivery_kv_reader_workers", "azurerm_private_endpoint.key_vault_delivery"] :
        strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nmodule \"workers\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "${a},")
      ]) &&
      alltrue([
        for a in ["azurerm_private_endpoint.key_vault_delivery"] :
        strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nmodule \"worker_pool\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "${a},")
      ])
    )
    error_message = "module.api must depend on its delivery vault grants, module.workers on both possible reader grants, and all of them, the pools included, on the delivery vault's private endpoint."
  }

  assert {
    condition     = output.delivery_key_vault_uri == azurerm_key_vault.delivery[0].vault_uri && output.delivery_key_vault_uri != output.key_vault_uri && output.delivery_key_vault_uri != output.audit_key_vault_uri
    error_message = "delivery_key_vault_uri must be the delivery vault's URI, not the main or audit vault's."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- Delivery jobs on "start" with "entra": no longer on the apps identity -----------------------

# migrations = "start" with database_auth = "entra" on the starter server: through 0.28.0 ca-workers
# ran as the apps identity here, which then held the reader beside the writer. ca-workers now runs as
# its own identity on this shape too, so the apps identity writes alone and id-<prefix>-workers reads.
run "delivery_vault_start_on_entra_gives_ca_api_the_writer_alone" {
  command = apply

  expect_failures = [check.production_migrations_at_start, check.builtin_auth_opted_out_in_production]

  variables {
    migrations    = "start"
    database_auth = "entra"
    api_image     = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = (
      local.workers_own_identity &&
      length(module.workers) == 1 &&
      length(module.workers_identity) == 1 &&
      toset([
        for ra in concat(azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers) :
        "${ra.scope}|${ra.principal_id}|${ra.role_definition_id}"
        ]) == toset([
        "${azurerm_key_vault.delivery[0].id}|aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${azurerm_role_definition.delivery_writer[0].role_definition_resource_id}",
        "${azurerm_key_vault.delivery[0].id}|bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_role_definition.delivery_reader[0].role_definition_resource_id}",
      ])
    )
    error_message = "On start with entra, id-<prefix>-apps must hold the delivery writer alone and id-<prefix>-workers the reader on the delivery vault, and no other identity any role there."
  }
}

# --- The same in demo ----------------------------------------------------------------------------

# Demo with migrations at start and Entra database auth: the same split.
run "delivery_vault_demo_start_on_entra_gives_ca_api_the_writer_alone" {
  command = apply

  variables {
    mode               = "demo"
    migrations         = "start"
    database_auth      = "entra"
    enable_workers     = true
    enable_service_bus = false
    worker_pools       = {}
    api_image          = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = (
      length(module.workers) == 1 &&
      local.workers_own_identity &&
      length(module.workers_identity) == 1 &&
      !local.worker_pools_enabled &&
      toset([
        for ra in concat(azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers) :
        "${ra.scope}|${ra.principal_id}|${ra.role_definition_id}"
        ]) == toset([
        "${azurerm_key_vault.delivery[0].id}|aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|${azurerm_role_definition.delivery_writer[0].role_definition_resource_id}",
        "${azurerm_key_vault.delivery[0].id}|bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|${azurerm_role_definition.delivery_reader[0].role_definition_resource_id}",
      ]) &&
      local.api_env["MASTERLY_DELIVERY_KEYVAULT_URL"] == "https://kvd-masterly-a1b2c3.vault.azure.net/"
    )
    error_message = "On start with entra in demo, id-<prefix>-apps must hold the delivery writer alone and id-<prefix>-workers the reader, and ca-api's env must carry the vault's URI."
  }
}

# --- The in-process loop: refused ----------------------------------------------------------------

# With enable_workers off and no pools the job loop would run in ca-api. The plan refuses that shape
# with the vault on (workers.tf, enable_workers), so the apps identity's delivery_kv_reader has no
# shape left with the vault: it stays only so that an upgrade from the shared shape removes it.
run "delivery_vault_in_process_is_refused" {
  command = plan

  variables {
    mode               = "demo"
    migrations         = "start"
    enable_workers     = false
    enable_service_bus = false
    worker_pools       = {}
  }

  expect_failures = [var.enable_workers]
}

# --- Threat: no other principal ------------------------------------------------------------------

# Every other identity the module creates, and every principal an input names, present at once:
# ca-edge, ca-serve, both certificate identities, the migrate job, ca-frontend, named secret
# operators and readers, and the default deployer. None of them holds a role on the delivery vault,
# and no built-in role is granted there.
run "delivery_vault_no_other_principal" {
  command = apply

  variables {
    # Derived from frontend_custom_domain's hostname.
    oidc_redirect_uri = null
    edge              = { image = "masterly.azurecr.io/mirror/envoy:v1.40.2@sha256:1111111111111111111111111111111111111111111111111111111111111111" }
    frontend_custom_domain = {
      hostname                        = "masterly.example.com"
      certificate_key_vault_secret_id = "https://kv-customer-certs.vault.azure.net/secrets/masterly-example-com"
      key_vault_id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-customer-certs/providers/Microsoft.KeyVault/vaults/kv-customer-certs"
    }
    edge_custom_domain = {
      hostname                        = "api.masterly.example.com"
      certificate_key_vault_secret_id = "https://kv-customer-certs.vault.azure.net/secrets/api-masterly-example-com"
      key_vault_id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-customer-certs/providers/Microsoft.KeyVault/vaults/kv-customer-certs"
    }
    key_vault_secret_operator_object_ids = ["e1e1e1e1-e1e1-e1e1-e1e1-e1e1e1e1e1e1"]
    key_vault_secret_reader_object_ids   = ["abababab-abab-abab-abab-abababababab"]
  }

  # The inputs took effect: each of those principals holds a grant somewhere.
  assert {
    condition = (
      length(azurerm_role_assignment.edge_certificate_reader) == 1 &&
      length(azurerm_role_assignment.frontend_certificate_reader) == 1 &&
      length(azurerm_role_assignment.acr_pull_edge) == 1 &&
      length(azurerm_role_assignment.kv_secrets_user_migrate) > 0 &&
      length(azurerm_role_assignment.kv_secrets_user_frontend) > 0 &&
      keys(azurerm_role_assignment.kv_secrets_officer_deployer) == ["e1e1e1e1-e1e1-e1e1-e1e1-e1e1e1e1e1e1"] &&
      keys(azurerm_role_assignment.kv_secrets_reader) == ["abababab-abab-abab-abab-abababababab"]
    )
    error_message = "The edge, certificate, migrate, frontend, operator and reader principals must each hold a grant elsewhere, or this run proves nothing."
  }

  # Every grant on the delivery vault, in the whole module, names the apps or workers identity, is
  # assigned by id (no built-in role) and is one of the two delivery roles.
  assert {
    condition = alltrue([
      for ra in concat(
        azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
        azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
        azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
        values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
        azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve,
        values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
        azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
        azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : (
        contains(["aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"], ra.principal_id) &&
        ra.role_definition_name == "(assigned by id)" &&
        contains([azurerm_role_definition.delivery_writer[0].role_definition_resource_id, azurerm_role_definition.delivery_reader[0].role_definition_resource_id], ra.role_definition_id)
      )
      if ra.scope == azurerm_key_vault.delivery[0].id || startswith(ra.scope, "${azurerm_key_vault.delivery[0].id}/")
    ])
    error_message = "Only the apps and workers identities may hold a role on the delivery vault, and only the two delivery roles: no frontend, migrate, edge, serve or certificate identity, secret operator or reader, the default deployer, or any built-in role."
  }

  # The delivery roles reach the delivery vault alone, and the apps and workers identities alone.
  assert {
    condition = (
      toset([
        for ra in concat(azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers) :
        "${ra.scope}|${ra.principal_id}"
        ]) == toset([
        "${azurerm_key_vault.delivery[0].id}|aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
        "${azurerm_key_vault.delivery[0].id}|bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
      ]) &&
      length([
        for ra in concat(
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
        ) : ra if contains([azurerm_role_definition.delivery_writer[0].role_definition_resource_id, azurerm_role_definition.delivery_reader[0].role_definition_resource_id], ra.role_definition_id)
      ]) == 0
    )
    error_message = "The delivery grants must be on the delivery vault and name the apps and workers identities alone, and no other grant may carry a delivery role."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- The DNS zone, injected ----------------------------------------------------------------------

run "delivery_vault_private_endpoint_uses_the_injected_zone" {
  command = apply

  variables {
    key_vault_private_dns_zone_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-hub-dns/providers/Microsoft.Network/privateDnsZones/privatelink.vaultcore.azure.net"
  }

  assert {
    condition = (
      length(azurerm_private_dns_zone.key_vault) == 0 &&
      length(azurerm_private_endpoint.key_vault_delivery) == 1 &&
      tolist(azurerm_private_endpoint.key_vault_delivery[0].private_dns_zone_group[0].private_dns_zone_ids) == tolist([var.key_vault_private_dns_zone_id])
    )
    error_message = "With key_vault_private_dns_zone_id set, the delivery vault's private endpoint must use that zone, and the module must create no Key Vault zone."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- The name, with the longest prefix -----------------------------------------------------------

run "delivery_vault_name_fits_with_a_long_prefix" {
  command = apply

  variables {
    name_prefix = "masterlyprodsweden123"
  }

  assert {
    condition = (
      azurerm_key_vault.delivery[0].name == "kvd-masterlyprods-a1b2c3" &&
      length(azurerm_key_vault.delivery[0].name) <= 24 &&
      azurerm_key_vault.delivery[0].name != azurerm_key_vault.this[0].name &&
      azurerm_key_vault.delivery[0].name != azurerm_key_vault.audit[0].name &&
      endswith(azurerm_key_vault.delivery[0].name, "-${random_string.install.result}")
    )
    error_message = "With a 21-character name_prefix the delivery vault's name must be at most 24 characters, carry the install suffix and differ from the main and audit vaults'."
  }

  assert {
    condition = (
      azurerm_role_definition.delivery_writer[0].name == "Masterly delivery secrets writer (masterlyprodsweden123-a1b2c3)" &&
      azurerm_role_definition.delivery_reader[0].name == "Masterly delivery secrets reader (masterlyprodsweden123-a1b2c3)"
    )
    error_message = "The delivery roles' names must carry the prefix and the install suffix."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# A prefix whose 13-character cut ends in a hyphen: Azure refuses "--" in a vault name.
run "delivery_vault_name_drops_a_trailing_hyphen_at_the_cut" {
  command = apply

  variables {
    name_prefix = "masterly-dev-eu"
  }

  assert {
    condition = (
      azurerm_key_vault.delivery[0].name == "kvd-masterly-dev-a1b2c3" &&
      !strcontains(azurerm_key_vault.delivery[0].name, "--") &&
      azurerm_key_vault.delivery[0].name != azurerm_key_vault.this[0].name &&
      azurerm_key_vault.delivery[0].name != azurerm_key_vault.audit[0].name
    )
    error_message = "A name_prefix cut at a hyphen must not leave two hyphens in a row in the delivery vault's name."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- Demo: public, with an allowlist entry for ca-api and ca-workers ----------------------------

run "delivery_vault_demo_is_public_and_allowlisted_for_api_and_workers" {
  command = apply

  # Demo takes no migrate job; caj-migrate's allowlist entries are still derived.
  variables {
    mode               = "demo"
    migrations         = "start"
    enable_diagnostics = true
  }

  assert {
    condition = (
      length(azurerm_key_vault.delivery) == 1 &&
      azurerm_key_vault.delivery[0].public_network_access_enabled &&
      azurerm_key_vault.delivery[0].public_network_access_enabled == azurerm_key_vault.this[0].public_network_access_enabled &&
      azurerm_key_vault.delivery[0].network_acls[0].default_action == "Allow" &&
      !azurerm_key_vault.delivery[0].purge_protection_enabled &&
      azurerm_key_vault.delivery[0].rbac_authorization_enabled &&
      length(azurerm_private_endpoint.key_vault_delivery) == 0 &&
      length(azurerm_monitor_diagnostic_setting.key_vault_delivery) == 1
    )
    error_message = "In demo the delivery vault must be public like the main vault, RBAC, with no purge protection and no private endpoint, and a diagnostic setting wherever the main vault has one."
  }

  assert {
    condition = (
      local.outbound_workload_entries["ca-api"]["delivery-key-vault"].destination == "kvd-masterly-a1b2c3.vault.azure.net" &&
      local.outbound_workload_entries["ca-api"]["delivery-key-vault"].protocol == "TCP" &&
      local.outbound_workload_entries["ca-api"]["delivery-key-vault"].ports == ["443"] &&
      local.outbound_workload_entries["ca-workers"]["delivery-key-vault"].destination == "kvd-masterly-a1b2c3.vault.azure.net" &&
      local.outbound_workload_entries["ca-workers"]["delivery-key-vault"].ports == ["443"] &&
      !contains(keys(local.outbound_workload_entries["ca-frontend"]), "delivery-key-vault") &&
      !contains(keys(local.outbound_workload_entries["caj-migrate"]), "delivery-key-vault") &&
      !contains(keys(local.outbound_workload_entries["ca-edge"]), "delivery-key-vault") &&
      contains(keys(local.outbound_workload_entries["ca-frontend"]), "key-vault") &&
      contains(keys(local.outbound_workload_entries["caj-migrate"]), "key-vault")
    )
    error_message = "In demo ca-api and ca-workers must list the delivery vault's FQDN on TCP 443, and ca-frontend, ca-edge and caj-migrate must not."
  }

  # ca-workers runs as its own identity here (password auth in demo), and reads; ca-api only writes.
  assert {
    condition = (
      local.workers_own_identity &&
      azurerm_role_assignment.delivery_kv_reader_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      length(azurerm_role_assignment.delivery_kv_reader) == 0 &&
      azurerm_role_assignment.delivery_kv_writer[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      local.workers_env["MASTERLY_DELIVERY_KEYVAULT_URL"] == "https://kvd-masterly-a1b2c3.vault.azure.net/"
    )
    error_message = "In demo with ca-workers on its own identity, the delivery reader grant must be its, ca-api's identity must hold the writer alone, and its env must carry the delivery vault's URI."
  }
}
