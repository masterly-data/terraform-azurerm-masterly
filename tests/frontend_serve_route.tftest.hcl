# ca-frontend's half of the serve route switch (ADR 0120 §2): browse and export go to ca-serve,
# everything else to ca-api. The BFF reads MASTERLY_SERVE_BASE_URL as ca-serve's origin and
# MASTERLY_SERVE_AUDIENCE as the audience of the workload token it presents there; with the URL
# unset it sends everything to ca-api (masterly-application-frontend MAS-3196). The module sets
# both on local.serve_gate_recorded (identity.tf) alone, the gate ca-edge's serve routes switch on
# (edge.tftest.hcl), and the audience only with ca-api's gate on (builtin_auth_api) as well.
#
# Plans only (mock providers; nothing reaches Azure), with the fixtures of serve.tftest.hcl's
# "serve gate" runs. The serve identity is overridden for the whole file, so serve_env's values are
# known wherever ca-serve exists.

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
  target  = module.serve_identity
  outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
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

  # ca-frontend's platform gate, in every run: production needs it (or a recorded opt-out), and the
  # serve audience depends on it. ca-api's gate (builtin_auth_api) is set per run.
  builtin_auth = {
    tenant_id = "00000000-0000-0000-0000-000000000000"
    client_id = "22222222-2222-2222-2222-222222222222"
  }
  builtin_auth_client_secret = "test-only-not-a-secret"
}

# --- Gate not recorded: the BFF keeps calling ca-api for everything --------------------------------
#
# Threat, an ungated image gets traffic: with the gate not recorded, ca-frontend gets neither the
# serve origin nor the serve audience, so no browse or export call reaches a serve image that has not
# passed its gate.

# No serve image at all: no ca-serve, no gate.
run "frontend_has_no_serve_route_without_a_serve_image" {
  command = plan

  assert {
    condition = (
      !local.serve_app &&
      !local.serve_gate_recorded &&
      !contains(keys(local.frontend_env), "MASTERLY_SERVE_BASE_URL") &&
      !contains(keys(local.frontend_env), "MASTERLY_SERVE_AUDIENCE") &&
      local.frontend_env["MASTERLY_API_BASE_URL"] == "http://ca-api"
    )
    error_message = "With no serve image there must be no ca-serve and no recorded gate, and ca-frontend must get neither MASTERLY_SERVE_BASE_URL nor MASTERLY_SERVE_AUDIENCE, and keep MASTERLY_API_BASE_URL = http://ca-api."
  }
}

# serve_image with serve_gate_passed unset, and ca-api's gate on: the frontend gets ca-api's
# audience, so the serve audience's absence is the serve gate's doing, not builtin_auth_api's.
run "frontend_has_no_serve_route_for_serve_image_with_the_gate_unset" {
  command = plan

  variables {
    serve_image      = "masterly.azurecr.io/release/serve:v0.138.0"
    builtin_auth_api = true
  }

  assert {
    condition = (
      local.serve_app &&
      !local.serve_gate_recorded &&
      local.frontend_env["MASTERLY_API_AUDIENCE"] == "22222222-2222-2222-2222-222222222222" &&
      !contains(keys(local.frontend_env), "MASTERLY_SERVE_BASE_URL") &&
      !contains(keys(local.frontend_env), "MASTERLY_SERVE_AUDIENCE")
    )
    error_message = "With serve_image set and serve_gate_passed unset, ca-frontend must get neither MASTERLY_SERVE_BASE_URL nor MASTERLY_SERVE_AUDIENCE, even with builtin_auth_api = true."
  }
}

# Demo with a release recording the gate: there is no ca-serve, so no gate.
run "frontend_has_no_serve_route_in_demo_with_a_gated_release" {
  command = plan

  # The api image at the floor of "start" on the file's "entra" (identity.tf, api_image_floor).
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
    condition = (
      !local.serve_gate_recorded &&
      !contains(keys(local.frontend_env), "MASTERLY_SERVE_BASE_URL") &&
      !contains(keys(local.frontend_env), "MASTERLY_SERVE_AUDIENCE")
    )
    error_message = "With mode = \"demo\" and a release recording serve_gate_passed, ca-frontend must get neither MASTERLY_SERVE_BASE_URL nor MASTERLY_SERVE_AUDIENCE."
  }
}

