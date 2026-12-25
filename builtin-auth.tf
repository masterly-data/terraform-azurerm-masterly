# Container Apps built-in authentication with Microsoft Entra ID (builtin_auth). It is the
# platform's gate, in front of the application's own sign-in: on ca-frontend, a browser request
# that does not carry an Entra sign-in for builtin_auth.tenant_id never reaches the container,
# except on its liveness path, /api/healthz, and the paths frontend_excluded_paths lists.
#
# ca-api is not gated unless builtin_auth_api is true (it is false by default). Without it,
# ca-api is reached internally, by the frontend's server-side calls inside the Container Apps
# environment, and the application authenticates its callers as identity_binding sets. With
# edge, ca-api stays internal regardless of api_ingress_external. With builtin_auth_api, ca-api answers 401 to every
# request, on every path, that does not carry a token issued to ca-frontend's or ca-edge's
# workload identity for builtin_auth's registration (ADR 0120 §2). The application still
# authenticates its callers as identity_binding sets: neither layer relies on the other.
#
# With builtin_auth_api the module wires both ends of that token (local.workload_trust_env
# below). ca-frontend is told the audience to request it for, the bare builtin_auth.client_id,
# and which of its identities to request it as; ca-api is told the issuer, audience and client
# ids to verify it against at L2 (ADR 0119), and to require it. That needs builtin_auth.client_id's
# registration to issue v2.0 access tokens (requestedAccessTokenVersion = 2 in its manifest):
# a v1 token's issuer is https://sts.windows.net/<tenant>/, which ca-api refuses.
#
# azurerm has no resource for an app's auth configuration, so it is written with azapi as the
# child resource Azure defines for it, Microsoft.App/containerApps/authConfigs, whose only valid
# name is "current". Its client secret is an ordinary Container App secret (main.tf,
# secret_values), which the configuration names rather than holds. ca-api carries that secret
# whenever builtin_auth is set; turning builtin_auth_api on or off changes the two apps' env, and
# nothing else on them.
#
# builtin_auth_recovery_until is the recovery fallback: it turns ca-frontend's gate off and, with
# builtin_auth_api, ca-api's too, for at most 60 minutes, only behind a network restriction, and
# the first plan after the time turns them back on (ADR 0117, amended 2026-11-02, item 5). With
# builtin_auth_api, ca-api is told the window's expiry: MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL, the
# input verbatim, only while MASTERLY_L1_TOKEN_REQUIRED is on and the window is open
# (local.builtin_auth_recovery_env below). The module only supplies it; what L2 does with it
# needs ca-api v0.146.0 or later (MAS-5664): from that release, until that time, L2 serves a
# verified session's request that carries no L1 token instead of refusing it (ADR 0119). An older
# api image does not read it and still refuses. ca-workers and the worker pools never carry it.
# Nothing else changes on either app: ca-api's ingress, and the rest of its environment, are as
# without the window. The activity-log alerts near the end of this file, one per gated app,
# report both writes. A further alert, on ca-api's 401s, exists with builtin_auth_api.
#
# ca-edge is not gated unless builtin_auth_edge is true (it is false by default). With it,
# ca-edge answers 401 at the platform to every request without a valid token, on every path
# except the machine paths Envoy's jwt_authn validates (ADR 0120, as amended by ADR 0117 and
# clarified 2026-11-22): a default-deny backstop behind Envoy, not a second check of the same
# paths. The recovery fallback never turns it off, because ca-edge serves no browser sign-in.

