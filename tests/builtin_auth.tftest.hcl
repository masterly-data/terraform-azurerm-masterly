# Container Apps built-in authentication (builtin-auth.tf).
#
# Branch coverage for the module's variable guards and conditional resources (mock providers, no
# cloud access; runs in CI via `terraform test`). One of the per-concern plan files
# (MAS-4478): add a run to the file of the concern it asserts on.
#
# Every plan file starts with the same two parts: the shared azurerm mock data in tests/mocks/install,
# and the same variables block below. Copy both into a new file, and change a value in every plan
# file at once (tests/README.md). A run's own `variables` block overrides the file's.

mock_provider "azurerm" {
  source = "./tests/mocks/install"
}
mock_provider "random" {}
mock_provider "azapi" {}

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
}

# --- Container Apps built-in authentication (builtin_auth) --------------------------------

run "builtin_auth_is_absent_by_default" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
  }

  assert {
    condition     = length(azapi_resource.builtin_auth) == 0
    error_message = "With builtin_auth unset, no app may get a built-in auth configuration."
  }

  assert {
    condition = (
      !contains(module.api.value_secret_names, "microsoft-provider-authentication-secret") &&
      !contains(module.frontend.value_secret_names, "microsoft-provider-authentication-secret")
    )
    error_message = "With builtin_auth unset, neither app may carry the built-in auth client secret."
  }
}

run "builtin_auth_gates_the_frontend_only" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    enable_workers        = true
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition     = toset(keys(azapi_resource.builtin_auth)) == toset(["frontend"])
    error_message = "builtin_auth must configure built-in auth on ca-frontend only, under the key \"frontend\" that earlier versions used."
  }

  assert {
    condition = (
      azapi_resource.builtin_auth["frontend"].name == "current" &&
      azapi_resource.builtin_auth["frontend"].type == "Microsoft.App/containerApps/authConfigs@2026-07-01"
    )
    error_message = "The frontend's auth configuration must be authConfigs/current at 2025-01-01, as in earlier versions, or the upgrade replaces it."
  }

  # The body as 0.19.0 and 0.19.1 planned it for the frontend, with one difference made on
  # purpose: /api/healthz in excludedPaths, so a gateway's health probe gets 200. That is the
  # only update to ca-frontend's gate on upgrade; any other difference is one this version must
  # not make.
  assert {
    condition = jsonencode(azapi_resource.builtin_auth["frontend"].body) == jsonencode({
      properties = {
        platform = {
          enabled = true
        }
        globalValidation = {
          unauthenticatedClientAction = "RedirectToLoginPage"
          excludedPaths               = ["/api/healthz"]
          redirectToProvider          = "azureactivedirectory"
        }
        identityProviders = {
          azureActiveDirectory = {
            registration = {
              clientId                = "22222222-2222-2222-2222-222222222222"
              clientSecretSettingName = "microsoft-provider-authentication-secret"
              openIdIssuer            = "https://login.microsoftonline.com/11111111-1111-1111-1111-111111111111/v2.0"
            }
            validation = {
              allowedAudiences = []
              defaultAuthorizationPolicy = {
                allowedApplications = ["22222222-2222-2222-2222-222222222222"]
              }
            }
          }
        }
      }
    })
    error_message = "The frontend's auth configuration body must be 0.19.1's plus /api/healthz: redirect to Entra sign-in, only /api/healthz excluded by default, and only its own registration's tokens admitted."
  }

  assert {
    condition     = length(local.builtin_auth_ignored_api_entries) == 0
    error_message = "With no api entries set, the deprecation warning must not fire."
  }

  assert {
    condition     = !local.builtin_auth_leaves_published_api_ungated
    error_message = "With the api internal, the published-api warning must not fire."
  }

  assert {
    condition = (
      contains(module.api.value_secret_names, "microsoft-provider-authentication-secret") &&
      contains(module.frontend.value_secret_names, "microsoft-provider-authentication-secret") &&
      !contains(module.workers[0].value_secret_names, "microsoft-provider-authentication-secret")
    )
    error_message = "The built-in auth client secret must stay on ca-api as well as ca-frontend, so that upgrading changes neither app, and never reach ca-workers, which has no ingress."
  }
}

# With the app ids known and builtin_auth_api unset (the default), nothing built-in auth
# configures may name ca-api as its parent. azapi_resource.builtin_auth is the module's only
# authConfigs resource. builtin_auth_api.tftest.hcl covers the switch turned on.
run "builtin_auth_configures_nothing_on_ca_api" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  override_module {
    target = module.api
    outputs = {
      id                        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-api"
      name                      = "ca-api"
      fqdn                      = "ca-api.internal.example.swedencentral.azurecontainerapps.io"
      memory                    = "1Gi"
      ingress_external          = false
      ingress_allow_insecure    = true
      ingress_allowed_ip_ranges = []
    }
  }

  override_module {
    target = module.frontend
    outputs = {
      id                        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
      name                      = "ca-frontend"
      fqdn                      = "ca-frontend.example.swedencentral.azurecontainerapps.io"
      memory                    = "1Gi"
      ingress_external          = true
      ingress_allow_insecure    = false
      ingress_allowed_ip_ranges = []
    }
  }

  assert {
    condition = length([
      for k, r in azapi_resource.builtin_auth : k
      if r.parent_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-api"
    ]) == 0
    error_message = "No built-in auth configuration may target ca-api: builtin_auth gates ca-frontend only."
  }

  assert {
    condition = (
      length(azapi_resource.builtin_auth) == 1 &&
      azapi_resource.builtin_auth["frontend"].parent_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
    )
    error_message = "builtin_auth must configure exactly one auth configuration, on ca-frontend."
  }
}

# The api entries are deprecated and ignored: setting them still plans, configures nothing on
# ca-api, leaves the frontend's configuration as it would be without them, and warns.
run "builtin_auth_ignores_the_api_entries_with_a_warning" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id                = "11111111-1111-1111-1111-111111111111"
      client_id                = "22222222-2222-2222-2222-222222222222"
      api_allowed_applications = ["33333333-3333-3333-3333-333333333333"]
      api_allowed_audiences    = ["api://masterly-api"]
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition     = toset(keys(azapi_resource.builtin_auth)) == toset(["frontend"])
    error_message = "The deprecated api entries must not bring back a configuration on ca-api."
  }

  assert {
    condition = (
      jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.identityProviders.azureActiveDirectory.validation.allowedAudiences) == jsonencode([]) &&
      jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.identityProviders.azureActiveDirectory.validation.defaultAuthorizationPolicy.allowedApplications) == jsonencode(["22222222-2222-2222-2222-222222222222"])
    )
    error_message = "The deprecated api entries must not reach the frontend's configuration."
  }

  expect_failures = [check.builtin_auth_api_entries_are_ignored]
}

