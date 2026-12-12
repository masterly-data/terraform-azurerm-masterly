# Inputs read by auth.tf: the OIDC identity provider, the trusted issuer of external tokens, the
# break-glass owner and the BFF's DPoP key.

variable "oidc_tenant_id" {
  type        = string
  default     = null
  description = "Your Microsoft Entra tenant (directory) id, when Entra is your identity provider. Set it and the three endpoints below default to that tenant's single-tenant v2.0 values: oidc_authority and oidc_allowed_issuers to https://login.microsoftonline.com/<tenant>/v2.0, oidc_jwks_uri to https://login.microsoftonline.com/<tenant>/discovery/v2.0/keys. Any of the three you set yourself wins. Leave null for another identity provider, or for a multitenant Entra registration, and set the three explicitly."

  validation {
    condition     = var.oidc_tenant_id == null || can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.oidc_tenant_id))
    error_message = "oidc_tenant_id must be a tenant id (a GUID such as 00000000-0000-0000-0000-000000000000), not a domain name. Find it as Directory (tenant) ID on the app registration's overview."
  }
}

variable "oidc_allowed_issuers" {
  type        = string
  default     = null
  description = "Comma-separated allowlist of acceptable token `iss` values — the trust boundary. Defaults from oidc_tenant_id when that is set. Entra v2.0: https://login.microsoftonline.com/{tenant_id}/v2.0. Normally ONE entry: this install's own issuer. Every entry is trusted install-wide, so do not add a customer tenant here to onboard them — register an org-scoped SSO connection in the product instead, which is bound to the Organizations that registered it."
}

variable "oidc_audience" {
  type        = string
  default     = null
  description = "Audience the ID token must carry. Null (the default) uses oidc_client_id: the backend verifies the ID token the BFF obtained, whose audience is that same client id, so one app registration serves both. Set it only if your identity provider issues tokens for a different audience."
}

variable "oidc_jwks_uri" {
  type        = string
  default     = null
  description = "The IdP's signing-key endpoint. Defaults from oidc_tenant_id when that is set. Entra multitenant: https://login.microsoftonline.com/organizations/discovery/v2.0/keys."
}

variable "oidc_authority" {
  type        = string
  default     = null
  description = "The IdP's discovery base for the BFF. Defaults from oidc_tenant_id when that is set. For example https://login.microsoftonline.com/organizations/v2.0 — /.well-known/openid-configuration is appended."
}

variable "oidc_redirect_uri" {
  type        = string
  default     = null
  description = "The BFF callback the IdP redirects to: https://<frontend host>/api/auth/callback. Leave it null and the module derives it, so a production install is one apply either way. With frontend_custom_domain set it is https://<hostname>/api/auth/callback, which you can register at your IdP before the first apply; a value set alongside the custom domain must name the same host, and the derived value is the one the frontend gets. Without a custom domain it is ca-frontend's own address, https://ca-frontend.<default domain of the environment ca-frontend runs in>/api/auth/callback (ca-frontend.internal.<domain> with frontend_ingress_external = false), the host of the frontend_url output: Azure assigns that domain when it creates the environment, so register the URI at your IdP once the apply has finished and frontend_url is known, before anyone signs in; no second apply is needed, because the value is read only during sign-in, never at boot or by the readiness probe. Set it explicitly when users reach the frontend through another host, such as an Application Gateway or a reverse proxy in front of ca-frontend: an explicit value wins over the derived one. Do not bring production up on the dev identity binding and switch afterwards: that second apply changes identity and the production posture at once, on a running install. See examples/production."

  # The redirect and the bound hostname cannot disagree: a callback to a host the install does
  # not serve breaks sign-in, or sends the authorization code somewhere else. The whole authority
  # is read: user information (anything before an @) is refused, since in
  # https://<hostname>:443@other.example/ the host is other.example, not <hostname>.
  validation {
    condition = var.oidc_redirect_uri == null ? true : (
      var.frontend_custom_domain == null ? true : (
        !strcontains(try(regex("^https://([^/?#]*)", var.oidc_redirect_uri)[0], "@"), "@") &&
        lower(replace(try(regex("^https://([^/?#]*)", var.oidc_redirect_uri)[0], ""), "/:[0-9]*$/", "")) == var.frontend_custom_domain.hostname
      )
    )
    error_message = "oidc_redirect_uri must be an https:// URL on frontend_custom_domain.hostname, with no user information (@) in its authority, when both are set; leave oidc_redirect_uri null and the module derives https://<hostname>/api/auth/callback."
  }
}

