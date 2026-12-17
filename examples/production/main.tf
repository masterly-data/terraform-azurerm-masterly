# A complete production install.
#
# `mode = "production"` is gated at PLAN time, not at apply: the module refuses the plan
# unless every input below is wired. That is deliberate — the app makes the same refusals
# at boot, and failing at plan is cheaper than failing in a running install.

terraform {
  required_version = ">= 1.10"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.8"
    }
  }
}

# azurerm 5 registers no resource providers on the subscription unless told to. Run
# scripts/preflight.sh against the subscription first (with --register if it reports any as
# unregistered) rather than turning the provider's v4 behaviour back on with
# `resource_provider_registrations = "legacy"`, which registers a set of about sixty, most of
# which this module does not use.
provider "azurerm" {
  subscription_id = var.subscription_id
  features {}
}

module "masterly" {
  # Sourced relatively so this example is testable in-repo. Copying it into your own
  # install repository? Use the registry, and pin a version:
  #
  #   source  = "masterly-data/masterly/azurerm"
  #   version = "~> 0.11"
  source = "../../"

  mode = "production"

  # --- Identity -------------------------------------------------------------------
  # Your install, your directory. Masterly is not in this path.
  # org_id names your one Organization. Leave it set: null is only for an install that takes the
  # Organization from each request, which needs app_settings too (see the org_id description).
  org_id     = var.org_id
  install_id = var.install_id
  org_name   = var.org_name

  location        = var.location
  masterly_region = var.masterly_region
  allowed_regions = [var.masterly_region]

  # --- Images ---------------------------------------------------------------------
  # Direct pull with the credential from your install bundle. This is the right choice
  # for a first apply: it needs no permissions in your subscription and no mirroring.
  # api_image and frontend_image are left unset, so both resolve to
  # masterly.azurecr.io/release/<role>@<digest>, the pair MANIFEST.json records for the
  # release channel.
  # serve_image is also left unset: ca-serve is created only when the selected release names
  # images.serve or you set an explicit serve_image. It runs only in production, and ca-edge's
  # serve routes and ca-frontend's browse and export calls reach it only once its gate is
  # recorded; leave it unset until you have a serving-role image to deploy.
  # Leave serve_gate_passed unset too: a release image uses its own gate record in MANIFEST.json.
  # Set serve_gate_passed = true only beside an explicit serve_image once that exact image has
  # passed the authorization-equivalence and /v1 compatibility tests (ADR 0124 D7).
  #
  # Mirroring into your own registry instead? Set registry_credential_mode =
  # "customer_registry", registry_location to your login server (+ acr_id if the module
  # should write the AcrPull grant) and remove registry_token: the plan refuses a token
  # outside the token mode. To pull from that registry over the install's VNet, add
  # registry_private_endpoint = true with acr_id set: a private endpoint and a
  # privatelink.azurecr.io zone linked to the VNet (a Premium registry; the token mode
  # refuses it). To pull every app as one identity you create and grant yourself, rather
  # than granting each app's own, add registry_identity_id = <its resource ID>; the module
  # then writes no AcrPull grant.
  registry_credential_mode = "token"
  registry_token           = var.registry_token
  release_channel          = var.release_channel

  # --- Licence --------------------------------------------------------------------
  # Verified locally against the bundled public key. The `sub` claim must equal org_id,
  # so a licence minted for another organization fails at startup, not silently.
  license_token      = var.license_token
  license_public_jwk = file("${path.module}/license-issuer.jwk.json")

  # --- Identity provider ----------------------------------------------------------
  # production requires oidc. There is no broker: the install verifies your tokens.
  # With Entra, the tenant id is enough: the issuer, the signing-key endpoint and the
  # authority follow from it, and the audience defaults to oidc_client_id. For another IdP,
  # set oidc_allowed_issuers, oidc_jwks_uri and oidc_authority instead.
  identity_binding   = "oidc"
  oidc_tenant_id     = var.oidc_tenant_id
  oidc_client_id     = var.oidc_client_id
  oidc_client_secret = var.oidc_client_secret

  # With a custom domain the redirect URI is https://<hostname>/api/auth/callback, derived by
  # the module: register it at your IdP and, with a Key Vault certificate, the install is ONE
  # apply. Create the DNS records in docs/networking.md first ("ca-frontend on your own
  # domain"). With managed_certificate = true (a public environment only) the CNAME follows the
  # first apply, and a second apply binds the certificate; nothing is edited between them.
  frontend_custom_domain = var.frontend_custom_domain

  # Without a custom domain the module derives the redirect URI from ca-frontend's own address,
  # in the same apply: leave oidc_redirect_uri null, then register
  # https://<frontend_url host>/api/auth/callback at your IdP once the apply has finished. It is
  # read only during sign-in, never at boot or by the readiness probe, so nothing waits on it and
  # no second apply is needed. Set it only when users reach the frontend through another host
  # (an Application Gateway, a reverse proxy); with a custom domain it stays null.
  oidc_redirect_uri = var.frontend_custom_domain == null ? var.oidc_redirect_uri : null

