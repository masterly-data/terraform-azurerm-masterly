# Production install

A complete `mode = "production"` install: OIDC against your own identity provider, Key
Vault, Redis, dedicated pipeline workers, a highly-available Postgres, and a
scaled-out api.

The full walkthrough — Azure prerequisites, quota lead times, upgrades and rollback —
is at **[masterlydata.com/docs/self-hosted](https://masterlydata.com/docs/self-hosted/install/)**.
This example is the Terraform half.

## What you need first

From your Masterly install bundle: `org_id`, the registry pull credential, the licence
JWT, and `license-issuer.jwk.json` (place it beside this example, or point `file()`
somewhere else). From your own directory: an app registration for Masterly's sign-in, set up
with [the Entra registration checklist](../../docs/identity.md#the-entra-registration-checklist)
before the first apply. Each item there names the error an install shows without it.

The registry credential arrives as `registry_token`, with the module's
`registry_credential_mode = "token"`: a direct pull of `masterly.azurecr.io/release/api` and
`release/frontend`, pinned by the digests `MANIFEST.json` records for `release_channel`
(`"stable"` by default). Mirroring into your own registry is the `"customer_registry"` mode; see
"Getting the images" in the [module README](../../README.md#getting-the-images-adr-0067). That
mode can also pull over the install's VNet with `registry_private_endpoint = true` and `acr_id`
(see [The registry over a private endpoint](../../README.md#the-registry-over-a-private-endpoint));
the token mode this example uses takes no private endpoint.

`mode = "production"` is gated at **plan** time. If any of it is missing, Terraform
refuses before touching Azure and names what is absent.

One of those gates is easy to miss because it is about *you*, not the install: production
runs the Key Vault private-endpoint-only, and Terraform has to write the install's secrets
into it. Set `key_vault_deployer_ip_rules` to the egress address of whatever runs the apply,
or `key_vault_deployer_in_vnet = true` if that already runs inside the VNet.

Production also requires the platform sign-in gate, `builtin_auth` (built-in authentication with
Entra ID on ca-frontend, supplied explicitly with `builtin_auth_client_secret` in this example),
or `builtin_auth_opt_out = { reason = "..." }` recording why the
install runs without it; every plan with the opt-out warns and quotes the reason.

Production also refuses a plan with no alert notification target. Set `alert_email` (required
by this example), or pass `alert_action_group_id` to the module instead; `alerts_routed_externally`
is the escape hatch for alerts routed outside Terraform.

A first apply takes 15 to 30 minutes when the install's egress and DNS are in place. If it times
out part-way, see [The first apply](../../docs/operations.md#the-first-apply) before you apply
again. Behind a hub firewall, admit [the control-plane hosts for your
region](../../docs/networking.md#masterlys-control-plane-hosts-per-masterly_region) first.

## One apply with your own domain

Set `frontend_custom_domain` (your hostname, the versionless secret id of its certificate in
your Key Vault, and that vault's resource id) and the redirect URI is known before anything
exists: `https://<hostname>/api/auth/callback`, which the module gives the frontend.

1. Register `https://<hostname>/api/auth/callback` at your IdP.
2. Create the `asuid.<hostname>` TXT record, as
   [docs/networking.md](../../docs/networking.md#ca-frontend-on-your-own-domain) describes
   (it also shows how to read its value before the first apply), and behind an Application
   Gateway the A or CNAME record to the gateway. Without a gateway the A or CNAME record points
   at the environment, so it follows the apply.
3. Make sure the identity that applies may create a role assignment on the certificate's vault
   (Owner, User Access Administrator or Role Based Access Control Administrator there).
4. Apply once. `oidc_redirect_uri` is not passed: the example leaves it null whenever
   `frontend_custom_domain` is set.

## The machine entry point on your own domain

ca-edge, the entry point for the Python SDK and MCP clients, is off by default.
`api_ingress_external = true` is refused without it. Set
`edge = {}` to run it, with `ingress_allowed_cidrs` listing the networks your clients call
from: the module refuses the edge with an empty list, which means unrestricted. The same list
also restricts the frontend, so include your users' networks too. Then set
`edge_custom_domain`, the same shape as `frontend_custom_domain` with a different hostname,
to serve it at `https://<hostname>` (the `edge_url` output). Create its `asuid.<hostname>` TXT
record before the apply, as
[docs/networking.md](../../docs/networking.md#ca-edge-on-your-own-domain) describes.

Behind Azure Front Door, set `front_door_id` to your profile's id, and `ca-frontend` refuses every
request your profile did not relay. Add `front_door_only = true` to `edge` when SDK and MCP
clients reach `ca-edge` through the same profile too; leave it out when they call `ca-edge`
directly. [docs/networking.md](../../docs/networking.md#behind-a-reverse-proxy-azure-front-door-a-gateway)
has the rest.

## Built-in authentication

Supply the frontend gate's registration explicitly, along with `builtin_auth_client_secret`:

```hcl
builtin_auth = { tenant_id = "<Entra directory id>", client_id = "<sign-in registration client id>" }
```

`builtin_auth` can also configure exclusions and proxy headers.
Set `builtin_auth_api = true` to gate `ca-api` too, which then admits only
`ca-frontend`'s and `ca-edge`'s workload-identity tokens. With `edge` set, turn on
`edge.workload_token` in the same apply, with `edge.jwt_authn`:

```hcl
builtin_auth_api = true
edge = {
  jwt_authn      = { audiences = ["<the API's client id>"] }
  workload_token = true
}
```

Both switches depend on the application releases you run; read
[docs/identity.md](../../docs/identity.md#built-in-authentication-in-front-of-the-frontend-builtin_auth)
first. `edge.workload_token` needs api `v0.141.0` or later, the first release that reads the
caller's credential from `X-Masterly-Credential` and starts with the module's empty recovery
client id. Module 0.27.0 is the first module release whose default api image is that new.

## Service accounts

A service account is bound to an Entra application of your own, so the api must trust your
tenant's tokens first. Without `trusted_issuer` no service account can be created:

```hcl
trusted_issuer = {
  api = { app_role = "<the REST API's app role>" }
  mcp = { audience = "<the MCP server's client id>", scope = "<its scope>", app_role = "<its app role>" }
}
```

`api.scope`, the REST API's delegated scope, is left out here: the api then accepts no person's
token from your tenant, which no released route takes yet. It needs api `v0.139.0` or later. With `edge.jwt_authn`, leave its `audiences` out: `ca-edge`
then accepts the REST API's and `mcp.audience`, the two `ca-api` trusts. Service accounts created
on an older api stop working at the apply that sets it; read
[docs/identity.md](../../docs/identity.md#trusted-issuer-trusted_issuer) first.

## One apply without one, too

Without a custom domain the frontend hostname is an **output** of the apply, so it cannot be
registered at your IdP beforehand. It does not need to be: leave `oidc_redirect_uri` unset and
the module derives `https://<frontend_url host>/api/auth/callback` from ca-frontend's own address
in the same apply.

1. Apply once.
2. Read `frontend_url` and register `https://<host>/api/auth/callback` at your IdP, beside
   `https://<host>/.auth/login/aad/callback` for the platform gate.

The install comes up healthy in full production posture before step 2: the redirect URI is read
only during sign-in, never at boot and never by the readiness probe. Set `oidc_redirect_uri`
yourself only when users reach the frontend through another host, such as an Application
Gateway; an explicit value wins over the derived one.

## Secrets

Supply them as environment variables, not in a file:

```bash
export TF_VAR_registry_token='{"username":"<appId>","password":"..."}'
export TF_VAR_license_token='...'
export TF_VAR_oidc_client_secret='...'
export TF_VAR_builtin_auth_client_secret='...'
```

`*.tfvars` is gitignored in this repository on purpose. Note also that **Terraform state
holds every one of these in plaintext** — treat the state backend as a secrets store:
Entra-only auth, versioning on, RBAC scoped to the principal that deploys. The Key Vault
above narrows who can read these at *runtime*; it does not change what is in state, because
Terraform is the thing writing them.

## Reading the plan

The first apply creates roughly 40 resources. Three worth checking before you approve:

- **Postgres** — `GP_Standard_D2ds_v5` with zone-redundant HA is two servers' worth of
  compute. HA is optional and off by default; this example turns it on, and removing the line
  halves the Postgres compute. Confirm your vCore quota covers it; a fresh subscription commonly starts at 0.
- **`redis_offering`** — this example sets `"managed"`. If you already run an Azure Cache
  for Redis and mean to keep it, set `"cache"`; applying `"managed"` over it plans a
  destroy of your running session store.
- **Authentication** — a new production install authenticates to Postgres and Redis with
  Microsoft Entra ID only, so the api image must be `v0.133.7` or later. Check the tag of the
  release your `release_channel` resolves to in `MANIFEST.json`, or of an `api_image` you set
  yourself. Upgrading an install
  that already exists? Its plan stops until you set `database_auth` and `redis_auth`; see
  "Moving an existing install to Microsoft Entra authentication" in the
  [data plane docs](../../docs/data-plane.md#moving-an-existing-install-to-microsoft-entra-authentication).
