# Identity

How the install authenticates its users and which identity each part of it runs as (ADR 0024):
the identity adapter, `ca-frontend` on your own domain, the built-in authentication in front of
the frontend, and the workload identity each role runs as (ADR 0120 §6).

## Identity (ADR 0024)

`identity_binding` selects the adapter:

- **`oidc`** — production: your own IdP. The backend verifies tokens against
  `oidc_allowed_issuers`/`oidc_audience`/`oidc_jwks_uri`; the frontend BFF is the
  confidential client (`oidc_client_id`/`oidc_client_secret`/`oidc_authority`/
  `oidc_redirect_uri`). With Entra, `oidc_tenant_id` fills in the issuer, the signing-key
  endpoint and the authority for a single-tenant registration; any of the three you set
  yourself wins. `oidc_audience` defaults to `oidc_client_id`. Optional break-glass local
  Owner via `breakglass_secret_hash` — a salted Argon2id value minted
  inside the api image with `python -m masterly_app.core.breakglass_credential`, never the
  secret and never a sha256 digest, which the api refuses at startup. A break-glass attempt
  made in the GUI is throttled by the browser's address rather than the frontend's, through
  the [BFF shared secret](#the-bff-shared-secret-masterly_bff_shared_secret) the module
  generates. Break-glass signs in as `breakglass_owner_email`, which defaults to
  `initial_owner_email` once a hash is set: that address becomes the first Owner, and
  break-glass admits only an existing Owner. See
  [Access and identity](https://masterlydata.com/docs/self-hosted/install/#access-and-identity).

  `oidc_allowed_issuers` normally holds **one** entry — this install's own issuer. Every
  issuer listed here is trusted **install-wide**, so it is not the way to onboard an
  additional organization onto one install: register an org-scoped SSO connection in the
  product instead, which is bound to the Organizations that registered it.
- **`dev`** — evaluation only. The module **refuses** `dev` with an open ingress:
  set `ingress_allowed_cidrs` (an IP allowlist) or switch to `oidc`.

**With a custom domain** (`frontend_custom_domain`) a production install is **one apply** with a
certificate from your Key Vault (with a managed certificate, two applies with nothing edited
between them; see below). The
redirect URI is known before anything exists: the module derives
`https://<hostname>/api/auth/callback` from the hostname and gives it to the frontend, so leave
`oidc_redirect_uri` unset and register that URI at your IdP before you apply. If you do set
`oidc_redirect_uri` alongside the custom domain it must name the same host, or the plan is refused.
Before the apply, create the DNS records and, for the Key Vault form, grant the deploying identity
the right to assign a role on the certificate's vault: see
[ca-frontend on your own domain](#ca-frontend-on-your-own-domain-frontend_custom_domain).

**Without a custom domain** a production install is **one apply** as well. Leave
`oidc_redirect_uri` unset and the module derives it from `ca-frontend`'s own address,
`https://ca-frontend.<default domain>/api/auth/callback`, where the default domain is that of the
environment `ca-frontend` runs in (`ca-frontend.internal.<default domain>` with
`frontend_ingress_external = false`). Azure assigns the domain when it creates the environment,
which happens earlier in the same apply, so the URI is not known before the apply but needs no
second one: once it has finished, read `frontend_url` and register
`https://<frontend host>/api/auth/callback` at your IdP. The value is read only during sign-in,
never at boot or by the readiness probe, so the install comes up healthy before you register it.
Set `oidc_redirect_uri` yourself when users reach the frontend through another host, such as an
Application Gateway or a reverse proxy in front of `ca-frontend`: an explicit value wins over the
derived one. [`examples/production/`](../examples/production/) leaves it unset. Do not bring a
production install up with `identity_binding = "dev"` and switch to `oidc` afterwards: that second
apply would change identity and everything else production requires — Key Vault with purge
protection, which cannot be turned off, the control-plane store, Redis — at once, on a running
install.

### The Entra registration checklist

Everything the sign-in app registration needs, in one place. The checklist assumes one Microsoft
Entra ID app registration serves both sign-ins: the application's (`oidc_client_id`, with
`identity_binding = "oidc"`) and the platform gate's (`builtin_auth.client_id`), which is how
[`examples/production/`](../examples/production/) is set up. With two registrations, items 1 and 2
belong to `builtin_auth.client_id`'s, items 3 to 5 to `oidc_client_id`'s, and item 4 to
`builtin_auth.client_id`'s as well with `builtin_auth_api`.

`<frontend host>` is your `frontend_custom_domain` hostname, or without one the host of the
`frontend_url` output once the apply has finished ([one apply](#identity-adr-0024)). Each item names
what an install shows when the setting is missing, so you can search for the message you see.

1. **Two Web redirect URIs.** Under **Authentication**, platform **Web**, register both:
   - `https://<frontend host>/.auth/login/aad/callback`, for the platform gate (`builtin_auth`);
   - `https://<frontend host>/api/auth/callback`, for the application's own sign-in.

   *Missing:* Entra shows `AADSTS50011` ("The redirect URI ... specified in the request does not
   match the redirect URIs configured for the application") instead of returning to the frontend.
   The URI in that message tells you which of the two is missing.
2. **ID tokens on.** Under **Authentication**, **Implicit grant and hybrid flows**, tick **ID
   tokens (used for implicit and hybrid flows)**. The platform gate asks Entra for an ID token
   directly.

   *Missing:* the sign-in redirect back to `/.auth/login/aad/callback` fails, and the reason,
   `AADSTS700054` ("response_type 'id_token' is not enabled for the application"), appears only
   in the log of the `http-auth` sidecar that Container Apps runs beside `ca-frontend`
   (`ContainerAppConsoleLogs`, container name `http-auth`), not in the application's own log.
3. **The optional ID-token claims `auth_time` and `email`, with the Graph `email` permission.**
   Under **Token configuration**, **Add optional claim**, token type **ID**, add `auth_time` and
   `email`, and accept the prompt to add the Microsoft Graph `email` permission (delegated; it
   appears under **API permissions**). Entra puts neither claim in an ID token by default.

   *Missing `auth_time`:* every sign-in is refused with `401` `SESSION_EXPIRED_POLICY`, and
   `ca-api`'s log has `oidc: token from <issuer> states no auth_time; an interactive sign-in is
   required`. The api needs the time of the interactive sign-in to bound a session's lifetime,
   so it never accepts a token without it.

   *Missing `email`:* the api signs the user in by `preferred_username` (the user principal
   name) instead, and logs `oidc: token from <issuer> carries no usable email; signing in by
   preferred_username`. Where the UPN is not the address in `initial_owner_email`, the one-time
   Owner bootstrap never matches, and the first user signs in with no Owner role and nobody to
   grant one.
4. **v2.0 access tokens.** In the registration's **Manifest**, set `requestedAccessTokenVersion`
   to `2` (`api.requestedAccessTokenVersion` in the Microsoft Graph form of the manifest).

   *Missing:* Entra issues v1 access tokens, whose issuer is `https://sts.windows.net/<tenant>/`,
   not the `https://login.microsoftonline.com/<tenant>/v2.0` the install trusts. With
   `builtin_auth_api` every workload token is refused and `ca-api` answers the frontend's calls
   with `401` (the `alert-<name_prefix>-api-401` alert fires); see
   [The api's gate](#the-apis-gate-builtin_auth_api).
5. **The first Owner's Email attribute.** In **Users**, open the user who is to become the first
   Owner and set **Contact information**, **Email**, to exactly the address in
   `initial_owner_email` (compared without regard to case). The `email` claim of item 3 carries
   this attribute, not the sign-in name.

   *Missing or different:* as for a missing `email` claim above: the sign-in succeeds, the user
   is not made Owner, and nothing in the product can make them one. Fix the attribute and sign
   in again; the bootstrap stays armed until an active Owner exists.
6. **Recommended: assignment required.** In **Enterprise applications**, open the registration's
   enterprise application, **Properties**, and set **Assignment required?** to **Yes**; then
   assign the users or groups who may use Masterly under **Users and groups**. Without it any
   user of your tenant passes both the platform gate and Entra sign-in, and only the application's
   membership check keeps them out.

   *Set, user not assigned:* Entra refuses the sign-in with `AADSTS50105` ("Your administrator
   has configured the application ... to block users unless they are specifically granted
   ('assigned') access").

Then, for `builtin_auth`: add a client secret and pass it as `builtin_auth_client_secret`, and set
`builtin_auth = { tenant_id = "...", client_id = "..." }` with the tenant the module deploys to
(the [steps below](#built-in-authentication-in-front-of-the-frontend-builtin_auth)). For
`identity_binding = "oidc"`: pass the same client id and a secret as `oidc_client_id` and
`oidc_client_secret`, and `oidc_tenant_id`.

### ca-frontend on your own domain (`frontend_custom_domain`)

Null by default, which binds no hostname and creates nothing: `ca-frontend` answers on its
Container Apps FQDN, as before the input existed. Set it and `ca-frontend` also answers on your
hostname. The Key Vault form uses your own certificate, held in your Key Vault, both on a public
environment and on an internal one (`aca_internal_load_balancer = true`) behind your Application
Gateway:

```hcl
frontend_custom_domain = {
  hostname                        = "masterly.example.com"
  certificate_key_vault_secret_id = "https://kv-contoso-certs.vault.azure.net/secrets/masterly-example-com"
  key_vault_id                    = "/subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.KeyVault/vaults/kv-contoso-certs"
}
```

- **The certificate stays in your vault.** The module takes a reference, the certificate's
  secret id **without a version**, and no certificate, key or password: none enters Terraform
  or its state. The Container App Environment reads the certificate from the vault itself, and
  because the reference names no version it picks up a certificate you renew in the vault
  without an apply. A versioned id, or a `/certificates/` URL, is refused at plan.
- **A dedicated identity reads it.** The module creates `id-<prefix>-frontend-cert`, attaches it
  to the Container App Environment and to no app, and grants it **Key Vault Secrets User** on
  the certificate's secret alone, never on the vault. It is not the frontend's identity: the
  frontend is the app an attacker reaches first, and a read on the certificate would hand them
  your hostname's private key.
- **The vault** must use Azure RBAC authorization, and must be reachable from the Container App
  Environment: a vault that admits only private endpoints the environment cannot reach, or a
  firewall that does not admit it, fails the certificate at apply. The module does not change
  your vault's network.
- **The deploying identity** needs the right to create that role assignment on the vault
  (`Microsoft.Authorization/roleAssignments/write`): **Owner**, **User Access Administrator** or
  **Role Based Access Control Administrator** on the vault or the secret. A subscription-scope
  grant of one of those covers it when the vault is in the install's subscription. Entra role
  assignments propagate eventually, so a first apply can fail on the certificate inside that
  window; re-run the apply.
- **The binding** is an SNI binding of exactly your hostname to `ca-frontend`. It changes
  nothing else about the app: `ingress_allowed_cidrs` applies to the hostname as to the FQDN,
  and ingress stays HTTPS-only.
- **`frontend_url`** becomes `https://<hostname>`, and on `identity_binding = "oidc"` the
  frontend's redirect URI is `https://<hostname>/api/auth/callback`.
- **The TXT record comes first.** Azure checks the `asuid.<hostname>` TXT record when it binds
  the hostname, during the first apply. Its value is the `custom_domain_verification_id` output,
  and can be read from your subscription before that apply. The A or CNAME record that routes
  the hostname points at your gateway, or at the environment once it exists.
  [docs/networking.md](networking.md#ca-frontend-on-your-own-domain) lists both records,
  when each can be created, and the Application Gateway settings.

#### With a certificate Azure issues (`managed_certificate = true`)

On a public environment you can leave the certificate to Azure instead:

```hcl
frontend_custom_domain = {
  hostname            = "masterly.example.com"
  managed_certificate = true
}
```

Container Apps issues a managed certificate for the hostname, in the environment `ca-frontend`
runs in, and renews it; the module binds it to the hostname by SNI, with the same effect on the
app, `frontend_url` and the redirect URI as above.

- **No Key Vault access at all.** Nothing of the Key Vault form is created: no
  `id-<prefix>-frontend-cert` identity, no role assignment, and no vault to name or reach. No
  certificate, key or password enters Terraform or its state.
- **One source.** Set `managed_certificate = true` with neither Key Vault field, or both Key Vault
  fields without it; an input that names both sources, or half a Key Vault reference, is refused
  at plan.
- **A public environment only.** Azure cannot issue a managed certificate on an internal
  environment, so the plan refuses it with `aca_internal_load_balancer = true`; behind an
  Application Gateway, use the Key Vault form.
- **A subdomain only, validated by CNAME.** Azure checks that the hostname is a CNAME to
  `ca-frontend`, which an apex name cannot be. The CNAME's target exists only once the
  environment does, so a fresh install takes **two applies**: the first stops before the hostname
  is bound, you create the CNAME, and the second binds it. The redirect URI is known before
  either and does not change, so nothing is edited between them.
  [docs/networking.md](networking.md#with-a-managed-certificate-managed_certificate--true) has the
  records and the order.

### Built-in authentication in front of the frontend (`builtin_auth`)

`identity_binding` decides how the **application** signs a caller in. `builtin_auth` adds a
second, independent gate at the **platform**: Container Apps built-in authentication (often
called EasyAuth) with Microsoft Entra ID, on `ca-frontend`, and on `ca-api` once you turn on
`builtin_auth_api`. A browser without an Entra sign-in for your tenant is redirected to Entra
sign-in before it reaches the frontend, and a user who passes it still has to sign in to the
application, which decides the member and their roles. Neither layer relies on the other. Unset
(the default), the module configures none.

**In production the gate is on by default.** With `mode = "production"`, a plan that sets neither
`builtin_auth` nor `builtin_auth_opt_out` is refused. To run a production install without the
platform gate, record why in `builtin_auth_opt_out = { reason = "..." }` (default `null`): the
plan then proceeds, and the check `builtin_auth_opted_out_in_production` warns on every plan,
quoting the reason. An empty or whitespace-only reason is refused, and so is the opt-out set
together with `builtin_auth`. In `mode = "demo"` the opt-out is accepted and has no effect.

| App | Unauthenticated request | Who is admitted |
|---|---|---|
| `ca-frontend` | Redirected to Entra sign-in | Users of `tenant_id` signing in through `client_id`. The module always serves the liveness path `/api/healthz` without sign-in, so a gateway's health probe gets `200`; the paths in `frontend_excluded_paths` (empty by default), each matched exactly, are served without sign-in too. `/api/readyz` and every other path stay gated unless listed. Every path served without sign-in is reachable by anyone `ingress_allowed_cidrs` admits. |
| `ca-api`, `builtin_auth_api = false` (the default) | Not gated | The module configures no built-in auth on the api. |
| `ca-api`, `builtin_auth_api = true` | `401`, on every path, with no redirect | Tokens for the audience `client_id` issued to `ca-frontend`'s workload identity (`id-<prefix>-frontend`) and, with `edge` set, `ca-edge`'s (`id-<prefix>-edge`). Nothing else: not a browser sign-in through `client_id`, and no other identity of the install. No path is excluded. |
| `ca-edge`, `builtin_auth_edge = false` (the default) | Not gated at the platform | Envoy alone answers: `jwt_authn` (`edge.jwt_authn`) on the machine paths, and `404` elsewhere. |
| `ca-edge`, `builtin_auth_edge = true` | `401`, with no redirect, on every path but the machine paths | Tokens issued to `client_id` by the issuer in `oidc_allowed_issuers`. `/v1`, `/v1/*`, `/mcp`, `/.well-known/oauth-protected-resource` and `/.well-known/oauth-protected-resource/mcp` reach Envoy without one. |

Without `builtin_auth_api` the module gates the frontend only. The api is reached internally: the
frontend's server-side calls go to `ca-api` inside the Container Apps environment, and the module
puts no platform gate on it; the application authenticates its callers as `identity_binding`
sets. With `edge`, ca-api stays internal in the aca environment even if
`api_ingress_external = true`; the ignored input warns, and outside clients use `edge_url`.
In the app environment ca-api keeps its VNet-only HTTPS ingress.

`api_allowed_applications` and `api_allowed_audiences` configured a gate on `ca-api` in 0.19.0
and 0.19.1. They are deprecated and ignored, and `builtin_auth_api` does not read them: a plan
that sets either succeeds and warns (`builtin_auth_api_entries_are_ignored`). Remove them from
`builtin_auth`.

#### The api's gate (`builtin_auth_api`)

`builtin_auth_api = true` (ADR 0120 §2) puts the platform gate on `ca-api` too. It validates
tokens against `builtin_auth`'s registration, so it requires `builtin_auth`, and a caller requests
its token for the audience `builtin_auth.client_id`, the bare client id: Easy Auth always admits a
registration's own client id as an audience, and the module adds no other. Only `ca-frontend`'s
and `ca-edge`'s workload identities are allowed applications: a browser's ID token for the same
registration carries that audience but is refused, because the registration itself is not one of
them. Every other request gets `401`; no path is excluded: a path that must be reached without
this token, such as a webhook, is for `ca-edge`'s proxy in front of the api to exempt, never for
the api's gate. The application still authenticates every caller as `identity_binding` sets.

- **Off by default. Turn it on only after the callers send their token.** With it on, `ca-api`
  refuses every request that does not carry `ca-frontend`'s or `ca-edge`'s workload-identity
  token. On a `ca-frontend` or `ca-edge` release that does not yet send that token, every call the
  frontend's server makes on a user's behalf is refused, and the application is unusable until the
  switch is turned off again, as happened with 0.19.x on 2026-10-22. Upgrade both apps to releases
  that send it first, then turn this on. The `ca-api` release must also verify the token and
  accept empty edge and recovery client ids (below), or it refuses to start. `ca-edge` is Envoy,
  configured by this module: it sends its token with `edge.workload_token = true`, set in the same
  apply (see [ca-edge's workload token](#ca-edges-workload-token-edgeworkload_token)). With
  `edge` set and `edge.workload_token` off, the check `builtin_auth_api_edge_sends_its_workload_token`
  warns that every machine call through `ca-edge` gets `401`.
- **The module wires both ends of the token.** With the switch on, `ca-frontend` gets
  `MASTERLY_API_AUDIENCE` (`builtin_auth.client_id`) and `AZURE_CLIENT_ID` (its own identity's
  client id, so a token request is not ambiguous when `registry_identity_id` gives it a second
  identity), and requests the token for that audience. `ca-api`, `ca-workers`, which shares its
  environment, and each worker pool (`worker_pools`), whose env is `ca-api`'s, get the trust the
  application verifies the token against (ADR 0119):
  `MASTERLY_WORKLOAD_ISSUER` (the gate's `https://login.microsoftonline.com/<tenant>/v2.0`),
  `MASTERLY_WORKLOAD_JWKS_URI` (`…/<tenant>/discovery/v2.0/keys`),
  `MASTERLY_WORKLOAD_API_AUDIENCE` (the same audience), `MASTERLY_WORKLOAD_FRONTEND_CLIENT_ID`,
  `MASTERLY_WORKLOAD_EDGE_CLIENT_ID` (`ca-edge`'s identity with `edge`, empty without it),
  `MASTERLY_WORKLOAD_RECOVERY_CLIENT_ID` (empty until `ca-recovery` exists), and
  `MASTERLY_L1_TOKEN_REQUIRED = "true"`. `ca-serve`, where it exists, gets the same trust, each
  value equal to `ca-api`'s. Off, none of them is set. Once `ca-serve`'s gate is recorded
  (`serve_gate_passed`; `docs/networking.md`, "The ca-serve routes"), `ca-frontend` also gets
  `MASTERLY_SERVE_AUDIENCE`, the audience it requests its token for when it calls `ca-serve`:
  `builtin_auth.client_id`, the same value `ca-serve` verifies as `MASTERLY_WORKLOAD_API_AUDIENCE`.
  With the switch off or the gate not recorded, it is not set.
- **The registration must issue v2.0 access tokens.** Set `requestedAccessTokenVersion` to `2`
  in the app registration's manifest (`api.requestedAccessTokenVersion` in the Microsoft Graph
  form). Without it Entra issues v1 tokens, whose issuer is `https://sts.windows.net/<tenant>/`,
  and the application refuses every workload token.
- **The registration must be in the deployment's tenant.** The workload identities' tokens come
  from the tenant the module deploys to, so `builtin_auth.tenant_id` must be that tenant; a plan
  where it is not warns through the check `builtin_auth_tenant_is_the_deployment_tenant`.
- **A broken gate is alerted on.** With the switch on, `alert-<name_prefix>-api-401` (severity 1)
  fires when `ca-api` returns more than 20 responses with status 401 in 15 minutes, which is what
  a wrong allowed-client list looks like. It routes through `alert_email` or
  `alert_action_group_id`, does not need `enable_diagnostics`, and also counts the application's
  own 401s, which are occasional and sit below the threshold.
- **Nothing else moves.** `ca-api` carries `builtin_auth_client_secret` whenever `builtin_auth` is
  set, so turning the switch on or off changes the env above, a new revision of each app that
  carries it (`ca-frontend`, `ca-api` and `ca-workers`, or each worker pool in place of
  `ca-workers`, and `ca-serve` where it runs), and the api's `authConfigs/current`
  (`module.masterly.azapi_resource.builtin_auth["api"]`, the address 0.19.0 and 0.19.1 used), and
  nothing else on them.
- **The recovery fallback turns it off too.** While `builtin_auth_recovery_until` is open, at most
  60 minutes and only behind a network restriction, it turns this gate off along with
  `ca-frontend`'s, so that under an Entra outage a caller reaches `ca-api` with the application's
  own authentication alone in front of it (ADR 0117, amended 2026-11-02).
  `MASTERLY_L1_TOKEN_REQUIRED` stays `"true"`, and the api is told the window's expiry: its
  environment gains `MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL`, the input as given. This needs ca-api
  v0.146.0 or later: from that release, until that time, the application serves a verified
  session's request that carries no workload token instead of refusing it (ADR 0119); an older
  api image does not read the variable and still refuses those requests. The rest of the api's
  configuration, its ingress and the rest of its environment stay as they are. Every write to the
  api's auth configuration raises the activity-log alert `alert-<prefix>-api-auth-config-write`,
  which exists whenever the switch is on. See
  [Recovery fallback](#recovery-fallback-turning-the-gates-off-builtin_auth_recovery_until).
- **A hand-made configuration is imported once.** An install that configured built-in auth on
  `ca-api` by hand imports it in the first apply that sets `builtin_auth_api`, as for the frontend
  below, with `["api"]` and the api's `authConfigs/current`.

#### ca-edge's backstop (`builtin_auth_edge`)

`builtin_auth_edge = true` (ADR 0120, as amended by ADR 0117 and clarified on 2026-11-22) puts a
default-deny gate on `ca-edge`, behind Envoy's own token check. The platform lets the machine
paths through without a token, because Envoy's `jwt_authn` validates them, and answers `401`,
with no redirect, to every other request that does not carry a token issued to
`builtin_auth.client_id` by the issuer in `oidc_allowed_issuers`. Off (the default), the module
configures nothing on `ca-edge`.

- **Exactly five paths are excluded.** An excluded path matches exactly, and `<path>/*` matches
  the whole tree below it but never a sibling. So `/v1` and `/v1/*` let through `/v1` and
  everything under it, but not `/v1x`. `/mcp` lets through that path only, so a path below
  `/mcp` is refused at the platform. `/.well-known/oauth-protected-resource` and
  `/.well-known/oauth-protected-resource/mcp` are let through. `/` and every other path answer
  `401`. Set `edge.jwt_authn` with it: the platform does not check a token on these paths, so
  without `jwt_authn` nothing in front of `ca-api` does.
- **It requires `builtin_auth`, `edge` and a single-tenant issuer.** The gate trusts the issuer
  Envoy's `jwt_authn` trusts, so `oidc_allowed_issuers` (or `oidc_tenant_id`) must be exactly
  one `https://login.microsoftonline.com/<tenant id>/v2.0`. A plan without `builtin_auth` or
  `edge`, or with a list of issuers, `organizations`, `common`, a v1 or a non-Entra issuer, is
  refused. That tenant should be `builtin_auth.tenant_id`: a plan where it is not warns through
  the check `builtin_auth_edge_tenant_is_builtin_auth_tenant`, because a registration lives in
  one tenant.
- **No secret.** `ca-edge` serves no browser sign-in, so its registration names no client secret
  and `ca-edge` carries none. Like the frontend's, its gate admits only tokens issued to the
  registration itself.
- **The recovery fallback never turns it off.** `builtin_auth_recovery_until` turns off
  `ca-frontend`'s gate and `ca-api`'s, never this one.
- **Alerted.** Every write to `ca-edge`'s auth configuration raises the activity-log alert
  `alert-<prefix>-edge-auth-config-write`, which exists whenever the switch is on.
- **Nothing else moves.** Turning the switch on or off adds or removes `ca-edge`'s
  `authConfigs/current` (`module.masterly.azapi_resource.builtin_auth["edge"]`) and the alert;
  `ca-edge`'s container app, its Envoy configuration, and the other gates stay as they are.

#### ca-edge's workload token (`edge.workload_token`)

`ca-api`'s gate (`builtin_auth_api`) admits only `ca-frontend`'s and `ca-edge`'s workload-identity
tokens, never a caller's own. `edge.workload_token = true` (layered authentication, ADR 0120 §2)
gives every request `ca-edge` forwards to `ca-api` two credentials: `Authorization` carries
`ca-edge`'s own token (L1, for the gate), and `X-Masterly-Credential` carries the caller's
`Authorization` value as it arrived, scheme included (L2, for the application). The caller's
`DPoP` header is forwarded unchanged. Off (the default), the caller's `Authorization` reaches
`ca-api` unchanged and `ca-edge`'s configuration is exactly as before.

- **It requires `builtin_auth_api = true` and `edge.jwt_authn`.** The token is requested for the
  audience `builtin_auth.client_id`, which only `ca-api`'s gate with its workload trust admits,
  and `ca-edge` attaches it only after `jwt_authn` has validated the caller. A plan with the
  switch on and either missing is refused.
- **Turn it on in the same apply as `builtin_auth_api`.** It cannot go first (the plan is
  refused without the gate), and after the gate every machine call through `ca-edge` gets `401`
  until it is on. Upgrade `ca-frontend` and `ca-api` to releases that send and verify the
  workload token first (above), with a `ca-api` release that also reads
  `X-Masterly-Credential` (next), then set both switches together. Turning it off again goes
  the same way: turn off `builtin_auth_api` with it, or the check warns.
- **Release dependency: api `v0.141.0` or later.** The api reads the caller's credential from
  `X-Masterly-Credential` when `Authorization` carries `ca-edge`'s workload token from `v0.138.0`
  (MAS-4376). Before `v0.141.0`, though, it refuses to start unless all six
  `MASTERLY_WORKLOAD_*` settings are non-empty, and the module always sets
  `MASTERLY_WORKLOAD_RECOVERY_CLIENT_ID` empty, because no `ca-recovery` exists yet; `v0.141.0`
  accepts an empty edge or recovery client id (MAS-5562). So `v0.141.0` is the first api release
  that both starts with `builtin_auth_api` on and serves calls through `ca-edge` with this switch
  on. Module 0.27.0 is the first module release whose default api image is that new: 0.25.0
  and 0.26.0 default to `v0.138.0`, which does not start with `builtin_auth_api` on. The module
  wires everything else this needs: the workload trust on `ca-api` above, and the header swap
  here. An api release
  older than `v0.138.0` that verifies the workload token reads the caller's credential from
  `Authorization` and refuses every SDK, REST and MCP call through `ca-edge` once the switch is
  on. So on an install that pins an older `api_image`, leave `builtin_auth_api` and this switch
  off until it runs `v0.141.0` or later: with the gate on and the switch off, the gate refuses
  the same calls with `401`.
- **Only on the forwarded routes.** `/v1` (the `ca-serve` routes included) and `/mcp` carry the
  swap; the routes `ca-edge` answers itself (`413`, `404`) never fetch or carry the token.
- **A caller's own `X-Masterly-Credential` is refused** with `400` at the edge, before any token
  is fetched: the caller never chooses the credential the application reads as its own.
- **It fails closed.** When a worker has no token (the managed identity endpoint unreachable or
  answering an error, or its variables unset, and no earlier token that has not expired),
  `ca-edge` answers `503` with an empty body and the request never reaches `ca-api`; the
  caller's token is never sent on in `Authorization`.
- **A failed refresh uses the token the worker still holds.** A worker fetches a new token from
  5 minutes before the old one expires. When that fetch fails, the request goes on with the old
  token, which has not expired, and the next request tries the fetch again. A short error of the
  endpoint in those 5 minutes therefore refuses nothing; `503` starts only when the old token
  has expired and no new one could be fetched. The request that tries the fetch waits for it
  first, at most 5 seconds when the endpoint does not answer; the others are not held up.
- **The token.** `ca-edge` requests it from the app's managed identity endpoint
  (`IDENTITY_ENDPOINT`, with `IDENTITY_HEADER`, both set by Container Apps in the running
  container) as `id-<prefix>-edge`, named by client id because `ca-edge` can also carry the pull
  identity (`registry_identity_id`). Each Envoy worker caches it per audience and fetches a new one
  5 minutes before it expires. Neither the token nor `IDENTITY_HEADER` is in the configuration,
  the plan, the revision or the access log, which still holds no `Authorization`,
  `X-Masterly-Credential` or `DPoP`.
- **One fetch at a time.** On each worker, one request fetches the token and the others send no
  identity request meanwhile. During a refresh they use the token the worker still holds, which
  has not expired. While a worker fetches its first token (after a new revision or replica
  starts, or when the last token expired with no traffic), it has none to give them: they are
  answered `503` with `Retry-After: 1`, and a retry a moment later is forwarded. This is brief
  (the endpoint runs beside the container) and counts toward the `edge-5xx` alert like any
  other `503`.
- **Envoy starts through `/bin/sh`.** The endpoint's address is known only in the running
  container, so with the switch on `ca-edge`'s args are a short `/bin/sh` script that reads it from
  `IDENTITY_ENDPOINT`, fills it into the configuration and `exec`s Envoy; it refuses to start
  Envoy when the variable is unset, is not `http://<host>:<port>/<path>`, or carries a query or
  fragment. The image's entrypoint still drops from root to the `envoy` user first
  (`exec su-exec envoy "${@}"`, whatever the command), for this script as for Envoy itself. A
  mirrored `edge.image` must keep the upstream image's entrypoint, `/bin/sh` and `sed`.
- **What moves.** Turning it on or off rolls a new `ca-edge` revision (its args); `ca-api`'s and
  the other apps' configurations stay as they are.

To set it up, use an app registration in your tenant (one you already use for built-in auth is
fine; the module takes over its configuration). [The Entra registration
checklist](#the-entra-registration-checklist) has every setting the registration needs, with what
fails without each; the steps here are the ones for `builtin_auth`:

1. Add `https://<frontend host>/.auth/login/aad/callback` as a **Web** redirect URI and enable
   **ID tokens**.
2. Add a client secret and pass it as `builtin_auth_client_secret`. The module stores it as the
   Container App secret `microsoft-provider-authentication-secret` (a Key Vault reference with
   `enable_key_vault`), the name Azure gives it. It is on `ca-frontend`, which uses it, and also
   on `ca-api`, which uses it with `builtin_auth_api` and carries it either way, so that turning
   the switch on or off, or upgrading from 0.19.0 or 0.19.1, never moves the secret.
3. Set `builtin_auth = { tenant_id = "...", client_id = "..." }`, with the tenant the module
   deploys to.
4. Before `builtin_auth_api`: set `requestedAccessTokenVersion` to `2` in the registration's
   manifest, so the workload tokens are v2.0.

An install that already configured built-in auth on the frontend by hand imports that
configuration once, in the first apply that sets `builtin_auth`, or the apply fails because it
already exists:

```hcl
import {
  to = module.masterly.azapi_resource.builtin_auth["frontend"]
  id = "/subscriptions/<subscription id>/resourceGroups/<aca resource group>/providers/Microsoft.App/containerApps/ca-frontend/authConfigs/current"
}
```

**Upgrading from 0.19.0 or 0.19.1.** Those versions also configured `ca-api`. Unless you set
`builtin_auth_api = true`, the first plan on this version destroys that one resource,
`module.masterly.azapi_resource.builtin_auth["api"]` (the api's `authConfigs/current`), and
changes nothing else: the frontend's configuration, both apps and their secrets stay as they are.
Set `builtin_auth_api = true` to keep it only once ca-frontend and ca-edge send their
workload-identity token (ca-edge with `edge.workload_token`); before that it refuses every BFF call (see
[The api's gate](#the-apis-gate-builtin_auth_api)). If your configuration still has the
`for_each` import block those versions documented, with `"api"` in it, narrow it to the frontend
as above or delete it first: without `builtin_auth_api = true`, an import block for `["api"]`
names an instance this version does not have, and the plan fails. An install that configured
built-in auth on `ca-api` by hand and never imported it keeps that configuration; remove it in
the portal (the app's **Authentication** page) if you want the api reached without it.

#### Behind a reverse proxy (`builtin_auth.forward_proxy`)

With a proxy that replaces `Host` in front of `ca-frontend`, such as Azure Front Door, set
`forward_proxy = { convention = "Standard" }` in `builtin_auth`, so the gate builds its sign-in
callback from `X-Forwarded-Host`. Unset, the body is written exactly as before and nothing changes
on upgrade. [Behind a reverse proxy](networking.md#behind-a-reverse-proxy-azure-front-door-a-gateway)
has the whole topology, including why it must be set only when every request comes through the
proxy.

#### Recovery fallback: turning the gates off (`builtin_auth_recovery_until`)

When users cannot pass the platform sign-in, for example during an Entra outage, and no other way
in is available, `builtin_auth_recovery_until` turns `ca-frontend`'s built-in authentication off,
and with `builtin_auth_api` `ca-api`'s too, until a time you set, so that a browser reaches the
application's own sign-in, including its break-glass path. Set it to an RFC 3339 UTC time, such as
`2026-11-14T15:30:00Z`, and apply.

- **At most 60 minutes.** A time more than 60 minutes after the plan is refused. To extend the
  window, plan and apply again with a new time.
- **Only behind a network restriction.** It is refused unless something besides the gate limits
  who reaches the frontend: an `ingress_allowed_cidrs` that is not empty and does not admit every
  address (`0.0.0.0/0`, or ranges that together cover the whole IPv4 space),
  `frontend_ingress_external = false`, or `aca_internal_load_balancer = true`. It is also refused
  without `builtin_auth`.
- **Not behind Azure Front Door.** It is refused with `front_door_id` set, whatever the allowlist
  or ingress. Every request then reaches `ca-frontend` through your Front Door profile, which
  anyone on the internet can reach, so the Front Door addresses in `ingress_allowed_cidrs` restrict
  nothing. To use the window on such an install, first take `ca-frontend` off Front Door: set
  `ingress_allowed_cidrs` to the networks that need it, unset `front_door_id`, and apply. Put both
  back once the window has closed.
- **The api's gate with `builtin_auth_api`, and nothing else.** Without `builtin_auth_api`,
  `ca-api` has no gate and the window changes nothing on it. With it, the window turns the api's
  gate off as well: under an Entra outage neither `ca-frontend`'s nor `ca-edge`'s
  workload-identity token can be issued, so the gate would otherwise refuse every call. The gates'
  `platform.enabled` changes; the rest of both configurations, and `ca-api`'s ingress, stay as
  they are. With `edge`, ca-api stays internal in the aca environment.
- **The api is told the window's expiry, and nothing else is.** With `builtin_auth_api`, `ca-api`'s
  environment carries `MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL`, set to `builtin_auth_recovery_until`
  verbatim, only while `MASTERLY_L1_TOKEN_REQUIRED` is on and the window is open (ADR 0117 item 5,
  ADR 0119). Without `builtin_auth_api`, or at the first plan after the time, it is not set.
  `ca-workers` and the worker pools never carry it. Opening, extending and closing the window each
  change `ca-api`'s environment, so each starts a new `ca-api` revision (see "The new `ca-api`
  revision must start during the outage" below).
- **Release dependency: api `v0.146.0` or later.** With `builtin_auth_api`, the fallback needs
  ca-api v0.146.0 or later (MAS-5664). The module only supplies the expiry. From that release the
  application reads it on each request and, until that time, serves a verified session's request
  that carries no workload token instead of refusing it; its own authentication stays in front.
  An older api image does not read the variable: there the application still refuses those
  requests while the window is open, the break-glass and BFF sessions among them, so the window
  lets nobody in. Module 0.27.0's default api image is `v0.143.0`, which is older. On an install
  that runs `builtin_auth_api` with an api image below `v0.146.0`, upgrade `ca-api` before you
  need the fallback: an outage is too late to find out.
- **The new `ca-api` revision must start during the outage.** With `builtin_auth_api`, opening
  the window rolls a new `ca-api` revision during the outage the fallback is for, because it
  changes `ca-api`'s environment. Before this variable existed, the window wrote only the gates'
  configurations and started no revision. That revision must start with managed-identity tokens:
  as `id-<prefix>-apps` it resolves its Key Vault secret references (`enable_key_vault`), pulls
  its image where the registry is read with a managed identity, and on `database_auth = "entra"`
  or `redis_auth = "entra"` signs in to PostgreSQL or Redis with one; its readiness probe opens
  PostgreSQL, Redis and Key Vault. Entra issues those tokens too, so an outage that stops user
  sign-in may stop them as well. Until the new revision is ready,
  the previous one keeps all traffic, without `MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL`: the
  gates are off, and the application still refuses the break-glass and BFF sessions. After the
  apply that opens the window, check that `ca-api`'s newest revision is ready and holds the
  traffic (`az containerapp revision list -n ca-api -g <resource group>`) before you rely on the
  fallback. That such a revision starts has not yet been confirmed on a live install, nor what
  an Entra outage does to the tokens it starts with: the check is open in
  [releasing.md](releasing.md#live-checks-before-the-next-tag).
- **Restored at the next plan, not at the time itself.** Terraform does not run on its own: the
  gates come back at the first plan and apply after the time has passed. Run that apply as soon
  as the window ends. A plan that still sets a passed time turns the gates back on and warns
  through the check `builtin_auth_recovery_window_has_expired`; remove the input then.
- **Alerted both ways.** With `builtin_auth` set, the module creates the activity-log alert
  `alert-<prefix>-frontend-auth-config-write`, which fires on every write to `ca-frontend`'s auth
  configuration and notifies the install's action group (`alert_email` or
  `alert_action_group_id`). With `builtin_auth_api`, it also creates
  `alert-<prefix>-api-auth-config-write`, which does the same for `ca-api`'s. Both exist for as
  long as their gate does, not only during a window. They fire on the disable and the restore,
  any change made outside Terraform, and also an apply that changes `builtin_auth` itself;
  confirm each one was intended. The api's alert covers every write after it exists, not the
  apply that turns `builtin_auth_api` on or off: turning it on creates the alert and `ca-api`'s
  configuration in the same apply, so that first write can land before the alert does, and
  turning it off deletes the configuration and the alert together. With `builtin_auth_edge`,
  `alert-<prefix>-edge-auth-config-write` does the same for `ca-edge`'s, which the window never
  writes.

The configuration is written with the `Azure/azapi` provider, because azurerm has no resource
for it; the same provider starts the [migrate job](data-plane.md#the-migrate-job) at apply. The module
requires that provider whether or not you set `builtin_auth`, so an
air-gapped install mirrors it alongside azurerm, random, tls and time.

### The BFF shared secret (`MASTERLY_BFF_SHARED_SECRET`)

Some calls do not reach the `api` from the browser. The browser asks the frontend's BFF, and the
BFF calls the `api` server-side, so on its own the `api` sees a frontend replica's address. Two
limits in the `api` are keyed on the caller's address, and both would then lump every browser
behind a replica together:

- **The sign-in page's public reads.** Before anyone signs in, the sign-in page asks the `api`
  for the Organization the install is bound to and for its sign-in logo, and once a person has
  chosen an Organization, for that Organization's logo. The `api` limits these reads per client,
  and a browser keeps each answer for five minutes. Keyed on the replica, all browsers would
  share one window, and past it the reads are refused and the sign-in page shows without the
  Organization's logo. This applies on every install, whether or not break-glass is armed, which
  is why the module sets the secret on every install.
- **A break-glass sign-in made in the GUI**, once `breakglass_secret_hash` is set. Its throttle
  and audit record are keyed on the address, so every GUI attempt would share one throttle
  window: a few wrong guesses from anyone would throttle the genuine break-glass sign-in through
  the GUI as well, and the audit record would name the replica rather than the person.

The module generates a secret for this (`random_password.bff_shared_secret`) and sets it as
`MASTERLY_BFF_SHARED_SECRET` on `ca-api` and `ca-frontend`, and on no other app, as a Container
App secret (a Key Vault reference with `enable_key_vault`). The BFF states the browser's address
and presents the secret; the `api` believes that address only on a request carrying the same
value, so a caller who does not hold it cannot choose its own address, whether it reaches the
`api` through the BFF or through `edge_url`.

The break-glass use needs `api` image `v0.133.4` or later and `frontend` image `v0.139.0` or
later. With an older image on either app the variable reaches the container and nothing reads
it, and GUI attempts are throttled per frontend replica as before. The sign-in reads arrive with
`api` image `v0.139.0` and `frontend` image `v0.152.0`, and carry the browser's address from
those images on.

To rotate it, replace it:

```bash
terraform apply -replace=random_password.bff_shared_secret
```

One apply gives both apps the new value, but they do not start using it at the same moment:
without the vault each app rolls to a new revision of its own, and with `enable_key_vault` each
picks the value up from its versionless reference within about 30 minutes. While the two hold
different values the `api` ignores the BFF's statement and attributes these calls to the
frontend replica, as it did before this secret existed. Nothing is refused because the values
differ, but until both apps hold the new value every browser behind a replica shares one window
again: on a busy sign-in page the reads past that window are refused and the page shows without
the Organization's logo, and GUI break-glass attempts share one throttle window. There is no
second step: unlike the session secret, nothing is signed with it, so nothing issued under the
old value has to keep working.

### The BFF's DPoP key (`enable_bff_dpop_key`)

The frontend's BFF proves possession of a key (DPoP) on every call it makes to the api for a
signed-in user, and the api binds each session to the key that proved its sign-in. With
`enable_bff_dpop_key = true` the module generates that key and hands it to `ca-frontend` alone:

- **What the frontend reads.** `MASTERLY_BFF_DPOP_KEY`, an EC P-256 private key in PKCS#8 PEM, and
  during a rotation `MASTERLY_BFF_DPOP_KEY_PREVIOUS`, the outgoing key. With the input off (the
  default) the frontend generates a key per process, so a DPoP-bound session does not survive a
  restart and cannot move between frontend replicas.
- **Which releases read it.** The key takes effect with the first frontend release after v0.145.0,
  and the api's session binding and DPoP replay cache arrive with the first api release after
  v0.137.0; on earlier images the key is set but unread. The input is off by default, so installs
  on 0.24.0's images are unaffected apart from the two new required providers.
- **Rotation every 90 days, at an apply.** The key is held in two slots, each replaced by its own
  timer, so a new key takes over every 90 days. A timer expires on the clock, but the key is
  replaced by the first apply after that: an install nobody applies keeps its key. Each rotation
  rolls `ca-frontend` twice, once when the new key arrives and once when the outgoing key is
  removed.
- **A 60-minute overlap.** For 60 minutes after a rotation the outgoing key stays on `ca-frontend`
  as `MASTERLY_BFF_DPOP_KEY_PREVIOUS`, so sessions bound to it (renewed within 15 minutes) survive
  the change; the first apply after those 60 minutes removes it. With the vault on, ACA re-reads a
  versionless Key Vault reference within 30 minutes, which the 60 minutes cover.
  Applying at least monthly keeps the slots about 90 days apart. If a slot expires inside the
  other slot's overlap, the older key's overlap is shortened to the gap between the two rotations;
  the key that was current immediately before the second rotation becomes `_PREVIOUS`. If both
  slots expire before the next apply, both keys are replaced together without retaining the
  outgoing key, and users must sign in again once.
- **Where the key is held.** With `enable_key_vault = true` each slot is a vault secret
  (`install-bff-dpop-key-a`, `install-bff-dpop-key-b`) that `ca-frontend` references by its
  versionless URL as its own identity, which holds Key Vault Secrets User on those two secrets
  alone, never on the vault. Both secrets stay for as long as the input is on: a rotation writes a
  new version, and never deletes a secret that purge protection would then keep the name of.
  Without the vault the key is a Container App secret on `ca-frontend`. `ca-api`, `ca-workers` and
  `caj-migrate` carry neither: the api checks each proof against the session's binding and reads
  no BFF key.
- **The private key is in Terraform state**, as the other secrets the module generates are, so
  whoever can read the state can read the key. With the vault on, the apps identity's app secrets
  role on the vault can read these secrets too, as it can every install secret there. ca-workers'
  own identity and the worker pools' cannot: their vault grants carry a condition that limits them
  to their own `install-*` secrets.
- **Two more providers.** The key and its timers use `hashicorp/tls` and `hashicorp/time`. The module
  requires both whether or not the input is on, so a calling configuration's `terraform init`
  installs them, and an air-gapped install mirrors them.
- **The api's replay cache.** The api keeps a cache of DPoP proofs it has seen. With
  `enable_redis` it is held in the install's Redis, on either `redis_offering`, so every api
  replica sees the same proofs; without Redis the cache is in memory and allowed on one api
  replica only, which is why `api_max_replicas > 1` requires `enable_redis`.

### Trusted issuer (`trusted_issuer`)

The api trusts access tokens from outside the install from one issuer only, your install's own
Entra tenant (ADR 0117). `trusted_issuer` tells it which scope and app role those tokens must carry
for each of its two resources, the REST API and the MCP server. It needs `identity_binding =
"oidc"` and api v0.139.0 or later; the plan refuses either missing.

- **Why set it.** From api v0.139.0, with `identity_binding = "oidc"`, a service account is
  created bound to your own Entra client: its `issuer` (your tenant's,
  `https://login.microsoftonline.com/<tenant GUID>/v2.0`) and its `client_id`. The api refuses to
  create one unless that issuer is trusted, so with `trusted_issuer` unset (the default) **no
  service account can be created** on such an install.
- **What the module writes.** `MASTERLY_TRUSTED_ISSUERS` on `ca-api` and `ca-workers`, with one
  entry. Its issuer and signing keys are `oidc_allowed_issuers` and `oidc_jwks_uri`, which must be
  exactly one tenant and that tenant's own keys, as `oidc_tenant_id` sets them; the plan refuses
  anything else (a multitenant authority, a second issuer, other keys). The REST API's audience is
  `oidc_audience`, by default `oidc_client_id`, the one `ca-api` already checks. With
  `trusted_issuer` unset nothing is written, as before the input existed.
- **What each value is.** Each scope and app role is the value Entra puts in the token, with no
  spaces: a scope's name (`Masterly.Access`, not `api://.../Masterly.Access`) and an app role's
  value (not its display name).
  - `api.scope`, **optional**: the delegated scope the REST API's app registration exposes under
    **Expose an API**. A person's token from your tenant is checked for it in `scp`. Left out, the
    entry carries an empty scope, which matches no token, so the api accepts no person's token from
    your tenant until you set it. Up to api v0.144.0, no published route accepts a person's token
    from outside the install anyway, so you can leave it out for now. Given, it follows the rule
    above; an empty string is refused.
  - `api.app_role`: an app role defined on the same registration under **App roles**, with
    allowed member type **Applications**. A service account's token is checked for it in `roles`.
  - `mcp.audience`, `mcp.scope`, `mcp.app_role`: the same three for the MCP server's own app
    registration. `mcp.audience` is that registration's application (client) ID, a GUID: Entra
    v2.0 access tokens carry it in `aud`, never the `api://` URI. The api reads no entry without an
    MCP part, so the module asks for it even if you do not use MCP.
- **With `edge.jwt_authn`.** `ca-edge` answers `403` to a token whose `aud` it does not list,
  before `ca-api` sees it. With `trusted_issuer` set it lists exactly the two audiences `ca-api`
  trusts your tenant's tokens for, `oidc_audience` and `mcp.audience`, so the two can never
  disagree. Leave `edge.jwt_authn.audiences` out (`edge = { jwt_authn = {} }`). If you set it as
  well, it must name the same two, in any order and case, or the plan is refused.

**A service account's client.** For each integration, register an Entra application of its own
(not the install's sign-in client, which the api refuses as a service account's client). Under
**API permissions** add the REST API registration's `api.app_role` as an application permission
and grant admin consent. The client then requests tokens with the client credentials flow for
`<the REST API's application ID URI>/.default`. In Masterly, create the service account with that
issuer and the client's application (client) ID.

**Before you set it on an install that already has service accounts.** Accounts created on an api
older than v0.139.0 name no issuer. While `trusted_issuer` is unset the api accepts their tokens by
client id alone. Once it is set, a token from your tenant is matched only to an account bound to
that issuer and client, so **every call those accounts make is refused with `401`
`SERVICE_ACCOUNT_INVALID` from the apply on**. Their client ids cannot be bound again: a client id
belongs to one service account, revoked or not. To keep the interruption short:

1. Before the apply, register a new client for each integration and grant it `api.app_role` with
   admin consent, as above.
2. Apply with `trusted_issuer` set, at a time those integrations can pause.
3. Straight after the apply, create a service account for each new client with your tenant's
   issuer, linked to the same principal as the account it replaces, and move the integration to
   the new client.
4. Revoke the old accounts.

Setting `trusted_issuer` back to `null` writes nothing again, and the api checks every token as it
did before.

## Workload identities: one per role (ADR 0120 §6)

Each part of the install runs as a user-assigned managed identity of its own, holding only the
grants that part uses, so a compromised app reaches no more than its own role needs. `<prefix>` is
`name_prefix`. With `acr_id` set, the module grants `AcrPull` to each identity below that pulls an
image; with `acr_id` null, grant it yourself to the matching `*_identity_principal_id` output.
With `registry_identity_id` set, none of them pulls: every app and job also carries that identity,
which you created and granted pull yourself, and pulls as it, and the module grants `AcrPull` to
none of the identities below, whatever `acr_id` says. Each still runs as itself: its grants,
`AZURE_CLIENT_ID`, Key Vault references and database role are unchanged, and the `AcrPull` in the
table below is then not held.

| Identity | Runs | Holds | Never holds |
|---|---|---|---|
| `id-<prefix>-frontend` | `ca-frontend` | `AcrPull`; Key Vault Secrets User on each of its own secrets only | Any vault-scope role, Service Bus, Redis, ACS, database access |
| `id-<prefix>-apps` | `ca-api` | `AcrPull`; the app secrets role on the vault; the signing key reader role on the vault (`keys/read`: a key's public half, for the audit signing-key, export and verify routes); on the audit vault, the signing key reader role and the audit head reader role (`getSecret`); on the delivery vault, the delivery secrets writer role, and the delivery secrets reader role only where delivery jobs run as this identity (`ca-workers` on it); on the erasure vault, the signing key reader role and the erasure secret reader role (`getSecret`); Service Bus Data Sender, and Service Bus Data Receiver on the namespace only where the job loop runs as this identity (`ca-api` in-process, or `ca-workers` on it); the email sender role on the ACS resource (no access keys, key rotation or delete); on `redis_auth = "entra"` a Redis data access policy; with `migrations = "job"` on the starter server, the DML-only database role `masterly_api` | Key Vault Crypto Officer or any key create or sign right; the ACS access keys (`listKeys`), key rotation or delete of the Communication Service; with `worker_pools` or `ca-workers` on its own identity, Service Bus Data Receiver or Data Owner at any scope (it holds Data Sender alone, and so cannot receive from a pool's queue or `masterly-jobs`) and the delivery secrets reader role; with `migrations = "job"`, any Postgres administrator |
| `id-<prefix>-workers` | `ca-workers` | `AcrPull`; the app secrets role and the signing keys role on the vault, each conditioned to read only its own `install-*` secrets and to write or delete none; the signing keys role on the audit vault; the delivery secrets reader role on the delivery vault; the signing keys role on the erasure vault, which with `worker_pools` in place of `ca-workers` the core pool's identity holds instead; Service Bus Data Sender and Data Receiver, and Data Owner on the jobs queue only while `ca-workers` scales on it; the email sender role on the ACS resource; on `redis_auth = "entra"` a Redis data access policy; with `migrations = "job"` on the starter server, or with `migrations = "start"` on `database_auth = "entra"` there, the DML-only database role `masterly_workers` | Key Vault Crypto Officer; the ACS access keys, key rotation or delete; any Postgres administrator; read of another identity's `install-*` secret (`ca-frontend`'s, `ca-api`'s, the migrate job's DSNs and the app roles' passwords), or any write or delete of an `install-*` secret |
| `id-<prefix>-workers-<pool>` | `ca-workers-<pool>`, one per `worker_pools` entry (`core`, `integration`); none by default (see [scaling.md](scaling.md), "Worker pools") | `AcrPull`; Key Vault Secrets User on the vault, conditioned to read only the pool's own `install-*` secrets; on `redis_auth = "entra"` a Redis data access policy; `core` only: the signing keys role on the vault (with the same condition, and no write of an `install-*` secret), on the audit vault and on the erasure vault, and the install credential (`MASTERLY_TELEMETRY_CLIENT_ID`, the telemetry and licence-refresh URLs, and the `telemetry-client-secret` reference: licence refresh and the fleet snapshot run there, ADR 0120 §6); `integration` only: the email sender role on the ACS resource, the delivery secrets reader role on the delivery vault and the erasure secret reader role (`getSecret`) on the erasure vault; with `enable_service_bus`, Service Bus Data Receiver and Data Owner on the pool's own queue (`masterly-jobs-<pool>-continuous_worker`) alone, and Service Bus Data Sender on the namespace | The app secrets role, Key Vault Secrets Officer or Crypto Officer; the signing key reader, audit head reader or delivery secrets writer role; any Service Bus role on another pool's queue or on `masterly-jobs`, and any Service Bus role at the namespace's scope other than Data Sender; any role at a resource group's or subscription's scope; any Postgres administrator; for `core`, any role on the delivery vault; for `integration`, any key right, any role on the audit vault, any role on the erasure vault other than the erasure secret reader, and the install credential's env, Key Vault reference or secret (its Secrets User's condition refuses `install-telemetry-client-secret`) |
| `id-<prefix>-migrate` | `caj-migrate`, with `migrations = "job"`; attached to no Container App and no ingress | `AcrPull`; Key Vault Secrets User on each of its own secrets and on the BYO-DB secrets named in `migrate_byo_database_secret_names`; on `database_auth = "entra"`, the starter server's only Microsoft Entra administrator | Any vault-scope role, any key right, Service Bus, Redis, ACS |
| `id-<prefix>-edge` | `ca-edge`, with `edge` set | `AcrPull` at most, for an image on the install's registry | Data, queue, secret or key rights |
| `id-<prefix>-serve` | `ca-serve` (ADR 0120 §6), the only app that runs as it; it exists with `mode = "production"` only, and `ca-serve` once a serve image is known (`serve_image`, or the release's `images.serve`). No other app attaches it | `AcrPull`, only where the module grants its own identities pull (`acr_id` set in an identity mode, no `registry_identity_id`); in the token mode with `ca-serve` created, Key Vault Secrets User on the `registry-password` secret alone (`kv_secrets_user_serve`), which `ca-serve` reads as a vault reference to pull its image (owner's decision, 2026-11-30); with `migrations = "job"` on the starter server, Key Vault Secrets User on each of `ca-serve`'s two database URL secrets alone (`serve-database-url`, `serve-audit-database-url`), and on `database_auth = "entra"` the read-only database role `masterly_serve` | Queue or key rights; any other secret, or any vault-scope role; any write to served data, or any other app's database URL |
| `id-<prefix>-serve-audit` | Nothing on its own: `ca-serve` attaches it beside `id-<prefix>-serve`, only with `migrations = "job"` on the starter server and `database_auth = "entra"`, and signs its audit pool in as it (`MASTERLY_SERVE_AUDIT_CLIENT_ID`) | The database role `masterly_serve_audit`, which may only `INSERT` into `audit_events`, `audit_event_scopes` and `dbu_events` (see [The migrate job](data-plane.md#the-migrate-job)) | Any Azure role: no `AcrPull`, Key Vault, storage, queue or Redis right |

The vault roles are seven roles the module defines on the data resource group, each with an
install-unique name, instead of the built-in Key Vault Secrets Officer and Crypto Officer, which
also carry purge, backup, restore, recover and rotate:

| Role | Data actions | Held by |
|---|---|---|
| `Masterly app secrets (<prefix>-<suffix>)` | `secrets/getSecret/action`, `secrets/setSecret/action`, `secrets/delete`, `secrets/readMetadata/action` | `id-<prefix>-apps`, `id-<prefix>-workers` |
| `Masterly signing key reader (<prefix>-<suffix>)` | `keys/read` | `id-<prefix>-apps` |
| `Masterly signing keys (<prefix>-<suffix>)` | `keys/create/action`, `keys/read`, `keys/sign/action`, `secrets/getSecret/action`, `secrets/setSecret/action` | `id-<prefix>-workers`; with `worker_pools`, `id-<prefix>-workers-core` in its place |
| `Masterly audit head reader (<prefix>-<suffix>)` | `secrets/getSecret/action` | `id-<prefix>-apps`, on the audit vault only |
| `Masterly erasure secret reader (<prefix>-<suffix>)` | `secrets/getSecret/action` | on the erasure vault only: `id-<prefix>-apps`; with `worker_pools`, `id-<prefix>-workers-integration` too |
| `Masterly delivery secrets writer (<prefix>-<suffix>)` | `secrets/setSecret/action`, `secrets/delete` | `id-<prefix>-apps`, on the delivery vault only |
| `Masterly delivery secrets reader (<prefix>-<suffix>)` | `secrets/getSecret/action` | on the delivery vault only: with `worker_pools`, `id-<prefix>-workers-integration`; with `ca-workers` on its own identity, `id-<prefix>-workers`; with `ca-workers` on the apps identity, `id-<prefix>-apps`, which then runs the delivery jobs |

The first three are assigned on the install's vault. ADR 0120's amendment of 2026-10-25 asks for
the erasure and audit grants to reach those names alone. A role assignment cannot name a key that
does not exist yet, the application creates each signing key at runtime, and Key Vault's conditions
cover secret actions only, so that scope needs a vault holding only those objects.

**Audit checkpoint vault.** The module provisions the **audit vault**, `kva-<prefix>-<suffix>`,
for the key `audit-checkpoint-signing-<env>` and the secret `audit-checkpoint-head-<env>`: the
infrastructure portion of ADR 0033 §10 and ADR 0120 §6. The protection takes effect only once an
application release reads `MASTERLY_AUDIT_KEYVAULT_URL`. Until then, the audit key and head remain
in the main vault under its existing grants. The module change alone does not move them or remove
`ca-api`'s main-vault secret-write access; application support requires a separate release.

On the audit vault the core worker pool's identity holds the signing keys role. With workers on
their own identity, `id-<prefix>-apps` holds the signing key reader role and the audit head reader
role, `keys/read` and `getSecret` in total. Once a supporting application release uses this vault,
these grants prevent `ca-api` from signing a checkpoint or overwriting the head there. No other
principal and no built-in role is granted there. The module sets its URI on `ca-api` and
`ca-workers` as `MASTERLY_AUDIT_KEYVAULT_URL` and publishes the output `audit_key_vault_uri`.
Terraform writes nothing into it, so `key_vault_deployer_ip_rules` does not open it: in production
its public endpoint stays off.

The erasure names get a vault of their own the same way, the erasure vault below. Until an
application release reads it they stay on the install's vault, where the signing roles reach every
key, which holds no keys besides its Environments' signing keys, and neither role can delete or
purge one. Defining the roles needs `Microsoft.Authorization/roleDefinitions/write` on the data resource
group: Owner or User Access Administrator, not Role Based Access Control Administrator.
`scripts/preflight.sh --principal <deployer object id>` checks it.

**Delivery target vault.** The module provisions the **delivery vault**, `kvd-<prefix>-<suffix>`,
for the secrets of delivery targets alone (ADR 0120 §6). The protection takes effect only once an
application release reads `MASTERLY_DELIVERY_KEYVAULT_URL` and writes delivery-target secrets there
(MAS-5815). Until then, delivery-target secrets remain in the main vault under its existing grants.
The module change alone does not move them or remove any main-vault grant, the core pool's Key
Vault Secrets User and signing keys roles there included; application support requires a separate
release.

On the delivery vault `id-<prefix>-apps` holds the delivery secrets writer role: `setSecret` and
`delete`, with no `readMetadata`, so it cannot list which targets exist, and no read. Only the
identity that runs delivery jobs holds the delivery secrets reader role, `getSecret` alone: with
`worker_pools`, the integration pool's identity, and the core pool's nothing; with `ca-workers` on
its own identity, `id-<prefix>-workers`; and `id-<prefix>-apps` only where the job loop runs as it
(`ca-workers` on the apps identity; the vault is refused without a workers process). No other
principal and no built-in role is granted there, so nothing gets purge, backup or restore on it
through these grants. The module sets its URI on `ca-api`, `ca-workers` and the worker pools as
`MASTERLY_DELIVERY_KEYVAULT_URL` (a URL, not a grant: the core pool carries it and holds no role
there) and publishes the output `delivery_key_vault_uri`. Terraform writes nothing into it, so
`key_vault_deployer_ip_rules` does not open it: in production its public endpoint stays off.

**Erasure vault.** The module provisions the **erasure vault**, `kve-<prefix>-<suffix>`, for the
erasure names of ADR 0081 alone: per Environment, the erasure signing key, the suppression key and
the mark (ADR 0120's erasure amendment). The protection takes effect only once an application
release reads `MASTERLY_ERASURE_KEYVAULT_URL` and moves the erasure names there. Until then, the
erasure names remain in the main vault under its existing grants. The module change alone does not
move them or remove the signing keys and signing key reader grants on the main vault; application
support requires a separate release, and moving a live install's keys and secrets is a step for
whoever operates it.

On the erasure vault one identity holds the signing keys role (create, read and sign keys; get and
set secrets): `id-<prefix>-workers`, or with `worker_pools` the core pool's,
`id-<prefix>-workers-core`. The grant is unconditioned, because the vault holds no `install-*`
names. Whoever holds that role there can sign an erasure listing, replace the suppression key or
move the mark, so `id-<prefix>-apps` never does: with the vault `ca-workers` always runs as its own
identity, and the vault is refused without a workers process. `id-<prefix>-apps` holds the signing
key reader role and the erasure secret reader role, `keys/read` and `getSecret` in total. With
`worker_pools`, the integration pool's identity, `id-<prefix>-workers-integration`, holds the
erasure secret reader role there and nothing else: `getSecret` on the suppression key and the mark,
no key right and no write. The core pool's signing keys role on the main vault stays until an
application release reads the erasure vault. No other principal (the frontend, serve, edge, migrate and
certificate identities, the deployer, `key_vault_secret_operator_object_ids` or
`key_vault_secret_reader_object_ids`) and no built-in role is granted there, so nothing gets delete,
purge, backup or restore on it through these grants. The module sets its URI on `ca-api`,
`ca-workers` and the worker pools as `MASTERLY_ERASURE_KEYVAULT_URL` (a URL, not a grant) and
publishes the output `erasure_key_vault_uri`. Terraform writes nothing into it, so
`key_vault_deployer_ip_rules` does not open it: in production its public endpoint stays off, and
its purge protection is irreversible, as on the other vaults.

**The signing keys need api v0.138.0 or later on `ca-api`.** From that release only the workers
process creates and signs with them; on an earlier api image `ca-api` still does, and with only key
read erasure fails. With the Key Vault on, the plan refuses an `api_image` tagged below v0.138.0
(the release channel's default is checked through `MANIFEST.json`), and warns when the reference
names no tag it can read, such as a digest alone.

**`ca-api` keeps the email sender role.** api v0.138.0 sends organization invitations and notification
verification codes from `ca-api` itself, while it handles the request, so the grant stays with
`ca-api` until a release moves those emails to the workers.

**Without the vault and with `acr_id` null**, where the apps pull from a registry as their
identities and you grant AcrPull yourself, `ca-workers` also stays on `id-<prefix>-apps`:
`id-<prefix>-workers` would be created in the apply that moves `ca-workers` to it, before you could
grant it AcrPull. Set `acr_id` or `registry_identity_id`, or turn the vault on, and it moves.

**`migrations = "start"` with `database_auth = "entra"`.** On the starter server `ca-api` migrates
at start and signs in to Postgres as the server's Entra administrator, `id-<prefix>-apps`. This is
a departure from ADR 0120 §6, and in `mode = "production"` every plan warns about it (the check
`production_migrations_at_start`). `migrations = "job"`, what a new production install sets,
removes it: see [The migrate job](data-plane.md#the-migrate-job). `ca-workers` runs as its own
identity, `id-<prefix>-workers`, with the same grants it holds on `migrations = "job"` and no
database administrator rights. It signs in as `masterly_workers`, a DML-only role that `ca-api`
creates at each start as an Entra principal for `id-<prefix>-workers`' object id, then grants on
the control plane and on every Environment's database. The module tells `ca-api` the role through
`MASTERLY_API_WORKERS_ROLE` and `MASTERLY_API_WORKERS_ROLE_OBJECT_ID`. `ca-workers` reads its own
DSN secrets, `workers-database-url` (and `workers-database-direct-url` with `postgres_pgbouncer`),
with no password in them, and runs with `MASTERLY_MIGRATIONS = "job"`: it leaves the migrations to
`ca-api` and only checks the schema stamps. This needs api v0.147.0 or later, the first release
that grants the role on every Environment's database; the plan refuses an `api_image` tagged below
it on this shape.

*Upgrading an install on this shape.* Module releases up to 0.27.0 ran `ca-workers` here as
`id-<prefix>-apps`, the only production shape where two apps shared an identity.

Before applying the identity transition, deploy api v0.147.0 or later to `ca-api` through the
install's image rollout/CD process. Verify that the active `ca-api` revision is running that
supported image and has started successfully. Also set `api_image` to that release or later, or
select a module channel whose api image meets the floor. The image floor checks the configured
reference; it neither upgrades nor verifies the running image, because Terraform ignores changes
to the container image. Changing `api_image` or the channel alone can leave an existing v0.146.0
revision running without the Environment grants that `masterly_workers` needs.

The first apply of a later module release:

- creates `id-<prefix>-workers` and its grants (the same ones as on `migrations = "job"`), and
  removes the grants `id-<prefix>-apps` held only for `ca-workers`: Service Bus Data Receiver, the
  jobs queue's Data Owner, the signing keys roles on the main and audit vaults, and the delivery
  vault's reader role, each after `ca-workers` has been updated;
- writes `workers-database-url` (and `workers-database-direct-url`) to the vault, and moves
  `ca-workers` to `id-<prefix>-workers`, to those secrets and to `MASTERLY_MIGRATIONS = "job"`;
- gives `ca-api` the two role settings, and updates `ca-workers` after `ca-api`.

After applying, `ca-workers` can sign in only once `ca-api`'s new revision has started with the two
role settings and granted `masterly_workers` access to the control plane and every Environment's
database. A `ca-workers` replica that starts first cannot sign in and restarts until then;
Terraform orders the updates, but waits for `ca-api`'s update only, not its start. With `acr_id`
null and no `registry_identity_id`, grant AcrPull to `id-<prefix>-workers` before `ca-workers`
moves, as in 0.24.0: apply `-target=module.workers_identity` first, grant it (the output
`workers_identity_principal_id`), then apply in full.

### Extra application settings (`app_settings`)

`app_settings` adds environment variables the module has no input for, per role: `api`
(`ca-api`), `workers` (`ca-workers` and every worker pool), `frontend` (`ca-frontend`) and
`migrate` (`caj-migrate`). Each role takes `values`, plain settings stored in the app's
configuration as written, and `key_vault_secrets`, references to secrets in the install's own Key
Vault. Unset, nothing changes.

A reference is the secret's versionless id, as `azurerm_key_vault_secret`'s `versionless_id` gives
it. Create the secret in the install's vault with the `key_vault_id` output. The app holds a Key
Vault reference, never the value, and resolves it as the identity it runs as. For each identity
that resolves it, the module adds **Key Vault Secrets User on that one secret**: never on the vault,
and never a write role. That is the only grant `app_settings` adds to the table above.

```hcl
resource "azurerm_key_vault_secret" "example" {
  name         = "example-api-token"
  value        = var.example_api_token
  key_vault_id = module.masterly.key_vault_id
}

module "masterly" {
  # ...
  app_settings = {
    api = {
      values            = { EXAMPLE_FEATURE_FLAG = "on" }
      key_vault_secrets = { EXAMPLE_API_TOKEN = azurerm_key_vault_secret.example.versionless_id }
    }
  }
}
```

The plan is refused when:

- a name is one the module sets on that role's app, in any letter case. `RUNTIME_ENV.json` lists
  those names per app, so the pass-through can add settings but never replace one the module
  decided, such as the bootstrap owner or break-glass account;
- a reference names a secret in another vault, names a version, or is not a secret's id;
- a reference names a secret the module itself keeps in the vault (`install-*`), or one the
  application seals there at runtime (`<name>-<ULID>`), in any letter case. Those hold other roles'
  credentials, such as the database URLs, and `app_settings` must not hand them to a role that
  would otherwise never read them. Name your own secrets in neither form;
- references are given without `enable_key_vault`;
- settings are given for a role that does not run: `workers` without `enable_workers` and without
  `worker_pools`, or `migrate` without `migrations = "job"`.
