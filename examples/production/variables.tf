# Values marked "bundle" come from your Masterly install bundle. Values marked "secret"
# should reach Terraform as TF_VAR_<name> environment variables, never a committed file —
# note that *.tfvars is gitignored in this repository for that reason.

variable "subscription_id" {
  type        = string
  description = "The Azure subscription the install lands in."
}

variable "org_id" {
  type        = string
  description = "Your Masterly Organization id (bundle). The licence's `sub` claim must match it."
}

variable "install_id" {
  type        = string
  description = "A short slug naming this install, e.g. \"prod\". Distinct from the bundle's control-plane install id."
  default     = "prod"
}

variable "org_name" {
  type        = string
  description = "Display name for the Organization."
}

variable "location" {
  type        = string
  description = "Azure region. Must offer Container Apps, your Postgres flavour, Key Vault and Redis — the lowest-availability dependency wins."
  default     = "swedencentral"
}

variable "masterly_region" {
  type        = string
  description = "Data-residency region for this install, e.g. \"eu\". Must be permitted by the licence's regions_allowed."
  default     = "eu"
}

variable "release_channel" {
  type        = string
  description = "Which MANIFEST.json release the images resolve to: \"stable\" (the release this module version shipped with) or \"previous\" (the newest older release with no known issue). The references seed the apps when they are created; changing the channel does not roll a running install (terraform apply does not roll a running image). Roll a running install back with az containerapp update --image."
  default     = "stable"
}

variable "registry_token" {
  type = object({
    username = string
    password = string
  })
  sensitive   = true
  description = "Registry pull credential from the bundle: username is the appId, password its client secret."
}

variable "license_token" {
  type        = string
  sensitive   = true
  description = "The signed licence JWT (bundle, secret). The public half is license-issuer.jwk.json beside this example."
}

variable "oidc_tenant_id" {
  type        = string
  description = "Directory (tenant) id of your identity provider."
}

variable "oidc_client_id" {
  type        = string
  description = "Application (client) id of the app registration for Masterly's sign-in."
}

variable "oidc_client_secret" {
  type        = string
  sensitive   = true
  description = "Client secret of that registration (secret)."
}

variable "oidc_redirect_uri" {
  type        = string
  description = "The BFF callback, without a custom domain. Leave it null and the module derives https://<frontend_url host>/api/auth/callback in the same apply; set it only when users reach the frontend through another host, such as an Application Gateway. Ignored with frontend_custom_domain set."
  default     = null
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
  description = "Trust your Entra tenant's access tokens, so service accounts can be bound to your own Entra clients: the REST API's app role and, optionally, its delegated scope (left out, no person's token from your tenant passes), and the MCP server's application (client) ID, scope and app role. Null (the default) trusts no external token, and no service account can be created. See docs/identity.md, \"Trusted issuer\"."
  default     = null
}

variable "builtin_auth_client_secret" {
  type        = string
  sensitive   = true
  description = "Client secret of the sign-in gate's registration (secret)."
}

variable "frontend_custom_domain" {
  type = object({
    hostname                        = string
    certificate_key_vault_secret_id = optional(string)
    key_vault_id                    = optional(string)
    managed_certificate             = optional(bool, false)
  })
  default     = null
  description = "Your own hostname for the frontend. With the certificate in your Key Vault: the hostname, the certificate's versionless secret id and the vault's resource id, and the install is one apply. Or, on a public environment, the hostname and managed_certificate = true for a certificate Azure issues: two applies, with the CNAME created between them. Null serves the Container Apps FQDN, in one apply: the module derives the redirect URI from it."
}

variable "builtin_auth" {
  type = object({
    tenant_id               = string
    client_id               = string
    frontend_excluded_paths = optional(list(string))
    forward_proxy = optional(object({
      convention               = string
      custom_host_header_name  = optional(string)
      custom_proto_header_name = optional(string)
    }))
  })
  description = "Required platform sign-in gate for this production example: set tenant_id to the Entra tenant's directory id and client_id to the app registration's client id, both in lower case. Needs builtin_auth_client_secret. frontend_excluded_paths and forward_proxy are as in the module."
}

variable "builtin_auth_api" {
  type        = bool
  default     = false
  description = "True gates ca-api too: it then admits only ca-frontend's and ca-edge's workload-identity tokens. Needs builtin_auth, and api and frontend releases that verify and send that token. With edge set, turn it on in the same apply as edge.workload_token."
}