locals {
  builtin_auth_enabled = var.builtin_auth != null

  # The secret name Azure gives the provider's client secret when built-in auth is configured
  # from the portal or the CLI. Using the same name means an install that configured it by hand
  # takes this input over without a second, orphaned copy of the secret.
  builtin_auth_secret_name  = "microsoft-provider-authentication-secret"
  builtin_auth_secret_names = local.builtin_auth_enabled ? [local.builtin_auth_secret_name] : []

  builtin_auth_registration = local.builtin_auth_enabled ? {
    clientId                = var.builtin_auth.client_id
    clientSecretSettingName = local.builtin_auth_secret_name
    openIdIssuer            = "https://login.microsoftonline.com/${var.builtin_auth.tenant_id}/v2.0"
  } : null

  # ca-edge's registration: the same client id, and the issuer Envoy's jwt_authn trusts
  # (oidc_allowed_issuers, a single Entra v2.0 tenant issuer, which builtin_auth_edge's validation
  # requires). No client secret: ca-edge never redeems a sign-in code, and carries none (its one
  # possible secret is the registry token's password, in the token mode, for its image pull).
  builtin_auth_edge_registration = local.builtin_auth_enabled ? {
    clientId     = var.builtin_auth.client_id
    openIdIssuer = local.oidc_allowed_issuers
  } : null

  # The registration each gate validates against, by the keys of builtin_auth_apps. Kept out of
  # builtin_auth_apps for the reason builtin_auth_forward_proxy is: the edge's has no secret
  # name, so its type differs from the others'. The frontend and ca-api keep the registration
  # earlier versions wrote, so that part of their bodies does not change.
  builtin_auth_registrations = {
    frontend = local.builtin_auth_registration
    api      = local.builtin_auth_registration
    edge     = local.builtin_auth_edge_registration
  }

  # The paths on ca-edge the platform lets through without a token: the machine paths, which
  # Envoy's jwt_authn validates. An entry matches its path exactly, and "<path>/*" the whole tree
  # below it but never a sibling: /v1x and /mcp/<sub> are refused (ADR 0120, clarified
  # 2026-11-22). Every other path, / included, answers 401 at the platform.
  builtin_auth_edge_excluded_paths = [
    "/v1",
    "/v1/*",
    "/mcp",
    "/.well-known/oauth-protected-resource",
    "/.well-known/oauth-protected-resource/mcp",
  ]

  # ca-edge gated: the switch, with builtin_auth and edge set (builtin_auth_edge's validations
  # refuse it without them).
  builtin_auth_edge_enabled = local.builtin_auth_enabled && local.edge_enabled && var.builtin_auth_edge

  # The paths on ca-api served without a token: none. A path that must be reached without one,
  # such as a webhook, is for ca-edge's proxy in front of ca-api to exempt, never ca-api's gate.
  builtin_auth_api_excluded_paths = []

  # The paths on ca-frontend served without sign-in: its liveness path, /api/healthz, always, so
  # a gateway's health probe gets 200 rather than a redirect or 401, then the customer's
  # frontend_excluded_paths. Each entry matches its path exactly; /api/readyz, which calls ca-api,
  # and every other path stay gated unless listed. distinct keeps the first occurrence, so
  # /api/healthz comes first and a customer entry repeating it is dropped.
  builtin_auth_frontend_excluded_paths = local.builtin_auth_enabled ? distinct(concat(["/api/healthz"], var.builtin_auth.frontend_excluded_paths)) : []

  # Who may present a token to ca-api: ca-frontend's workload identity and, with edge set,
  # ca-edge's, and nothing else. Not the registration itself, whose tokens are what a browser
  # sign-in yields, and not the deprecated builtin_auth.api_allowed_applications.
  builtin_auth_api_allowed_applications = concat(
    [module.frontend_identity.client_id],
    local.edge_enabled ? [one(module.edge_identity[*].client_id)] : [],
  )

  # ca-api gated: the switch, with builtin_auth set (builtin_auth_api's validation refuses it
  # without). main.tf reads the switch only through this and the env maps below.
  workload_trust_enabled = local.builtin_auth_enabled && var.builtin_auth_api

  # ca-frontend's half of the L1 token, merged into local.frontend_env (main.tf): the audience its
  # workload token is requested for, and the identity it is requested as. The audience is the
  # bare client id, which Easy Auth always admits as an audience of its own registration and
  # which a v2.0 token carries as aud; an api:// form would need an allowed_additional_audience
  # entry. AZURE_CLIENT_ID names the frontend's identity because ca-frontend can carry a second
  # one, the pull identity (registry_identity_id), and a token request that names none is then
  # ambiguous. MASTERLY_SERVE_AUDIENCE is frontend_serve_token_env's, below.
  workload_token_env = local.workload_trust_enabled ? {
    MASTERLY_API_AUDIENCE = var.builtin_auth.client_id
    AZURE_CLIENT_ID       = module.frontend_identity.client_id
  } : {}

  # The audience ca-frontend requests its workload token for when the BFF calls ca-serve (browse
  # and export, ADR 0120 §2), merged into local.frontend_env right after workload_token_env. The
  # value ca-serve verifies as MASTERLY_WORKLOAD_API_AUDIENCE (serve_env below), never another, so
  # the two cannot drift and the token admits no more callers than ca-api's. Set only with ca-api's
  # gate on and ca-serve's gate recorded (local.serve_gate_recorded, identity.tf), the same gate
  # that gives the BFF ca-serve's origin; without either it is unset.
  frontend_serve_token_env = local.workload_trust_enabled && local.serve_gate_recorded ? {
    MASTERLY_SERVE_AUDIENCE = var.builtin_auth.client_id
  } : {}

  # ca-api's half, merged into local.api_env (main.tf): the trust it verifies the L1 token
  # against at L2 (ADR 0119), set together or not at all, and the requirement that a request
  # carry one (layered design §18 M4). The issuer is the gate's own, so the two cannot drift. The
  # client ids are those builtin_auth_api_allowed_applications admits; a role this install does
  # not run is the empty string, never another identity's id: ca-edge without edge, and ca-recovery
  # until it exists. Every value is a public identifier, none a secret.
  workload_trust_env = local.workload_trust_enabled ? {
    MASTERLY_WORKLOAD_ISSUER             = local.builtin_auth_registration.openIdIssuer
    MASTERLY_WORKLOAD_API_AUDIENCE       = var.builtin_auth.client_id
    MASTERLY_WORKLOAD_FRONTEND_CLIENT_ID = module.frontend_identity.client_id
    MASTERLY_WORKLOAD_EDGE_CLIENT_ID     = local.edge_enabled ? one(module.edge_identity[*].client_id) : ""
    MASTERLY_WORKLOAD_RECOVERY_CLIENT_ID = ""
    MASTERLY_WORKLOAD_JWKS_URI           = "https://login.microsoftonline.com/${var.builtin_auth.tenant_id}/discovery/v2.0/keys"
    MASTERLY_L1_TOKEN_REQUIRED           = "true"
  } : {}

  # The recovery window's expiry, for ca-api's L2 (ADR 0117, amended 2026-11-02, item 5; ADR 0119),
  # merged into local.api_env (main.tf) right after workload_trust_env. Set only while
  # MASTERLY_L1_TOKEN_REQUIRED is (the same workload_trust_enabled) and the window is open, so the
  # two cannot disagree and a passed time is gone at the first plan after it. The value is the
  # input itself, never a time computed here: the application (ca-api v0.146.0 or later; an older
  # image does not read it) reads it on each request and closes the window at that time without a
  # restart. ca-workers and the worker pools never carry it
  # (local.builtin_auth_recovery_env_names, filtered out of workers_env and worker_pools_env).
  builtin_auth_recovery_env = local.workload_trust_enabled && local.builtin_auth_recovery_open ? {
    MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL = var.builtin_auth_recovery_until
  } : {}

  # The names above, by name alone (local.api_env is sensitive): what main.tf filters out of the
  # env ca-workers and the worker pools copy from ca-api's.
  builtin_auth_recovery_env_names = ["MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL"]

  # ca-serve's whole env (module.serve, main.tf): the identity it runs as, and the same L1 trust
  # ca-api verifies, so the two agree on every key. AZURE_CLIENT_ID names the serve identity because
  # ca-serve can carry a second one, the pull identity (registry_identity_id), and on "entra" with
  # its roles a third, the audit identity. With its roles on "entra" (migrate.tf,
  # migrate_serve_roles) it mints a token per pool: the read pool's as AZURE_CLIENT_ID (masterly_serve)
  # and the audit pool's as MASTERLY_SERVE_AUDIT_CLIENT_ID, id-<prefix>-serve-audit
  # (masterly_serve_audit); on "password" each DSN carries its own role's password and neither key is
  # set. Its DSNs are secret refs (serve_env_secret_refs, main.tf). Nothing else: its Redis, export,
  # queue, signing-key and ACS settings wait for their grants (MAS-5678). Not
  # MASTERLY_SERVE_AUDIENCE either: that is the caller's, ca-frontend's (frontend_serve_token_env
  # above), and the value ca-serve checks it against is this env's MASTERLY_WORKLOAD_API_AUDIENCE.
  # Here rather than in main.tf, so main.tf still reads local.workload_trust_env once, through
  # ca-api's env. Empty without ca-serve, whose identity then may not exist.
  serve_env = local.serve_app ? merge(
    { AZURE_CLIENT_ID = module.serve_identity[0].client_id },
    local.workload_trust_env,
    local.migrate_serve_roles && nonsensitive(local.database_entra) ? {
      MASTERLY_DATABASE_AUTH         = "entra"
      MASTERLY_SERVE_AUDIT_CLIENT_ID = module.serve_audit_identity[0].client_id
    } : {},
  ) : {}

  # Per app: whether the gate is on, what an unauthenticated request gets, which paths skip the
  # gate, and who besides the registration itself may present a token. The frontend admits
  # only tokens issued to its own registration, which is what a browser sign-in yields, and
  # skips the gate on builtin_auth_frontend_excluded_paths. ca-api, with builtin_auth_api,
  # answers 401. Both gates are off while the recovery fallback is open, and only
  # platform_enabled changes: every other field is as with the window closed, so the restore
  # puts back exactly what was there. The map and its keys are the ones earlier versions used,
  # so the frontend's configuration keeps its address and is updated in place, its body gaining
  # only /api/healthz in excludedPaths, and an install's import blocks for ["api"] from 0.19.0
  # and 0.19.1 line up again.
  builtin_auth_apps = local.builtin_auth_enabled ? merge(
    {
      frontend = {
        app_id                      = module.frontend.id
        platform_enabled            = !local.builtin_auth_recovery_open
        unauthenticated_action      = "RedirectToLoginPage"
        redirect_to_provider        = "azureactivedirectory"
        excluded_paths              = local.builtin_auth_frontend_excluded_paths
        allowed_applications        = [var.builtin_auth.client_id]
        allowed_additional_audience = []
      }
    },
    var.builtin_auth_api ? {
      api = {
        app_id                      = module.api.id
        platform_enabled            = !local.builtin_auth_recovery_open
        unauthenticated_action      = "Return401"
        redirect_to_provider        = null
        excluded_paths              = local.builtin_auth_api_excluded_paths
        allowed_applications        = local.builtin_auth_api_allowed_applications
        allowed_additional_audience = []
      }
    } : {},
    # ca-edge, with builtin_auth_edge: 401 without a token, outside the machine paths. Its gate
    # stays on while the recovery fallback is open, whatever builtin_auth_recovery_until says,
    # and it admits, like the frontend's, only tokens issued to the registration itself.
    local.builtin_auth_edge_enabled ? {
      edge = {
        app_id                      = one(azurerm_container_app.edge[*].id)
        platform_enabled            = true
        unauthenticated_action      = "Return401"
        redirect_to_provider        = null
        excluded_paths              = local.builtin_auth_edge_excluded_paths
        allowed_applications        = [var.builtin_auth.client_id]
        allowed_additional_audience = []
      }
    } : {},
  ) : {}

  # The reverse proxy in front of each gate, by the keys of builtin_auth_apps: the frontend's is
  # builtin_auth.forward_proxy, and ca-api, which only ca-frontend and ca-edge call, has none;
  # nor has ca-edge, which is itself the proxy in front of ca-api. Kept out of builtin_auth_apps,
  # whose entries must share one type: the frontend's typed null and the api's untyped one would
  # not.
  builtin_auth_forward_proxy = local.builtin_auth_enabled ? {
    frontend = var.builtin_auth.forward_proxy
    api      = null
    edge     = null
  } : {}

  # The api entries of builtin_auth, which configured ca-api's gate in 0.19.0 and 0.19.1 and are
  # now ignored, with or without builtin_auth_api. The check below warns while any is set.
  builtin_auth_ignored_api_entries = local.builtin_auth_enabled ? concat(
    var.builtin_auth.api_allowed_applications,
    var.builtin_auth.api_allowed_audiences,
  ) : []

  # ca-api published to ingress_allowed_cidrs while builtin_auth gates the frontend only, that
  # is, without builtin_auth_api. The check below warns while it holds.
  builtin_auth_leaves_published_api_ungated = local.builtin_auth_enabled && local.api_published && !var.builtin_auth_api

  # The recovery fallback (builtin_auth_recovery_until): ca-frontend's gate, and ca-api's with
  # builtin_auth_api, is off while the time is set and still after this plan, and on again at
  # the first plan after it. The try() leaves a malformed time to the variable's validation.
  builtin_auth_recovery_open = var.builtin_auth_recovery_until == null ? false : try(timecmp(plantimestamp(), var.builtin_auth_recovery_until) < 0, false)

  # A recovery time that has passed: the gate is back on, and the check below warns until the
  # input is removed.
  builtin_auth_recovery_expired = var.builtin_auth_recovery_until == null ? false : try(timecmp(plantimestamp(), var.builtin_auth_recovery_until) >= 0, false)
}