# With edge, the requested external api ingress is ignored. The frontend remains the only
# platform gate while builtin_auth_api is unset, and there is no published api to warn about.
run "builtin_auth_with_edge_warns_only_about_ignored_api_ingress" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    api_ingress_external  = true
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  override_module {
    target = module.api
    outputs = {
      id                        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-api"
      name                      = "ca-api"
      fqdn                      = "ca-api.example.swedencentral.azurecontainerapps.io"
      memory                    = "1Gi"
      ingress_external          = false
      ingress_allow_insecure    = true
      ingress_allowed_ip_ranges = []
    }
  }

  override_module {
    target = module.frontend
    outputs = {
      id                        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
      name                      = "ca-frontend"
      fqdn                      = "ca-frontend.example.swedencentral.azurecontainerapps.io"
      memory                    = "1Gi"
      ingress_external          = true
      ingress_allow_insecure    = false
      ingress_allowed_ip_ranges = []
    }
  }

  assert {
    condition     = !local.builtin_auth_leaves_published_api_ungated
    error_message = "With edge, api_ingress_external = true must not cause an ungated-published-api warning."
  }

  assert {
    condition = (
      toset(keys(azapi_resource.builtin_auth)) == toset(["frontend"]) &&
      length([
        for k, r in azapi_resource.builtin_auth : k
        if r.parent_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-api"
      ]) == 0
    )
    error_message = "Requesting external api ingress must not bring back a built-in auth configuration on ca-api."
  }

  expect_failures = [check.api_ingress_external_is_ignored_with_edge]
}

run "builtin_auth_excluded_paths_reach_the_frontend" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id               = "11111111-1111-1111-1111-111111111111"
      client_id               = "22222222-2222-2222-2222-222222222222"
      frontend_excluded_paths = ["/", "/login"]
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition     = jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.globalValidation.excludedPaths) == jsonencode(["/api/healthz", "/", "/login"])
    error_message = "frontend_excluded_paths must reach ca-frontend's configuration, as given, after /api/healthz."
  }
}

# The frontend's gate always lets ca-frontend's liveness path through, so a gateway's health
# probe gets 200, and nothing else when frontend_excluded_paths is unset: no wildcard, no prefix,
# and not /api/readyz, which calls ca-api. ca-api's and ca-edge's lists are not touched.
run "builtin_auth_frontend_always_exempts_healthz_only" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition = (
      jsonencode(local.builtin_auth_frontend_excluded_paths) == jsonencode(["/api/healthz"]) &&
      jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.globalValidation.excludedPaths) == jsonencode(["/api/healthz"])
    )
    error_message = "With frontend_excluded_paths unset, ca-frontend must exclude exactly [\"/api/healthz\"]."
  }

  assert {
    condition = (
      alltrue([for p in azapi_resource.builtin_auth["frontend"].body.properties.globalValidation.excludedPaths : !strcontains(p, "*")]) &&
      !contains(azapi_resource.builtin_auth["frontend"].body.properties.globalValidation.excludedPaths, "/api/readyz")
    )
    error_message = "ca-frontend's excluded paths must hold no wildcard and never /api/readyz."
  }

  assert {
    condition     = jsonencode(local.builtin_auth_api_excluded_paths) == jsonencode([])
    error_message = "The /api/healthz exemption is ca-frontend's alone: ca-api's excluded paths must stay empty."
  }
}

# A customer's paths come after /api/healthz, in the order given.
run "builtin_auth_frontend_excluded_paths_follow_healthz" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id               = "11111111-1111-1111-1111-111111111111"
      client_id               = "22222222-2222-2222-2222-222222222222"
      frontend_excluded_paths = ["/", "/start"]
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition     = jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.globalValidation.excludedPaths) == jsonencode(["/api/healthz", "/", "/start"])
    error_message = "frontend_excluded_paths = [\"/\", \"/start\"] must give exactly [\"/api/healthz\", \"/\", \"/start\"]."
  }
}

# A customer entry repeating /api/healthz is dropped: the path stays first, once.
run "builtin_auth_frontend_excluded_paths_drop_a_repeated_healthz" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id               = "11111111-1111-1111-1111-111111111111"
      client_id               = "22222222-2222-2222-2222-222222222222"
      frontend_excluded_paths = ["/", "/api/healthz"]
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition     = jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.globalValidation.excludedPaths) == jsonencode(["/api/healthz", "/"])
    error_message = "frontend_excluded_paths = [\"/\", \"/api/healthz\"] must give exactly [\"/api/healthz\", \"/\"], with no duplicate."
  }
}

run "builtin_auth_refuses_a_non_uuid_client_id" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "masterly-frontend"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.builtin_auth]
}

# The ids reach ca-api's workload trust verbatim, and Entra writes them in lower case in a
# token's iss and aud: an upper-case id is refused at the input, not lowered.
run "builtin_auth_refuses_an_upper_case_tenant_id" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "AAAAAAAA-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.builtin_auth]
}

run "builtin_auth_refuses_an_upper_case_client_id" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "BBBBBBBB-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.builtin_auth]
}

run "builtin_auth_refuses_a_relative_excluded_path" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id               = "11111111-1111-1111-1111-111111111111"
      client_id               = "22222222-2222-2222-2222-222222222222"
      frontend_excluded_paths = ["login"]
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.builtin_auth]
}

run "builtin_auth_requires_its_client_secret" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
  }

  expect_failures = [var.builtin_auth]
}

# ca-api's gate validates tokens against builtin_auth's registration, so the switch without
# builtin_auth is refused, with the message naming builtin_auth (the validation's error_message
# in variables-builtin-auth.tf).
run "builtin_auth_api_is_refused_without_builtin_auth" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth_api      = true
  }

  expect_failures = [var.builtin_auth_api]
}

