# The apps' managed identities, the registry and image defaults, and the AcrPull grants.

# --- App identities --------------------------------------------------------------
# One identity per role (ADR 0120 §6), each holding only the grants that role uses. The first
# reason was the frontend: it is the only internet-facing app in the install, and it needs nothing
# but image pull, so it never shared the backend's identity. The second is the api: since api
# v0.138.0 it creates and signs no key, so it holds key read and Service Bus send, and the workers'
# create, sign and receive rights are on ca-workers' own identity (workers_identity, below).
#
# `apps_identity` is ca-api's identity. Its name, id-<prefix>-apps, predates the split and is kept:
# renaming a user-assigned identity replaces it, which would change its principal, and with it every
# grant and, under migrations = "job", the database role the migrate job bound to its object id.
module "apps_identity" {
  source = "./modules/user-assigned-identity"

  name                = "id-${var.name_prefix}-apps"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# The frontend's own identity. Image pull, plus read on each of its own vault secrets
# (kv_secrets_user_frontend) — not the vault, no Service Bus, no ACS. Nothing here grows
# without a reason to give the public app that reach.
module "frontend_identity" {
  source = "./modules/user-assigned-identity"

  name                = "id-${var.name_prefix}-frontend"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# The migrate job's own identity (migrate.tf). On database_auth = "entra" it is the starter
# server's Microsoft Entra administrator, the install's most privileged database
# principal, so it gets image pull and read on its own vault secrets and explicitly named
# per-Environment BYO-DB DSNs, and never: a Container App, a vault-scope role, a Key Vault crypto
# or Officer role, Service Bus, Redis or ACS. Only with migrations = "job".
module "migrate_identity" {
  source = "./modules/user-assigned-identity"
  count  = local.migrate_job ? 1 : 0

  name                = "id-${var.name_prefix}-migrate"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# ca-workers' own identity, and with migrations = "job" on the starter server the principal of its
# database role, masterly_workers, which the migrate job creates on database_auth = "entra" from
# this identity's object id (migrate.tf). ca-workers runs as it (workers.tf) and it holds the backend
# grants ca-workers needs (each `*_workers` grant), and is no Postgres administrator.
# With migrations = "start" and database_auth = "entra" on the starter server it is also the
# principal of masterly_workers, which ca-api creates there at start from its object id
# (local.workers_role_at_start, workers.tf). Wherever ca-workers exists, except an install whose
# pull grant would have to reach it out of band first (local.workers_own_identity, workers.tf),
# where ca-workers stays on the apps identity. With the app roles but without ca-workers
# (enable_workers = false) the identity still exists for the migrate job's role, but holds no
# grant and no DSN secret.
module "workers_identity" {
  source = "./modules/user-assigned-identity"
  count  = local.migrate_app_roles || local.workers_own_identity ? 1 : 0

  name                = "id-${var.name_prefix}-workers"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# ca-serve's own identity (ADR 0120 §6), with mode = "production" only. ca-serve (main.tf) runs as
# it once a serve image is known; the identity exists ahead of that app so that the grants it needs
# have a principal to attach to. Here it holds image pull (acr_pull_serve, below) and, in the token
# mode with ca-serve created, read of registry-password alone (kv_secrets_user_serve, keyvault.tf);
# with ca-serve's Postgres roles (migrate.tf, migrate_serve_roles) it is also the read-only role
# masterly_serve on database_auth = "entra", and reads ca-serve's two DSN secrets, each by its own
# grant (kv_secrets_user_serve_database). Never queue, storage, other secret or key rights. No
# other app attaches it.
module "serve_identity" {
  source = "./modules/user-assigned-identity"
  count  = var.mode == "production" ? 1 : 0

  name                = "id-${var.name_prefix}-serve"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# ca-serve's audit identity: a database principal only. On database_auth = "entra" with ca-serve's
# roles, the migrate job creates masterly_serve_audit from its object id, the role that may only
# INSERT into audit_events, audit_event_scopes and dbu_events. ca-serve attaches it beside its own
# identity and signs its audit pool in as it (MASTERLY_SERVE_AUDIT_CLIENT_ID, builtin-auth.tf), so
# the read and audit sessions never share a credential (ADR 0120 §2). It holds no Azure role: no
# image pull (ca-serve pulls as id-<prefix>-serve), no Key Vault, storage or queue right.
module "serve_audit_identity" {
  source = "./modules/user-assigned-identity"
  count  = local.migrate_serve_roles && nonsensitive(local.database_entra) ? 1 : 0