  # Service accounts are bound to your own Entra clients, so they need your tenant trusted:
  # without trusted_issuer no service account can be created. It needs the oidc binding above and
  # api v0.139.0 or later. Read docs/identity.md ("Trusted issuer") before you set it on an
  # install that already has service accounts: those made before v0.139.0 stop working at the apply.
  trusted_issuer = var.trusted_issuer

  # --- Platform sign-in gate ------------------------------------------------------
  # production requires builtin_auth, Container Apps built-in authentication with Entra ID on
  # ca-frontend, in front of the application's own sign-in.
  # Register https://<frontend host>/.auth/login/aad/callback as a web
  # redirect URI on builtin_auth.client_id's registration and enable ID token issuance.
  # Running production without it is a decision you record instead: remove these lines and set
  # builtin_auth_opt_out = { reason = "..." }, which every plan then quotes in a warning.
  # Set builtin_auth to the tenant and registration; it can also configure exclusions or proxy headers.
  # builtin_auth_api = true also gates ca-api with ca-frontend's and ca-edge's workload
  # identities. Enable it only with compatible application releases; docs/identity.md
  # describes the app registration setup and the order to turn the gates on.
  builtin_auth               = var.builtin_auth
  builtin_auth_client_secret = var.builtin_auth_client_secret
  builtin_auth_api           = var.builtin_auth_api

  # --- Machine entry point --------------------------------------------------------
  # ca-edge, the Envoy entry point for the Python SDK and MCP clients, is off unless edge is
  # set (edge = {} for its defaults). It is published on ingress_allowed_cidrs, which must
  # then list the networks your clients call from: empty means unrestricted, and the module
  # refuses the edge with it. edge_custom_domain gives it your own hostname, the same shape
  # as frontend_custom_domain's Key Vault form but a different hostname; it needs edge set.
  # Create its DNS records first, as docs/networking.md describes ("ca-edge on your own domain").
  #
  # With builtin_auth_api = true, ca-api refuses the caller's token ca-edge forwards. Set
  # edge = { jwt_authn = { audiences = [...] }, workload_token = true } in the same apply
  # (jwt_authn = {} with trusted_issuer set, which supplies the audiences):
  # ca-edge then validates the caller's token, moves it to X-Masterly-Credential and sends its
  # own workload-identity token to ca-api. It needs an api release that reads
  # X-Masterly-Credential (docs/identity.md, "ca-edge's workload token").
  edge                  = var.edge
  edge_custom_domain    = var.edge_custom_domain
  ingress_allowed_cidrs = var.ingress_allowed_cidrs
  front_door_id         = var.front_door_id

  # --- First Owner ----------------------------------------------------------------
  # One-shot: the first sign-in with this address becomes the Organization's Owner, then
  # the rule disarms permanently. It is the ONLY route to a first Owner — break-glass is
  # not a substitute, because that path admits an address that already holds the role.
  initial_owner_email = var.initial_owner_email

  # Break-glass: set the hash and it signs in as initial_owner_email (breakglass_owner_email
  # defaults to it). Null leaves break-glass off.
  breakglass_secret_hash = var.breakglass_secret_hash

  # --- Durable stores -------------------------------------------------------------
  enable_key_vault = true
  enable_redis     = true

  # With the vault on, the install's secrets live IN it and the apps hold references — so a
  # Contributor on this resource group can no longer read the DSN, the licence, or the Redis
  # key out of the Container Apps. The price is that Terraform needs a way IN to write them,
  # and in production the vault has no public presence. State one of the two:
  key_vault_deployer_ip_rules = var.key_vault_deployer_ip_rules
  key_vault_deployer_in_vnet  = var.key_vault_deployer_in_vnet

  # No default, on purpose. "managed" provisions Azure Managed Redis, which any tenant
  # can create; "cache" keeps an Azure Cache for Redis you already run. Microsoft blocked
  # NEW customers from creating the latter on 1 April 2026, so a tenant that never ran one
  # cannot use "cache" at all — and switching an existing install plans a destroy of your
  # session store. Visible in the plan, but easy to walk into.
  redis_offering = "managed"

  # production requires workers: the pipeline runs here, not in the api.
  # Keep worker_pools unset (default {}) until the live verification in MAS-4467;
  # the pools, their per-pool queues and their grants are described in docs/scaling.md.
  enable_workers     = true
  enable_service_bus = true
  # No default in production, on purpose: the module asks rather than guesses, because moving
  # an existing namespace to or from Premium replaces it (with its queue and role
  # assignments). "Premium" is Azure's recommended baseline: the namespace runs private, with
  # public network access disabled and a private endpoint in the install's network, at one
  # messaging unit, about $677 per month in Sweden Central. "Standard" (about $10 per month)
  # is the opt-down and keeps a public endpoint; set it instead to keep an existing Standard
  # namespace unchanged. Or remove enable_service_bus altogether: the apps then run their job
  # queue in Postgres and no broker is billed.
  servicebus_sku = "Premium"