# With the vault on, the built-in auth client secret is a vault reference like every other
# install secret, and the frontend reads it with its own identity's per-secret grant.
run "builtin_auth_secret_is_a_vault_reference_in_production" {
  command = plan

  variables {
    mode                 = "production"
    identity_binding     = "oidc"
    oidc_allowed_issuers = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience        = "api-client-id"
    oidc_jwks_uri        = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id       = "bff-client-id"
    oidc_client_secret   = "s3cret"
    oidc_authority       = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri    = "https://app.example.com/api/auth/callback"
    license_token        = "eyJ.fake.jwt"
    license_public_jwk   = "{\"kty\":\"EC\"}"
    initial_owner_email  = "owner@example.com"
    enable_key_vault     = true
    enable_redis         = true
    redis_offering       = "cache"
    enable_workers       = true
    api_max_replicas     = 3
    registry_username    = "install-puller"
    registry_password    = "pull-secret"
    telemetry_url        = "https://cp.masterlydata.com"
    telemetry_client_id  = "sa_01TEST"

    telemetry_client_secret = "telemetry-secret"
    breakglass_owner_email  = "owner@example.com"
    breakglass_secret_hash  = "0000000000000000000000000000000000000000000000000000000000000000"
    external_database_url   = "postgresql+asyncpg://masterly:pw@pg.example.com:5432/postgres?ssl=require"

    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    migrations                 = "job"
  }


  assert {
    condition = (
      contains(module.api.vault_backed_secret_names, "microsoft-provider-authentication-secret") &&
      contains(module.frontend.vault_backed_secret_names, "microsoft-provider-authentication-secret") &&
      length(module.frontend.value_secret_names) == 0
    )
    error_message = "With the Key Vault on, the built-in auth client secret must reach both apps as a vault reference, never as a value."
  }

  assert {
    condition     = contains(keys(azurerm_role_assignment.kv_secrets_user_frontend), "microsoft-provider-authentication-secret")
    error_message = "The frontend's identity must be granted read on the built-in auth secret alone, like each of its other secrets."
  }
}

# --- The recovery fallback (builtin_auth_recovery_until) and the auth-configuration alert ----

# Times 30, 59 and 61 minutes after this run's plan, for the runs below that need one relative
# to the 60-minute window (tests/helpers/plan-time).
run "plan_time" {
  command = plan

  module {
    source = "./tests/helpers/plan-time"
  }
}

run "builtin_auth_recovery_is_off_by_default" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition     = !local.builtin_auth_recovery_open && !local.builtin_auth_recovery_expired
    error_message = "With builtin_auth_recovery_until unset, no recovery window may be open or reported as expired."
  }

  assert {
    condition     = azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == true
    error_message = "With builtin_auth_recovery_until unset, ca-frontend's gate must stay on."
  }
}

# With builtin_auth unset, neither the gate nor its alert exists: the module plans exactly what
# it planned before either input existed.
run "builtin_auth_unset_creates_no_auth_config_or_alert" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
  }

  assert {
    condition = (
      length(azapi_resource.builtin_auth) == 0 &&
      length(azurerm_monitor_activity_log_alert.builtin_auth_config_write) == 0
    )
    error_message = "With builtin_auth unset, the module must create no auth configuration and no auth-configuration alert."
  }
}

# The api as a plan without builtin_auth_recovery_until sees it: the next run asserts the same
# values with the window open.
run "builtin_auth_recovery_baseline_api" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  override_module {
    target = module.frontend
    outputs = {
      id                        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
      name                      = "ca-frontend"
      fqdn                      = "ca-frontend.example.swedencentral.azurecontainerapps.io"
      memory                    = "1Gi"
      ingress_external          = true
      ingress_allow_insecure    = false
      ingress_allowed_ip_ranges = ["203.0.113.7/32"]
    }
  }

  assert {
    condition = (
      module.api.ingress_external == false &&
      module.api.ingress_allow_insecure == true &&
      length(module.api.ingress_allowed_ip_ranges) == 0
    )
    error_message = "Without the recovery window, ca-api must be internal, with no ip restrictions of its own."
  }

  assert {
    condition = nonsensitive(jsonencode(module.api.env_names)) == jsonencode([
      "MASTERLY_ALLOWED_REGIONS",
      "MASTERLY_DPOP_INTERNAL_ORIGIN",
      "MASTERLY_ERASURE_BACKUP_RETENTION_DAYS",
      "MASTERLY_IDENTITY_BINDING",
      "MASTERLY_INSTALL_ID",
      "MASTERLY_MODE",
      "MASTERLY_ORG_ID",
      "MASTERLY_REGION",
    ])
    error_message = "Without the recovery window, ca-api's env must be the install's own settings and nothing about built-in authentication."
  }

  # The values, not only the names: the next run asserts the same map with the window open.
  assert {
    condition = jsonencode(local.api_env) == jsonencode({
      MASTERLY_ALLOWED_REGIONS               = "eu"
      MASTERLY_DPOP_INTERNAL_ORIGIN          = "http://ca-api"
      MASTERLY_ERASURE_BACKUP_RETENTION_DAYS = "7"
      MASTERLY_IDENTITY_BINDING              = "dev"
      MASTERLY_INSTALL_ID                    = "test"
      MASTERLY_MODE                          = "demo"
      MASTERLY_ORG_ID                        = "org_test"
      MASTERLY_REGION                        = "eu"
    })
    error_message = "Without the recovery window, ca-api's plain env values must be the install's own settings."
  }

  # Which secret each secret-backed env variable reads, and which secrets the app carries: names
  # only, never the material.
  assert {
    condition = (
      jsonencode(local.api_env_secret_refs) == jsonencode({
        MASTERLY_BFF_SHARED_SECRET = "bff-shared-secret"
        MASTERLY_DATABASE_URL      = "database-url"
        MASTERLY_SESSION_SECRET    = "session-secret"
      }) &&
      jsonencode(sort(module.api.value_secret_names)) == jsonencode(sort([
        "bff-shared-secret",
        "database-url",
        "microsoft-provider-authentication-secret",
        "session-secret",
      ])) &&
      length(module.api.vault_backed_secret_names) == 0
    )
    error_message = "Without the recovery window, ca-api's secret-backed env must read the install's own secrets."
  }
}

