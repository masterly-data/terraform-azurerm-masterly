# Identity binding guards, the session secret and the BFF shared secret (auth.tf).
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

  # Production needs builtin_auth or a recorded opt-out (no effect in demo). Production runs expect
  # its warning, check.builtin_auth_opted_out_in_production, except targeted ones and refusals.
  builtin_auth_opt_out = { reason = "Test install: the platform sign-in gate is not under test in this file." }
}

# Guard: dev identity with an open ingress is unrepresentable.
run "open_ingress_dev_identity_is_rejected" {
  command = plan

  expect_failures = [var.identity_binding]
}

# Threat: an allowlist that names every address is as open as an empty one.
run "dev_identity_with_an_allowlist_of_every_address_is_rejected" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.identity_binding]
}

# So are ranges that only together cover the whole IPv4 space.
run "dev_identity_with_ranges_that_cover_every_address_is_rejected" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["0.0.0.0/1", "128.0.0.0/1"]
  }

  expect_failures = [var.identity_binding]
}

# Not an over-refusal: a broad list that leaves addresses out is accepted. A duplicate and a
# range inside another count once, so the half twice and a /8 within it do not add up to everyone.
run "dev_identity_accepts_a_broad_allowlist_that_leaves_addresses_out" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["0.0.0.0/1", "0.0.0.0/1", "10.0.0.0/8", "198.51.100.0/24"]
  }

  assert {
    condition     = !local.allowlist_admits_everyone.ingress && module.frontend.ingress_allowed_ip_ranges == ["0.0.0.0/1", "0.0.0.0/1", "10.0.0.0/8", "198.51.100.0/24"]
    error_message = "A list that leaves 128.0.0.0/1 out must not count as admitting every address, and ca-frontend must carry it as given."
  }
}

# Guard: oidc requires both the backend verification half and the BFF client half.
run "half_configured_oidc_is_rejected" {
  command = plan

  variables {
    identity_binding     = "oidc"
    oidc_allowed_issuers = "https://login.microsoftonline.com/aaa/v2.0"
    oidc_audience        = "api-client-id"
    oidc_jwks_uri        = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
  }

  expect_failures = [var.identity_binding]
}

# --- Rotating the session secret ------------------------------------------------------
# Replacing the signing secret on its own signs out every signed-in user. The api accepts a
# retired secret for verification while it is configured, so the rotation is two applies —
# but only if the module can actually express the outgoing value.

run "no_session_secret_rotation_window_by_default" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
  }

  # The steady state is one key. Absent, not empty: an empty value would be a second key the
  # api is told to accept, and the empty string is not a key anyone should sign with.
  assert {
    condition     = !contains(keys(local.api_env_secret_refs), "MASTERLY_SESSION_SECRET_PREVIOUS")
    error_message = "With no rotation in flight the api must not be told to accept a second session secret."
  }

  assert {
    condition     = !contains(module.api.value_secret_names, "session-secret-previous")
    error_message = "The retired-secret slot must not exist on the app when no rotation is in flight."
  }
}

run "session_secret_rotation_window_reaches_the_api" {
  command = plan

  variables {
    ingress_allowed_cidrs   = ["203.0.113.7/32"]
    session_secret_previous = "the-outgoing-session-secret-0123456789ab"
  }

  # It travels as a Container App secret, exactly like the secret it replaces — never plain
  # environment, where any reader of the app's configuration would have the key.
  assert {
    condition     = local.api_env_secret_refs["MASTERLY_SESSION_SECRET_PREVIOUS"] == "session-secret-previous"
    error_message = "The outgoing session secret must reach the api as a secret reference."
  }

  assert {
    condition     = !contains(keys(local.api_env), "MASTERLY_SESSION_SECRET_PREVIOUS")
    error_message = "The outgoing session secret must never appear in the plain environment map."
  }

  assert {
    condition     = contains(module.api.value_secret_names, "session-secret-previous")
    error_message = "The outgoing session secret must be carried by the app it is verified in."
  }

  # The frontend signs and verifies nothing. A key it never needs is a key it must not hold.
  assert {
    condition     = !contains(module.frontend.value_secret_names, "session-secret-previous")
    error_message = "No session secret, current or retired, may reach the frontend."
  }
}