  # --- Data plane -----------------------------------------------------------------
  # Bring your own Postgres, or leave external_database_url null for the starter server.
  # production refuses a burstable SKU and requires >= 14 days of backups on the provisioned
  # server; zone-redundant HA is optional (postgres_zone_redundant_ha below).
  external_database_url             = var.external_database_url
  external_database_admin_url       = var.external_database_admin_url # the migrate job's DSN; null reuses the one above
  migrations                        = var.migrations                  # "job": caj-migrate runs migrations, the only Postgres admin (backend > v0.135.0)
  migrate_byo_database_secret_names = var.migrate_byo_database_secret_names
  postgres_sku_name                 = "GP_Standard_D2ds_v5"
  postgres_zone_redundant_ha        = true # optional, off by default: a synchronous standby in another zone (docs/scaling.md)
  postgres_backup_retention_days    = 14
  # postgres_version is left unset: the server is created on PostgreSQL 18, and later module
  # releases keep the version it runs. Set it only to upgrade, following "Upgrading the
  # PostgreSQL major version" in the module's docs/data-plane.md; a lower version is refused.

  # --- Egress ---------------------------------------------------------------------
  # Outbound traffic takes Azure's default path. To force all of it through your firewall,
  # set egress_firewall = { next_hop_ip = "<firewall private IP>" } (or { route_table_id =
  # "<your route table id>" }), after your firewall admits every destination in
  # docs/networking.md ("Egress"). It needs aca_internal_load_balancer = true: with public
  # ingress, as here, the module refuses it. On injected subnets the hub's route table does
  # this instead, and the module refuses the input.

  # --- Scale ----------------------------------------------------------------------
  # production refuses a single-replica api: one replica is a single point of failure,
  # and > 1 requires redis so sessions survive a replica moving.
  api_min_replicas      = 2
  api_max_replicas      = 3
  frontend_min_replicas = 1

  # Zone redundancy of the front, app and workers environments: create-time only, so decide it
  # when you create the install. It covers apps moved to those environments (frontend_environment
  # = "front", edge_environment = "front", api_environment = "app", workers_environment =
  # "workers") at two replicas or more; see docs/networking.md, "Zone redundancy".
  # environment_zone_redundant = true

  # Per-replica size. Unlisted apps keep the module's default of 0.5 vCPU / 1Gi; the api gets
  # 1 vCPU / 2Gi in production, where it carries every interactive request.
  app_resources = {
    api = { cpu = 1, memory = "2Gi" }
  }

  # The notification target for the install's alerts. A production plan with none is refused.
  # To route to an existing action group instead, set alert_action_group_id (it wins over
  # alert_email); if alert routing is done outside Terraform (an Azure Policy or
  # subscription-level alert processing rules), set alerts_routed_externally = true.
  alert_email = var.alert_email

  tags = var.tags
}

output "frontend_url" {
  value       = module.masterly.frontend_url
  description = "With a custom domain, https://<hostname>. Without one, ca-frontend's own address: register https://<this host>/api/auth/callback at your IdP. No second apply is needed."
}

output "edge_url" {
  value       = module.masterly.edge_url
  description = "Where SDK and MCP clients reach ca-edge: https://<hostname> with edge_custom_domain, the Container Apps FQDN without it, null with edge unset."
}

output "custom_domain_verification_id" {
  value       = module.masterly.custom_domain_verification_id
  sensitive   = true
  description = "The asuid.<hostname> TXT record's value, the same for the frontend's and the edge's hostname (not a secret; sensitive because the provider marks it)."
}

output "outbound_allowlist" {
  value       = module.masterly.outbound_allowlist
  description = "What each subnet reaches outside the VNet, for your firewall: per subnet, entries of destination, kind, protocol, ports, why and source. docs/networking.md, \"The outbound_allowlist output\"."
}

output "deployment_stamp" {
  value       = module.masterly.deployment_stamp
  description = "What this install is: module_version, release_ring, capacity_profile, add_ons, environments and database_provider_profile."
}

output "key_vault_id" {
  value       = module.masterly.key_vault_id
  description = "The install's Key Vault's resource id, for referencing it from another root (a role assignment or a secret of your own)."
}

output "virtual_network_id" {
  value       = module.masterly.virtual_network_id
  description = "The install's VNet's resource id, for peering your hub to it."
}

output "identities" {
  value       = module.masterly.identities
  description = "Each app identity's id, name, principal_id and client_id, keyed apps, frontend, migrate, workers, serve, edge and worker_pools (null where the install has no such identity)."
}