# The window open, behind an allowlist: ca-frontend's gate is off, and nothing else moves.
# ca-api's ingress and env are the baseline run's, and no auth configuration names ca-api.
run "builtin_auth_recovery_opens_only_the_frontend_gate" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  override_module {
    target = module.frontend
    outputs = {
      id                        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
      name                      = "ca-frontend"
      fqdn                      = "ca-frontend.example.swedencentral.azurecontainerapps.io"
      memory                    = "1Gi"
      ingress_external          = true
      ingress_allow_insecure    = false
      ingress_allowed_ip_ranges = ["203.0.113.7/32"]
    }
  }

  assert {
    condition     = local.builtin_auth_recovery_open && !local.builtin_auth_recovery_expired
    error_message = "A builtin_auth_recovery_until 30 minutes after the plan must open the recovery window."
  }

  assert {
    condition     = azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == false
    error_message = "With the recovery window open, ca-frontend's built-in authentication must be planned off."
  }

  # Only platform.enabled differs from the configuration without the window: the excluded
  # paths are the same list, /api/healthz included, so the restore puts back exactly that.
  assert {
    condition = (
      jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.globalValidation) == jsonencode({
        unauthenticatedClientAction = "RedirectToLoginPage"
        excludedPaths               = ["/api/healthz"]
        redirectToProvider          = "azureactivedirectory"
      }) &&
      azapi_resource.builtin_auth["frontend"].body.properties.identityProviders.azureActiveDirectory.registration.clientId == "22222222-2222-2222-2222-222222222222" &&
      jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.identityProviders.azureActiveDirectory.validation.defaultAuthorizationPolicy.allowedApplications) == jsonencode(["22222222-2222-2222-2222-222222222222"])
    )
    error_message = "The recovery window must change platform.enabled only; the rest of ca-frontend's configuration stays as it is without it."
  }

  assert {
    condition = (
      toset(keys(azapi_resource.builtin_auth)) == toset(["frontend"]) &&
      azapi_resource.builtin_auth["frontend"].parent_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
    )
    error_message = "The recovery window must touch ca-frontend's auth configuration only, and configure none on ca-api."
  }

  assert {
    condition = (
      module.api.ingress_external == false &&
      module.api.ingress_allow_insecure == true &&
      length(module.api.ingress_allowed_ip_ranges) == 0
    )
    error_message = "The recovery window must leave ca-api's ingress as it is without it: internal, with no ip restrictions of its own."
  }

  assert {
    condition = nonsensitive(jsonencode(module.api.env_names)) == jsonencode([
      "MASTERLY_ALLOWED_REGIONS",
      "MASTERLY_DPOP_INTERNAL_ORIGIN",
      "MASTERLY_ERASURE_BACKUP_RETENTION_DAYS",
      "MASTERLY_IDENTITY_BINDING",
      "MASTERLY_INSTALL_ID",
      "MASTERLY_MODE",
      "MASTERLY_ORG_ID",
      "MASTERLY_REGION",
    ])
    error_message = "The recovery window must leave ca-api's env as it is without it (the baseline run's names)."
  }

  assert {
    condition = jsonencode(local.api_env) == jsonencode({
      MASTERLY_ALLOWED_REGIONS               = "eu"
      MASTERLY_DPOP_INTERNAL_ORIGIN          = "http://ca-api"
      MASTERLY_ERASURE_BACKUP_RETENTION_DAYS = "7"
      MASTERLY_IDENTITY_BINDING              = "dev"
      MASTERLY_INSTALL_ID                    = "test"
      MASTERLY_MODE                          = "demo"
      MASTERLY_ORG_ID                        = "org_test"
      MASTERLY_REGION                        = "eu"
    })
    error_message = "The recovery window must leave ca-api's plain env values as they are without it (the baseline run's values)."
  }

  assert {
    condition = (
      jsonencode(local.api_env_secret_refs) == jsonencode({
        MASTERLY_BFF_SHARED_SECRET = "bff-shared-secret"
        MASTERLY_DATABASE_URL      = "database-url"
        MASTERLY_SESSION_SECRET    = "session-secret"
      }) &&
      jsonencode(sort(module.api.value_secret_names)) == jsonencode(sort([
        "bff-shared-secret",
        "database-url",
        "microsoft-provider-authentication-secret",
        "session-secret",
      ])) &&
      length(module.api.vault_backed_secret_names) == 0
    )
    error_message = "The recovery window must leave ca-api's secret-backed env and its secrets as they are without it (the baseline run's names)."
  }
}