# A rotation window is only as strong as the weakest key in it: a listed secret still
# verifies sessions, so it is held to the minimum the api enforces for the one it signs with.
run "a_weak_retired_session_secret_is_rejected" {
  command = plan

  variables {
    ingress_allowed_cidrs   = ["203.0.113.7/32"]
    session_secret_previous = "short"
  }

  expect_failures = [var.session_secret_previous]
}

# --- The BFF shared secret ----------------------------------------------------------------
# The sign-in page's public reads, and a break-glass attempt made in the GUI, reach the api from
# the frontend's BFF, so the api attributes them to the browser's address only when the BFF
# presents MASTERLY_BFF_SHARED_SECRET and the api holds the same value. Unset on either app, every
# browser behind a frontend replica shares that replica's window for the sign-in reads and its
# throttle window for break-glass. The sign-in reads are on every install, so the module
# generates the value on every install and sets it on exactly those two apps, as a secret
# reference on both.

run "bff_shared_secret_reaches_the_api_and_the_frontend_and_nothing_else" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    enable_workers        = true
  }

  assert {
    condition = (
      lookup(local.api_env_secret_refs, "MASTERLY_BFF_SHARED_SECRET", null) == "bff-shared-secret" &&
      lookup(local.frontend_env_secret_refs, "MASTERLY_BFF_SHARED_SECRET", null) == "bff-shared-secret"
    )
    error_message = "MASTERLY_BFF_SHARED_SECRET must reach both ca-api and ca-frontend as a secret reference."
  }

  # Never plain env, on either app: anything that can read an app's configuration would then
  # hold the credential that lets it state any caller address to the api.
  assert {
    condition = (
      !contains(module.api.env_names, "MASTERLY_BFF_SHARED_SECRET") &&
      !contains(module.frontend.env_names, "MASTERLY_BFF_SHARED_SECRET")
    )
    error_message = "MASTERLY_BFF_SHARED_SECRET must never appear in an app's plain environment."
  }

  # Each app carries the secret its reference names. Both fill it from the one catalogue entry,
  # and so from one generated value: a mismatch would leave the mechanism silently off. (The
  # value itself is unknown until apply, so it is the name that is asserted here.)
  assert {
    condition = (
      contains(module.api.value_secret_names, "bff-shared-secret") &&
      contains(module.frontend.value_secret_names, "bff-shared-secret")
    )
    error_message = "ca-api and ca-frontend must both carry the BFF shared secret their references name."
  }

  # ca-workers serves no request, so it has no use for the credential that authenticates the
  # frontend's requests. It still gets the rest of the api's secrets.
  assert {
    condition = (
      !contains(module.workers[0].value_secret_names, "bff-shared-secret") &&
      !contains(keys(local.backend_env_secret_refs), "MASTERLY_BFF_SHARED_SECRET") &&
      !contains(module.workers[0].env_names, "MASTERLY_BFF_SHARED_SECRET") &&
      module.workers[0].value_secret_names == tolist([for name in module.api.value_secret_names : name if name != "bff-shared-secret"])
    )
    error_message = "ca-workers must carry the api's secrets except the BFF shared secret."
  }

  # The api refuses to start with fewer than 32 bytes. Alphanumeric, like the session secret.
  assert {
    condition     = random_password.bff_shared_secret.length >= 32 && random_password.bff_shared_secret.special == false
    error_message = "The BFF shared secret must be at least 32 alphanumeric characters, the minimum the api accepts at startup."
  }
}