  name                = "id-${var.name_prefix}-serve-audit"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# --- Registry and images -----------------------------------------------------------
# Where the apps pull from, how they authenticate, and which images they run when api_image and
# frontend_image are left null. The deprecated inputs (acr_login_server, registry_username,
# registry_password) map onto the new ones here, so every app below reads only these locals.
locals {
  release_manifest = jsondecode(file("${path.module}/MANIFEST.json"))

  # registry_location, else the deprecated acr_login_server (where "" renders no registry block).
  # With neither, Masterly's registry when something pulls from it (a credential mode, a pull
  # credential, an AcrPull grant through acr_id or a pull identity); otherwise "", no registry block
  # and public images, which is what acr_login_server = "" migrates to.
  registry_server = var.registry_location != null ? var.registry_location : (
    var.acr_login_server != null ? var.acr_login_server : (
      var.registry_credential_mode != null || local.registry_token_set || local.registry_username_set || var.acr_id != null || var.registry_identity_id != null ? "masterly.azurecr.io" : ""
    )
  )

  # Whether a credential was supplied is not the secret: the same narrow unmarking as the
  # licence's presence in backend_secret_names.
  registry_token_set = nonsensitive(var.registry_token != null)
  # The same for the deprecated registry_username, which a calling root may pass from a variable
  # it declares sensitive: unmarked, its presence would mark the derived mode, and with it the
  # registry-password key of every secret for_each (azurerm_key_vault_secret.install). Only the
  # null test is unmarked; the username itself keeps whatever mark the caller gave it.
  registry_username_set = nonsensitive(var.registry_username != null)

  registry_credential_mode = var.registry_credential_mode != null ? var.registry_credential_mode : (
    local.registry_token_set || local.registry_username_set ? "token" : (
      contains(["", "masterly.azurecr.io"], lower(local.registry_server)) ? "managed_identity" : "customer_registry"
    )
  )
  registry_token_mode = local.registry_credential_mode == "token"

  # The appId is not the secret either and is shown in the registry block; the password stays marked.
  registry_username = !local.registry_token_mode ? null : (
    local.registry_token_set ? nonsensitive(var.registry_token.username) : var.registry_username
  )
  registry_password = !local.registry_token_mode ? null : (
    local.registry_token_set ? var.registry_token.password : var.registry_password
  )
  registry_password_secret_name = local.registry_token_mode ? "registry-password" : null

  # The caller's pull identity (registry_identity_id): every app and job that pulls as an identity
  # pulls as it, and the module grants pull to none of its own identities, which then never pull.
  # Its variable refuses it with the token mode and with no registry, so wherever an app has a
  # registry block here, it pulls with this identity.
  registry_identity_id = var.registry_identity_id
  # Whether the module grants AcrPull on acr_id to its own identities: an identity mode, acr_id set,
  # and no shared pull identity.
  acr_pull_own_identities = !local.registry_token_mode && var.acr_id != null && var.registry_identity_id == null

  # The images the apps are created with, after the channel and the explicit inputs are resolved
  # (module.release_channel below). Every app reads these, as does the licence claims-floor check.
  release_channel_version = module.release_channel.version
  api_image               = module.release_channel.images.api
  frontend_image          = module.release_channel.images.frontend
  # Null unless serve_image is set or the release names images.serve.
  serve_image = module.release_channel.images.serve

  # ca-serve exists with mode = "production" and a known serve image only (main.tf); every serve
  # resource counts on this.
  serve_app = var.mode == "production" && local.serve_image != null

  # True only when ca-serve runs and the serve image's own source records that it passed its gate
  # (ADR 0124 D7): serve_gate_passed = true beside an explicit serve_image, or, with no explicit
  # image, the release's serve_gate_passed in MANIFEST.json. A release's gate never covers an
  # explicit image, and demo mode never records one. ca-edge reads it (edge.tf): true sends the
  # serve routes to ca-serve, false keeps them on ca-api. So does ca-frontend: true gives its BFF
  # ca-serve's origin as MASTERLY_SERVE_BASE_URL (main.tf) and, with builtin_auth_api, the audience
  # MASTERLY_SERVE_AUDIENCE (builtin-auth.tf); false sets neither, and the BFF calls ca-api for all.
  serve_gate_recorded = local.serve_app && (var.serve_image != null ? var.serve_gate_passed == true : module.release_channel.serve_gate_passed == true)
}

# --- The api image is new enough for the grants this module makes -------------------------------
#
# Five of this module's choices hold only for a recent enough api image, and the module cannot
# see the image's code, so it reads the version:
#   - migrations = "start" with database_auth = "entra" on the starter server, with ca-workers
#     (workers_role_at_start, workers.tf): ca-workers signs in as masterly_workers, which ca-api
#     creates at start from MASTERLY_API_WORKERS_ROLE and grants on the control plane and on every
#     Environment's database in api v0.147.0 and later. With an older ca-api the role does not
#     exist, or holds no grant on any Environment's database, and ca-workers' jobs fail.
#   - trusted_issuer (auth.tf): service accounts bound to a trusted issuer's client, and the
#     consume, ingest and MCP chains that map its tokens to them, are in api v0.139.0 and later.
#     An older image reads MASTERLY_TRUSTED_ISSUERS but binds no account to it.
#   - the Key Vault grants (keyvault.tf): ca-api holds key read alone, because from api v0.138.0
#     only the workers process creates and signs keys (MAS-3117, MAS-3578). An older ca-api creates
#     and signs erasure keys itself, and erasure would fail.
#   - migrations = "job" (migrate.tf): the migrate entry point, MASTERLY_MIGRATIONS and the app
#     roles are in api v0.136.0 and later; an older image cannot run the job.
#   - ca-serve's Postgres roles (migrate.tf, migrate_serve_roles): the job creates masterly_serve
#     and masterly_serve_audit from MASTERLY_MIGRATE_SERVE_* in api v0.146.0 and later. An older
#     job ignores those settings and creates neither, so ca-serve's DSNs would name roles that do
#     not exist.
# The floor is the highest of those that apply, and its reason is that one's.
# The version is the tag MANIFEST.json records for the channel's release when api_image is unset
# (the default reference is pinned by digest and names no tag), and otherwise the semver tag of
# api_image, with or without a digest after it. A reference with no such tag (a digest alone, a
# mirror's own tag, a pre-release) cannot be judged: the plan warns rather than refuses, because
# refusing would block every install that pins by digest or mirrors under its own tags, and the
# image may well be new enough. The warning names the floor so the operator can check it.
locals {
  # The release's api tag, from its manifest entry when api_image is unset (the channel's version
  # is the module's, not the api's).
  api_image_reference = var.api_image != null ? var.api_image : try(local.release_manifest.releases[local.release_channel_version].images.api, "")
  api_image_version = try(
    regex(":v?([0-9]+\\.[0-9]+\\.[0-9]+)(@sha256:[0-9a-f]{64})?$", local.api_image_reference)[0], null
  )
  # Each floor this install's inputs call for, highest first, so the first is the floor. A new
  # floor goes in its place in this order.
  # The workers role's floor is kept apart from the others because it reads enable_workers
  # (workers_role_at_start): the check below reads the others alone, so a plan that refuses
  # enable_workers still evaluates it, and the role's own check covers that floor.
  api_image_workers_role_floor = { version = "0.147.0", reason = "migrations = \"start\" with database_auth = \"entra\": ca-workers signs in as masterly_workers, which ca-api creates at start and grants on every Environment's database in v0.147.0 and later" }
  api_image_input_floors = [for floor in [
    { applies = local.migrate_serve_roles, version = "0.146.0", reason = "ca-serve with migrations = \"job\" on the starter server: the migrate job creates ca-serve's roles, masterly_serve and masterly_serve_audit, in v0.146.0 and later" },
    { applies = var.trusted_issuer != null, version = "0.139.0", reason = "trusted_issuer: service accounts bound to a trusted issuer's client are in v0.139.0 and later" },
    { applies = var.enable_key_vault, version = "0.138.0", reason = "enable_key_vault: ca-api holds Key Vault key read only, and from v0.138.0 only the workers process creates and signs keys" },
    { applies = local.migrate_job, version = "0.136.0", reason = "migrations = \"job\": the migrate entry point and the app roles are in v0.136.0 and later" },
  ] : floor if floor.applies]
  api_image_floors       = concat(local.workers_role_at_start ? [local.api_image_workers_role_floor] : [], local.api_image_input_floors)
  api_image_floor        = length(local.api_image_floors) == 0 ? null : local.api_image_floors[0].version
  api_image_floor_reason = length(local.api_image_floors) == 0 ? "" : local.api_image_floors[0].reason

  # Compared as one number per version, each part weighted by 10^6, so 0.1000.0 is above 0.138.0.
  api_image_meets_floor = local.api_image_floor == null || local.api_image_version == null ? true : (
    sum([for i, p in split(".", local.api_image_version) : tonumber(p) * pow(1000000, 2 - i)]) >=
    sum([for i, p in split(".", local.api_image_floor) : tonumber(p) * pow(1000000, 2 - i)])
  )
}

check "api_image_version_is_known" {
  assert {
    condition     = length(local.api_image_input_floors) == 0 || local.api_image_version != null
    error_message = "api_image (${coalesce(var.api_image, "unset")}) names no semver tag this module can read, so the plan cannot check it against the floor this install needs: api v${try(local.api_image_input_floors[0].version, "0.0.0")} or later (${try(local.api_image_input_floors[0].reason, "")}). Confirm the image is that release or later; an older one breaks it at runtime."
  }
}

# The same warning for the workers role's floor, which the check above leaves out (see
# api_image_workers_role_floor).
check "api_image_version_is_known_for_the_workers_role" {
  assert {
    condition     = !local.workers_role_at_start || local.api_image_version != null
    error_message = "api_image (${coalesce(var.api_image, "unset")}) names no semver tag this module can read, so the plan cannot check it against the floor this install needs: api v${local.api_image_workers_role_floor.version} or later (${local.api_image_workers_role_floor.reason}). Confirm the image is that release or later; an older one leaves ca-workers on a database role that does not exist or holds no grant on any Environment's database."
  }
}

# The release each channel resolves to in MANIFEST.json, and the default references it gives:
# always release/<role> on the selected registry (Masterly's when the apps have no registry
# block), pinned by the digest the release records or by its tag for a release that records none.
# Only that last part differs between channels. A channel that resolves to no release refuses
# the plan (the module's `images` output), unless both images are set explicitly. A submodule,
# so the resolution is proven against a synthetic manifest (tests/release_channel.tftest.hcl).
module "release_channel" {
  source = "./modules/release-channel"