check "builtin_auth_api_entries_are_ignored" {
  assert {
    condition     = length(local.builtin_auth_ignored_api_entries) == 0
    error_message = "builtin_auth.api_allowed_applications and builtin_auth.api_allowed_audiences are deprecated and ignored: they never reach ca-api's gate, which builtin_auth_api turns on and which admits only ca-frontend's and ca-edge's workload identities. Remove both from builtin_auth."
  }
}

check "api_ingress_external_is_ignored_with_edge" {
  assert {
    condition     = !(var.api_ingress_external && local.edge_enabled)
    error_message = "api_ingress_external = true is ignored with edge: ca-api stays internal in the aca environment. Use the edge_url output for clients outside the environment, and remove api_ingress_external or set it to false."
  }
}

check "builtin_auth_does_not_gate_the_published_api" {
  assert {
    condition     = !local.builtin_auth_leaves_published_api_ungated
    error_message = "builtin_auth gates ca-frontend only while builtin_auth_api is false, and api_ingress_external = true publishes ca-api to ingress_allowed_cidrs without that gate: a caller those CIDRs admit reaches the api without passing built-in authentication, and only the application's own authentication (identity_binding) stands in front of it. Narrow ingress_allowed_cidrs to the callers that need the api, set api_ingress_external = false if nothing outside the Container Apps environment calls it, or, once ca-frontend and ca-edge send their workload-identity token, set builtin_auth_api = true."
  }
}

