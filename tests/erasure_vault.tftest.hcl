# The erasure vault (keyvault.tf, azurerm_key_vault.erasure; ADR 0081, ADR 0120's erasure
# amendment): a fourth vault reserved for the erasure signing key, suppression key and mark of each
# Environment, its private endpoint and diagnostic setting, the grants on it and to whom (with
# ca-workers, and with the worker pools in its place), MASTERLY_ERASURE_KEYVAULT_URL on ca-api and
# ca-workers and never on ca-frontend or caj-migrate, its outbound allowlist entry, the apps'
# ordering after its grants, and the erasure_key_vault_uri output.
#
# Applies, in its own file, for the reason workers_identity.tftest.hcl gives: the grants' scopes are
# the vaults' ids, computed, so at plan they are unknown on Terraform 1.10. Each vault and each role
# the module defines gets a distinct id here (the shared mock gives every vault the same one), and
# every identity a distinct principal, so a grant on the wrong vault, of the wrong role or to the
# wrong identity fails. The signing keys role carries keys/sign and secrets/setSecret: whoever holds
# it on this vault can forge an erasure listing, replace the suppression key or move the mark, so its
# holder and scope are asserted exactly, by principal id, role definition id and scope.

mock_provider "azurerm" {
  source = "./tests/mocks/migrate"

  # The shared mock gives every resource group the data group's id: the apps group gets its own, so a
  # role defined on or assignable within it fails the data-group asserts below.
  override_resource {
    target = azurerm_resource_group.aca
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca"
    }
  }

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

  override_resource {
    target = azurerm_key_vault.erasure
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kve-masterly-a1b2c3"
      vault_uri = "https://kve-masterly-a1b2c3.vault.azure.net/"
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
    target = azurerm_role_definition.erasure_secret_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000005"
    }
  }

  override_resource {
    target = azurerm_role_definition.delivery_writer
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000006"
    }
  }

  override_resource {
    target = azurerm_role_definition.delivery_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000007"
    }
  }

  # The custom-domain run binds certificates; these ids are parsed by the provider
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