# With the vault on it is a Key Vault reference like every other install secret — and it is
# the frontend's own secret even when nothing else is, so the frontend resolves it with its
# own identity, which gets read on that secret and nothing more.
run "bff_shared_secret_is_a_vault_reference_on_both_apps" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    enable_key_vault      = true
    enable_workers        = true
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

  assert {
    condition = (
      contains(module.api.vault_backed_secret_names, "bff-shared-secret") &&
      module.frontend.vault_backed_secret_names == tolist(["bff-shared-secret"]) &&
      !contains(module.api.value_secret_names, "bff-shared-secret") &&
      length(module.frontend.value_secret_names) == 0
    )
    error_message = "With the vault on, the BFF shared secret must reach ca-api and ca-frontend as a Key Vault reference, never a value."
  }

  # Written once, under the install- prefix, and read by both apps from that one entry.
  assert {
    condition     = azurerm_key_vault_secret.install["bff-shared-secret"].name == "install-bff-shared-secret"
    error_message = "The BFF shared secret must be written to the vault once, as install-bff-shared-secret."
  }

  assert {
    condition = (
      !contains(module.workers[0].vault_backed_secret_names, "bff-shared-secret") &&
      !contains(module.workers[0].value_secret_names, "bff-shared-secret")
    )
    error_message = "ca-workers must not carry the BFF shared secret, as a reference or a value."
  }

  # The frontend resolves it with its own identity, which therefore holds Secrets User — read —
  # on that secret. A reference naming the backend's identity would never resolve on an app
  # that does not carry it, and the revision would never start.
  assert {
    condition = (
      module.frontend.secret_ref_identity_ids == tolist([module.frontend_identity.id]) &&
      toset(keys(azurerm_role_assignment.kv_secrets_user_frontend)) == toset(["bff-shared-secret"]) &&
      alltrue([
        for k, ra in azurerm_role_assignment.kv_secrets_user_frontend :
        ra.role_definition_name == "Key Vault Secrets User" && ra.principal_id == module.frontend_identity.principal_id
      ])
    )
    error_message = "The frontend must resolve the BFF shared secret with its own identity, granted Key Vault Secrets User on that secret and nothing more."
  }
}

# --- The OIDC redirect URI without a custom domain (MAS-6048 item 2) -----------------------
# Unset, it is ca-frontend's own address, built from the default domain of the environment
# ca-frontend runs in, so a production install is one apply; an explicit value wins.

run "oidc_redirect_uri_derives_from_the_frontend_environment" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "00000000-0000-0000-0000-000000000000"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "test-only"
  }

  override_module {
    target = module.aca_env[0]
    outputs = {
      id                             = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/managedEnvironments/aca-masterly"
      default_domain                 = "example.swedencentral.azurecontainerapps.io"
      internal_load_balancer_enabled = false
      logs_destination               = "azure-monitor"
      mutual_tls_enabled             = true
      identity_ids                   = []
      workload_profile_names         = null
      custom_domain_verification_id  = "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"
    }
  }

  assert {
    condition     = local.oidc_redirect_uri == "https://ca-frontend.example.swedencentral.azurecontainerapps.io/api/auth/callback"
    error_message = "With oidc_redirect_uri and frontend_custom_domain unset, the redirect URI must be https://ca-frontend.<default domain of aca-<prefix>>/api/auth/callback."
  }

  assert {
    condition     = local.frontend_env["MASTERLY_OIDC_REDIRECT_URI"] == local.oidc_redirect_uri
    error_message = "ca-frontend must get the derived redirect URI as MASTERLY_OIDC_REDIRECT_URI."
  }
}

run "oidc_redirect_uri_derives_the_internal_form_without_external_ingress" {
  command = plan

  variables {
    identity_binding          = "oidc"
    oidc_tenant_id            = "00000000-0000-0000-0000-000000000000"
    oidc_client_id            = "bff-client-id"
    oidc_client_secret        = "test-only"
    frontend_ingress_external = false
  }

  override_module {
    target = module.aca_env[0]
    outputs = {
      id                             = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/managedEnvironments/aca-masterly"
      default_domain                 = "example.swedencentral.azurecontainerapps.io"
      internal_load_balancer_enabled = false
      logs_destination               = "azure-monitor"
      mutual_tls_enabled             = true
      identity_ids                   = []
      workload_profile_names         = null
      custom_domain_verification_id  = "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"
    }
  }

  assert {
    condition     = local.oidc_redirect_uri == "https://ca-frontend.internal.example.swedencentral.azurecontainerapps.io/api/auth/callback"
    error_message = "With frontend_ingress_external = false the derived redirect URI must use the internal form Azure gives the app's fqdn."
  }
}