# Threat: a production install runs with no platform gate and nothing records it. The
# opt-out is accepted (layered authentication keeps the gate optional until the private recovery
# path is proven), and every plan quotes the reason recorded for it.
check "builtin_auth_opted_out_in_production" {
  assert {
    condition     = var.mode == "production" && var.builtin_auth_opt_out != null ? false : true
    error_message = "mode = \"production\" runs without the platform sign-in gate (builtin_auth) on ca-frontend, by builtin_auth_opt_out, whose recorded reason is: \"${try(var.builtin_auth_opt_out.reason, "")}\". Anyone ingress_allowed_cidrs admits reaches the frontend with only the application's own sign-in in front of it. Set builtin_auth (and builtin_auth_client_secret) and remove builtin_auth_opt_out once the reason no longer holds."
  }
}

check "builtin_auth_recovery_window_has_expired" {
  assert {
    condition     = !local.builtin_auth_recovery_expired
    error_message = "builtin_auth_recovery_until has passed: the recovery window has expired, and this plan turns ca-frontend's built-in authentication back on, and ca-api's too where builtin_auth_api is set. Remove builtin_auth_recovery_until."
  }
}

# ca-api's gate admits ca-edge's workload token only, never a caller's own: with edge set and
# edge.workload_token off, ca-edge sends the caller's token in Authorization and ca-api answers
# every machine call through it with 401. A warning rather than a refusal, so an install that
# turned builtin_auth_api on before edge.workload_token existed still plans. A conditional, not
# `&&`, for the reason given on builtin_auth's validations.
check "builtin_auth_api_edge_sends_its_workload_token" {
  assert {
    condition     = local.workload_trust_enabled && local.edge_enabled ? local.edge_workload_token_enabled : true
    error_message = "builtin_auth_api turns ca-api's built-in authentication on, which admits only ca-frontend's and ca-edge's workload-identity tokens, but edge.workload_token is off: ca-edge forwards the caller's own token in Authorization, so every SDK, REST and MCP call through ca-edge gets 401 from ca-api. Set edge.workload_token = true (it needs edge.jwt_authn) in the same apply as builtin_auth_api."
  }
}