# Threat: an open gate with no network restriction. An unrestricted, public frontend refuses
# the window.
run "builtin_auth_recovery_is_refused_without_a_network_restriction" {
  command = plan

  variables {
    ingress_allowed_cidrs      = []
    frontend_ingress_external  = true
    aca_internal_load_balancer = false
    identity_binding           = "oidc"
    oidc_allowed_issuers       = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience              = "api-client-id"
    oidc_jwks_uri              = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id             = "bff-client-id"
    oidc_client_secret         = "s3cret"
    oidc_authority             = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri          = "https://app.example.com/api/auth/callback"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

# Threat: an open gate behind a public proxy. With front_door_id set, every request reaches
# ca-frontend through the customer's Front Door, which anyone can reach, so an allowlist of Front
# Door's addresses restricts nothing, and neither does private ingress behind the profile. The
# window is refused with either; the same allowlist without front_door_id opens it
# (builtin_auth_recovery_opens_only_the_frontend_gate).
run "builtin_auth_recovery_is_refused_behind_front_door" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["13.107.246.0/24"]
    front_door_id         = "6c1a9f0e-2b4d-4e8a-9f3c-0d7e5b1a2c3f"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

run "builtin_auth_recovery_is_refused_behind_front_door_with_private_ingress" {
  command = plan

  variables {
    ingress_allowed_cidrs      = ["13.107.246.0/24"]
    aca_internal_load_balancer = true
    front_door_id              = "6c1a9f0e-2b4d-4e8a-9f3c-0d7e5b1a2c3f"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

# An allowlist that admits every address is no network restriction either: 0.0.0.0/0, or ranges
# that only together cover the whole IPv4 space.
run "builtin_auth_recovery_is_refused_with_an_allowlist_of_every_address" {
  command = plan

  variables {
    ingress_allowed_cidrs      = ["0.0.0.0/0"]
    frontend_ingress_external  = true
    aca_internal_load_balancer = false
    identity_binding           = "oidc"
    oidc_allowed_issuers       = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience              = "api-client-id"
    oidc_jwks_uri              = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id             = "bff-client-id"
    oidc_client_secret         = "s3cret"
    oidc_authority             = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri          = "https://app.example.com/api/auth/callback"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

run "builtin_auth_recovery_is_refused_with_ranges_that_cover_every_address" {
  command = plan

  variables {
    ingress_allowed_cidrs      = ["0.0.0.0/1", "128.0.0.0/1"]
    frontend_ingress_external  = true
    aca_internal_load_balancer = false
    identity_binding           = "oidc"
    oidc_allowed_issuers       = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience              = "api-client-id"
    oidc_jwks_uri              = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id             = "bff-client-id"
    oidc_client_secret         = "s3cret"
    oidc_authority             = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri          = "https://app.example.com/api/auth/callback"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

# A broad list that leaves addresses out is still a restriction, and the window is accepted.
run "builtin_auth_recovery_is_accepted_with_a_broad_allowlist_that_leaves_addresses_out" {
  command = plan

  variables {
    ingress_allowed_cidrs      = ["0.0.0.0/1", "198.51.100.0/24"]
    frontend_ingress_external  = true
    aca_internal_load_balancer = false
    identity_binding           = "oidc"
    oidc_allowed_issuers       = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience              = "api-client-id"
    oidc_jwks_uri              = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id             = "bff-client-id"
    oidc_client_secret         = "s3cret"
    oidc_authority             = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri          = "https://app.example.com/api/auth/callback"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  assert {
    condition     = azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == false
    error_message = "An allowlist that leaves 128.0.0.0/1 out is a network restriction: the recovery window must be accepted and turn ca-frontend's gate off."
  }
}

# Private ingress is a network restriction: an internal environment with no allowlist accepts
# the window.
run "builtin_auth_recovery_is_accepted_on_an_internal_environment" {
  command = plan

  variables {
    ingress_allowed_cidrs      = []
    aca_internal_load_balancer = true
    identity_binding           = "oidc"
    oidc_allowed_issuers       = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience              = "api-client-id"
    oidc_jwks_uri              = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id             = "bff-client-id"
    oidc_client_secret         = "s3cret"
    oidc_authority             = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri          = "https://app.example.com/api/auth/callback"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  assert {
    condition     = azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == false
    error_message = "On an internal environment, the recovery window must be accepted and turn ca-frontend's gate off."
  }
}

# So is a frontend with no ingress beyond the environment.
run "builtin_auth_recovery_is_accepted_with_private_frontend_ingress" {
  command = plan

  variables {
    ingress_allowed_cidrs     = []
    frontend_ingress_external = false
    identity_binding          = "oidc"
    oidc_allowed_issuers      = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience             = "api-client-id"
    oidc_jwks_uri             = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id            = "bff-client-id"
    oidc_client_secret        = "s3cret"
    oidc_authority            = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri         = "https://app.example.com/api/auth/callback"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  assert {
    condition     = azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == false
    error_message = "With frontend_ingress_external = false, the recovery window must be accepted and turn ca-frontend's gate off."
  }
}

# Threat: a recovery input with no gate to turn off.
run "builtin_auth_recovery_is_refused_without_builtin_auth" {
  command = plan

  variables {
    ingress_allowed_cidrs       = ["203.0.113.7/32"]
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

# Threat: a long or indefinite window. A time beyond 60 minutes after the plan is refused, with
# the message naming the limit (the validation's error_message in variables-builtin-auth.tf).
run "builtin_auth_recovery_is_refused_beyond_60_minutes" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = "2099-01-01T00:00:00Z"
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

# The limit itself: 59 minutes after the plan is accepted, 61 minutes is refused.
run "builtin_auth_recovery_accepts_59_minutes" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time.in_59_minutes
  }

  assert {
    condition     = azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == false
    error_message = "A builtin_auth_recovery_until 59 minutes after the plan is within the limit and must turn ca-frontend's gate off."
  }
}

# 61 minutes falls back inside the window as time passes, so it is read from a plan taken
# directly before this run, not from plan_time, which the runs above have aged by then.
run "plan_time_for_61_minutes" {
  command = plan

  module {
    source = "./tests/helpers/plan-time"
  }
}

run "builtin_auth_recovery_refuses_61_minutes" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = run.plan_time_for_61_minutes.in_61_minutes
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

run "builtin_auth_recovery_refuses_a_time_that_is_not_rfc3339" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = "2026-11-14 15:30"
  }

  expect_failures = [var.builtin_auth_recovery_until]
}

# A time that has passed: the plan turns the gate back on and warns that the input is stale.
run "builtin_auth_recovery_expired_restores_the_gate_and_warns" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_recovery_until = "2020-01-01T00:00:00Z"
  }

  assert {
    condition     = !local.builtin_auth_recovery_open && local.builtin_auth_recovery_expired
    error_message = "A builtin_auth_recovery_until in the past must close the window and be reported as expired."
  }

  assert {
    condition     = azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == true
    error_message = "Once builtin_auth_recovery_until has passed, the plan must turn ca-frontend's gate back on."
  }

  expect_failures = [check.builtin_auth_recovery_window_has_expired]
}

# Every write to ca-frontend's auth configuration alerts: one activity-log alert, whenever
# builtin_auth is set, scoped to ca-frontend. The routing to the module's own action group
# (alert_email, the file-wide value here) is asserted in builtin_auth_alert_routing.tftest.hcl,
# because that group's id is known only after an apply.
run "builtin_auth_alerts_on_frontend_auth_config_writes" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  override_module {
    target = module.frontend
    outputs = {
      id                        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
      name                      = "ca-frontend"
      fqdn                      = "ca-frontend.example.swedencentral.azurecontainerapps.io"
      memory                    = "1Gi"
      ingress_external          = true
      ingress_allow_insecure    = false
      ingress_allowed_ip_ranges = ["203.0.113.7/32"]
    }
  }

  assert {
    condition = (
      length(azurerm_monitor_activity_log_alert.builtin_auth_config_write) == 1 &&
      azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].name == "alert-masterly-frontend-auth-config-write" &&
      azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].resource_group_name == azurerm_resource_group.aca.name &&
      azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].location == "global"
    )
    error_message = "builtin_auth must create one activity-log alert, alert-<prefix>-frontend-auth-config-write, beside the install's other app alerts."
  }

  assert {
    condition = (
      azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].criteria[0].category == "Administrative" &&
      azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].criteria[0].operation_name == "Microsoft.App/containerApps/authConfigs/write" &&
      toset(azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].scopes) == toset(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"])
    )
    error_message = "The alert must fire on Microsoft.App/containerApps/authConfigs/write, an Administrative operation, on ca-frontend alone."
  }
}

# With an action group given by id, the alert routes to it.
run "builtin_auth_alert_routes_to_a_given_action_group" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    alert_email           = null
    alert_action_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ops/providers/microsoft.insights/actionGroups/ag-ops"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition = (
      length(azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].action) == 1 &&
      contains([for a in azurerm_monitor_activity_log_alert.builtin_auth_config_write[0].action : a.action_group_id], var.alert_action_group_id)
    )
    error_message = "With alert_action_group_id set, the auth-configuration alert must route to it."
  }
}