variable "trusted_issuer" {
  type = object({
    api = object({
      scope    = optional(string)
      app_role = string
    })
    mcp = object({
      audience = string
      scope    = string
      app_role = string
    })
  })
  default     = null
  description = "The issuer whose access tokens the api trusts from outside the install (ADR 0117): your Entra tenant, for service accounts bound to your own Entra clients and for the MCP server. Null (the default) writes nothing, as before this input existed: MASTERLY_TRUSTED_ISSUERS stays unset, the api trusts no external token, and from api v0.139.0, with identity_binding = \"oidc\", no service account can be created, because a new account must name a trusted issuer. Set it and ca-api (and ca-workers, which reads the api's settings) gets MASTERLY_TRUSTED_ISSUERS with one entry, the install's Entra tenant: its issuer and signing keys are oidc_allowed_issuers and oidc_jwks_uri, and the plan is refused unless they are the single https://login.microsoftonline.com/<tenant GUID>/v2.0 and that tenant's https://login.microsoftonline.com/<tenant GUID>/discovery/v2.0/keys, as oidc_tenant_id sets them (the rule edge.jwt_authn holds too). The API's audience is oidc_audience, by default oidc_client_id. api.scope (optional): the delegated scope the API's app registration exposes, which a person's token must carry in scp. Left out (null), the entry's scope is empty, which matches no token, so the api accepts no person's token from your tenant until you set it; up to api v0.144.0 no published route accepts one anyway. api.app_role: the app role each service account's client is granted on that registration, which its token must carry in roles. mcp.audience: the MCP server's application (client) ID, a GUID, as Entra v2.0 tokens carry it in aud. mcp.scope and mcp.app_role: as for the API, on the MCP server's registration. Each scope and role is the value Entra puts in the token (a scope's name, not its api:// URI; an app role's value, not its display name), with no spaces. Needs identity_binding = \"oidc\" and api v0.139.0 or later, which the plan checks. With edge.jwt_authn set, ca-edge accepts exactly these two audiences, the REST API's (oidc_audience) and mcp.audience: leave edge.jwt_authn.audiences out, or list the same two, or the plan is refused. Before you set it on an install with service accounts created on an api older than v0.139.0: those accounts name no issuer, and once it is set their tokens, which your tenant issues, are matched only to an account bound to that issuer and client, so every call they make is refused with 401 from the apply on. Their clients cannot be bound again (a client id belongs to one account, revoked or not), so after the apply register a new client for each, grant it api.app_role, create its service account with your tenant's issuer, move the integration to it and revoke the old account. See docs/identity.md, \"Trusted issuer\"."

  validation {
    condition     = var.trusted_issuer == null || var.identity_binding == "oidc"
    error_message = "trusted_issuer needs identity_binding = \"oidc\": it trusts your Entra tenant's tokens, which only the oidc binding verifies. Set identity_binding = \"oidc\" with its oidc_* inputs, or leave trusted_issuer unset."
  }

  # A scope or role that is empty, or carries a space, matches nothing in a token (scp is
  # space-delimited), so every external token would be refused. api.scope alone may be left out
  # (null): the entry then carries an empty scope on purpose, so no person's token passes, while
  # service tokens are checked for api.app_role as before. Given, it is held to the same rule, so an
  # empty string is not a second way to leave it out.
  validation {
    condition = var.trusted_issuer == null ? true : alltrue([
      for value in concat(
        var.trusted_issuer.api.scope == null ? [] : [var.trusted_issuer.api.scope],
        [var.trusted_issuer.api.app_role, var.trusted_issuer.mcp.scope, var.trusted_issuer.mcp.app_role],
      ) : can(regex("^\\S+$", value))
    ])
    error_message = "trusted_issuer's api.app_role, mcp.scope and mcp.app_role, and api.scope when given, must each be one non-empty value with no spaces: the scope's name as Entra puts it in scp (not its api:// URI) and the app role's value as it puts it in roles (not its display name). To accept no person's token, leave api.scope out rather than empty."
  }

  validation {
    condition     = var.trusted_issuer == null ? true : can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.trusted_issuer.mcp.audience))
    error_message = "trusted_issuer.mcp.audience must be the MCP server's application (client) ID, a GUID: Entra v2.0 access tokens carry it in aud, never the application ID URI (api://...)."
  }
}

variable "breakglass_owner_email" {
  type        = string
  default     = null
  description = "Break-glass local Owner (ADR 0024): IdP-independent emergency sign-in for an email that already holds the Owner role — recovery, not bootstrap (the endpoint answers 403 until that member exists). Armed only when both breakglass inputs are set; initial_owner_email remains the bootstrap. Null (the default) uses initial_owner_email once breakglass_secret_hash is set, which is the usual choice: that address becomes the first Owner, so it is the one break-glass can admit. Without a hash it stays unset, as before."
}

# --- The BFF's DPoP key ------------------------------------------------------------------
# The frontend's BFF proves possession of a key on every call it makes to the api for a signed-in
# user (DPoP), and the api binds each session to the key that proved its sign-in. auth.tf
# generates the key, rotates it, and hands it to ca-frontend alone. docs/identity.md, "The BFF's
# DPoP key", has the rotation and where the key is held.

variable "enable_bff_dpop_key" {
  type        = bool
  default     = false
  description = "Generate the BFF's DPoP signing key (EC P-256) and hand it to ca-frontend alone, as MASTERLY_BFF_DPOP_KEY (PKCS#8 PEM). The module replaces it every 90 days, at the first apply after the period ends, and keeps the outgoing key on ca-frontend as MASTERLY_BFF_DPOP_KEY_PREVIOUS for 60 minutes after each rotation, so sessions bound to it survive the change; the first apply after those 60 minutes removes it. Applying at least monthly keeps the slots about 90 days apart. If a slot expires inside the other slot's overlap, the older key's overlap is shortened to the gap between rotations; the key current just before the second rotation becomes MASTERLY_BFF_DPOP_KEY_PREVIOUS. If both slots expire before the next apply, both keys are replaced together without retaining the outgoing key, and users must sign in again once. With enable_key_vault the key is a Key Vault secret that ca-frontend reads with its own identity, which holds Key Vault Secrets User on that secret alone; without it, a Container App secret on ca-frontend. The private key is held in Terraform state. Off (default): the frontend generates a key per process, so DPoP-bound sessions do not survive a restart and cannot span frontend replicas. The key takes effect with the first frontend release after v0.145.0; the api's session binding and DPoP replay cache arrive with the first api release after v0.137.0, so on earlier images the key is set but unread. With enable_redis, the api's DPoP replay cache is held in the install's Redis, on either redis_offering; the in-memory cache it uses without Redis is allowed on one api replica only, which api_max_replicas enforces."
}