variable "edge" {
  type = object({
    image                       = optional(string)
    max_request_body_bytes      = optional(number)
    rate_limit_per_token        = optional(number)
    rate_limit_per_client       = optional(number)
    rate_limit_interval_seconds = optional(number)
    jwt_authn = optional(object({
      audiences = optional(list(string))
    }))
    workload_token  = optional(bool)
    front_door_only = optional(bool)
  })
  default     = null
  description = "Run ca-edge, the machine entry point for the Python SDK and MCP clients: edge = {} for its defaults. Null (the default) creates nothing. Needs ingress_allowed_cidrs. jwt_authn = { audiences = [...] } makes ca-edge validate the caller's token before it forwards; with trusted_issuer set, jwt_authn = {} takes the audiences from it. workload_token = true makes it send its own workload-identity token to ca-api and the caller's in X-Masterly-Credential: it needs jwt_authn, builtin_auth and builtin_auth_api = true, and an api release that reads X-Masterly-Credential. front_door_only = true makes ca-edge refuse every request your Front Door profile did not relay; it needs front_door_id."
}

variable "front_door_id" {
  type        = string
  default     = null
  description = "Your Azure Front Door profile's id (az afd profile show ... --query frontDoorId), when ca-frontend, and with edge.front_door_only ca-edge, are reached through it: each then refuses every request whose X-Azure-FDID is not exactly this id. Null (the default) sets nothing. docs/networking.md, \"Behind a reverse proxy\"."
}

variable "edge_custom_domain" {
  type = object({
    hostname                        = string
    certificate_key_vault_secret_id = string
    key_vault_id                    = string
  })
  default     = null
  description = "Your own hostname for ca-edge, the same shape as frontend_custom_domain's Key Vault form and a different hostname. Needs edge set. Null serves the edge on its Container Apps FQDN."
}

variable "ingress_allowed_cidrs" {
  type        = list(string)
  default     = []
  description = "CIDRs allowed to reach the frontend and, with edge set, ca-edge. Empty means unrestricted, which the module refuses for the edge."
}

variable "initial_owner_email" {
  type        = string
  description = "The address that becomes the first Owner on first sign-in. Must be one you can actually authenticate as."
}

variable "breakglass_secret_hash" {
  type        = string
  sensitive   = true
  default     = null
  description = "A strong secret in the stored form the api verifies: a salted Argon2id value, minted inside the api image with `python -m masterly_app.core.breakglass_credential` (it prompts, so the secret never reaches shell history). A bare sha256 digest is refused at startup. Break-glass needs this AND breakglass_owner_email; the email alone arms nothing."
}

variable "external_database_url" {
  type        = string
  sensitive   = true
  default     = null
  description = "Your own Postgres (BYO-DB). The role needs CREATEDB. Null provisions the module's starter server instead."
}

variable "external_database_admin_url" {
  type        = string
  sensitive   = true
  default     = null
  description = "BYO-DB only: a DSN for the role that runs migrations and creates databases, carried by the migrate job alone as an ACA job secret, never in the shared install vault. Needs migrations = \"job\". Null uses external_database_url."
}

variable "migrations" {
  type        = string
  default     = "job"
  description = "\"job\" (this example's value, and the recommendation for a new install): caj-migrate runs the schema migrations as the only Postgres administrator, and ca-api and ca-workers connect as DML-only roles; needs an api image from a backend release later than v0.135.0. The module requires the value in production. An install that already runs without caj-migrate is on \"start\": set \"start\" to keep it, and move to \"job\" deliberately (\"The migrate job\" in the module's docs/data-plane.md)."
}

variable "migrate_byo_database_secret_names" {
  type        = set(string)
  default     = []
  description = "Existing per-Environment BYO-DB connection secret names in the install vault. With migrations = \"job\", grants the job read on each listed secret; add or update names and apply before provisioning."
}

variable "key_vault_deployer_ip_rules" {
  type        = list(string)
  default     = []
  description = "Public IPv4 address(es) of the machine or runner that applies this — production runs the vault private-endpoint-only, and Terraform still has to write the install's secrets into it. Leave empty only if you apply from INSIDE the install's VNet, and then set key_vault_deployer_in_vnet. Key Vault rejects /31 and /32: give a single address bare (203.0.113.7)."
}

variable "key_vault_deployer_in_vnet" {
  type        = bool
  default     = false
  description = "True when the apply runs inside the install's VNet (self-hosted runner, jumpbox, VPN), so the vault needs no firewall exception at all. Exactly one of this and key_vault_deployer_ip_rules must be set in production."
}

variable "alert_email" {
  type        = string
  description = "Email address that receives the install's alerts (postgres-unavailable, <app>-unavailable, app-not-ready and the rest). A production plan with no notification target is refused; see main.tf for the alternatives."
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags applied to every resource the module creates."
}