# --- Behind a reverse proxy (builtin_auth.forward_proxy) ----------------------------------------
# Unset, the body is the one builtin_auth_gates_the_frontend_only pins, so an install that does not
# set it plans no change.

run "builtin_auth_forward_proxy_standard_reads_x_forwarded_host" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id     = "11111111-1111-1111-1111-111111111111"
      client_id     = "22222222-2222-2222-2222-222222222222"
      forward_proxy = { convention = "Standard" }
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition = jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.httpSettings) == jsonencode({
      forwardProxy = { convention = "Standard" }
    })
    error_message = "forward_proxy = { convention = \"Standard\" } must set httpSettings.forwardProxy.convention to Standard, with no custom header names."
  }

  assert {
    condition = (
      azapi_resource.builtin_auth["frontend"].body.properties.globalValidation.unauthenticatedClientAction == "RedirectToLoginPage" &&
      azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == true
    )
    error_message = "forward_proxy must change nothing else in the gate."
  }
}

run "builtin_auth_forward_proxy_custom_names_its_headers" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
      forward_proxy = {
        convention               = "Custom"
        custom_host_header_name  = "X-Original-Host"
        custom_proto_header_name = "X-Original-Proto"
      }
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition = jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.httpSettings) == jsonencode({
      forwardProxy = {
        convention            = "Custom"
        customHostHeaderName  = "X-Original-Host"
        customProtoHeaderName = "X-Original-Proto"
      }
    })
    error_message = "forward_proxy with convention Custom must name both headers in httpSettings.forwardProxy."
  }
}

run "builtin_auth_forward_proxy_unknown_convention_is_refused" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id     = "11111111-1111-1111-1111-111111111111"
      client_id     = "22222222-2222-2222-2222-222222222222"
      forward_proxy = { convention = "NoProxy" }
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.builtin_auth]
}

run "builtin_auth_forward_proxy_custom_without_a_header_is_refused" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id     = "11111111-1111-1111-1111-111111111111"
      client_id     = "22222222-2222-2222-2222-222222222222"
      forward_proxy = { convention = "Custom" }
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.builtin_auth]
}

run "builtin_auth_forward_proxy_standard_with_a_custom_header_is_refused" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    builtin_auth = {
      tenant_id     = "11111111-1111-1111-1111-111111111111"
      client_id     = "22222222-2222-2222-2222-222222222222"
      forward_proxy = { convention = "Standard", custom_host_header_name = "X-Original-Host" }
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.builtin_auth]
}

# --- ca-edge's backstop (builtin_auth_edge) ------------------------------------------------------
# ADR 0120, as amended by ADR 0117 and clarified 2026-11-22: a plain excluded path matches
# exactly, and "<path>/*" the tree below it but never a sibling. The alert's scope and ca-edge's
# container app, whose ids are known only after an apply, are in builtin_auth_edge.tftest.hcl.

# Switch unset, edge set: the gates are the ones earlier versions planned, and nothing on ca-edge.
run "builtin_auth_edge_off_configures_nothing_on_ca_edge" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_tenant_id        = "11111111-1111-1111-1111-111111111111"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  assert {
    condition = (
      var.builtin_auth_edge == false &&
      jsonencode(keys(local.builtin_auth_apps)) == jsonencode(["frontend"]) &&
      !contains(keys(azapi_resource.builtin_auth), "edge") &&
      length(azurerm_monitor_activity_log_alert.builtin_auth_edge_config_write) == 0
    )
    error_message = "With builtin_auth_edge unset, built-in auth must configure ca-frontend only, nothing under the key \"edge\", and no ca-edge auth-config alert."
  }

  # The body builtin_auth_gates_the_frontend_only pins, with edge set: /api/healthz is the only
  # excluded path, as without edge.
  assert {
    condition = jsonencode(azapi_resource.builtin_auth["frontend"].body) == jsonencode({
      properties = {
        platform = {
          enabled = true
        }
        globalValidation = {
          unauthenticatedClientAction = "RedirectToLoginPage"
          excludedPaths               = ["/api/healthz"]
          redirectToProvider          = "azureactivedirectory"
        }
        identityProviders = {
          azureActiveDirectory = {
            registration = {
              clientId                = "22222222-2222-2222-2222-222222222222"
              clientSecretSettingName = "microsoft-provider-authentication-secret"
              openIdIssuer            = "https://login.microsoftonline.com/11111111-1111-1111-1111-111111111111/v2.0"
            }
            validation = {
              allowedAudiences = []
              defaultAuthorizationPolicy = {
                allowedApplications = ["22222222-2222-2222-2222-222222222222"]
              }
            }
          }
        }
      }
    })
    error_message = "With builtin_auth_edge unset, ca-frontend's auth configuration must be the one builtin_auth_gates_the_frontend_only pins, /api/healthz its only excluded path."
  }
}

# Switch unset, with builtin_auth_api: the frontend's and ca-api's gates, and still nothing on
# ca-edge. builtin_auth_api.tftest.hcl pins ca-api's body.
run "builtin_auth_edge_off_with_builtin_auth_api_gates_frontend_and_api" {
  command = plan

  # The deployment's tenant is builtin_auth.tenant_id, as on a real install: with
  # builtin_auth_api the check builtin_auth_tenant_is_the_deployment_tenant compares the two.
  override_data {
    target = data.azurerm_client_config.current
    values = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      object_id = "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"
    }
  }

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_api           = true
  }

  assert {
    condition = (
      jsonencode(keys(local.builtin_auth_apps)) == jsonencode(["api", "frontend"]) &&
      length(azurerm_monitor_activity_log_alert.builtin_auth_edge_config_write) == 0 &&
      length(azurerm_monitor_activity_log_alert.builtin_auth_api_config_write) == 1
    )
    error_message = "With builtin_auth_api and without builtin_auth_edge, built-in auth must configure ca-frontend and ca-api only, with no ca-edge auth-config alert."
  }

  assert {
    condition     = jsonencode(azapi_resource.builtin_auth["api"].body.properties.identityProviders.azureActiveDirectory.registration) == jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.identityProviders.azureActiveDirectory.registration)
    error_message = "ca-api's gate must keep the registration ca-frontend's names, secret setting included."
  }

  # edge set without edge.workload_token: ca-api's gate refuses the caller tokens ca-edge
  # forwards, and the check says so.
  expect_failures = [check.builtin_auth_api_edge_sends_its_workload_token]
}