# --- Gate recorded: browse and export go to ca-serve ------------------------------------------------

# Default placement: the short name, the host ca-edge's serve cluster uses. ca-api's origin is
# unchanged.
run "frontend_serve_route_is_the_short_name_with_the_gate_recorded" {
  command = plan

  variables {
    serve_image       = "masterly.azurecr.io/release/serve:v0.138.0"
    serve_gate_passed = true
  }

  assert {
    condition = (
      local.serve_gate_recorded &&
      local.frontend_env["MASTERLY_SERVE_BASE_URL"] == "http://ca-serve" &&
      local.frontend_env["MASTERLY_SERVE_BASE_URL"] == "http://${local.edge_serve_upstream_host}" &&
      local.frontend_env["MASTERLY_API_BASE_URL"] == local.api_internal_origin &&
      local.frontend_env["MASTERLY_API_BASE_URL"] == "http://ca-api"
    )
    error_message = "With serve_image and serve_gate_passed = true, ca-frontend's MASTERLY_SERVE_BASE_URL must be http://ca-serve, and MASTERLY_API_BASE_URL must stay local.api_internal_origin."
  }
}

# The same with the gate recorded by the release itself (no explicit image).
run "frontend_serve_route_is_set_for_a_gated_release_in_production" {
  command = plan

  override_module {
    target  = module.release_channel
    outputs = { version = "9.9.9", images = { api = "masterly.azurecr.io/release/api:v0.138.0", frontend = "masterly.azurecr.io/release/frontend:v0.0.0", serve = "masterly.azurecr.io/release/serve@sha256:8888888888888888888888888888888888888888888888888888888888888888" }, serve_gate_passed = true }
  }

  assert {
    condition = (
      local.serve_gate_recorded &&
      local.frontend_env["MASTERLY_SERVE_BASE_URL"] == "http://ca-serve" &&
      local.frontend_env["MASTERLY_API_BASE_URL"] == local.api_internal_origin
    )
    error_message = "With a release recording serve_gate_passed in production, ca-frontend's MASTERLY_SERVE_BASE_URL must be http://ca-serve, and MASTERLY_API_BASE_URL must stay local.api_internal_origin."
  }
}