run "oidc_redirect_uri_derives_from_the_front_environment_when_ca_frontend_moves" {
  command = plan

  variables {
    identity_binding      = "oidc"
    oidc_tenant_id        = "00000000-0000-0000-0000-000000000000"
    oidc_client_id        = "bff-client-id"
    oidc_client_secret    = "test-only"
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    frontend_environment  = "front"
    edge_environment      = "front"
    api_environment       = "app"
  }

  override_module {
    target  = module.environments["front"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.App/managedEnvironments/aca-masterly-front", default_domain = "front-1a2b.swedencentral.azurecontainerapps.io", static_ip_address = "203.0.113.50", custom_domain_verification_id = "FEDCBA9876543210FEDCBA9876543210FEDCBA9876543210FEDCBA9876543210" }
  }

  assert {
    condition     = local.oidc_redirect_uri == "https://ca-frontend.front-1a2b.swedencentral.azurecontainerapps.io/api/auth/callback"
    error_message = "With frontend_environment = \"front\" the derived redirect URI must be on the front environment's default domain."
  }
}

run "an_explicit_oidc_redirect_uri_wins_over_the_derived_one" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "00000000-0000-0000-0000-000000000000"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "test-only"
    oidc_redirect_uri  = "https://masterly-gateway.example.com/api/auth/callback"
  }

  assert {
    condition     = local.oidc_redirect_uri == "https://masterly-gateway.example.com/api/auth/callback" && local.frontend_env["MASTERLY_OIDC_REDIRECT_URI"] == var.oidc_redirect_uri
    error_message = "An explicit oidc_redirect_uri (a host in front of ca-frontend) must reach ca-frontend unchanged."
  }
}

# --- The trusted issuer (auth.tf, trusted_issuer) ---------------------------------------
# One entry, the install's Entra tenant, written as MASTERLY_TRUSTED_ISSUERS for ca-api and
# ca-workers only when trusted_issuer is set. Its issuer and keys are the ones ca-api already
# trusts, so the plan refuses anything but a single tenant and that tenant's own keys, and an
# api image older than the release that binds service accounts to it.

run "trusted_issuer_unset_writes_nothing" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
  }

  assert {
    condition     = local.trusted_issuers_json == null && !contains(keys(local.api_env), "MASTERLY_TRUSTED_ISSUERS") && !contains(keys(local.workers_env), "MASTERLY_TRUSTED_ISSUERS")
    error_message = "With trusted_issuer unset MASTERLY_TRUSTED_ISSUERS must not be written at all, as before the input existed."
  }

  assert {
    condition     = local.api_image_floor == null
    error_message = "With trusted_issuer unset (and no Key Vault or migrate job) no api image floor may apply."
  }
}

run "trusted_issuer_writes_one_entry_for_the_install_tenant" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  assert {
    condition = jsondecode(local.api_env["MASTERLY_TRUSTED_ISSUERS"]) == [{
      issuer   = "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0"
      jwks_uri = "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/discovery/v2.0/keys"
      api      = { audience = "bff-client-id", scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp      = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }]
    error_message = "MASTERLY_TRUSTED_ISSUERS must be one entry: the tenant's issuer and keys, the API's audience (oidc_audience, by default oidc_client_id), and the scopes, roles and MCP audience given."
  }

  assert {
    condition     = local.workers_env["MASTERLY_TRUSTED_ISSUERS"] == local.api_env["MASTERLY_TRUSTED_ISSUERS"]
    error_message = "ca-workers reads the api's settings, so it must get the same MASTERLY_TRUSTED_ISSUERS."
  }

  assert {
    condition     = !contains(keys(local.frontend_env), "MASTERLY_TRUSTED_ISSUERS")
    error_message = "MASTERLY_TRUSTED_ISSUERS is the api's: ca-frontend verifies no external token."
  }

  assert {
    condition     = local.api_image_floor == "0.139.0" && startswith(local.api_image_floor_reason, "trusted_issuer:") && local.api_image_meets_floor
    error_message = "trusted_issuer must set the api image floor to v0.139.0, which v0.139.0 meets."
  }
}

run "trusted_issuer_api_audience_follows_oidc_audience" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_audience      = "33333333-4444-5555-6666-777777777777"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.144.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  assert {
    condition     = jsondecode(local.api_env["MASTERLY_TRUSTED_ISSUERS"])[0].api.audience == "33333333-4444-5555-6666-777777777777"
    error_message = "The API's audience must be the one ca-api already verifies, oidc_audience when it is set."
  }
}