# ca-edge's gate validates builtin_auth.client_id against the issuer Envoy trusts
# (oidc_allowed_issuers), while ca-frontend's validates it against builtin_auth.tenant_id. Two
# different tenants are not refused, but a registration lives in one tenant, so one of the two
# gates then refuses every token. A conditional, not `&&`, for the reason given on builtin_auth's
# validations; an issuer with no tenant is builtin_auth_edge's validation to refuse, not this.
check "builtin_auth_edge_tenant_is_builtin_auth_tenant" {
  assert {
    condition     = local.builtin_auth_edge_enabled && local.edge_jwt_authn_tenant != null ? lower(local.edge_jwt_authn_tenant) == lower(var.builtin_auth.tenant_id) : true
    error_message = "builtin_auth_edge validates builtin_auth.client_id against the tenant in oidc_allowed_issuers, which is not builtin_auth.tenant_id: a registration lives in one tenant, so ca-edge's gate or ca-frontend's refuses every token. Set oidc_allowed_issuers (or oidc_tenant_id) to the tenant builtin_auth.client_id is registered in."
  }
}

# ca-frontend's and ca-edge's workload identities live in the deployment's tenant, so their tokens
# carry its issuer, while ca-api's gate and its L2 trust name builtin_auth.tenant_id's. Two
# different tenants are not refused, but ca-api then refuses every workload token. A conditional,
# not `&&`, for the reason given on builtin_auth's validations.
check "builtin_auth_tenant_is_the_deployment_tenant" {
  assert {
    condition     = local.workload_trust_enabled ? lower(var.builtin_auth.tenant_id) == lower(data.azurerm_client_config.current.tenant_id) : true
    error_message = "builtin_auth_api trusts workload tokens issued by builtin_auth.tenant_id, but ca-frontend's and ca-edge's managed identities are in the deployment's tenant, which is not builtin_auth.tenant_id: ca-api refuses every call from them. Register builtin_auth.client_id in the tenant this module deploys to and set builtin_auth.tenant_id to it."
  }
}