  manifest       = local.release_manifest
  channel        = var.release_channel
  registry       = local.registry_server != "" ? local.registry_server : "masterly.azurecr.io"
  api_image      = var.api_image
  frontend_image = var.frontend_image
  serve_image    = var.serve_image
}

# Optional: grant pull on the registry (the deploying principal needs
# roleAssignments/write on the registry's scope — true for the demo install, where
# platform-iac's principal manages the shared registry; customers typically grant
# pull out of band and leave acr_id null). The token mode pulls with its credential, and
# registry_identity_id pulls as the caller's identity, which the caller grants, so neither
# creates a grant.
#
# EVERY identity needs the grant when acr_id is null and you grant out of band (unless
# registry_identity_id is set, when only that identity does) — see the
# `apps_identity_principal_id` / `frontend_identity_principal_id` /
# `migrate_identity_principal_id` / `workers_identity_principal_id` /
# `serve_identity_principal_id` outputs.
resource "azurerm_role_assignment" "acr_pull" {
  count = local.acr_pull_own_identities ? 1 : 0

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = module.apps_identity.principal_id
}

resource "azurerm_role_assignment" "acr_pull_frontend" {
  count = local.acr_pull_own_identities ? 1 : 0

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = module.frontend_identity.principal_id
}

resource "azurerm_role_assignment" "acr_pull_migrate" {
  count = local.migrate_job && local.acr_pull_own_identities ? 1 : 0

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = module.migrate_identity[0].principal_id
}

# ca-workers pulls as its own identity once it runs as it (the registry block takes the app's
# first identity, modules/aca-container-app), unless registry_identity_id is set.
resource "azurerm_role_assignment" "acr_pull_workers" {
  count = local.workers_own_identity && local.acr_pull_own_identities ? 1 : 0

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = module.workers_identity[0].principal_id
}

# ca-serve's identity gets pull with mode = "production", ahead of the app, which runs as it once a
# serve image is known; not with registry_identity_id set, when ca-serve pulls as that identity.
resource "azurerm_role_assignment" "acr_pull_serve" {
  count = var.mode == "production" && local.acr_pull_own_identities ? 1 : 0

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = module.serve_identity[0].principal_id
}