# Switch on: ca-edge answers 401 at the platform outside the machine paths, with no redirect, no
# forward proxy and no client secret, and nothing about ca-frontend's gate moves.
run "builtin_auth_edge_on_returns_401_outside_the_machine_paths" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_tenant_id        = "11111111-1111-1111-1111-111111111111"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  assert {
    condition = (
      jsonencode(keys(local.builtin_auth_apps)) == jsonencode(["edge", "frontend"]) &&
      azapi_resource.builtin_auth["edge"].name == "current" &&
      azapi_resource.builtin_auth["edge"].type == "Microsoft.App/containerApps/authConfigs@2026-07-01"
    )
    error_message = "builtin_auth_edge must add ca-edge's authConfigs/current, under the key \"edge\", beside ca-frontend's."
  }

  # The whole body: on, Return401, the five machine paths excluded, the registration without a
  # secret setting, and only the registration's own tokens admitted.
  assert {
    condition = jsonencode(azapi_resource.builtin_auth["edge"].body) == jsonencode({
      properties = {
        platform = {
          enabled = true
        }
        globalValidation = {
          unauthenticatedClientAction = "Return401"
          excludedPaths = [
            "/v1",
            "/v1/*",
            "/mcp",
            "/.well-known/oauth-protected-resource",
            "/.well-known/oauth-protected-resource/mcp",
          ]
        }
        identityProviders = {
          azureActiveDirectory = {
            registration = {
              clientId     = "22222222-2222-2222-2222-222222222222"
              openIdIssuer = "https://login.microsoftonline.com/11111111-1111-1111-1111-111111111111/v2.0"
            }
            validation = {
              allowedAudiences = []
              defaultAuthorizationPolicy = {
                allowedApplications = ["22222222-2222-2222-2222-222222222222"]
              }
            }
          }
        }
      }
    })
    error_message = "ca-edge's auth configuration must be on, answer 401 with no redirect outside the five machine paths, name no client secret, and admit only the registration's own tokens."
  }

  assert {
    condition = (
      azapi_resource.builtin_auth["edge"].body.properties.globalValidation.unauthenticatedClientAction == "Return401" &&
      !contains(keys(azapi_resource.builtin_auth["edge"].body.properties.globalValidation), "redirectToProvider") &&
      !contains(keys(azapi_resource.builtin_auth["edge"].body.properties), "httpSettings") &&
      jsonencode(azapi_resource.builtin_auth["edge"].body.properties.globalValidation.excludedPaths) == jsonencode(local.builtin_auth_edge_excluded_paths)
    )
    error_message = "ca-edge's gate must answer 401 with no redirectToProvider and no httpSettings, and exclude exactly local.builtin_auth_edge_excluded_paths."
  }

  # The exclusions pinned: each matches exactly, and /v1/* the tree below /v1, so /v1x, /mcp/<sub>
  # and / answer 401 at the platform.
  assert {
    condition = jsonencode(local.builtin_auth_edge_excluded_paths) == jsonencode([
      "/v1",
      "/v1/*",
      "/mcp",
      "/.well-known/oauth-protected-resource",
      "/.well-known/oauth-protected-resource/mcp",
    ])
    error_message = "local.builtin_auth_edge_excluded_paths must be exactly /v1, /v1/*, /mcp and the two protected-resource metadata paths, in that order."
  }

  # Threat: too wide an exclusion lets an unauthenticated request past the platform.
  assert {
    condition     = length(setintersection(toset(local.builtin_auth_edge_excluded_paths), toset(["/v1*", "/v1/**", "/mcp/*", "/", "/*"]))) == 0
    error_message = "ca-edge's exclusions must contain no wider pattern: not /v1*, /v1/**, /mcp/*, / or /*."
  }

  # Threat: a foreign issuer. ca-edge's gate trusts the issuer Envoy's jwt_authn trusts.
  assert {
    condition     = azapi_resource.builtin_auth["edge"].body.properties.identityProviders.azureActiveDirectory.registration.openIdIssuer == local.oidc_allowed_issuers
    error_message = "ca-edge's registration must name local.oidc_allowed_issuers as its issuer."
  }

  # Threat: a secret through the shared registration. ca-edge's names none; ca-frontend's still
  # names the one it redeems sign-in codes with.
  assert {
    condition = (
      !contains(keys(azapi_resource.builtin_auth["edge"].body.properties.identityProviders.azureActiveDirectory.registration), "clientSecretSettingName") &&
      azapi_resource.builtin_auth["frontend"].body.properties.identityProviders.azureActiveDirectory.registration.clientSecretSettingName == "microsoft-provider-authentication-secret"
    )
    error_message = "ca-edge's registration must name no client secret setting, and ca-frontend's must still name microsoft-provider-authentication-secret."
  }

  # Threat: the platform's identity headers reaching ca-api. The edge still strips them.
  assert {
    condition = alltrue([
      for h in ["x-ms-client-principal", "x-ms-client-principal-id", "x-ms-client-principal-idp", "x-ms-client-principal-name"] :
      contains(local.edge_stripped_request_headers, h)
    ])
    error_message = "With builtin_auth_edge on, ca-edge must still strip the four x-ms-client-principal headers before ca-api."
  }

  # ca-frontend's gate is the one builtin_auth_gates_the_frontend_only pins: /api/healthz is its
  # only excluded path, never one of ca-edge's machine paths.
  assert {
    condition = jsonencode(azapi_resource.builtin_auth["frontend"].body) == jsonencode({
      properties = {
        platform = {
          enabled = true
        }
        globalValidation = {
          unauthenticatedClientAction = "RedirectToLoginPage"
          excludedPaths               = ["/api/healthz"]
          redirectToProvider          = "azureactivedirectory"
        }
        identityProviders = {
          azureActiveDirectory = {
            registration = {
              clientId                = "22222222-2222-2222-2222-222222222222"
              clientSecretSettingName = "microsoft-provider-authentication-secret"
              openIdIssuer            = "https://login.microsoftonline.com/11111111-1111-1111-1111-111111111111/v2.0"
            }
            validation = {
              allowedAudiences = []
              defaultAuthorizationPolicy = {
                allowedApplications = ["22222222-2222-2222-2222-222222222222"]
              }
            }
          }
        }
      }
    })
    error_message = "builtin_auth_edge must not move ca-frontend's auth configuration, whose only excluded path is /api/healthz."
  }

  assert {
    condition = (
      length(azurerm_monitor_activity_log_alert.builtin_auth_edge_config_write) == 1 &&
      azurerm_monitor_activity_log_alert.builtin_auth_edge_config_write[0].name == "alert-masterly-edge-auth-config-write" &&
      azurerm_monitor_activity_log_alert.builtin_auth_edge_config_write[0].location == "global" &&
      azurerm_monitor_activity_log_alert.builtin_auth_edge_config_write[0].criteria[0].category == "Administrative" &&
      azurerm_monitor_activity_log_alert.builtin_auth_edge_config_write[0].criteria[0].operation_name == "Microsoft.App/containerApps/authConfigs/write" &&
      length(azurerm_monitor_activity_log_alert.builtin_auth_config_write) == 1
    )
    error_message = "builtin_auth_edge must add one alert, alert-masterly-edge-auth-config-write, on authConfigs writes, beside the frontend's."
  }
}

