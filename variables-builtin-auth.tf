# Inputs read by builtin-auth.tf: the built-in sign-in.

variable "builtin_auth" {
  type = object({
    tenant_id                = string
    client_id                = string
    api_allowed_applications = optional(list(string), [])
    api_allowed_audiences    = optional(list(string), [])
    frontend_excluded_paths  = optional(list(string), [])
    forward_proxy = optional(object({
      convention               = string
      custom_host_header_name  = optional(string)
      custom_proto_header_name = optional(string)
    }))
  })
  default     = null
  description = <<-EOT
    Container Apps built-in authentication (often called EasyAuth) with Microsoft Entra ID, on
    ca-frontend, and on ca-api with builtin_auth_api: a gate at the platform, in front of the
    application's own sign-in. Null (the default) configures none, exactly as before this input
    existed. Production requires builtin_auth or builtin_auth_opt_out with a recorded reason.
    It is independent of identity_binding: with identity_binding = "oidc" a browser
    signs in twice, once at the platform (who may reach the frontend at all) and once in the
    application (which member, which roles), and neither layer relies on the other.

    - ca-frontend redirects an unauthenticated browser to Entra sign-in.
    - ca-api is not gated unless builtin_auth_api = true (false by default). Without it, ca-api
      is reached internally, by the frontend's server-side calls to http://ca-api inside the
      Container Apps environment; the application authenticates its callers as identity_binding
      sets. With edge, ca-api stays internal regardless of api_ingress_external. With builtin_auth_api, ca-api
      answers 401 to every request without a token issued to ca-frontend's or ca-edge's
      workload identity for this registration; see builtin_auth_api.
    - ca-edge is not gated at the platform unless builtin_auth_edge = true (false by default);
      see builtin_auth_edge.

    tenant_id: the Entra tenant users sign in from (the issuer is
    https://login.microsoftonline.com/<tenant_id>/v2.0). client_id: the app registration the
    platform signs users in with. Both are UUIDs in lower case, as Entra writes them in a
    token; an upper-case id is refused. Register
    https://<frontend host>/.auth/login/aad/callback as a web redirect URI on it and enable ID
    token issuance; its client secret is builtin_auth_client_secret.

    frontend_excluded_paths: further paths on ca-frontend served without sign-in, each matched
    exactly. The module always serves ca-frontend's liveness path, /api/healthz, without sign-in,
    first in the list, so a gateway's health probe gets 200 rather than a redirect or 401; listing
    it again changes nothing. /api/readyz and every other path stay gated unless listed. Every path
    served without sign-in, /api/healthz included, is reachable by anyone ingress_allowed_cidrs
    admits, so leave the list empty (the default) unless a page must be public.

    forward_proxy: for ca-frontend behind a reverse proxy that replaces the Host header, such as
    Azure Front Door or an Application Gateway sending the app's default hostname. Without it the
    platform builds its sign-in callback from the Host it receives, which is not the address the
    browser used, and Entra refuses the redirect URI. convention = "Standard" reads the public host
    from X-Forwarded-Host (and the scheme from X-Forwarded-Proto), which Azure Front Door sets and
    overwrites; "Custom" reads custom_host_header_name (and, optionally,
    custom_proto_header_name) instead, for a proxy that uses other headers. Null (the default)
    leaves the setting out, so the platform uses the Host header, exactly as before this attribute
    existed. Set it only when every request reaches ca-frontend through that proxy, and the proxy
    overwrites the header: a client that reaches ca-frontend directly chooses the host the
    platform redirects to. See docs/networking.md, "Behind a reverse proxy".

    api_allowed_applications and api_allowed_audiences are deprecated and ignored: they configured
    a gate on ca-api in 0.19.0 and 0.19.1, and builtin_auth_api does not read them. A plan that
    sets either warns; remove them.
  EOT

  validation {
    # A conditional, not `||`: Terraform before 1.12 evaluates both sides of `||`, and the
    # right side reads attributes of a null object when the input is unset. The deprecated api
    # entries are not checked: an ignored value cannot fail a plan. Lower case only: with
    # builtin_auth_api the module copies both ids verbatim into ca-api's workload trust (the
    # issuer, the JWKS URI and the audience), and Entra writes them in lower case in a token's
    # iss and aud, so an upper-case id would make ca-api refuse every workload token.
    condition = var.builtin_auth == null ? true : alltrue([
      for id in [var.builtin_auth.tenant_id, var.builtin_auth.client_id] :
      can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", id))
    ])
    error_message = "builtin_auth.tenant_id and client_id must be UUIDs in lower case (as Entra writes them in a token's issuer and audience): the tenant's directory id and the registration's application (client) id, not an object id or a name."
  }

  validation {
    condition     = var.builtin_auth == null ? true : alltrue([for p in var.builtin_auth.frontend_excluded_paths : startswith(p, "/")])
    error_message = "builtin_auth.frontend_excluded_paths entries must be absolute paths starting with \"/\"."
  }

  validation {
    # A conditional, not `||`, for the reason given on the first validation.
    condition = var.builtin_auth == null ? true : (
      var.builtin_auth.forward_proxy == null ? true : (
        contains(["Standard", "Custom"], var.builtin_auth.forward_proxy.convention) && (
          var.builtin_auth.forward_proxy.convention == "Standard" ? (
            var.builtin_auth.forward_proxy.custom_host_header_name == null &&
            var.builtin_auth.forward_proxy.custom_proto_header_name == null
            ) : (
            can(regex("^[A-Za-z0-9-]{1,64}$", coalesce(var.builtin_auth.forward_proxy.custom_host_header_name, " "))) &&
            (var.builtin_auth.forward_proxy.custom_proto_header_name == null ? true : can(regex("^[A-Za-z0-9-]{1,64}$", var.builtin_auth.forward_proxy.custom_proto_header_name)))
          )
        )
      )
    )
    error_message = "builtin_auth.forward_proxy.convention must be \"Standard\" (X-Forwarded-Host and X-Forwarded-Proto, with no custom header names) or \"Custom\" with custom_host_header_name set (and custom_proto_header_name optional), each a header name of letters, digits and hyphens."
  }

  validation {
    condition     = var.builtin_auth == null || var.builtin_auth_client_secret != null
    error_message = "builtin_auth requires builtin_auth_client_secret: the platform redeems the sign-in code with it."
  }
}

variable "builtin_auth_opt_out" {
  type        = object({ reason = string })
  default     = null
  description = <<-EOT
    The recorded decision to run a production install without builtin_auth, the platform
    sign-in gate on ca-frontend. Null (the default) records none.

    With mode = "production" a plan needs builtin_auth or this, and refuses neither: the gate
    is on by default in production, and turning it off is a decision someone states. reason says
    why, in words a later operator can act on (for example "SSO is enforced by our own reverse
    proxy in front of the frontend"); an empty or blank reason is refused. Every plan with it
    then warns, quoting the reason. Refused together with builtin_auth, which it would
    contradict. With mode = "demo" it is accepted and has no effect.
  EOT

  validation {
    # try(): a null reason is refused here rather than failing the trim.
    condition     = var.builtin_auth_opt_out == null ? true : try(trimspace(var.builtin_auth_opt_out.reason), "") != ""
    error_message = "builtin_auth_opt_out.reason must say why this install runs without builtin_auth, the platform sign-in gate: an empty or blank reason records nothing."
  }

  validation {
    condition     = var.builtin_auth_opt_out == null ? true : var.builtin_auth == null
    error_message = "builtin_auth_opt_out cannot be set together with builtin_auth: the opt-out records running without the platform sign-in gate that builtin_auth turns on. Remove builtin_auth_opt_out, or remove builtin_auth."
  }

  # Threat: a production install runs with no platform gate and nothing records it.
  validation {
    condition     = var.mode != "production" ? true : (var.builtin_auth != null || var.builtin_auth_opt_out != null)
    error_message = "mode = \"production\" requires builtin_auth or builtin_auth_opt_out: the platform sign-in gate on ca-frontend is on by default in production. Set builtin_auth (and builtin_auth_client_secret), or set builtin_auth_opt_out = { reason = \"...\" } to record why this install runs without it."
  }
}

variable "builtin_auth_api" {
  type        = bool
  default     = false
  nullable    = false
  description = <<-EOT
    Built-in authentication on ca-api, off by default; callers request the audience
    builtin_auth.client_id, and turning it on before ca-frontend and ca-edge send that token
    refuses every BFF call, as on 2026-10-22.

    True turns on Container Apps built-in authentication on ca-api (ADR 0120 §2), admitting only
    ca-frontend's and ca-edge's workload identities: ca-api then admits only a token issued to
    the user-assigned identity id-<name_prefix>-frontend or, with edge set,
    id-<name_prefix>-edge, and answers 401 to everything else, on every path, with no redirect.
    False (the default) leaves ca-api ungated at the platform, as before this input existed.
    It requires builtin_auth: the gate
    validates tokens against builtin_auth's registration, so a caller requests a token for the
    audience builtin_auth.client_id, the bare client id. A browser sign-in token for that same
    registration is refused, because the registration itself is not an allowed application.

    The module wires both ends of that token. With it on, ca-frontend gets MASTERLY_API_AUDIENCE
    (builtin_auth.client_id) and AZURE_CLIENT_ID (its own identity's client id), so it requests
    the token; ca-api, and ca-workers, which shares its env, get the six MASTERLY_WORKLOAD_*
    settings and MASTERLY_L1_TOKEN_REQUIRED = "true", so the application verifies the token too
    and refuses a request without one. MASTERLY_WORKLOAD_EDGE_CLIENT_ID is empty without edge,
    and MASTERLY_WORKLOAD_RECOVERY_CLIENT_ID is empty until ca-recovery exists. Off, none of them
    is set. builtin_auth.client_id's app registration must issue v2.0 access tokens
    (requestedAccessTokenVersion = 2 in its manifest), and be in the tenant this module deploys
    to: otherwise ca-api refuses every workload token, and the second case warns at plan.

    Turn it on only once the ca-frontend, ca-edge and ca-api releases you run send and verify
    the workload-identity token, with empty edge and recovery client ids accepted. Before that,
    ca-api refuses every call the frontend's server makes on a user's behalf, or does not start,
    and the application is unusable until it is turned off again. Turning it on or off changes
    the env of ca-frontend, ca-api and ca-workers and nothing else on them: ca-api carries
    builtin_auth_client_secret whenever builtin_auth is set. builtin_auth_recovery_until turns
    this gate off too, with ca-frontend's, for its window of at most 60 minutes, and every write
    to ca-api's authentication configuration raises the activity-log alert
    alert-<name_prefix>-api-auth-config-write. The application still authenticates its callers
    as identity_binding sets; this gate is in front of that, not instead of it.

    With it on, the module also creates the alert alert-<name_prefix>-api-401 (severity 1): more
    than 20 responses with status 401 from ca-api in 15 minutes. It fires only once an install
    passes 20 requests in 15 minutes, so a quiet install with a broken gate may not trigger it.
  EOT

  validation {
    # A conditional, not `||`, for the reason given on builtin_auth's validations.
    condition     = var.builtin_auth_api ? var.builtin_auth != null : true
    error_message = "builtin_auth_api turns on built-in authentication on ca-api with builtin_auth's registration, so it requires builtin_auth. Set builtin_auth (and builtin_auth_client_secret), or set builtin_auth_api = false."
  }
}

variable "builtin_auth_edge" {
  type        = bool
  default     = false
  nullable    = false
  description = <<-EOT
    Built-in authentication on ca-edge, off by default: a backstop that answers 401 on every path
    but /v1, /v1/*, /mcp and the protected-resource metadata paths, so a path below /mcp, and /,
    is refused.

    True turns on Container Apps built-in authentication on ca-edge (ADR 0120, as amended by ADR
    0117 and clarified 2026-11-22). The platform lets through, without a token, exactly the
    machine paths Envoy's jwt_authn (edge.jwt_authn) validates: /v1 and the whole tree below it
    (/v1/*, but not a sibling such as /v1x), /mcp (that path only), and
    /.well-known/oauth-protected-resource and /.well-known/oauth-protected-resource/mcp. Every
    other path answers 401 at the platform with no redirect unless the request carries a token
    issued to builtin_auth.client_id by the issuer in oidc_allowed_issuers. False (the default)
    configures nothing on ca-edge, exactly as before this input existed. Set edge.jwt_authn with
    it: the platform checks no token on the machine paths.

    It requires builtin_auth and edge, and oidc_allowed_issuers (or oidc_tenant_id) naming a
    single tenant's Entra issuer, https://login.microsoftonline.com/<tenant id>/v2.0, the one
    Envoy's jwt_authn trusts; a plan without them is refused. That tenant should be
    builtin_auth.tenant_id, and a plan where it is not warns. ca-edge carries no client secret:
    it serves no browser sign-in. builtin_auth_recovery_until never turns this gate off. Every
    write to ca-edge's authentication configuration raises the activity-log alert
    alert-<name_prefix>-edge-auth-config-write.
  EOT

  # Conditionals, not `||`, for the reason given on builtin_auth's validations.
  validation {
    condition     = var.builtin_auth_edge ? var.builtin_auth != null : true
    error_message = "builtin_auth_edge turns on built-in authentication on ca-edge with builtin_auth's registration, so it requires builtin_auth. Set builtin_auth (and builtin_auth_client_secret), or set builtin_auth_edge = false."
  }

  validation {
    condition     = var.builtin_auth_edge ? var.edge != null : true
    error_message = "builtin_auth_edge turns on built-in authentication on ca-edge, so it requires edge. Set edge, or set builtin_auth_edge = false."
  }

  validation {
    condition     = var.builtin_auth_edge ? local.edge_jwt_authn_tenant != null : true
    error_message = "builtin_auth_edge validates tokens against the issuer Envoy's jwt_authn trusts, so oidc_allowed_issuers (or oidc_tenant_id) must name exactly one issuer, https://login.microsoftonline.com/<tenant id>/v2.0: not a list, not organizations or common, not a v1 or non-Entra issuer. Set it, or set builtin_auth_edge = false."
  }
}

variable "builtin_auth_recovery_until" {
  type        = string
  default     = null
  description = <<-EOT
    The recovery fallback for builtin_auth: an RFC 3339 UTC time (for example
    2026-11-14T15:30:00Z) until which ca-frontend's built-in authentication, and with
    builtin_auth_api ca-api's, is turned off. A browser then reaches the application's own
    sign-in (and its break-glass path) without an Entra sign-in at the platform. Use it only when
    no other way in is available, such as an Entra outage that blocks the platform sign-in. Null
    (the default) leaves the gates on.

    - The time must be at most 60 minutes after the plan; a later time is refused.
    - It is refused without builtin_auth, and refused without a network restriction in front of
      ca-frontend: an ingress_allowed_cidrs that is not empty and does not admit every address
      (0.0.0.0/0, or ranges that together cover the whole IPv4 space), frontend_ingress_external
      = false, or aca_internal_load_balancer = true.
    - It is refused with front_door_id set. Every request then reaches ca-frontend through your
      Azure Front Door profile, which anyone on the internet can reach, so neither the Front Door
      addresses in ingress_allowed_cidrs nor private ingress behind the profile restricts who
      reaches the application's sign-in. To use the window behind Front Door, first take
      ca-frontend off it: set ingress_allowed_cidrs to the networks that need it, unset
      front_door_id, and apply; then set this input.
    - With builtin_auth_api, it turns ca-api's gate off too, so that a caller reaches ca-api
      without an Entra token at the platform, and tells ca-api the window's expiry: ca-api's
      environment gains MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL, this input verbatim, only while
      MASTERLY_L1_TOKEN_REQUIRED is on (with builtin_auth_api) and the window is open. ca-workers
      and the worker pools never carry it. Nothing else changes: the other fields of both
      authentication configurations, ca-api's ingress and the rest of its environment are as
      without this input.
    - Release dependency: with builtin_auth_api, the fallback needs ca-api v0.146.0 or later
      (the api image). The module only supplies the expiry. From that release the application
      reads it and, until that time, serves a verified session's request that carries no workload
      token instead of refusing it. An older api image does not read it: there the application
      still refuses those requests while the window is open, the break-glass and BFF sessions
      among them, so the window lets nobody in.
    - Terraform cannot act at the time itself: the gates come back at the first plan and apply
      after the time has passed. A plan that still sets a passed time restores them and warns;
      remove the input then.
    - Every change to ca-frontend's authentication configuration, the disable and the restore
      alike, raises the activity-log alert that builtin_auth creates; with builtin_auth_api,
      every change to ca-api's raises the alert alert-<name_prefix>-api-auth-config-write.
  EOT

  validation {
    # A conditional, not `||`, for the reason given on builtin_auth's validations.
    condition     = var.builtin_auth_recovery_until == null ? true : can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$", var.builtin_auth_recovery_until)) && can(timecmp(var.builtin_auth_recovery_until, var.builtin_auth_recovery_until))
    error_message = "builtin_auth_recovery_until must be an RFC 3339 time in UTC, such as 2026-11-14T15:30:00Z."
  }

  validation {
    condition     = var.builtin_auth_recovery_until == null || var.builtin_auth != null
    error_message = "builtin_auth_recovery_until turns off the gate builtin_auth configures, so it requires builtin_auth. Without builtin_auth there is no gate to turn off; remove builtin_auth_recovery_until."
  }

  validation {
    condition     = var.builtin_auth_recovery_until == null || (length(var.ingress_allowed_cidrs) > 0 && !local.allowlist_admits_everyone.ingress) || !var.frontend_ingress_external || var.aca_internal_load_balancer
    error_message = "builtin_auth_recovery_until turns off ca-frontend's gate, which is refused while ca-frontend is open to the internet: set ingress_allowed_cidrs to the networks that need it (not empty, and not a list that admits every address, such as 0.0.0.0/0), or use private ingress (frontend_ingress_external = false or aca_internal_load_balancer = true)."
  }

  validation {
    condition     = var.builtin_auth_recovery_until == null || var.front_door_id == null
    error_message = "builtin_auth_recovery_until turns off ca-frontend's gate, which is refused with front_door_id set: every request then reaches ca-frontend through your Front Door profile, which anyone on the internet can reach, so the gate would be off for the whole internet. Take ca-frontend off Front Door first (ingress_allowed_cidrs set to the networks that need it, front_door_id unset, applied), then set builtin_auth_recovery_until."
  }

  validation {
    # plantimestamp() is unknown under `terraform validate`, so this holds there and is checked
    # at plan. The try() leaves a malformed time to the format validation above.
    condition     = var.builtin_auth_recovery_until == null ? true : try(timecmp(var.builtin_auth_recovery_until, timeadd(plantimestamp(), "60m")) <= 0, true)
    error_message = "builtin_auth_recovery_until must be at most 60 minutes after the plan: the gate may be off for at most 60 minutes per apply. Set a time no later than 60 minutes from now, and plan again if the window must be extended."
  }
}