# The Key Vault's floor (v0.138.0) is below trusted_issuer's: the higher one, and its reason, win.
run "trusted_issuer_floor_wins_over_the_key_vault_floor" {
  command = plan

  variables {
    identity_binding      = "oidc"
    oidc_tenant_id        = "11111111-2222-3333-4444-555555555555"
    oidc_client_id        = "bff-client-id"
    oidc_client_secret    = "s3cret"
    oidc_redirect_uri     = "https://app.example.com/api/auth/callback"
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    enable_key_vault      = true
    enable_workers        = true
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  # The file's api image, v0.138.0, meets the Key Vault's floor but not trusted_issuer's.
  expect_failures = [azurerm_resource_group.aca]
}

run "trusted_issuer_needs_the_oidc_binding" {
  command = plan

  variables {
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    api_image             = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [var.trusted_issuer]
}

# Threat: a scope or role that matches nothing. scp is space-delimited, so a value with a space,
# or an empty one, would refuse every external token without saying why.
run "trusted_issuer_refuses_a_scope_with_a_space" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access Masterly.Admin", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [var.trusted_issuer]
}

run "trusted_issuer_refuses_an_empty_app_role" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "" }
    }
  }

  expect_failures = [var.trusted_issuer]
}

# The delegated scope may be left out. The entry then carries an empty scope, which the api
# matches against nothing, so no person's token passes; a service token is checked for
# api.app_role as before.
run "trusted_issuer_without_an_api_scope_writes_an_empty_one" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  assert {
    condition     = jsondecode(local.api_env["MASTERLY_TRUSTED_ISSUERS"])[0].api == { audience = "bff-client-id", scope = "", app_role = "Masterly.Service" }
    error_message = "With api.scope left out, the entry's api part must carry an empty scope, with the audience and app role as before."
  }
}

# Threat: an empty string as a second way to leave the scope out, easy to write by mistake for a
# value meant to be filled in. Only null leaves it out.
run "trusted_issuer_refuses_an_empty_api_scope" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [var.trusted_issuer]
}

# Entra v2.0 access tokens carry the client ID GUID in aud, never the api:// URI.
run "trusted_issuer_refuses_an_mcp_audience_that_is_not_a_guid" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "api://masterly-mcp", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [var.trusted_issuer]
}