# ca-serve's audit identity, created with ca-serve's roles on database_auth = "entra" (identity.tf).
override_module {
  target  = module.serve_audit_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve-audit", principal_id = "5a5a5a5a-5a5a-5a5a-5a5a-5a5a5a5a5a5a", client_id = "5a5a5a5a-5a5a-5a5a-5a5a-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve-audit" }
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
  # its warning, check.builtin_auth_opted_out_in_production, except refusals.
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

# --- Application release prerequisite, and the docs ---------------------------------------------

run "erasure_vault_documentation_requires_application_release_support" {
  command = plan

  variables {
    mode             = "demo"
    migrations       = "start"
    enable_key_vault = false
  }

  # The erasure vault's own README section, its paragraph in docs/identity.md, and the changelog
  # after release folding: each says the boundary protects only once a release reads the URL, and
  # what holds until then.
  assert {
    condition = alltrue([
      for section in [
        try(regex("(?s)### Erasure vault\n(.*?)\n## ", file("${path.module}/README.md"))[0], ""),
        try(regex("(?s)\\*\\*Erasure vault\\.\\*\\*(.*?)\n\n", file("${path.module}/docs/identity.md"))[0], ""),
        join("\n", concat([file("${path.module}/CHANGELOG.md")], [for fragment in fileset(path.module, "changelog.d/*.md") : file("${path.module}/${fragment}")]))
        ] : alltrue([
          for qualifier in [
            "only once an application release reads `MASTERLY_ERASURE_KEYVAULT_URL`",
            "Until then, the erasure names remain in the main vault under its existing grants.",
          ] : strcontains(replace(section, "/\\s+/", " "), qualifier)
      ])
    ])
    error_message = "Erasure-vault documentation must state that protection requires an application release reading MASTERLY_ERASURE_KEYVAULT_URL and that until then the erasure names remain in the main vault under its existing grants."
  }

  # The README section names the grants and the irreversible purge protection; the backup note and
  # docs/networking.md name the vault.
  assert {
    condition = (
      alltrue([
        for phrase in ["signing keys", "signing key reader", "erasure secret reader", "irreversible", "`worker_pools`"] :
        strcontains(replace(try(regex("(?s)### Erasure vault\n(.*?)\n## ", file("${path.module}/README.md"))[0], ""), "/\\s+/", " "), phrase)
      ]) &&
      strcontains(try(regex("(?s)### Erasure keys belong in your secret backup\n(.*?)\n### ", file("${path.module}/README.md"))[0], ""), "erasure vault") &&
      strcontains(file("${path.module}/docs/networking.md"), "erasure vault")
    )
    error_message = "The README's erasure vault section must name its grants, the irreversible purge protection and worker_pools; the backup note and docs/networking.md must name the erasure vault."
  }

  # The worker pools' two grants are named in the README section, the whole "Erasure vault" part of
  # docs/identity.md (its grants are in the second paragraph) and docs/scaling.md, each beside the
  # core pool's main-vault role, which stays until a release reads the erasure vault.
  assert {
    condition = alltrue([
      for doc in [
        {
          text = try(regex("(?s)### Erasure vault\n(.*?)\n## ", file("${path.module}/README.md"))[0], "")
          phrases = [
            "With `worker_pools`, the integration pool's identity holds that secret reader role too, and no other role there.",
            "The core pool's identity holds `Masterly signing keys` there, and no other pool's does.",
            "The integration pool's identity holds `Masterly erasure secret reader` there (`getSecret` alone,",
            "The core pool's `Masterly signing keys` on the main vault stays until an application release reads the erasure vault.",
          ]
        },
        {
          text = try(regex("(?s)\\*\\*Erasure vault\\.\\*\\*(.*?)\n\n\\*\\*The signing keys need", file("${path.module}/docs/identity.md"))[0], "")
          phrases = [
            "one identity holds the signing keys role (create, read and sign keys; get and set secrets): `id-<prefix>-workers`, or with `worker_pools` the core pool's, `id-<prefix>-workers-core`.",
            "`id-<prefix>-workers-integration`, holds the erasure secret reader role there and nothing else:",
            "The core pool's signing keys role on the main vault stays until an application release reads the erasure vault.",
          ]
        },
        {
          text = file("${path.module}/docs/scaling.md")
          phrases = [
            "| The signing keys role on the main vault, on the audit vault and on the erasure vault | yes | no |",
            "| The erasure secret reader role (`getSecret` alone) on the erasure vault | no | yes |",
            "`core`'s signing keys role on the main vault stays until an application release reads the erasure vault.",
          ]
        },
      ] : alltrue([for phrase in doc.phrases : strcontains(replace(doc.text, "/\\s+/", " "), phrase)])
    ])
    error_message = "README \"Erasure vault\", docs/identity.md and docs/scaling.md must each name the core pool's signing keys role and the integration pool's erasure secret reader role on the erasure vault, and say core's main-vault role stays until an application release reads that vault."
  }

  # And none of them, nor the unreleased changelog, still says that no pool is granted there.
  assert {
    condition = alltrue([
      for text in concat(
        [for f in ["README.md", "docs/identity.md", "docs/scaling.md"] : file("${path.module}/${f}")],
        [for fragment in fileset(path.module, "changelog.d/*.md") : file("${path.module}/${fragment}")],
        ) : alltrue([
          for stale in [
            "no pool holds a",
            "no pool is granted",
            "no identity holds `Masterly signing keys`",
            "grant there comes in a later",
            "grant on it comes in a later",
            "pool's grant arrives in a later",
            "the only identity that holds it there",
            "`id-<prefix>-workers` alone holds",
            "any role on the erasure vault (",
          ] : !strcontains(replace(text, "/\\s+/", " "), stale)
      ])
    ])
    error_message = "The docs and the unreleased changelog must not say that no pool holds a role on the erasure vault, or that the core pool's grant there comes later."
  }
}

# --- The vault off -------------------------------------------------------------------------------

run "erasure_vault_off_plans_nothing" {
  command = plan

  variables {
    mode             = "demo"
    migrations       = "start"
    enable_key_vault = false
  }

  assert {
    condition = (
      length(azurerm_key_vault.erasure) == 0 &&
      length(azurerm_private_endpoint.key_vault_erasure) == 0 &&
      length(azurerm_monitor_diagnostic_setting.key_vault_erasure) == 0 &&
      length(azurerm_role_definition.erasure_secret_reader) == 0 &&
      length(azurerm_role_assignment.erasure_kv_signing_key_reader) + length(azurerm_role_assignment.erasure_kv_secret_reader) + length(azurerm_role_assignment.erasure_kv_signing_keys_workers) == 0 &&
      output.erasure_key_vault_uri == null &&
      !contains(keys(local.api_env), "MASTERLY_ERASURE_KEYVAULT_URL") &&
      !contains(keys(local.workers_env), "MASTERLY_ERASURE_KEYVAULT_URL") &&
      alltrue([for w, m in local.outbound_workload_entries : !contains(keys(m), "erasure-key-vault")])
    )
    error_message = "With enable_key_vault off the module must plan no erasure vault, endpoint, diagnostic setting, role or grant, set no MASTERLY_ERASURE_KEYVAULT_URL, and output null."
  }
}

# --- Production, migrations = "job", ca-workers on its own identity ------------------------------

run "erasure_vault_production_with_workers_own_identity" {
  command = apply

  # The vault: RBAC, the main vault's retention, purge protection and closed network posture.
  assert {
    condition = (
      length(azurerm_key_vault.erasure) == 1 &&
      azurerm_key_vault.erasure[0].resource_group_name == azurerm_resource_group.data.name &&
      azurerm_key_vault.erasure[0].rbac_authorization_enabled &&
      azurerm_key_vault.erasure[0].soft_delete_retention_days == var.key_vault_soft_delete_retention_days &&
      azurerm_key_vault.erasure[0].purge_protection_enabled &&
      azurerm_key_vault.erasure[0].network_acls[0].bypass == "AzureServices" &&
      azurerm_key_vault.erasure[0].network_acls[0].default_action == "Deny" &&
      azurerm_key_vault.erasure[0].name == "kve-masterly-a1b2c3" &&
      length(azurerm_key_vault.erasure[0].name) >= 3 &&
      length(azurerm_key_vault.erasure[0].name) <= 24 &&
      length(toset([azurerm_key_vault.this[0].name, azurerm_key_vault.audit[0].name, azurerm_key_vault.delivery[0].name, azurerm_key_vault.erasure[0].name])) == 4
    )
    error_message = "In production the erasure vault must be RBAC, keep the main vault's soft-delete retention, arm purge protection, default-deny, and carry a 3-24 character name of its own."
  }

  # The deployer firewall is the main vault's alone: key_vault_deployer_ip_rules is set in this
  # file, and opens the main vault's public endpoint to that address, but the erasure vault, which
  # Terraform writes nothing into, keeps its public endpoint off and lists no address.
  assert {
    condition = (
      azurerm_key_vault.this[0].public_network_access_enabled &&
      tolist(azurerm_key_vault.this[0].network_acls[0].ip_rules) == tolist(["203.0.113.7"]) &&
      !azurerm_key_vault.erasure[0].public_network_access_enabled &&
      length(azurerm_key_vault.erasure[0].network_acls[0].ip_rules) == 0
    )
    error_message = "In production the erasure vault's public endpoint must stay off and list no IP rule, whatever key_vault_deployer_ip_rules opens on the main vault."
  }

  # Its private endpoint, in the main vault's privatelink zone, on the same subnet, and no second
  # zone or VNet link.
  assert {
    condition = (
      length(azurerm_private_endpoint.key_vault_erasure) == 1 &&
      azurerm_private_endpoint.key_vault_erasure[0].name == "pe-masterly-kv-erasure" &&
      azurerm_private_endpoint.key_vault_erasure[0].private_service_connection[0].private_connection_resource_id == azurerm_key_vault.erasure[0].id &&
      tolist(azurerm_private_endpoint.key_vault_erasure[0].private_service_connection[0].subresource_names) == tolist(["vault"]) &&
      azurerm_private_endpoint.key_vault_erasure[0].subnet_id == azurerm_private_endpoint.key_vault[0].subnet_id &&
      tolist(azurerm_private_endpoint.key_vault_erasure[0].private_dns_zone_group[0].private_dns_zone_ids) == tolist([local.key_vault_dns_zone_id]) &&
      tolist(azurerm_private_endpoint.key_vault_erasure[0].private_dns_zone_group[0].private_dns_zone_ids) == tolist([azurerm_private_dns_zone.key_vault[0].id]) &&
      length(azurerm_private_dns_zone.key_vault) == 1 &&
      length(azurerm_private_dns_zone_virtual_network_link.key_vault) == 1
    )
    error_message = "In production the erasure vault must have a private endpoint (subresource vault) on the private endpoints subnet, in the main vault's privatelink zone, and no second zone or VNet link."
  }

  # No zone or link under another name either: the module declares the six zones and seven links it
  # declared before the erasure vault (environment, key_vault, servicebus, postgres, redis, registry,
  # and the extra links), and the erasure endpoint uses the main vault's zone group.
  assert {
    condition = (
      length(regexall("(?m)^resource \"azurerm_private_dns_zone\" \"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 6 &&
      length(regexall("(?m)^resource \"azurerm_private_dns_zone_virtual_network_link\" \"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 7 &&
      tolist(azurerm_private_endpoint.key_vault_erasure[0].private_dns_zone_group[0].private_dns_zone_ids) == tolist(azurerm_private_endpoint.key_vault[0].private_dns_zone_group[0].private_dns_zone_ids)
    )
    error_message = "The erasure vault adds no private DNS zone or VNet link: its endpoint uses the main vault's Key Vault zone."
  }

  # Its audit log, wherever the main vault's is sent.
  assert {
    condition = (
      length(azurerm_monitor_diagnostic_setting.key_vault) == 1 &&
      length(azurerm_monitor_diagnostic_setting.key_vault_erasure) == 1 &&
      azurerm_monitor_diagnostic_setting.key_vault_erasure[0].target_resource_id == azurerm_key_vault.erasure[0].id &&
      azurerm_monitor_diagnostic_setting.key_vault_erasure[0].log_analytics_workspace_id == azurerm_monitor_diagnostic_setting.key_vault[0].log_analytics_workspace_id &&
      [for l in azurerm_monitor_diagnostic_setting.key_vault_erasure[0].enabled_log : l.category] == ["AuditEvent"] &&
      [for m in azurerm_monitor_diagnostic_setting.key_vault_erasure[0].enabled_metric : m.category] == ["AllMetrics"]
    )
    error_message = "The erasure vault must send AuditEvent and AllMetrics to the main vault's workspace wherever the main vault does."
  }

  # The roles. The erasure secret reader holds getSecret alone, with no control-plane action, no
  # not_* list and no wildcard, named per install and assignable only in the data resource group.
  # The signing keys role is ADR 0120's five, and the signing key reader keys/read alone.
  assert {
    condition = (
      tolist(azurerm_role_definition.erasure_secret_reader[0].permissions[0].data_actions) == tolist(["Microsoft.KeyVault/vaults/secrets/getSecret/action"]) &&
      length(azurerm_role_definition.erasure_secret_reader[0].permissions[0].actions) == 0 &&
      try(length(azurerm_role_definition.erasure_secret_reader[0].permissions[0].not_actions), 0) == 0 &&
      try(length(azurerm_role_definition.erasure_secret_reader[0].permissions[0].not_data_actions), 0) == 0 &&
      !anytrue([for a in concat(tolist(azurerm_role_definition.erasure_secret_reader[0].permissions[0].data_actions), tolist(azurerm_role_definition.erasure_secret_reader[0].permissions[0].actions)) : strcontains(a, "*")]) &&
      strcontains(azurerm_role_definition.erasure_secret_reader[0].name, random_string.install.result) &&
      azurerm_role_definition.erasure_secret_reader[0].name == "Masterly erasure secret reader (masterly-a1b2c3)" &&
      azurerm_role_definition.erasure_secret_reader[0].scope == azurerm_resource_group.data.id &&
      tolist(azurerm_role_definition.erasure_secret_reader[0].assignable_scopes) == tolist([azurerm_resource_group.data.id]) &&
      toset(azurerm_role_definition.signing_keys[0].permissions[0].data_actions) == toset([
        "Microsoft.KeyVault/vaults/keys/create/action",
        "Microsoft.KeyVault/vaults/keys/read",
        "Microsoft.KeyVault/vaults/keys/sign/action",
        "Microsoft.KeyVault/vaults/secrets/getSecret/action",
        "Microsoft.KeyVault/vaults/secrets/setSecret/action",
      ]) &&
      length(azurerm_role_definition.signing_keys[0].permissions[0].data_actions) == 5 &&
      length(azurerm_role_definition.signing_keys[0].permissions[0].actions) == 0 &&
      tolist(azurerm_role_definition.signing_key_reader[0].permissions[0].data_actions) == tolist(["Microsoft.KeyVault/vaults/keys/read"]) &&
      length(azurerm_role_definition.signing_key_reader[0].permissions[0].actions) == 0
    )
    error_message = "erasure_secret_reader must hold exactly secrets/getSecret/action, no actions, no not_* list and no wildcard, carry the install suffix and be scoped and assignable in the data resource group alone; signing_keys must be ADR 0120's five data actions and signing_key_reader keys/read alone."
  }

  # The source of the role, too: no not_* list or wildcard is written into it.
  assert {
    condition = (
      !strcontains(regex("(?s)resource \"azurerm_role_definition\" \"erasure_secret_reader\" \\{.*?\\n\\}\\n", file("${path.module}/keyvault.tf")), "not_") &&
      !strcontains(regex("(?s)resource \"azurerm_role_definition\" \"erasure_secret_reader\" \\{.*?\\n\\}\\n", file("${path.module}/keyvault.tf")), "*")
    )
    error_message = "The erasure secret reader role's source must carry no not_actions, not_data_actions or wildcard."
  }

  # Threat, a compromised ca-api forges a listing, replaces the suppression key or moves the mark:
  # every grant in the module scoped to the erasure vault, together, is exactly the apps identity's
  # signing key reader and erasure secret reader and id-<prefix>-workers' signing keys role.
  assert {
    condition = toset([
      for ra in concat(
        azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
        azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
        azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
        values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
        azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
        values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
        azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
        azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
      ) : "${ra.principal_id}|${ra.role_definition_name}|${ra.role_definition_id}"
      if ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")
      ]) == toset([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.signing_key_reader[0].role_definition_resource_id}",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id}",
      "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}",
    ])
    error_message = "On the erasure vault the apps identity must hold exactly the signing key reader and erasure secret reader, id-<prefix>-workers alone the signing keys role, and no other principal or built-in role any grant."
  }

  # Each grant by address: its scope is the erasure vault's id exactly, its role and principal the
  # ones named, and the workers grant carries no condition (the vault holds no install-* names).
  assert {
    condition = (
      local.workers_own_identity &&
      length(module.workers_identity) == 1 &&
      azurerm_role_assignment.erasure_kv_signing_key_reader[0].scope == azurerm_key_vault.erasure[0].id &&
      azurerm_role_assignment.erasure_kv_signing_key_reader[0].role_definition_id == azurerm_role_definition.signing_key_reader[0].role_definition_resource_id &&
      azurerm_role_assignment.erasure_kv_signing_key_reader[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      azurerm_role_assignment.erasure_kv_secret_reader[0].scope == azurerm_key_vault.erasure[0].id &&
      azurerm_role_assignment.erasure_kv_secret_reader[0].role_definition_id == azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id &&
      azurerm_role_assignment.erasure_kv_secret_reader[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      azurerm_role_assignment.erasure_kv_signing_keys_workers[0].scope == azurerm_key_vault.erasure[0].id &&
      azurerm_role_assignment.erasure_kv_signing_keys_workers[0].role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id &&
      azurerm_role_assignment.erasure_kv_signing_keys_workers[0].principal_id == module.workers_identity[0].principal_id &&
      azurerm_role_assignment.erasure_kv_signing_keys_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_role_assignment.erasure_kv_signing_keys_workers[0].condition == null
    )
    error_message = "Each erasure_kv_* grant must be scoped to the erasure vault's id exactly, with its own role and principal; the workers grant carries no condition."
  }

  # The erasure secret reader is granted nowhere but the erasure vault.
  assert {
    condition = length([
      for ra in concat(
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
        azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
        azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
        azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
      ) : ra if ra.role_definition_id == azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id && ra.scope != azurerm_key_vault.erasure[0].id
    ]) == 0
    error_message = "The erasure secret reader role must be granted on the erasure vault alone."
  }

  # Threat, an erasure grant reaches BYO-DB strings, app secrets or audit objects: Terraform writes
  # no secret or key into the erasure vault (every secret it writes is in the main vault), and the
  # module's source names the erasure vault's id only in its grants (three in the root, and the scope
  # passed to the worker pools' grants module), endpoint and diagnostic setting.
  assert {
    condition = (
      alltrue([for s in values(azurerm_key_vault_secret.install) : s.key_vault_id == azurerm_key_vault.this[0].id]) &&
      alltrue([for s in concat(azurerm_key_vault_secret.migrate_api_role_password, azurerm_key_vault_secret.migrate_workers_role_password) : s.key_vault_id == azurerm_key_vault.this[0].id]) &&
      length(regexall("resource \"azurerm_key_vault_key\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 0 &&
      length(regexall("key_vault_id\\s*=\\s*azurerm_key_vault\\.erasure", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 0 &&
      length(regexall("azurerm_key_vault\\.erasure\\[0\\]\\.id", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 6
    )
    error_message = "No azurerm_key_vault_secret or azurerm_key_vault_key may target the erasure vault, and its id may appear only in its three root grants, once in module.worker_pool_grants (the pools' grants), in its private endpoint and in its diagnostic setting."
  }

  # Threat, the default deployer on the erasure vault: Terraform writes nothing there, so the
  # identity running it holds Secrets Officer on the main vault and nothing on this one.
  assert {
    condition = (
      contains(keys(azurerm_role_assignment.kv_secrets_officer_deployer), "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee") &&
      alltrue([for ra in values(azurerm_role_assignment.kv_secrets_officer_deployer) : ra.scope == azurerm_key_vault.this[0].id])
    )
    error_message = "The default deployer must hold Secrets Officer on the main vault alone, and nothing on the erasure vault."
  }

  # The upgrade adds only: the main vault's grants keep their scope, role and principal, and the
  # main vault keeps its own settings.
  assert {
    condition = (
      azurerm_key_vault.this[0].name == "kv-masterly-a1b2c3" &&
      azurerm_key_vault.this[0].rbac_authorization_enabled &&
      azurerm_key_vault.this[0].purge_protection_enabled &&
      azurerm_role_assignment.kv_app_secrets[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_app_secrets[0].role_definition_id == azurerm_role_definition.app_secrets[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_key_reader[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_signing_key_reader[0].role_definition_id == azurerm_role_definition.signing_key_reader[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_key_reader[0].principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" &&
      azurerm_role_assignment.kv_signing_keys_workers[0].scope == azurerm_key_vault.this[0].id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id &&
      azurerm_role_assignment.kv_signing_keys_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_role_assignment.kv_signing_keys_workers[0].condition == local.install_secret_conditions["workers_signing_keys"]
    )
    error_message = "The main vault and its grants must keep their scope, role, principal and condition beside the erasure vault's."
  }

  # MASTERLY_ERASURE_KEYVAULT_URL on ca-api and ca-workers, never on ca-frontend or caj-migrate.
  assert {
    condition = (
      local.api_env["MASTERLY_ERASURE_KEYVAULT_URL"] == azurerm_key_vault.erasure[0].vault_uri &&
      local.workers_env["MASTERLY_ERASURE_KEYVAULT_URL"] == azurerm_key_vault.erasure[0].vault_uri &&
      local.api_env["MASTERLY_ERASURE_KEYVAULT_URL"] == "https://kve-masterly-a1b2c3.vault.azure.net/" &&
      local.api_env["MASTERLY_KEYVAULT_URL"] == azurerm_key_vault.this[0].vault_uri &&
      contains(module.api.env_names, "MASTERLY_ERASURE_KEYVAULT_URL") &&
      contains(module.workers[0].env_names, "MASTERLY_ERASURE_KEYVAULT_URL") &&
      !contains(module.frontend.env_names, "MASTERLY_ERASURE_KEYVAULT_URL") &&
      !contains(keys(local.frontend_env), "MASTERLY_ERASURE_KEYVAULT_URL") &&
      !contains(keys(local.migrate_env), "MASTERLY_ERASURE_KEYVAULT_URL") &&
      length(azurerm_container_app_job.migrate) == 1 &&
      !contains([for e in azurerm_container_app_job.migrate[0].template[0].container[0].env : e.name], "MASTERLY_ERASURE_KEYVAULT_URL")
    )
    error_message = "MASTERLY_ERASURE_KEYVAULT_URL must be the erasure vault's URI on ca-api and ca-workers, and absent from ca-frontend and caj-migrate."
  }

  # In production the vault is reached over its private endpoint: no allowlist entry, and the front
  # subnet's NSG exception never names the erasure vault's endpoint.
  assert {
    condition = (
      alltrue([for w, m in local.outbound_workload_entries : !contains(keys(m), "erasure-key-vault")]) &&
      !strcontains(file("${path.module}/network.tf"), "azurerm_private_endpoint.key_vault_erasure")
    )
    error_message = "In production no workload may list the erasure vault, and the front subnet's NSG rule must not name its private endpoint."
  }

  # ca-api and ca-workers are updated only after their grants on the erasure vault and its private
  # endpoint exist. The lists are read from the source, with comments stripped.
  assert {
    condition = (
      alltrue([
        for a in ["azurerm_role_assignment.erasure_kv_signing_key_reader", "azurerm_role_assignment.erasure_kv_secret_reader", "azurerm_private_endpoint.key_vault_erasure"] :
        strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nmodule \"api\" \\{.*?\\n\\}\\n", file("${path.module}/main.tf")))[0], "/#[^\\n]*/", ""), "${a},")
      ]) &&
      alltrue([
        for a in ["azurerm_role_assignment.erasure_kv_signing_keys_workers", "azurerm_private_endpoint.key_vault_erasure"] :
        strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nmodule \"workers\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "${a},")
      ])
    )
    error_message = "module.api must depend on its erasure vault grants, and module.workers on its signing keys grant there, and both on the erasure vault's private endpoint."
  }

  # The worker pools, as the audit and delivery vaults' endpoints: they carry the URL, so they start
  # only once the vault's private path exists.
  assert {
    condition = (
      strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nmodule \"worker_pool\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "azurerm_private_endpoint.key_vault_erasure,") &&
      strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nresource \"azurerm_container_app_job\" \"worker_pool_run_to_completion\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "azurerm_private_endpoint.key_vault_erasure,")
    )
    error_message = "The worker pools (module.worker_pool and the run-to-completion jobs) must depend on the erasure vault's private endpoint."
  }

  assert {
    condition = (
      output.erasure_key_vault_uri == azurerm_key_vault.erasure[0].vault_uri &&
      length(toset([output.erasure_key_vault_uri, output.key_vault_uri, output.audit_key_vault_uri, output.delivery_key_vault_uri])) == 4
    )
    error_message = "erasure_key_vault_uri must be the erasure vault's URI, not another vault's."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- The same grants on each database shape ------------------------------------------------------

# migrations = "start" with database_auth = "password".
run "erasure_vault_start_on_password" {
  command = apply

  expect_failures = [check.production_migrations_at_start, check.builtin_auth_opted_out_in_production]

  variables {
    migrations    = "start"
    database_auth = "password"
  }

  assert {
    condition = (
      local.workers_own_identity &&
      length(module.workers_identity) == 1 &&
      toset([
        for ra in concat(
          azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : "${ra.principal_id}|${ra.role_definition_name}|${ra.role_definition_id}"
        if ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")
        ]) == toset([
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.signing_key_reader[0].role_definition_resource_id}",
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id}",
        "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}",
      ])
    )
    error_message = "On start with password, the apps identity must hold exactly the erasure vault's two read roles and id-<prefix>-workers alone its signing keys role."
  }
}

# migrations = "start" with database_auth = "entra" on the starter server: the last shape that kept
# ca-workers on the apps identity through 0.28.0. It runs as its own here too, so ca-api never holds
# the signing keys role on the erasure vault.
run "erasure_vault_start_on_entra" {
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
      length(module.workers_identity) == 1 &&
      toset([
        for ra in concat(
          azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : "${ra.principal_id}|${ra.role_definition_name}|${ra.role_definition_id}"
        if ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")
        ]) == toset([
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.signing_key_reader[0].role_definition_resource_id}",
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id}",
        "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}",
      ])
    )
    error_message = "On start with entra, the apps identity must hold exactly the erasure vault's two read roles and id-<prefix>-workers alone its signing keys role."
  }
}

# A BYO-DB install (external_database_url), with migrations = "job".
run "erasure_vault_byo_database" {
  command = apply

  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    external_database_url = "postgresql+asyncpg://masterly:pw@pg.example.com:5432/postgres?ssl=require"
  }

  assert {
    condition = (
      local.workers_own_identity &&
      length(module.workers_identity) == 1 &&
      toset([
        for ra in concat(
          azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : "${ra.principal_id}|${ra.role_definition_name}|${ra.role_definition_id}"
        if ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")
        ]) == toset([
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.signing_key_reader[0].role_definition_resource_id}",
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id}",
        "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}",
      ])
    )
    error_message = "On BYO-DB, the apps identity must hold exactly the erasure vault's two read roles and id-<prefix>-workers alone its signing keys role."
  }

  # The BYO-DB connection string is a secret in the main vault, never in the erasure vault.
  assert {
    condition = (
      contains(keys(azurerm_key_vault_secret.install), "database-url") &&
      alltrue([for s in values(azurerm_key_vault_secret.install) : s.key_vault_id == azurerm_key_vault.this[0].id])
    )
    error_message = "On BYO-DB the database URL must be a secret in the main vault, and no install secret may be written to the erasure vault."
  }
}

# --- Threat: no other principal ------------------------------------------------------------------

# Every other identity the module creates, and every principal an input names, present at once:
# ca-edge, ca-serve, both certificate identities, the migrate job, named secret operators and
# readers, and the deployer. None of them holds a role on the erasure vault.
run "erasure_vault_no_other_principal" {
  command = apply

  variables {
    # Derived from frontend_custom_domain's hostname.
    oidc_redirect_uri = null
    serve_image       = "masterly.azurecr.io/release/serve:v0.138.0"
    # ca-serve with migrations = "job" on the starter server needs the api image whose migrate job
    # creates ca-serve's roles (identity.tf, api_image_input_floors).
    api_image = "masterly.azurecr.io/release/api:v0.146.0"
    edge      = { image = "masterly.azurecr.io/mirror/envoy:v1.40.2@sha256:1111111111111111111111111111111111111111111111111111111111111111" }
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
      length(azurerm_role_assignment.acr_pull_serve) == 1 &&
      length(azurerm_role_assignment.kv_secrets_user_migrate) > 0 &&
      length(azurerm_role_assignment.kv_secrets_user_frontend) > 0 &&
      keys(azurerm_role_assignment.kv_secrets_officer_deployer) == ["e1e1e1e1-e1e1-e1e1-e1e1-e1e1e1e1e1e1"] &&
      keys(azurerm_role_assignment.kv_secrets_reader) == ["abababab-abab-abab-abab-abababababab"]
    )
    error_message = "The edge, serve, certificate, migrate, frontend, operator and reader principals must each hold a grant elsewhere, or this run proves nothing."
  }

  assert {
    condition = length([
      for ra in concat(
        azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
        azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
        azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
        values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
        azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
        values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
        azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
        azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
      ) : ra
      if(ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")) && !contains([
        "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
        "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
      ], ra.principal_id)
    ]) == 0
    error_message = "No frontend, migrate, edge, serve or certificate identity, secret operator or reader, or the deployer may hold a role on the erasure vault: only the apps and workers identities."
  }

  # And by name: none of those principals holds any grant on the erasure vault.
  assert {
    condition = length([
      for ra in concat(
        azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
        azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
        azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
        values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
        azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
        values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
        azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
        azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
      ) : ra
      if(ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")) && contains([
        "ffffffff-ffff-ffff-ffff-ffffffffffff",
        "dddddddd-dddd-dddd-dddd-dddddddddddd",
        "99999999-9999-9999-9999-999999999999",
        "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e",
        "cccccccc-cccc-cccc-cccc-cccccccccccc",
        "12121212-1212-1212-1212-121212121212",
        "e1e1e1e1-e1e1-e1e1-e1e1-e1e1e1e1e1e1",
        "abababab-abab-abab-abab-abababababab",
        "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee",
      ], ra.principal_id)
    ]) == 0
    error_message = "No frontend, migrate, edge, serve or certificate identity, secret operator or reader, or the default deployer may hold a role on the erasure vault."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- The DNS zone, injected ----------------------------------------------------------------------

run "erasure_vault_private_endpoint_uses_the_injected_zone" {
  command = apply

  variables {
    key_vault_private_dns_zone_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-hub-dns/providers/Microsoft.Network/privateDnsZones/privatelink.vaultcore.azure.net"
  }

  assert {
    condition = (
      length(azurerm_private_dns_zone.key_vault) == 0 &&
      length(azurerm_private_dns_zone_virtual_network_link.key_vault) == 0 &&
      length(azurerm_private_endpoint.key_vault_erasure) == 1 &&
      azurerm_private_endpoint.key_vault_erasure[0].private_service_connection[0].private_connection_resource_id == azurerm_key_vault.erasure[0].id &&
      tolist(azurerm_private_endpoint.key_vault_erasure[0].private_service_connection[0].subresource_names) == tolist(["vault"]) &&
      tolist(azurerm_private_endpoint.key_vault_erasure[0].private_dns_zone_group[0].private_dns_zone_ids) == tolist([var.key_vault_private_dns_zone_id]) &&
      tolist(azurerm_private_endpoint.key_vault_erasure[0].private_dns_zone_group[0].private_dns_zone_ids) == tolist([local.key_vault_dns_zone_id])
    )
    error_message = "With key_vault_private_dns_zone_id set, the erasure vault's private endpoint must use that zone, and the module must create no Key Vault zone or VNet link."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- The name, with the longest prefix -----------------------------------------------------------

run "erasure_vault_name_fits_with_a_long_prefix" {
  command = apply

  variables {
    name_prefix = "masterlyprodsweden123"
  }

  assert {
    condition = (
      azurerm_key_vault.erasure[0].name == "kve-masterlyprods-a1b2c3" &&
      length(azurerm_key_vault.erasure[0].name) >= 3 &&
      length(azurerm_key_vault.erasure[0].name) <= 24 &&
      length(toset([azurerm_key_vault.this[0].name, azurerm_key_vault.audit[0].name, azurerm_key_vault.delivery[0].name, azurerm_key_vault.erasure[0].name])) == 4 &&
      endswith(azurerm_key_vault.erasure[0].name, "-${random_string.install.result}")
    )
    error_message = "With a 21-character name_prefix the erasure vault's name must be 3-24 characters, carry the install suffix and differ from the main, audit and delivery vaults' names."
  }

  assert {
    condition     = azurerm_role_definition.erasure_secret_reader[0].name == "Masterly erasure secret reader (masterlyprodsweden123-a1b2c3)"
    error_message = "The erasure secret reader role's name must carry the prefix and the install suffix."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# A prefix whose 13-character cut ends in a hyphen: Azure refuses "--" in a vault name.
run "erasure_vault_name_drops_a_trailing_hyphen_at_the_cut" {
  command = apply

  variables {
    name_prefix = "masterly-dev-eu"
  }

  assert {
    condition = (
      azurerm_key_vault.erasure[0].name == "kve-masterly-dev-a1b2c3" &&
      !strcontains(azurerm_key_vault.erasure[0].name, "--") &&
      length(azurerm_key_vault.erasure[0].name) <= 24 &&
      length(toset([azurerm_key_vault.this[0].name, azurerm_key_vault.audit[0].name, azurerm_key_vault.delivery[0].name, azurerm_key_vault.erasure[0].name])) == 4
    )
    error_message = "A name_prefix cut at a hyphen must not leave two hyphens in a row in the erasure vault's name, which must differ from the other vaults' names."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- Production, diagnostics off -----------------------------------------------------------------

run "erasure_vault_has_no_diagnostic_setting_where_the_main_vault_has_none" {
  command = apply

  variables {
    enable_diagnostics = false
  }

  assert {
    condition = (
      length(azurerm_monitor_diagnostic_setting.key_vault) == 0 &&
      length(azurerm_monitor_diagnostic_setting.key_vault_erasure) == 0 &&
      length(azurerm_key_vault.erasure) == 1
    )
    error_message = "With diagnostics off neither vault may have a diagnostic setting, and the erasure vault must still be planned."
  }

  expect_failures = [check.builtin_auth_opted_out_in_production]
}

# --- Demo: public, with an allowlist entry for ca-api and ca-workers ----------------------------

run "erasure_vault_demo_is_public_and_allowlisted_for_api_and_workers" {
  command = apply

  # Demo takes no migrate job; caj-migrate's allowlist entries are still derived. Diagnostics are
  # off by default in demo, so they are turned on here to see the erasure vault's setting follow.
  variables {
    mode               = "demo"
    migrations         = "start"
    enable_diagnostics = true
  }

  assert {
    condition = (
      length(azurerm_key_vault.erasure) == 1 &&
      azurerm_key_vault.erasure[0].rbac_authorization_enabled &&
      azurerm_key_vault.erasure[0].public_network_access_enabled &&
      azurerm_key_vault.erasure[0].public_network_access_enabled == azurerm_key_vault.this[0].public_network_access_enabled &&
      azurerm_key_vault.erasure[0].network_acls[0].default_action == "Allow" &&
      length(azurerm_key_vault.erasure[0].network_acls[0].ip_rules) == 0 &&
      !azurerm_key_vault.erasure[0].purge_protection_enabled &&
      azurerm_key_vault.erasure[0].soft_delete_retention_days == var.key_vault_soft_delete_retention_days &&
      length(azurerm_private_endpoint.key_vault_erasure) == 0 &&
      length(azurerm_monitor_diagnostic_setting.key_vault) == 1 &&
      length(azurerm_monitor_diagnostic_setting.key_vault_erasure) == 1 &&
      azurerm_monitor_diagnostic_setting.key_vault_erasure[0].target_resource_id == azurerm_key_vault.erasure[0].id
    )
    error_message = "In demo the erasure vault must be RBAC and public like the main vault, with no purge protection and no private endpoint, and a diagnostic setting wherever the main vault has one."
  }

  assert {
    condition = (
      local.outbound_workload_entries["ca-api"]["erasure-key-vault"].destination == "kve-masterly-a1b2c3.vault.azure.net" &&
      local.outbound_workload_entries["ca-api"]["erasure-key-vault"].destination == "${azurerm_key_vault.erasure[0].name}.vault.azure.net" &&
      local.outbound_workload_entries["ca-api"]["erasure-key-vault"].protocol == "TCP" &&
      local.outbound_workload_entries["ca-api"]["erasure-key-vault"].ports == ["443"] &&
      local.outbound_workload_entries["ca-workers"]["erasure-key-vault"].destination == "kve-masterly-a1b2c3.vault.azure.net" &&
      local.outbound_workload_entries["ca-workers"]["erasure-key-vault"].ports == ["443"] &&
      !contains(keys(local.outbound_workload_entries["ca-frontend"]), "erasure-key-vault") &&
      !contains(keys(local.outbound_workload_entries["caj-migrate"]), "erasure-key-vault") &&
      !contains(keys(local.outbound_workload_entries["ca-edge"]), "erasure-key-vault")
    )
    error_message = "In demo ca-api and ca-workers must list the erasure vault's FQDN on TCP 443, and ca-frontend, caj-migrate and ca-edge must not."
  }

  # ca-workers runs as its own identity here (password auth in demo), and holds the signing grant.
  assert {
    condition = (
      local.workers_own_identity &&
      azurerm_role_assignment.erasure_kv_signing_keys_workers[0].principal_id == "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" &&
      azurerm_role_assignment.erasure_kv_signing_keys_workers[0].scope == azurerm_key_vault.erasure[0].id &&
      local.workers_env["MASTERLY_ERASURE_KEYVAULT_URL"] == "https://kve-masterly-a1b2c3.vault.azure.net/"
    )
    error_message = "In demo with ca-workers on its own identity, the signing keys grant on the erasure vault must be its, and its env must carry the erasure vault's URI."
  }
}

# --- Demo with both pools: ca-api's two reads, core's signing keys, integration's getSecret -----

# Threats: a pool other than core forges an erasure listing, replaces the suppression key or moves
# the mark; or the core role falls back to ca-api. With worker_pools and enable_workers = false, the
# core pool's identity alone holds signing_keys on the erasure vault, the integration pool's holds
# getSecret alone, and ca-api's identity its two read roles.
run "erasure_vault_with_pools_grants_core_signing_and_integration_get_secret" {
  command = apply

  # Distinct principals: core c0c0, integration 1a1a.
  override_module {
    target  = module.worker_pool_identity["core"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core", principal_id = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", client_id = "c0c0c0c0-c0c0-c0c0-c0c0-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-core" }
  }

  override_module {
    target  = module.worker_pool_identity["integration"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-integration", principal_id = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a", client_id = "1a1a1a1a-1a1a-1a1a-1a1a-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-integration" }
  }

  variables {
    mode               = "demo"
    migrations         = "start"
    enable_workers     = false
    enable_service_bus = false
    database_auth      = "password"
    worker_pools = {
      core        = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
      integration = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    }
  }

  assert {
    condition = (
      length(azurerm_key_vault.erasure) == 1 &&
      length(module.workers) == 0 &&
      length(module.worker_pool) == 2 &&
      length(azurerm_role_assignment.erasure_kv_signing_keys_workers) == 0 &&
      module.worker_pool_identity["core"].principal_id == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0" &&
      module.worker_pool_identity["integration"].principal_id == "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" &&
      local.api_env["MASTERLY_ERASURE_KEYVAULT_URL"] == "https://kve-masterly-a1b2c3.vault.azure.net/"
    )
    error_message = "Both pools must run in place of ca-workers, each with its own principal, with no ca-workers grant on the erasure vault, or this run proves nothing."
  }

  # Every role assignment on the erasure vault, the root's and both pools' together, is exactly these
  # four. A sorted list, not a set, so a second grant of the same role fails too.
  assert {
    condition = sort([
      for ra in concat(
        [
          for ra in concat(
            azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
            azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
            azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
            azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
            azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
            values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
            azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
            values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
            azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
            azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
            azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
          ) : { scope = ra.scope, role_definition_name = ra.role_definition_name, role_definition_id = ra.role_definition_id, principal_id = ra.principal_id }
        ],
        [
          for ra in concat(module.worker_pool_grants["core"].role_assignments, module.worker_pool_grants["integration"].role_assignments) :
          { scope = ra.scope, role_definition_name = ra.role_definition_name, role_definition_id = ra.role_definition_id, principal_id = ra.principal_id }
        ],
      ) : "${ra.principal_id}|${ra.role_definition_name}|${ra.role_definition_id}|${ra.scope}"
      if ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")
      ]) == sort([
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.signing_key_reader[0].role_definition_resource_id}|${azurerm_key_vault.erasure[0].id}",
      "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa|(assigned by id)|${azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id}|${azurerm_key_vault.erasure[0].id}",
      "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0|(assigned by id)|${azurerm_role_definition.signing_keys[0].role_definition_resource_id}|${azurerm_key_vault.erasure[0].id}",
      "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a|(assigned by id)|${azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id}|${azurerm_key_vault.erasure[0].id}",
    ])
    error_message = "With both pools, the erasure vault's role assignments must be exactly ca-api's signing key reader and erasure secret reader, the core pool's signing keys role and the integration pool's erasure secret reader."
  }

  # Threat, the integration pool gains a key action or a write on the erasure names: its one grant
  # there is the erasure secret reader role, unconditioned, and that role is getSecret alone.
  assert {
    condition = (
      [
        for ra in module.worker_pool_grants["integration"].role_assignments : "${ra.principal_id}|${ra.role_definition_id}|${ra.scope}|${coalesce(ra.condition, "no condition")}"
        if ra.scope == azurerm_key_vault.erasure[0].id || startswith(ra.scope, "${azurerm_key_vault.erasure[0].id}/")
        ] == [
        "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a|${azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id}|${azurerm_key_vault.erasure[0].id}|no condition",
      ] &&
      tolist(azurerm_role_definition.erasure_secret_reader[0].permissions[0].data_actions) == tolist(["Microsoft.KeyVault/vaults/secrets/getSecret/action"]) &&
      length(azurerm_role_definition.erasure_secret_reader[0].permissions[0].actions) == 0 &&
      length([for ra in module.worker_pool_grants["integration"].role_assignments : ra if ra.role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id]) == 0
    )
    error_message = "The integration pool's only role on the erasure vault must be the erasure secret reader, whose data actions are exactly secrets/getSecret/action, and it must hold the signing keys role nowhere."
  }

  # The core pool's signing keys role: once on each of the main, audit and erasure vaults, and
  # nowhere else. The main vault's grant keeps its install-* condition; the other two have none.
  assert {
    condition = (
      sort([
        for ra in module.worker_pool_grants["core"].role_assignments : "${ra.principal_id}|${ra.scope}|${coalesce(ra.condition, "no condition")}"
        if ra.role_definition_id == azurerm_role_definition.signing_keys[0].role_definition_resource_id
        ]) == sort([
        "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0|${azurerm_key_vault.this[0].id}|${local.worker_pool_install_secret_conditions["core"].signing_keys}",
        "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0|${azurerm_key_vault.audit[0].id}|no condition",
        "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0|${azurerm_key_vault.erasure[0].id}|no condition",
      ]) &&
      strcontains(local.worker_pool_install_secret_conditions["core"].signing_keys, "install-")
    )
    error_message = "The core pool's identity must hold the signing keys role exactly once on each of the main vault (with its install-* condition), the audit vault and the erasure vault (both without a condition)."
  }

  # Threat, the grant spreads: the erasure secret reader is assigned on the erasure vault alone, the
  # pools' grants included, and no root role assignment names a pool's principal.
  assert {
    condition = (
      length([
        for ra in concat(
          azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader, azurerm_role_assignment.acr_pull_edge,
          azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
          azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve,
          azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_keys_workers,
          azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
          values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
          azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
          values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
          azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
          azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
        ) : ra
        if contains(["c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a"], ra.principal_id) ||
        (ra.role_definition_id == azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id && ra.scope != azurerm_key_vault.erasure[0].id)
      ]) == 0 &&
      length([
        for ra in concat(module.worker_pool_grants["core"].role_assignments, module.worker_pool_grants["integration"].role_assignments) : ra
        if ra.role_definition_id == azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id && ra.scope != azurerm_key_vault.erasure[0].id
      ]) == 0
    )
    error_message = "The erasure secret reader role must be granted on the erasure vault alone, by the root and by the pools' grants, and no root role assignment may name a pool's principal."
  }
}

# --- Demo without workers: refused ----------------------------------------------------------------

# With enable_workers off and no worker pools the loop would run in ca-api, and ca-api's identity
# would need the signing keys role on the erasure vault. The plan refuses the vault without a
# workers process (workers.tf, enable_workers), so the core role never falls back to ca-api.
run "erasure_vault_without_workers_is_refused" {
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