# Threat: the backstop off during a frontend recovery window. The window turns ca-frontend's gate
# off and leaves ca-edge's on.
run "builtin_auth_edge_stays_on_in_the_recovery_window" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_tenant_id        = "11111111-1111-1111-1111-111111111111"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret  = "test-only-not-a-secret"
    builtin_auth_edge           = true
    builtin_auth_recovery_until = run.plan_time.in_30_minutes
  }

  assert {
    condition = (
      local.builtin_auth_recovery_open &&
      azapi_resource.builtin_auth["edge"].body.properties.platform.enabled == true &&
      azapi_resource.builtin_auth["frontend"].body.properties.platform.enabled == false
    )
    error_message = "With the recovery window open, ca-edge's gate must stay on while ca-frontend's is off."
  }
}

# The frontend's forward proxy is the frontend's: ca-edge's gate has no httpSettings.
run "builtin_auth_edge_takes_no_forward_proxy" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_tenant_id        = "11111111-1111-1111-1111-111111111111"
    builtin_auth = {
      tenant_id     = "11111111-1111-1111-1111-111111111111"
      client_id     = "22222222-2222-2222-2222-222222222222"
      forward_proxy = { convention = "Standard" }
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  assert {
    condition = (
      jsonencode(azapi_resource.builtin_auth["frontend"].body.properties.httpSettings) == jsonencode({
        forwardProxy = { convention = "Standard" }
      }) &&
      !contains(keys(azapi_resource.builtin_auth["edge"].body.properties), "httpSettings")
    )
    error_message = "builtin_auth.forward_proxy must set ca-frontend's httpSettings as without builtin_auth_edge, and none on ca-edge."
  }
}

# The issuer comes from oidc_allowed_issuers, not builtin_auth.tenant_id: with two tenants, ca-edge
# names the one Envoy trusts, and the plan warns.
run "builtin_auth_edge_warns_when_its_tenant_is_not_builtin_auth_tenant" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_tenant_id        = "11111111-2222-3333-4444-555555555555"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  assert {
    condition = (
      azapi_resource.builtin_auth["edge"].body.properties.identityProviders.azureActiveDirectory.registration.openIdIssuer == local.oidc_allowed_issuers &&
      azapi_resource.builtin_auth["edge"].body.properties.identityProviders.azureActiveDirectory.registration.openIdIssuer == "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0" &&
      azapi_resource.builtin_auth["frontend"].body.properties.identityProviders.azureActiveDirectory.registration.openIdIssuer == "https://login.microsoftonline.com/11111111-1111-1111-1111-111111111111/v2.0"
    )
    error_message = "ca-edge's issuer must be oidc_allowed_issuers, and ca-frontend's builtin_auth.tenant_id's, each unchanged by the other."
  }

  expect_failures = [check.builtin_auth_edge_tenant_is_builtin_auth_tenant]
}

# Threat: a gate with no registration, no app or a foreign issuer. Each refused at plan.
run "builtin_auth_edge_is_refused_without_builtin_auth" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_tenant_id        = "11111111-1111-1111-1111-111111111111"
    builtin_auth_edge     = true
  }

  expect_failures = [var.builtin_auth_edge]
}

run "builtin_auth_edge_is_refused_without_edge" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    oidc_tenant_id        = "11111111-1111-1111-1111-111111111111"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  expect_failures = [var.builtin_auth_edge]
}

run "builtin_auth_edge_is_refused_without_an_issuer" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  expect_failures = [var.builtin_auth_edge]
}

run "builtin_auth_edge_is_refused_with_two_issuers" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_tenant_id        = "11111111-1111-1111-1111-111111111111"
    oidc_allowed_issuers  = "https://login.microsoftonline.com/11111111-1111-1111-1111-111111111111/v2.0,https://login.microsoftonline.com/66666666-7777-8888-9999-000000000000/v2.0"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  expect_failures = [var.builtin_auth_edge]
}

run "builtin_auth_edge_is_refused_with_a_non_entra_issuer" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_allowed_issuers  = "https://idp.example.com/11111111-1111-1111-1111-111111111111/v2.0"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  expect_failures = [var.builtin_auth_edge]
}

run "builtin_auth_edge_is_refused_with_a_multitenant_issuer" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_allowed_issuers  = "https://login.microsoftonline.com/organizations/v2.0"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  expect_failures = [var.builtin_auth_edge]
}

run "builtin_auth_edge_is_refused_with_a_v1_issuer" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    edge                  = {}
    oidc_allowed_issuers  = "https://sts.windows.net/11111111-1111-1111-1111-111111111111/"
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    builtin_auth_edge          = true
  }

  expect_failures = [var.builtin_auth_edge]
}