resource "azapi_resource" "builtin_auth" {
  for_each = local.builtin_auth_apps

  type      = "Microsoft.App/containerApps/authConfigs@2026-07-01"
  name      = "current"
  parent_id = each.value.app_id

  body = {
    # httpSettings only when forward_proxy is set: an unset attribute leaves the body exactly as
    # earlier versions wrote it, so an install that does not set it plans no change.
    properties = merge({
      platform = {
        enabled = each.value.platform_enabled
      }
      globalValidation = merge(
        {
          unauthenticatedClientAction = each.value.unauthenticated_action
          excludedPaths               = each.value.excluded_paths
        },
        each.value.redirect_to_provider != null ? { redirectToProvider = each.value.redirect_to_provider } : {},
      )
      identityProviders = {
        azureActiveDirectory = {
          registration = local.builtin_auth_registrations[each.key]
          validation = {
            # The registration's own client id is always an allowed audience; these are the
            # others.
            allowedAudiences = each.value.allowed_additional_audience
            defaultAuthorizationPolicy = {
              allowedApplications = each.value.allowed_applications
            }
          }
        }
      }
      }, local.builtin_auth_forward_proxy[each.key] == null ? {} : {
      httpSettings = {
        forwardProxy = merge(
          { convention = local.builtin_auth_forward_proxy[each.key].convention },
          local.builtin_auth_forward_proxy[each.key].custom_host_header_name == null ? {} : { customHostHeaderName = local.builtin_auth_forward_proxy[each.key].custom_host_header_name },
          local.builtin_auth_forward_proxy[each.key].custom_proto_header_name == null ? {} : { customProtoHeaderName = local.builtin_auth_forward_proxy[each.key].custom_proto_header_name },
        )
      }
    })
  }
}

# Every write to ca-frontend's auth configuration, from this module or from anywhere else: the
# recovery fallback's disable and its restore, and a change made in the portal. It exists for as
# long as builtin_auth does, not only during a recovery window, or the write that restores the
# gate would go unreported. An activity-log alert takes no severity; it notifies the install's
# action group like the other alerts (diagnostics.tf); ca-api's has its own alert below.
# Activity-log alert rules are global resources: "global" is the location Azure accepts for every
# region this module deploys to.
resource "azurerm_monitor_activity_log_alert" "builtin_auth_config_write" {
  count = local.builtin_auth_enabled ? 1 : 0

  name                = "alert-${var.name_prefix}-frontend-auth-config-write"
  resource_group_name = azurerm_resource_group.aca.name
  location            = "global"
  scopes              = [module.frontend.id]
  description         = "ca-frontend's built-in authentication configuration was written: the recovery fallback turned the gate off or back on, or the configuration was changed outside Terraform. Confirm the change was intended."

  criteria {
    category       = "Administrative"
    operation_name = "Microsoft.App/containerApps/authConfigs/write"
  }

  dynamic "action" {
    for_each = local.alert_action_group_ids
    content {
      action_group_id = action.value
    }
  }

  tags = local.tags
}