# Threat, origin drift to the external form (404 from the ACA proxy): with ca-api (and so ca-serve)
# in the app environment, the origin is https://ca-serve.<app default domain>, built from the
# environment's default domain (mocked here), never from module.serve's fqdn.
run "frontend_serve_route_uses_the_app_default_domain_in_the_app_environment" {
  command = plan

  variables {
    serve_image          = "masterly.azurecr.io/release/serve:v0.138.0"
    serve_gate_passed    = true
    edge                 = {}
    frontend_environment = "front"
    edge_environment     = "front"
    api_environment      = "app"
  }

  override_module {
    target  = module.environments["app"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/managedEnvironments/aca-masterly-app", default_domain = "app-3c4d.swedencentral.azurecontainerapps.io", static_ip_address = "10.30.6.10" }
  }

  assert {
    condition = (
      local.serve_gate_recorded &&
      local.frontend_env["MASTERLY_SERVE_BASE_URL"] == "https://ca-serve.app-3c4d.swedencentral.azurecontainerapps.io" &&
      local.frontend_env["MASTERLY_SERVE_BASE_URL"] == "https://${local.edge_serve_upstream_host}" &&
      local.frontend_env["MASTERLY_API_BASE_URL"] == local.api_internal_origin &&
      local.frontend_env["MASTERLY_API_BASE_URL"] == "https://ca-api.app-3c4d.swedencentral.azurecontainerapps.io"
    )
    error_message = "With api_environment = \"app\" and the gate recorded, ca-frontend's MASTERLY_SERVE_BASE_URL must be https://ca-serve.<app default domain>, the edge's serve host, and MASTERLY_API_BASE_URL must stay local.api_internal_origin."
  }

  assert {
    condition = (
      strcontains(regex("serve_internal_origin\\s*=[^\\n]*", file("${path.module}/environment.tf")), "module.environments[\"app\"].default_domain") &&
      !strcontains(regex("serve_internal_origin\\s*=[^\\n]*", file("${path.module}/environment.tf")), "fqdn") &&
      !strcontains(regex("serve_internal_origin\\s*=[^\\n]*", file("${path.module}/environment.tf")), "module.serve")
    )
    error_message = "local.serve_internal_origin must be built from the app environment's default domain, never from module.serve's fqdn."
  }
}

# The origin names no output of module.serve (the run above), so the env does not order the two apps.
# module "frontend" names module.serve in its depends_on instead: in an apply that creates ca-serve
# and records its gate at once, ca-frontend's revision must not roll before ca-serve exists. Read
# from the source with comments stripped: a plan does not show an ordering.
run "frontend_revision_waits_for_ca_serve" {
  command = plan

  assert {
    condition = length(regexall(
      "(?m)^\\s*module\\.serve,\\s*$",
      replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)module \"frontend\" \\{(.*?)\\n\\}", file("${path.module}/main.tf"))[0])[0], "/#[^\\n]*/", ""),
    )) == 1
    error_message = "module \"frontend\" must name module.serve in its depends_on, so ca-frontend's revision (which is given ca-serve's origin once the gate is recorded) is created or updated after ca-serve."
  }
}

# --- The serve audience -----------------------------------------------------------------------------

# Threat, audience drift or widening: with the gate recorded and ca-api's gate on, the audience the
# BFF requests for ca-serve is exactly the one ca-serve verifies, builtin_auth.client_id.
run "frontend_serve_audience_is_the_one_ca_serve_verifies" {
  command = plan

  variables {
    serve_image       = "masterly.azurecr.io/release/serve:v0.138.0"
    serve_gate_passed = true
    builtin_auth_api  = true
  }

  assert {
    condition = (
      local.serve_gate_recorded &&
      local.frontend_env["MASTERLY_SERVE_AUDIENCE"] == local.serve_env["MASTERLY_WORKLOAD_API_AUDIENCE"] &&
      local.serve_env["MASTERLY_WORKLOAD_API_AUDIENCE"] == var.builtin_auth.client_id &&
      local.frontend_env["MASTERLY_SERVE_AUDIENCE"] == "22222222-2222-2222-2222-222222222222" &&
      local.frontend_env["MASTERLY_SERVE_BASE_URL"] == "http://ca-serve" &&
      !contains(keys(local.serve_env), "MASTERLY_SERVE_AUDIENCE")
    )
    error_message = "With the gate recorded and builtin_auth_api = true, ca-frontend's MASTERLY_SERVE_AUDIENCE must equal ca-serve's MASTERLY_WORKLOAD_API_AUDIENCE and builtin_auth.client_id, and ca-serve must carry no MASTERLY_SERVE_AUDIENCE."
  }
}

# builtin_auth set but ca-api's gate off: the route switches, but there is no workload token, so no
# audience.
run "frontend_has_no_serve_audience_with_builtin_auth_api_unset" {
  command = plan

  variables {
    serve_image       = "masterly.azurecr.io/release/serve:v0.138.0"
    serve_gate_passed = true
  }

  assert {
    condition = (
      local.serve_gate_recorded &&
      local.frontend_env["MASTERLY_SERVE_BASE_URL"] == "http://ca-serve" &&
      !contains(keys(local.frontend_env), "MASTERLY_SERVE_AUDIENCE") &&
      !contains(keys(local.frontend_env), "MASTERLY_API_AUDIENCE")
    )
    error_message = "With the gate recorded and builtin_auth_api unset, ca-frontend must get MASTERLY_SERVE_BASE_URL but no MASTERLY_SERVE_AUDIENCE."
  }
}
