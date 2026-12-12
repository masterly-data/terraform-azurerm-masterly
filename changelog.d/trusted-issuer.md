### Added

- `trusted_issuer`: trust your Entra tenant's access tokens, so service accounts can be bound to
  your own Entra clients and the MCP server accepts tokens for its own registration. Set, it writes
  `MASTERLY_TRUSTED_ISSUERS` on `ca-api` and `ca-workers` with one entry: the issuer and signing
  keys `oidc_allowed_issuers` and `oidc_jwks_uri` give (refused unless they are a single tenant and
  that tenant's own keys, as `oidc_tenant_id` sets them), the REST API's audience `oidc_audience`,
  and the scopes, app roles and MCP audience you give. `api.scope` is optional: left out, the
  entry's scope is empty and no person's token from your tenant passes. It needs
  `identity_binding = "oidc"` and api v0.139.0 or later, which the plan checks. Null (the default)
  writes nothing, and the install plans as before. From api v0.139.0, with
  `identity_binding = "oidc"`, no service account can be created without it.
  **Before you set it on an install with service accounts created on an api older than
  v0.139.0:** those accounts name no issuer, and every call they make is refused with `401` from
  the apply on. Their client ids cannot be bound again: register a new client for each, create its
  service account after the apply, and revoke the old one. docs/identity.md ("Trusted issuer")
  has the steps.

### Changed

- `edge.jwt_authn.audiences` is optional when `trusted_issuer` is set: `ca-edge` then accepts
  exactly the audiences `ca-api` trusts your tenant's tokens for, `oidc_audience` and
  `trusted_issuer.mcp.audience`, so the edge and the api cannot disagree. A list given as well
  must name the same two, in any order and case, or the plan is refused. Without
  `trusted_issuer` it is required, as before, and nothing changes for an install that does not
  set `trusted_issuer`.