# The same for ca-api's auth configuration, for as long as builtin_auth_api gates it: the
# recovery fallback turns that gate off and back on too. A resource of its own rather than a
# second instance of the one above, so the frontend's alert keeps its address and is not
# replaced.
resource "azurerm_monitor_activity_log_alert" "builtin_auth_api_config_write" {
  count = local.builtin_auth_enabled && var.builtin_auth_api ? 1 : 0

  name                = "alert-${var.name_prefix}-api-auth-config-write"
  resource_group_name = azurerm_resource_group.aca.name
  location            = "global"
  scopes              = [module.api.id]
  description         = "ca-api's built-in authentication configuration was written: the recovery fallback turned the gate off or back on, or the configuration was changed outside Terraform. Confirm the change was intended."

  criteria {
    category       = "Administrative"
    operation_name = "Microsoft.App/containerApps/authConfigs/write"
  }

  dynamic "action" {
    for_each = local.alert_action_group_ids
    content {
      action_group_id = action.value
    }
  }

  tags = local.tags
}

# The same for ca-edge's auth configuration, for as long as builtin_auth_edge gates it. The
# recovery fallback never writes it, so every write this alert reports is this module turning the
# backstop on or off, or a change made outside Terraform.
resource "azurerm_monitor_activity_log_alert" "builtin_auth_edge_config_write" {
  count = local.builtin_auth_edge_enabled ? 1 : 0

  name                = "alert-${var.name_prefix}-edge-auth-config-write"
  resource_group_name = azurerm_resource_group.aca.name
  location            = "global"
  scopes              = [one(azurerm_container_app.edge[*].id)]
  description         = "ca-edge's built-in authentication configuration was written: builtin_auth_edge turned the backstop on or changed it, or the configuration was changed outside Terraform. Confirm the change was intended."

  criteria {
    category       = "Administrative"
    operation_name = "Microsoft.App/containerApps/authConfigs/write"
  }

  dynamic "action" {
    for_each = local.alert_action_group_ids
    content {
      action_group_id = action.value
    }
  }

  tags = local.tags
}

# A sustained rate of 401s from ca-api, while its gate (builtin_auth_api) is on. A wrong
# allowed-client list on ca-api refuses every call from ca-frontend (the BFF) and ca-edge with a
# 401, fails closed, and trips no health check (ADR 0120, "Detecting a broken L1"). When the gate
# is broken the 401 count tracks total traffic, so a count over a 15-minute window well above
# ordinary refusals is the signal. The Requests metric counts 401s at ca-api's ingress, so it
# also counts the application's own (L2) refusals; those are occasional, and the threshold is set
# above them rather than trying to tell them apart.
#
# Unlike app_5xx this alert does not depend on diagnostics_enabled: a platform metric alert reads
# the metric directly and needs no diagnostic setting, and detecting a broken gate is a condition
# of turning it on. It exists exactly as long as builtin_auth_api does.
resource "azurerm_monitor_metric_alert" "builtin_auth_api_401" {
  count = var.builtin_auth_api ? 1 : 0

  name                = "alert-${var.name_prefix}-api-401"
  resource_group_name = azurerm_resource_group.aca.name
  scopes              = [module.api.id]
  description         = "Reads ca-api's Requests metric filtered to statusCode 401: Total over a 15-minute window, evaluated every 5 minutes, severity 1, fires above 20. Fires while ca-api's built-in authentication gate is on and it returned more than 20 responses with status 401 in 15 minutes. Every call from ca-frontend and ca-edge is refused when the gate's allowed-client list is wrong, so a sustained rate of 401s means the gate is likely refusing the callers it should admit. The count includes the application's own 401s, which are occasional and sit below this threshold, and 401s to direct external callers the gate refuses. It fires only once the install passes 20 requests in 15 minutes, so a quiet install with a broken gate may not trigger it."
  severity            = 1
  frequency           = "PT5M"
  window_size         = "PT15M"

  criteria {
    metric_namespace = "Microsoft.App/containerapps"
    metric_name      = "Requests"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 20

    dimension {
      name     = "statusCode"
      operator = "Include"
      values   = ["401"]
    }
  }

  dynamic "action" {
    for_each = local.alert_action_group_ids
    content {
      action_group_id = action.value
    }
  }

  tags = local.tags
}