# Threat: a widened issuer. A multitenant authority would let any tenant's tokens bind.
run "trusted_issuer_refuses_a_multitenant_issuer" {
  command = plan

  variables {
    identity_binding     = "oidc"
    oidc_allowed_issuers = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_audience        = "api-client-id"
    oidc_jwks_uri        = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id       = "bff-client-id"
    oidc_client_secret   = "s3cret"
    oidc_authority       = "https://login.microsoftonline.com/organizations/v2.0"
    oidc_redirect_uri    = "https://app.example.com/api/auth/callback"
    api_image            = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

# Threat: a second issuer. oidc_allowed_issuers may list several for ca-api's own tokens, but the
# trusted issuer is one tenant.
run "trusted_issuer_refuses_two_issuers" {
  command = plan

  variables {
    identity_binding     = "oidc"
    oidc_allowed_issuers = "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0,https://login.microsoftonline.com/99999999-2222-3333-4444-555555555555/v2.0"
    oidc_audience        = "api-client-id"
    oidc_jwks_uri        = "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/discovery/v2.0/keys"
    oidc_client_id       = "bff-client-id"
    oidc_client_secret   = "s3cret"
    oidc_authority       = "https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0"
    oidc_redirect_uri    = "https://app.example.com/api/auth/callback"
    api_image            = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

# Threat: keys from anywhere but the tenant. A token signed by any key at oidc_jwks_uri verifies.
run "trusted_issuer_refuses_keys_that_are_not_the_tenants" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_jwks_uri      = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    api_image          = "masterly.azurecr.io/release/api:v0.139.0"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

# The binding of service accounts to the trusted issuer is in api v0.139.0; the file's v0.138.0
# reads the variable but binds no account to it.
run "trusted_issuer_refuses_an_api_image_below_its_floor" {
  command = plan

  variables {
    identity_binding   = "oidc"
    oidc_tenant_id     = "11111111-2222-3333-4444-555555555555"
    oidc_client_id     = "bff-client-id"
    oidc_client_secret = "s3cret"
    oidc_redirect_uri  = "https://app.example.com/api/auth/callback"
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [azurerm_resource_group.aca]
}

# One list feeds both validators (ADR 0117): with trusted_issuer set, ca-edge accepts the audiences
# ca-api trusts the tenant's tokens for, and edge.jwt_authn.audiences may be left out.
run "trusted_issuer_supplies_the_edge_audiences" {
  command = plan

  variables {
    identity_binding      = "oidc"
    oidc_tenant_id        = "11111111-2222-3333-4444-555555555555"
    oidc_client_id        = "bff-client-id"
    oidc_client_secret    = "s3cret"
    oidc_redirect_uri     = "https://app.example.com/api/auth/callback"
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    api_image             = "masterly.azurecr.io/release/api:v0.139.0"
    edge                  = { jwt_authn = {} }
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  assert {
    condition     = one(values(one([for f in local.edge_envoy_config.static_resources.listeners[0].filter_chains[0].filters[0].typed_config.http_filters : f.typed_config if f.name == "envoy.filters.http.jwt_authn"]).providers)).audiences == tolist(["bff-client-id", "66666666-7777-8888-9999-000000000000"])
    error_message = "With trusted_issuer set, ca-edge's audiences must be oidc_audience and trusted_issuer.mcp.audience, exactly."
  }
}

# Threat: an edge that lists only the API's audience would answer 403 to every MCP token the
# trusted issuer grants, before ca-api sees it. A list that differs is refused, not ignored.
run "trusted_issuer_refuses_an_edge_audience_list_that_lacks_one" {
  command = plan

  variables {
    identity_binding      = "oidc"
    oidc_tenant_id        = "11111111-2222-3333-4444-555555555555"
    oidc_client_id        = "bff-client-id"
    oidc_client_secret    = "s3cret"
    oidc_redirect_uri     = "https://app.example.com/api/auth/callback"
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    api_image             = "masterly.azurecr.io/release/api:v0.139.0"
    edge                  = { jwt_authn = { audiences = ["bff-client-id"] } }
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [azurerm_container_app.edge]
}

# Threat: an extra audience, Microsoft Graph's here, would let the tenant's tokens for another
# resource through the edge.
run "trusted_issuer_refuses_an_edge_audience_list_with_another" {
  command = plan

  variables {
    identity_binding      = "oidc"
    oidc_tenant_id        = "11111111-2222-3333-4444-555555555555"
    oidc_client_id        = "bff-client-id"
    oidc_client_secret    = "s3cret"
    oidc_redirect_uri     = "https://app.example.com/api/auth/callback"
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    api_image             = "masterly.azurecr.io/release/api:v0.139.0"
    edge                  = { jwt_authn = { audiences = ["bff-client-id", "66666666-7777-8888-9999-000000000000", "00000003-0000-0000-c000-000000000000"] } }
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-000000000000", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  expect_failures = [azurerm_container_app.edge]
}

run "trusted_issuer_takes_an_edge_audience_list_that_names_the_same_two" {
  command = plan

  variables {
    identity_binding      = "oidc"
    oidc_tenant_id        = "11111111-2222-3333-4444-555555555555"
    oidc_audience         = "aaaaaaaa-2222-3333-4444-555555555555"
    oidc_client_id        = "bff-client-id"
    oidc_client_secret    = "s3cret"
    oidc_redirect_uri     = "https://app.example.com/api/auth/callback"
    ingress_allowed_cidrs = ["203.0.113.7/32"]
    api_image             = "masterly.azurecr.io/release/api:v0.139.0"
    edge                  = { jwt_authn = { audiences = ["AAAAAAAA-2222-3333-4444-555555555555", "66666666-7777-8888-9999-00000000000A"] } }
    trusted_issuer = {
      api = { scope = "Masterly.Access", app_role = "Masterly.Service" }
      mcp = { audience = "66666666-7777-8888-9999-00000000000a", scope = "Mcp.Access", app_role = "Mcp.Service" }
    }
  }

  assert {
    condition     = contains(keys(local.api_env), "MASTERLY_TRUSTED_ISSUERS")
    error_message = "With the edge listing both audiences the trusted issuer must plan, and be written."
  }

  assert {
    condition     = one(values(one([for f in local.edge_envoy_config.static_resources.listeners[0].filter_chains[0].filters[0].typed_config.http_filters : f.typed_config if f.name == "envoy.filters.http.jwt_authn"]).providers)).audiences == tolist(["aaaaaaaa-2222-3333-4444-555555555555", "66666666-7777-8888-9999-00000000000a"])
    error_message = "ca-edge must use the audiences trusted_issuer gives, not the list's own spelling."
  }
}
