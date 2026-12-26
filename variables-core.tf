# Inputs of the Masterly self-hosted install module (Layer 5).
# Consumed as: source = "masterly-data/masterly/azurerm", version = "~> X.Y"

variable "name_prefix" {
  type        = string
  default     = "masterly"
  description = "Prefix for install-local resource names (rg-<prefix>-aca, ca-api, …). Customer installs keep the default per the naming conventions (rg-masterly-<purpose>)."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name_prefix))
    error_message = "name_prefix must be lowercase alphanumeric/hyphens, starting with a letter, max 21 chars."
  }
}

variable "mode" {
  type        = string
  default     = "demo"
  description = "The app's startup posture (ADR 0066): demo (dev-shaped seams on real infrastructure — evaluation) or production (crash-fast; every seam durable). production wires MASTERLY_CONTROLPLANE_STORE=postgres and requires the inputs below. Production is also the security profile: it requires builtin_auth, the platform sign-in gate, or builtin_auth_opt_out with a recorded reason. Every published app refuses plain HTTP."

  validation {
    condition     = contains(["demo", "production"], var.mode)
    error_message = "mode must be \"demo\" or \"production\"."
  }

  # Mirror of the app's production posture: refuse at plan what the app would refuse at
  # boot, so a misconfigured install fails in terraform, not in a crash loop.
  validation {
    condition = var.mode != "production" || (
      var.identity_binding == "oidc" &&
      var.license_token != null &&
      var.license_public_jwk != null &&
      var.enable_key_vault &&
      var.enable_redis &&
      # enable_redis alone is not enough to guarantee a session registry: the offering selects
      # which of the two Redis resources is actually provisioned, and an unset one provisions
      # neither. Checked here as well as on the variable so production cannot reach a plan
      # where enable_redis is true and no cache exists.
      var.redis_offering != null
    )
    error_message = "mode=production requires identity_binding=oidc, license_token + license_public_jwk, enable_key_vault, and enable_redis with redis_offering set (ADR 0066, ADR 0071) — the app refuses fixture seams in production."
  }

  # An install nobody can sign into is worse than a refused apply. The one-shot Owner
  # bootstrap is the only way the FIRST Owner of a fresh production install comes into
  # existence: the control-plane store mints it on the first sign-in whose email matches
  # MASTERLY_INITIAL_OWNER_EMAIL (app backend core/controlplane_pg.py), and every other route
  # to membership — invitation, SCIM, role grant — needs an Owner to perform it. Break-glass
  # is not a second bootstrap: that route resolves the caller's Owner membership before it
  # mints a session (app backend api/routes/v1/auth.py), so on an install with no member row
  # it answers 403 however the two break-glass inputs are set. Unlike the guards above, this
  # one is not mirrored by the app: at boot it cannot tell a fresh install from one that
  # already has an Owner without reading the control plane, so plan time is the only place
  # the lockout can be caught. With org_id = null there is no install-wide bootstrap owner (the
  # application refuses MASTERLY_INITIAL_OWNER_EMAIL under the per-request binding), so this guard
  # cannot apply; how each Organization gets its first Owner is the application's, and has to exist
  # before any install runs with org_id = null.
  validation {
    condition     = var.mode != "production" || var.initial_owner_email != null || var.org_id == null
    error_message = "mode=production with org_id set requires initial_owner_email — the one-shot Owner bootstrap (ADR 0066) is the only way the first Owner of a fresh install is created, so without it the apply yields an install nobody can sign into. Break-glass is not a substitute: it admits an email that already holds the Owner role. On an install that already has an active Owner the input is a harmless no-op (the rule is permanently disarmed)."
  }
}

variable "org_name" {
  type        = string
  default     = null
  description = "Display name of the Organization (production bootstrap, ADR 0066). Null = org_id."
}

variable "initial_owner_email" {
  type        = string
  default     = null
  description = "One-shot Owner bootstrap (ADR 0066): the first sign-in with this email becomes the Organization's Owner; the rule disarms permanently once an active Owner exists. Required by mode=production — it is the only path to the first Owner. Break-glass is not an alternative to it: that route admits an email that already holds the Owner role (set breakglass_owner_email to this same address to make break-glass usable from day one)."
}

variable "location" {
  type        = string
  description = "Azure region for every resource of this install (the install is region-pinned — the Environment's geo)."
}

variable "masterly_region" {
  type        = string
  default     = "eu"
  description = "The Masterly geo of this install (eu | us) — the data-residency boundary, surfaced to the apps as MASTERLY_REGION."
}

# --- Install identity (ADR 0039) -------------------------------------------------
# An Install is one deployment of the stack (this module) hosting a set of an Org's
# Environments: Organization 1—N Install 1—N Environment. These inputs identify the Install
# and its owning Org for the control plane / license and the Org-level Install registry.
# Recorded as resource tags + outputs today; consumed by the app when that wiring lands (the
# app currently hardcodes ALLOWED_REGIONS and uses a fixture Org — app backend controlplane.py).

variable "org_id" {
  type        = string
  description = <<-EOT
    Logical id of the Organization that owns this Install (ADR 0039), e.g. "org_acme". Ties multiple
    Installs of one customer together in the Org-level registry. Required: set it on every install
    that serves one Organization.

    null only for an install that serves many Organizations and takes the Organization from each
    request (ADR 0139). No released application image serves that yet: until one does, an install
    with org_id = null plans but its apps refuse to start, so leave org_id set. The module then sets neither MASTERLY_ORG_ID nor the org-id tag, and the
    plan is refused unless app_settings gives MASTERLY_ORG_BINDING = "request", as a plain value,
    to every backend role that runs: api, workers (with enable_workers or worker_pools) and migrate
    (with migrations = "job"). It is also refused with org_name, initial_owner_email,
    breakglass_owner_email or breakglass_secret_hash set: each acts for one Organization, and the
    application refuses them under the per-request binding. With org_id set, the plan refuses
    MASTERLY_ORG_BINDING = "request" on any role.
  EOT

  validation {
    condition     = var.org_id == null || can(regex("^[a-z][a-z0-9_-]{1,40}$", var.org_id))
    error_message = "org_id must be lowercase alphanumeric/underscore/hyphen, starting with a letter, max 41 chars."
  }
}

variable "install_id" {
  type        = string
  description = "Stable slug identifying this Install within its Organization (ADR 0039), e.g. \"prod\" or \"non-prod\". The logical identity surfaced to the control plane/license; for multiple Installs co-located in one subscription, also set name_prefix to include it so resource names stay collision-free."

  validation {
    condition     = can(regex("^[a-z][a-z0-9_-]{1,40}$", var.install_id))
    error_message = "install_id must be lowercase alphanumeric/underscore/hyphen, starting with a letter, max 41 chars."
  }
}

variable "allowed_regions" {
  type        = list(string)
  default     = null
  description = "Data-residency geos in which Environments may be created in this Install (ADR 0031/0039) — wired as MASTERLY_ALLOWED_REGIONS and enforced by the app at Environment creation. Region is pinned per Environment and immutable. Leave unset: it defaults to this install's own geo, which is the only geo whose data a single data plane can hold. Setting any other geo is refused at plan."
}

variable "demo_environments" {
  type        = list(string)
  default     = []
  nullable    = false
  description = "Extra Environments the demo-mode control plane seeds at start, by name, in this install's own geo (masterly_region), so an evaluation or demo install can declare the Environments it runs on. On mode = \"demo\" the control plane is in memory and its Environments are a fixed fixture list (prd-eu and non-prd-eu): one created in the product is gone when ca-api restarts, while one named here is seeded again at every start under an id derived from its name, so it is the same Environment after a restart. Written to ca-api, and to ca-workers with enable_workers, as MASTERLY_DEMO_ENVIRONMENTS, comma-separated; read by api v0.137.0 and later, and ignored by an earlier image. Each name is lowercase, starts with a letter, ends with a letter or digit, has only letters, digits and hyphens, is at most 40 characters, appears once and is not a fixture name. Empty (the default) sets nothing, exactly as before this input existed. Refused on mode = \"production\": there Environments are created in the product and persist in the control-plane store."

  # The names travel comma-joined in one variable, so the character set below is also what
  # keeps a comma out of a name. It is narrower than the application's own rule
  # (MASTERLY_DEMO_ENVIRONMENTS: lowercase letters, digits and inner hyphens, at most 63), never
  # wider, so a name this accepts cannot stop the api from starting.
  validation {
    condition     = alltrue([for name in var.demo_environments : can(regex("^[a-z]([a-z0-9-]{0,38}[a-z0-9])?$", name))])
    error_message = "Every demo_environments entry must be an Environment name: lowercase, starting with a letter and ending with a letter or digit, only letters, digits and hyphens, at most 40 characters (for example \"dev-eu\")."
  }

  validation {
    condition     = length(distinct(var.demo_environments)) == length(var.demo_environments)
    error_message = "demo_environments names an Environment more than once. List each name once."
  }

  # Names are unique within the Organization, and the fixture list already holds these two.
  validation {
    condition     = !anytrue([for name in var.demo_environments : contains(["prd-eu", "non-prd-eu"], name)])
    error_message = "demo_environments cannot name prd-eu or non-prd-eu: the demo control plane already has those Environments. Choose other names."
  }

  validation {
    condition     = length(var.demo_environments) == 0 || var.mode == "demo"
    error_message = "demo_environments requires mode = \"demo\". On mode = \"production\" Environments are created in the product and persist in the control-plane store: leave demo_environments empty and create them there."
  }
}

variable "deployed_switches" {
  type        = list(string)
  default     = []
  nullable    = false
  description = "The deployment switches this install has deployed, by name, so the backend's module-activation check (run by config import and config pull) knows which optional capabilities exist here. \"assets\" is the install's Blob storage account, one container per Environment. \"media\" is the media worker pool and its libraries. \"extensions\" is the extension environment. \"replica\" is a Postgres read replica. This input only tells the backend which of these the install has deployed; it deploys nothing itself. Name only what is actually running: a module whose needs include an unlisted switch is refused at activation (422 MODULE_SWITCH_NOT_DEPLOYED), and naming a switch that is not running lets such a module activate and then fail. Written to ca-api, and to ca-workers with enable_workers, as MASTERLY_DEPLOYED_SWITCHES, comma-separated in the order given; read by api v0.136.0 and later, and ignored by an earlier image. Empty (the default) sets nothing, which the backend reads as no switch deployed, exactly as before this input existed. The backend refuses to start on a name it does not know, so only these four names are accepted and each may appear once."

  # The backend's DEPLOYMENT_SWITCHES is this same list. Keep this list no wider than the
  # backend's, so a name accepted here cannot stop ca-api from starting.
  validation {
    condition     = alltrue([for s in var.deployed_switches : contains(["assets", "media", "extensions", "replica"], s)])
    error_message = "Every deployed_switches entry must be one of \"assets\", \"media\", \"extensions\" or \"replica\"; the backend refuses to start on any other name."
  }

  validation {
    condition     = length(distinct(var.deployed_switches)) == length(var.deployed_switches)
    error_message = "deployed_switches names a switch more than once. List each of \"assets\", \"media\", \"extensions\" and \"replica\" at most once."
  }
}

variable "location_geo" {
  type        = string
  default     = null
  description = "The Masterly geo (eu | us) whose data-residency commitment the Azure `location` satisfies. Leave unset for the locations this module knows. Set it for a location it does not — notably the UK and Switzerland, which are not in the EU and whose suitability for an \"eu\" commitment is a legal question this module refuses to answer by omission."

  validation {
    # `||` does not short-circuit in Terraform — both operands evaluate, so contains()
    # is handed the null and throws. A conditional evaluates only the branch it takes.
    condition     = var.location_geo == null ? true : contains(["eu", "us"], var.location_geo)
    error_message = "location_geo must be \"eu\" or \"us\"."
  }
}

variable "registry_credential_mode" {
  type        = string
  default     = null
  description = "How the apps authenticate to the registry. \"token\": direct pull from registry_location (Masterly's registry unless you set it) with the pull credential from your install bundle (registry_token), stored as the Container App secret registry-password on every app; no AcrPull grant is created. \"managed_identity\": each app pulls as its own user-assigned identity (or as registry_identity_id when set), and acr_id (when set) grants AcrPull to both app identities and to the migrate job's. \"customer_registry\": you mirror the images into your own registry, named by registry_location, under the same release/api and release/frontend repositories, and the apps pull from it as their identities, with AcrPull through acr_id as for managed_identity. Setting a mode makes an omitted registry_location mean Masterly's registry. Null (the default) derives the mode: \"token\" when a pull credential is set, \"customer_registry\" when the registry is not Masterly's, and \"managed_identity\" otherwise; with no registry block (registry_location, the mode, a credential and acr_id all omitted) nothing pulls with it."

  validation {
    condition     = var.registry_credential_mode == null ? true : contains(["token", "managed_identity", "customer_registry"], var.registry_credential_mode)
    error_message = "registry_credential_mode must be \"token\", \"managed_identity\" or \"customer_registry\"."
  }

  validation {
    condition     = var.registry_credential_mode != "token" || nonsensitive(var.registry_token != null) || var.registry_username != null
    error_message = "registry_credential_mode = \"token\" needs the pull credential from your install bundle: set registry_token."
  }

  validation {
    condition     = var.registry_credential_mode == null || var.registry_credential_mode == "token" || (nonsensitive(var.registry_token == null) && var.registry_username == null)
    error_message = "registry_token (or registry_username and registry_password) is used only with registry_credential_mode = \"token\". Remove it, or set the mode to \"token\"."
  }

  validation {
    condition = var.registry_credential_mode != "customer_registry" || !contains(
      ["", "masterly.azurecr.io"],
      var.registry_location != null ? var.registry_location : (var.acr_login_server != null ? lower(var.acr_login_server) : "")
    )
    error_message = "registry_credential_mode = \"customer_registry\" needs registry_location set to your own registry's login server (e.g. acme.azurecr.io), not Masterly's."
  }
}

variable "registry_token" {
  type = object({
    username = string
    password = string
  })
  default     = null
  sensitive   = true
  description = "The registry pull credential from your install bundle (ADR 0067, option 1): username is the per-customer pull principal's appId and password its client secret. Used with registry_credential_mode = \"token\", which is also the mode derived when it is set. The password is stored as the Container App secret registry-password on every app (a Key Vault reference when enable_key_vault is on); rotate by setting the principal's second active secret. Replaces registry_username and registry_password."

  validation {
    condition     = nonsensitive(var.registry_token == null) || (var.registry_username == null && nonsensitive(var.registry_password == null))
    error_message = "Set registry_token or the deprecated registry_username and registry_password, not both. Move the pair into registry_token = { username = ..., password = ... }."
  }

  validation {
    condition     = nonsensitive(var.registry_token == null ? true : length(trimspace(var.registry_token.username)) > 0 && length(var.registry_token.password) > 0)
    error_message = "registry_token needs both a username and a password, from your install bundle."
  }
}

variable "registry_username" {
  type        = string
  default     = null
  description = "Deprecated: use registry_token. The pull principal's appId from the install bundle (ADR 0067, option 1). Set together with registry_password, it is the token credential, and registry_credential_mode, when not set, derives to \"token\"."

  validation {
    condition     = (var.registry_username == null) == (var.registry_password == null)
    error_message = "registry_username and registry_password must be set together (both from the install bundle) or both omitted."
  }
}

variable "acr_id" {
  type        = string
  default     = null
  description = "Resource ID of the registry, for the AcrPull role assignments on the install's two app identities (backend apps + frontend) in the managed_identity and customer_registry modes; the token mode pulls with its credential and creates none, and with registry_identity_id set the apps pull as that identity and none is created either. Null skips them (grant pull access to BOTH principals out of band). The deploying principal needs roleAssignments/write on the registry's scope. Also the registry the private endpoint connects to when registry_private_endpoint is on, which needs it set."
}

variable "ingress_allowed_cidrs" {
  type        = list(string)
  default     = []
  description = "CIDRs allowed to reach the frontend's public ingress. Empty = unrestricted (ACA semantics). Where an allowlist is required (identity_binding = \"dev\", builtin_auth_recovery_until on a public ca-frontend, api_ingress_external, and edge unless edge_ingress_allowed_cidrs is set), an empty list is refused, and so is a list that admits every address: 0.0.0.0/0, or ranges that together cover the whole IPv4 space, such as 0.0.0.0/1 with 128.0.0.0/1. Each entry must be an IPv4 address (one host) or CIDR, such as 203.0.113.7/32. The demo install pins this to the operator's IP until real authentication lands."

  # IPv4 only, the entries allowlist_admits_everyone (main.tf) can count. The provider would
  # also pass an IPv6 address or range to Azure, ::/0 included, which that check cannot weigh.
  validation {
    condition     = var.ingress_allowed_cidrs == null ? true : alltrue([for c in var.ingress_allowed_cidrs : can(cidrnetmask(strcontains(c, "/") ? c : "${c}/32"))])
    error_message = "Every ingress_allowed_cidrs entry must be an IPv4 address or CIDR, such as 203.0.113.7/32. IPv6 entries are not accepted."
  }
}

# --- Identity (ADR 0024) ------------------------------------------------------------
# The self-hosted identity path is `oidc`: the customer's own IdP (Entra, Okta, Keycloak —
# anything publishing OIDC discovery). `dev` is the evaluation binding and is only
# representable behind an ingress IP allowlist. `stytch` is Masterly-hosted-tier wiring
# and not selectable here.

variable "identity_binding" {
  type        = string
  default     = "dev"
  description = "Identity adapter the apps run (ADR 0024): `oidc` (customer IdP — production) or `dev` (evaluation; requires ingress_allowed_cidrs)."

  validation {
    condition     = contains(["dev", "oidc"], var.identity_binding)
    error_message = "identity_binding must be \"dev\" or \"oidc\"."
  }

  # The unsafe combination is unrepresentable: dev identity accepts anyone, so it may
  # only run behind an IP allowlist, and one that does not admit every address (main.tf,
  # allowlist_admits_everyone).
  validation {
    condition     = var.identity_binding != "dev" || (length(var.ingress_allowed_cidrs) > 0 && !local.allowlist_admits_everyone.ingress)
    error_message = "identity_binding=dev is the evaluation identity — it must be paired with an ingress_allowed_cidrs that names the networks allowed to reach it: not empty, and not a list that admits every address (0.0.0.0/0, or ranges that together cover the whole IPv4 space). Or switch to identity_binding=oidc."
  }

  # oidc needs both halves configured: backend token verification + frontend BFF client. The
  # redirect URI derives from frontend_custom_domain when that is set.
  validation {
    condition = var.identity_binding != "oidc" || (
      (var.oidc_allowed_issuers != null || var.oidc_tenant_id != null) &&
      (var.oidc_jwks_uri != null || var.oidc_tenant_id != null) &&
      (var.oidc_authority != null || var.oidc_tenant_id != null) &&
      var.oidc_client_id != null &&
      var.oidc_client_secret != null
    )
    error_message = "identity_binding=oidc requires oidc_client_id and oidc_client_secret (oidc_redirect_uri is optional: unset, it derives from frontend_custom_domain's hostname or from ca-frontend's own address), and either oidc_tenant_id (Entra, single tenant) or all three of oidc_allowed_issuers, oidc_jwks_uri and oidc_authority. oidc_audience defaults to oidc_client_id."
  }
}

variable "oidc_client_id" {
  type        = string
  default     = null
  description = "OIDC client id of the frontend BFF's confidential client."
}

variable "oidc_client_secret" {
  type        = string
  default     = null
  sensitive   = true
  description = "OIDC client secret of the frontend BFF's confidential client. Used only server-side at token exchange; stored as a Container App secret."
}

variable "oidc_scopes" {
  type        = string
  default     = null
  description = "Space-delimited OIDC scopes for the BFF. Null = the app default (\"openid profile email\")."
}

variable "builtin_auth_client_secret" {
  type        = string
  default     = null
  sensitive   = true
  description = "Client secret of builtin_auth.client_id's app registration. Stored as the Container App secret `microsoft-provider-authentication-secret` (a Key Vault reference with enable_key_vault), the name Azure itself gives it, on ca-frontend, whose built-in auth uses it, and on ca-api, whose built-in auth uses it with builtin_auth_api = true. ca-api carries it whenever builtin_auth is set, gated or not, so that turning builtin_auth_api on or off, or upgrading from 0.19.0 or 0.19.1, changes neither app. Rotate by adding a new secret on the registration, applying with it, then deleting the old one."
}

variable "breakglass_secret_hash" {
  type        = string
  default     = null
  sensitive   = true
  description = "The break-glass secret in the stored form the api verifies (ADR 0024): a salted Argon2id value, never the secret itself. A bare sha256 digest is no longer accepted — the api refuses one at startup, so ca-api and ca-workers crash-loop until it is replaced. Mint the value inside the api image this install runs, with `python -m masterly_app.core.breakglass_credential`: that image is where the accepted parameters live, so a value minted there is one it verifies. https://masterlydata.com/docs/self-hosted/install/#access-and-identity"
}

# --- Rotating the session secret ------------------------------------------------------
# The module generates the session signing secret (`random_password.session_secret`) and the
# api signs every session token with it. Replacing it on its own signs out everyone who is
# signed in, at the moment the new revision takes traffic — which turns the operation you
# perform when a secret may have leaked into an outage you schedule, and a rotation you
# schedule is a rotation you postpone.
#
# The api accepts retired secrets for VERIFICATION only, so a rotation is two ordinary
# applies with no session loss. "Rotating the session secret" in the README has the order.

variable "session_secret_previous" {
  type        = string
  default     = null
  sensitive   = true
  description = "The outgoing session secret, kept acceptable for verifying EXISTING sessions while a rotation completes — never for signing new ones. Set it to the value the install is signing with today, in the same apply that replaces `random_password.session_secret`, and no signed-in user is signed out; clear it in a second apply once no session signed with that value can still be within its lifetime, after which it is refused like any other stale token. Leave it unset in the steady state. Several comma-separated values are accepted, for a second rotation inside the first one's window. A value here still verifies sessions, so it is held to the same minimum as the secret it replaced."

  validation {
    condition     = var.session_secret_previous == null ? true : length(var.session_secret_previous) >= 32
    error_message = "session_secret_previous must be the real outgoing secret: at least 32 characters, the same key-material minimum the api enforces for the secret it signs with (RFC 7518 §3.2 for HS256). A key too weak to sign with is too weak to keep accepting."
  }
}

# --- License (ADR 0013/0018) --------------------------------------------------------
# The install's entitlement: a platform-minted ES256 JWT plus the issuer's PUBLIC JWK.
# Both arrive in the customer's install bundle. Unset = the app's fixture license
# (evaluation); a configured-but-invalid license crashes the install at startup.

# --- Telemetry to the Masterly control plane (ADR 0034/0056) --------------------------
# The reporter exists in the application and self-schedules hourly once these are set; it
# posts the usage ledger incrementally, from a watermark, to <telemetry_url>/v1/telemetry/usage.
# Unset on every install until now, which is why no self-hosted install has ever reported.
#
# Self-hosted is fixed-price, so this is NOT billing input — it is fleet visibility: which
# installs exist, on what versions, and whether their licence is near expiry. The install is
# fully functional without it, and a customer who declines telemetry simply leaves it unset.
#
# telemetry_url is the switch. telemetry_client_id / telemetry_client_secret are the install
# credential — the install service account from the bundle — and despite the name they are not
# telemetry-only: licence refresh (license_issuer_url, below) authenticates with the same pair.
# Each feature needs the credential; neither feature needs the other's URL.

variable "telemetry_url" {
  type        = string
  default     = null
  description = "Base URL of the Masterly control plane that receives usage reports (from the install bundle). This is the switch for fleet telemetry: leave it unset to report nothing, whatever else is set. Requires the install credential (telemetry_client_id and telemetry_client_secret); the module refuses the URL without it at plan."
}

variable "telemetry_client_id" {
  type        = string
  default     = null
  description = "The install credential's client id: the install service account from the install bundle. Despite the name it is not telemetry-only — it authenticates licence refresh (license_issuer_url) and fleet telemetry (telemetry_url), whichever of the two you turn on. Set it with telemetry_client_secret, and only beside at least one of those features; the module refuses a credential with neither at plan."
}

variable "telemetry_client_secret" {
  type        = string
  default     = null
  sensitive   = true
  description = "The install credential's secret, from the install bundle: the other half of telemetry_client_id, and required whenever it is set. Travels as a Container App secret, never plain environment."
}

variable "license_token" {
  type        = string
  default     = null
  sensitive   = true
  description = "The install's license JWT (ES256): the install bundle's initial_license_jwt field, verbatim. Stored as a Container App secret, and given to ca-api, ca-workers and, with migrations = \"job\", caj-migrate, which checks it against org_id before it writes anything. The plan refuses a value that is not a compact JWT: three non-empty base64url segments separated by dots, with no whitespace. Only that shape is checked here; the application verifies the signature and the claims at startup."

  # A wrong value used to pass plan and crash-loop ca-api with "LicenseInvalid: Not enough
  # segments". The shape only: the payload is never decoded here (modules/license-claims-floor
  # reads the JOSE header alone). The result is unmarked so the plan can report it; the message
  # never includes the value.
  validation {
    condition     = var.license_token == null || nonsensitive(can(regex("^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+$", var.license_token)))
    error_message = "license_token is not a compact JWT. It must be the install bundle's initial_license_jwt field, verbatim: three non-empty base64url segments (A-Z, a-z, 0-9, - and _) separated by two dots, with no quotes, spaces or line breaks (read from a file, wrap it in trimspace(file(...))). The value is not shown here because it is a secret."
  }
}

variable "license_public_jwk" {
  type        = string
  default     = null
  description = "The license issuer's public JWK (JSON) used to verify license_token. Public material — plain env, not a secret."
}

# --- Licence refresh (ADR 0074) ---------------------------------------------------------
# With this set, the application refreshes its licence from Masterly's control plane once a
# day and re-verifies what comes back against license_public_jwk before adopting it. The
# install authenticates with the install credential (telemetry_client_id /
# telemetry_client_secret — the bundle's install service account), so refresh is on only when
# this AND that pair are set. The module refuses the half-configuration at plan.
#
# telemetry_url is not part of it. Refresh and fleet telemetry share the credential and
# nothing else (ADR 0074): an install can refresh its licence and report nothing, report and
# never refresh, do both, or do neither.
#
# Unset = the offline posture: no outbound call, and the licence is governed by its own
# expiry and grace alone. Air-gapped installs leave it unset and lose nothing. Where it is
# set, seven days without a successful refresh puts the install in read-only mode (reads,
# exports and sign-in continue; writes are refused) until refresh succeeds again.

variable "license_issuer_url" {
  type        = string
  default     = null
  description = "The licence refresh endpoint of Masterly's control plane, verbatim from the install bundle (a full URL, not an origin). Leave unset for an offline install — no outbound call is made. Requires the install credential, telemetry_client_id and telemetry_client_secret: refresh authenticates as that install service account, and the module refuses the URL without it at plan. Does not require telemetry_url, and does not turn usage reporting on."
}

# --- Outbound egress posture ---------------------------------------------------------

variable "gitops_api_urls" {
  type        = list(string)
  default     = []
  description = "The API base URLs of the GitOps providers your Environments' GitOps bindings will name (ADR 0026), for the outbound_allowlist output: https://api.github.com for github.com (the binding's default), https://dev.azure.com for Azure DevOps Services, or https://<host>/api/v3 for GitHub Enterprise Server. Each URL's host and port (443 unless it names one) is listed on the subnets of ca-api and ca-workers, the two apps that call the provider, with the reason \"GitOps provider (Environment configuration, ADR 0026)\". It changes no app and opens nothing: the binding is configured per Environment in the product, and this only tells your firewall team what to admit. Empty (the default) lists none, which is right for an install whose Environments all use Managed (Click-Ops) configuration. https:// URLs only, each with a host and no user information."

  validation {
    condition = alltrue([
      for url in var.gitops_api_urls :
      can(regex("^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[^@?#]*)?$", url))
    ])
    error_message = "Each gitops_api_urls entry must be an https:// URL with a host name and an optional port and path, such as https://api.github.com or https://github.example.com/api/v3, and no user information, query or fragment."
  }
}

variable "allowed_private_egress_cidrs" {
  type        = list(string)
  default     = []
  description = "The PRIVATE address ranges the application may make outbound connections into, as CIDRs (\"10.20.0.0/16\", \"fd00:1::/64\"; a single host is \"10.20.3.4/32\"). On mode=production the application refuses a customer-configured outbound target that resolves to a private or reserved address (an SSRF guard over notification and Teams webhooks, the SMTP relay, stream push endpoints, a local AI endpoint, and a BYO-DB Environment's connection string) unless the address falls inside a range listed here. List the ranges those targets legitimately sit on — most often the subnet a BYO-DB Environment's database is reached on, over peering or a private endpoint, which mode=production otherwise refuses — and nothing wider: every private address outside the list stays refused. Loopback (127.0.0.0/8, ::1), link-local (169.254.0.0/16 — the cloud metadata endpoint — and fe80::/10) and the unspecified address are refused whatever is listed; an entry covering one of them is refused at plan here and at startup by the application. Install-wide, not per Environment, and it does NOT apply to external_database_url or the starter server: the install's own database is operator configuration, never restricted. Empty (the default) sets nothing and leaves the application's posture in force (demo unrestricted, production admits nothing private). Reaches ca-api and ca-workers, the two apps that make these connections — the frontend makes none. Replaces allow_private_egress."

  validation {
    condition     = alltrue([for entry in var.allowed_private_egress_cidrs : can(cidrhost(entry, 0))])
    error_message = "Every allowed_private_egress_cidrs entry must be a CIDR range with a prefix length — \"10.20.0.0/16\", \"fd00:1::/64\", or \"10.20.3.4/32\" for a single host."
  }

  # The application refuses these ranges whatever the list says (loopback, link-local, the
  # unspecified address), and refuses to START on an entry that claims to admit one of them, so
  # the plan says so first. This check reads the entry's network address and prefix and catches
  # the entries an operator actually writes; the application's startup check is the complete
  # overlap test and remains the authority.
  validation {
    condition = alltrue([
      for entry in var.allowed_private_egress_cidrs :
      can(cidrhost(entry, 0)) ? !(
        tonumber(split("/", entry)[1]) == 0
        || can(regex("^(127\\.|169\\.254\\.|0\\.0\\.0\\.0$)", cidrhost(entry, 0)))
        || can(regex("^(::1?$|fe[89ab])", cidrhost(entry, 0)))
      ) : true
    ])
    error_message = "allowed_private_egress_cidrs can never admit loopback (127.0.0.0/8, ::1), link-local (169.254.0.0/16, fe80::/10) or the unspecified address, and a /0 covers all of them: the application keeps those refused whatever is listed and refuses to start on an entry that claims otherwise. List the private ranges your targets are actually on."
  }

  # One input says what the install admits. The deprecated flag beside a list would either
  # widen the list back to every RFC1918 range or be silently inert; the application refuses
  # to start with both set, so the plan refuses first.
  validation {
    condition     = !(var.allow_private_egress && length(var.allowed_private_egress_cidrs) > 0)
    error_message = "allowed_private_egress_cidrs replaces allow_private_egress: list the ranges and remove the deprecated flag, not both. The application refuses to start with both set."
  }
}

variable "allow_private_egress" {
  type        = bool
  default     = false
  description = "DEPRECATED — use allowed_private_egress_cidrs, which names the private ranges the application may connect into instead of admitting all of them. Kept for one release: true now means an allowlist of every RFC1918 range, the CGNAT range (100.64.0.0/10) and IPv6 unique-local (fc00::/7) — it no longer admits loopback or link-local, the cloud metadata endpoint included, which it used to. The application logs a deprecation warning at every start while it is set, and refuses to start when both inputs are set. False (the default) sets nothing. Reaches ca-api and ca-workers, like its replacement."
}

# --- Forced-tunnel egress through your firewall --------------------------------------
#
# A route table on snet-aca (or, once retired, on every environment subnet) whose one route sends 0.0.0.0/0 to a firewall you run, usually in
# your hub. The module routes; your firewall decides what passes, and docs/networking.md
# ("Egress") lists every destination it must admit and what fails when one is missing. Not the
# same control as allowed_private_egress_cidrs above, which is the application's own list of the
# private addresses it may connect into, enforced inside the apps.

variable "egress_firewall" {
  type = object({
    next_hop_ip    = optional(string)
    route_table_id = optional(string)
  })
  default     = null
  description = "Force all outbound traffic from the Container Apps subnets through your firewall: snet-aca while aca-<name_prefix> runs, and with retire_runtime_environment = true every environment subnet the module creates instead (front, app and workers, core and outbound with split_processing, extension with extensions). Set exactly one of: next_hop_ip, your firewall's private IPv4 address, and the module creates a route table in rg-<name_prefix>-aca with one route, 0.0.0.0/0 to that address as a virtual appliance; or route_table_id, the resource ID of a route table you manage, which the module attaches as it is and does not change. Either way snet-private-endpoints gets none, and the apps' traffic to the private endpoints stays inside the VNet. While aca-<name_prefix> runs it is refused with any workload moved off it, because the environment subnets would get no route; remove it before the moves and set it again after retire_runtime_environment = true. Only for a network the module builds: on an injected network (aca_subnet_id or private_endpoints_subnet_id set) the plan is refused, because the hub's route table goes on the injected subnets and is attached by your platform team. Refused unless aca_internal_load_balancer = true: Microsoft documents forced tunnelling only for an internal environment behind an Application Gateway, not alongside public ingress. Refused too when an environment it routes reports no workload profile, on which Azure ignores the route. The container apps and the migrate job are created after the route table is attached. Your firewall must admit the destinations docs/networking.md lists under \"Egress\"; with one missing, the part of the install that needs it fails with the symptom given there. Null (the default) attaches no route table and leaves Azure's default outbound path."

  validation {
    condition = var.egress_firewall == null || (
      (try(var.egress_firewall.next_hop_ip, null) == null) != (try(var.egress_firewall.route_table_id, null) == null)
    )
    error_message = "egress_firewall takes exactly one of next_hop_ip (the module creates the route table) or route_table_id (your own route table), not both and not neither: two sources for one subnet's route would leave it unclear which one is in effect."
  }

  # A host address, not a range or a name: Azure's next hop is one IPv4 address. cidrhost of the
  # address as a /32 gives it back only for a well-formed IPv4 address.
  validation {
    condition = try(var.egress_firewall.next_hop_ip, null) == null || try(
      can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", var.egress_firewall.next_hop_ip)) &&
      cidrhost("${var.egress_firewall.next_hop_ip}/32", 0) == var.egress_firewall.next_hop_ip &&
      var.egress_firewall.next_hop_ip != "0.0.0.0",
      false
    )
    error_message = "egress_firewall.next_hop_ip must be your firewall's IPv4 address, such as \"10.0.0.4\": one host, not a CIDR range (\"10.0.0.0/24\"), a hostname or an IPv6 address."
  }

  validation {
    condition     = try(var.egress_firewall.route_table_id, null) == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/routeTables/[^/]+$", var.egress_firewall.route_table_id))
    error_message = "egress_firewall.route_table_id must be a route table's resource ID: /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/routeTables/<name>."
  }

  # A subnet holds one route table. On an injected subnet the module attaching its own would
  # replace the hub's routing from outside the platform team's configuration, and accepting the
  # input while attaching nothing would be a control that is silently not there.
  validation {
    condition     = var.egress_firewall == null || (var.aca_subnet_id == null && var.private_endpoints_subnet_id == null)
    error_message = "egress_firewall is for a network the module builds. With aca_subnet_id or private_endpoints_subnet_id set, the hub's route table (0.0.0.0/0 to your firewall) goes on the injected environment subnets (front_subnet_id, app_subnet_id, workers_subnet_id and any add-on subnet ids), and on aca_subnet_id while aca-<name_prefix> runs, attached by the platform team that owns them: a subnet holds one route table, and the module attaching its own would replace the hub's. Remove egress_firewall."
  }

  # Microsoft Learn (read 2026-11-14) documents forced tunnelling only for an internal
  # environment behind Application Gateway. An external environment takes its inbound traffic
  # on a public IP in the managed resource group, and nothing documents that public ingress
  # alongside 0.0.0.0/0 to a firewall, so the module does not offer a combination it cannot
  # stand behind (docs/networking.md, "Egress").
  validation {
    condition     = var.egress_firewall == null || var.aca_internal_load_balancer
    error_message = "egress_firewall needs aca_internal_load_balancer = true. Microsoft documents forced tunnelling for Container Apps only as an internal environment behind an Application Gateway, with the route to your firewall on the environment's subnet. On an external environment inbound traffic arrives on a public IP in the managed resource group, and public ingress alongside 0.0.0.0/0 to a firewall is not a documented configuration. Set aca_internal_load_balancer = true and publish the frontend through your Application Gateway (frontend_custom_domain), or remove egress_firewall."
  }

  # While aca-<name_prefix> runs the route table goes on snet-aca only. An app moved to the front or
  # app environment would leave through a subnet with no route table, with egress believed forced.
  # Once retired, it goes on every environment subnet instead (network.tf).
  validation {
    condition     = var.egress_firewall == null || var.retire_runtime_environment || (var.frontend_environment == "aca" && var.edge_environment == "aca" && var.api_environment == "aca")
    error_message = "egress_firewall cannot be combined with frontend_environment, edge_environment or api_environment off \"aca\" while aca-<name_prefix> runs: the route table is then attached to snet-aca only, and the front and app environment subnets get no route table, so the moved apps' egress would not go through your firewall while it is believed forced. Keep all three \"aca\", or remove egress_firewall until every workload has moved and retire_runtime_environment = true, after which egress_firewall routes every environment subnet."
  }
}

# --- Trusting a private CA (MAS-446) --------------------------------------------------
#
# The allowlist above tells the application WHICH private addresses it may reach. It says
# nothing about whether it TRUSTS what answers there — a TLS handshake, STARTTLS included,
# still verifies the peer's certificate against the process's trust store, and a relay
# behind allowed_private_egress_cidrs presenting a certificate from an internal CA fails
# that unless the CA is trusted too (MAS-375 made the api's SMTP STARTTLS verify rather than
# accept anything, which is what surfaces this for a relay on a private CA).

variable "ca_bundle_pem" {
  type        = string
  default     = null
  description = "One or more of YOUR OWN internal CA certificates, PEM-encoded and concatenated — not a copy of any public trust store — trusted install-wide for outbound TLS: the SMTP relay's STARTTLS handshake, stream push endpoints and a local AI endpoint alike (the same targets allowed_private_egress_cidrs names; this is the trust half, not the reachability half). Mounted into ca-api and ca-workers as a file and pointed to with SSL_CERT_FILE (OpenSSL's default-verify-paths mechanism, read by every outbound TLS connection those apps make, httpx included — not only the target that needed it). Public material — not customer credentials. The mounted file is this content ADDED to the image's own CA bundle, not a replacement for it: the module writes the image's public roots first and this content after, so a target presenting a publicly-trusted certificate (Masterly's control plane, Azure Communication Services) keeps verifying exactly as it did before you set this. Keep this input to just your own CA(s) — production requires enable_key_vault, which stores it as a Key Vault secret capped at Azure's documented 25 KB, far below your CA(s) but well below the image's own ~230 KB bundle too, which is why that bundle is never something you supply here. Null (the default) sets nothing — outbound TLS verifies against the image's own trust store exactly as before this input existed. See \"Trusting a private CA\" in docs/data-plane.md."

  # Ternary, not `== null ||`: Terraform's `||` evaluates both sides regardless of the first,
  # so trimspace(null)/strcontains(null, ...) would error on the unset (and by far most common)
  # case. The conditional expression below evaluates only the branch it selects.
  validation {
    condition     = var.ca_bundle_pem == null ? true : length(trimspace(var.ca_bundle_pem)) > 0
    error_message = "ca_bundle_pem must not be an empty (or all-whitespace) string — that would set SSL_CERT_FILE to an empty trust store and fail every outbound TLS connection the install makes, not only the one you meant to fix. Leave it unset (null) instead."
  }

  validation {
    condition     = var.ca_bundle_pem == null ? true : strcontains(var.ca_bundle_pem, "-----BEGIN CERTIFICATE-----")
    error_message = "ca_bundle_pem does not look like a PEM certificate bundle (no \"-----BEGIN CERTIFICATE-----\" marker). Concatenate one or more PEM certificates — a private key or some other file mounted here would silently break outbound TLS at apply time, not at plan time."
  }
}

# --- Data plane seam (ADR 0065) -----------------------------------------------------

variable "external_database_url" {
  type        = string
  default     = null
  sensitive   = true
  description = "BYO-DB: the install-level SQLAlchemy async DSN (postgresql+asyncpg://…) of the customer's own Postgres (role needs CREATEDB — the api creates one database per Masterly Environment, ADR 0003). When set, the module provisions NO database: no Flexible Server, no private endpoint, no Postgres private DNS zone — network reachability is the customer's responsibility. Null (default) provisions the starter Postgres Flexible Server. The postgres_* inputs are ignored when set, except postgres_server_parameters, which is refused when non-empty."
}

variable "external_database_admin_url" {
  type        = string
  default     = null
  sensitive   = true
  description = "BYO-DB only: a second DSN to the same database, for a role allowed to run schema migrations and create databases (ADR 0065, amended). Only the migrate job (caj-migrate) carries it, as an ACA job secret even with enable_key_vault; it never enters the shared install vault or gets a Key Vault grant. ca-api and ca-workers keep external_database_url. Null (default): the migrate job uses external_database_url too. Refused unless external_database_url is set: on the starter server the module composes the migrate job's DSN itself. Refused unless migrations = \"job\", since without the job nothing reads it."

  validation {
    condition     = var.external_database_admin_url == null || var.external_database_url != null
    error_message = "external_database_admin_url is set but external_database_url is not. external_database_admin_url is the migrate job's DSN to your own database (BYO-DB) and applies only with external_database_url; on the starter server the module composes the migrate job's DSN itself. Set external_database_url, or leave external_database_admin_url unset."
  }

  validation {
    condition     = var.external_database_admin_url == null || var.migrations == "job"
    error_message = "external_database_admin_url is set but migrations is not \"job\". Only the migrate job reads external_database_admin_url, and it exists only with migrations = \"job\". Set migrations = \"job\", or leave external_database_admin_url unset."
  }
}

# Capacity profile (ADR 0120 §4): one input that sizes the services together. Each sized input
# resolves in main.tf as the value set explicitly, else the profile's, else its earlier default,
# and every validation that reads a sized input judges that resolved value (Terraform 1.9 and
# later let a validation read a local value). A variable's own validation must name the variable
# and cannot read a local built from it (that would be a cycle), so a check on a sized input
# repeats the resolution from the profile's value: coalesce(var.x, local.capacity.x), or
# local.capacity_postgres.x for the Postgres inputs, which is the same value as local.x in
# main.tf. postgres_sku_name, a string, writes the same choice as a conditional, so an empty
# string cannot make coalesce() fail.
variable "capacity_profile" {
  type        = string
  default     = null
  description = "Sizes the install's services together: the Postgres SKU, its built-in pooler (postgres_pgbouncer), and the minimum replicas of ca-api, ca-frontend and ca-workers. \"small\" (evaluation only; mode=production refuses it): B_Standard_B1ms, no pooler, minimum replicas 1/1/1. \"standard\": GP_Standard_D2ds_v5, pooler on, 2/1/1. \"enterprise\": GP_Standard_D4ds_v5, pooler on, 2/2/2, sized for Service Bus Premium. A profile never changes the topology, never raises a maximum replica count, and never chooses a Service Bus tier: enterprise with enable_service_bus = true needs servicebus_sku set, because moving an existing namespace to or from Premium replaces it. Each sized input set explicitly wins over the profile, and the profile's Postgres values do not apply with external_database_url. Null (default) changes nothing: every input keeps its earlier default. No profile turns on zone-redundant HA: that is postgres_zone_redundant_ha alone, off by default. Changing the Postgres SKU updates the server in place but restarts it, so plan the change in a maintenance window; the pooler needs an api image that carries MAS-1615. See docs/scaling.md."

  # coalesce() keeps the check total for null; the explicit != "" refuses an empty string, which
  # an unset TF_VAR_ or a rendered template produces, rather than reading it as unset.
  validation {
    condition     = var.capacity_profile != "" && contains(["small", "standard", "enterprise"], coalesce(var.capacity_profile, "small"))
    error_message = "capacity_profile must be \"small\", \"standard\" or \"enterprise\", or null (unset) to keep each input's own default."
  }

  validation {
    condition     = var.mode != "production" || var.capacity_profile != "small"
    error_message = "capacity_profile = \"small\" is for evaluation only, and mode = \"production\" refuses it whatever the other inputs say: it sizes a burstable Postgres server, which production refuses. Set \"standard\" or \"enterprise\", or leave capacity_profile unset and size each input yourself."
  }
}

variable "postgres_sku_name" {
  type        = string
  default     = null
  description = "Postgres Flexible Server SKU. Unset (null), capacity_profile decides (B_Standard_B1ms for small, GP_Standard_D2ds_v5 for standard, GP_Standard_D4ds_v5 for enterprise), and with no profile it is B_Standard_B1ms, the earlier default (burstable, demo/small-install sized). Burstable SKUs do not support zone-redundant HA; mode=production refuses them on the provisioned starter server."

  # Refuse the dev-grade burstable default in production (ADR 0066): burstable SKUs run on
  # CPU credits and cannot carry zone-redundant HA — unfit for a production data plane. Only
  # bites when the module actually provisions the starter server (BYO-DB ignores this input).
  # Judged on the resolved SKU (main.tf), so the unset default cannot slip past it.
  validation {
    condition     = var.mode != "production" || var.external_database_url != null || !can(regex("^B_", var.postgres_sku_name != null ? var.postgres_sku_name : local.capacity_postgres.postgres_sku_name))
    error_message = "mode=production refuses a burstable Postgres SKU (B_*) on the provisioned starter server — set postgres_sku_name to a General Purpose (GP_*) or Memory Optimized (MO_*) SKU, e.g. \"GP_Standard_D2ds_v5\", or bring your own database via external_database_url."
  }
}

variable "postgres_server_parameters" {
  type        = map(string)
  default     = {}
  description = "Postgres server parameters to set on the starter Flexible Server, as name => value (for example { max_connections = \"400\" }). Applied beside the three log parameters the module sets itself. Refused: log_error_verbosity, log_parameter_max_length_on_error and log_parameter_max_length (they limit the values the server writes to its error log), and any entry at all when external_database_url is set (the server is then not the module's). A static parameter, max_connections among them, takes effect only after a server restart; the azurerm provider restarts the server on apply unless the root configuration turns restart_server_on_configuration_value_change off. When max_connections is set here, the connections alert measures against it (alert_postgres_max_connections still wins)."

  # The keys the module owns: keep this list equal to the keys of local.postgres_log_parameters
  # in main.tf. They are one part of the ADR 0080 log redaction, which must not be weakened from
  # here; the other is the workspace transformation rule in diagnostics.tf.
  validation {
    condition     = length(setintersection([for k in keys(var.postgres_server_parameters) : lower(k)], ["log_error_verbosity", "log_parameter_max_length_on_error", "log_parameter_max_length"])) == 0
    error_message = "postgres_server_parameters may not set ${join(", ", sort(tolist(setintersection([for k in keys(var.postgres_server_parameters) : lower(k)], ["log_error_verbosity", "log_parameter_max_length_on_error", "log_parameter_max_length"]))))} (in any letter case): the module sets these itself, to limit the values the server writes to its error log (ADR 0080)."
  }

  # Postgres parameter names are case-insensitive; the guards above and the alert's lookup of
  # max_connections match the lowercase spelling, so only that spelling is accepted.
  validation {
    condition     = alltrue([for k in keys(var.postgres_server_parameters) : k == lower(k)])
    error_message = "postgres_server_parameters keys must be lowercase. Postgres parameter names are case-insensitive, and the module accepts only the lowercase spelling so that its own guards and the connections alert lookup cannot be bypassed by a different letter case (write TimeZone as timezone)."
  }

  validation {
    condition     = var.external_database_url == null || length(var.postgres_server_parameters) == 0
    error_message = "postgres_server_parameters must be empty when external_database_url is set: the module provisions no Postgres server then, and sets no parameter on one it does not own."
  }

  validation {
    condition     = can(regex("^[1-9][0-9]*$", lookup(var.postgres_server_parameters, "max_connections", "1")))
    error_message = "postgres_server_parameters[\"max_connections\"] must be a whole number of at least 1, for example \"400\"."
  }
}

variable "postgres_pgbouncer" {
  type        = bool
  default     = null
  description = "Turn on the Flexible Server's built-in PgBouncer in transaction mode (ADR 0003). Unset (null), capacity_profile decides (on for standard and enterprise, off for small), and with no profile, or with external_database_url, it is off, the earlier default. The module sets pgbouncer.enabled = true, pgbouncer.pool_mode = TRANSACTION and pgbouncer.max_prepared_statements = 100 (above 0, so prepared statements survive transaction pooling), opens port 6432 on the endpoints subnet, points MASTERLY_DATABASE_URL at the pooler on 6432, sets MASTERLY_DATABASE_POOLER = transaction, and gives ca-api and ca-workers MASTERLY_DATABASE_DIRECT_URL (the same server, role and database on 5432, as a secret) for work a transaction pooler cannot carry. Needs an api image that carries MAS-1615 (masterly-application-backend PR #488): without one the api cannot use the pooler. Refused on a burstable (B_*) postgres_sku_name, where Azure does not offer built-in PgBouncer, with external_database_url (the database is not the module's), and when postgres_server_parameters sets a pgbouncer.* key (the module owns them). Unset with no capacity_profile changes nothing."

  # Each check judges the resolved pooler and SKU (main.tf), so a profile that turns the pooler
  # on is held to the same rules as postgres_pgbouncer = true.
  validation {
    condition     = !coalesce(var.postgres_pgbouncer, local.capacity_postgres.postgres_pgbouncer) || !can(regex("^B_", local.postgres_sku_name))
    error_message = "The built-in PgBouncer (postgres_pgbouncer = true, or capacity_profile \"standard\" or \"enterprise\" with postgres_pgbouncer unset) is refused on a burstable (B_*) postgres_sku_name: Azure does not offer the built-in PgBouncer on burstable SKUs. Set postgres_sku_name to a General Purpose (GP_*) or Memory Optimized (MO_*) SKU, or set postgres_pgbouncer = false."
  }

  validation {
    condition     = !coalesce(var.postgres_pgbouncer, local.capacity_postgres.postgres_pgbouncer) || var.external_database_url == null
    error_message = "postgres_pgbouncer = true is refused with external_database_url: the module provisions no Postgres server then, so there is no built-in PgBouncer to turn on. Run your own pooler in front of your database."
  }

  # Keep this list equal to the keys of local.postgres_pgbouncer_parameters in main.tf.
  validation {
    condition     = !coalesce(var.postgres_pgbouncer, local.capacity_postgres.postgres_pgbouncer) || length(setintersection([for k in keys(var.postgres_server_parameters) : lower(k)], ["pgbouncer.enabled", "pgbouncer.pool_mode", "pgbouncer.max_prepared_statements"])) == 0
    error_message = "The built-in PgBouncer (postgres_pgbouncer = true, or capacity_profile \"standard\" or \"enterprise\" with postgres_pgbouncer unset) is refused when postgres_server_parameters sets pgbouncer.enabled, pgbouncer.pool_mode or pgbouncer.max_prepared_statements: the module owns these keys when the pooler is on. Remove them from postgres_server_parameters, or set postgres_pgbouncer = false."
  }
}

variable "postgres_storage_mb" {
  type        = number
  default     = 32768
  description = "Postgres storage in MB. Storage can only grow: Azure cannot shrink a disk. Once autogrow (postgres_auto_grow) or an earlier increase has made the server's disk larger than this value, the module plans the server's real size, never this smaller number; raise it above the real size to grow the disk."
}

variable "postgres_auto_grow" {
  type        = bool
  default     = null
  description = "Storage autogrow for the provisioned Postgres server: Azure grows the disk before it fills, so a full disk does not make the server read-only. Unset (null), mode=production turns it on and evaluation installs leave it off; unset therefore turns autogrow on, in place, for an existing production install on upgrade. Set true or false to decide yourself. Grown storage cannot be shrunk, and it raises cost for good."
}

variable "postgres_storage_tier" {
  type        = string
  default     = null
  description = "Storage performance tier of the provisioned Postgres server (P4 to P80), which sets its IOPS and throughput. Null (default) keeps Azure's default tier for the storage size. Azure accepts only tiers at or above that default, so the tier must suit postgres_storage_mb; the module checks the name, not the fit. With autogrow on, Azure can grow the disk past postgres_storage_mb and the minimum tier for the larger size can rise above a pinned tier, so raise the tier when that happens."

  validation {
    condition     = var.postgres_storage_tier == null || contains(["P4", "P6", "P10", "P15", "P20", "P30", "P40", "P50", "P60", "P70", "P80"], coalesce(var.postgres_storage_tier, "none"))
    error_message = "postgres_storage_tier must be one of P4, P6, P10, P15, P20, P30, P40, P50, P60, P70, P80, or null for Azure's default."
  }
}

variable "postgres_version" {
  type        = string
  default     = null
  description = "PostgreSQL major version of the starter server, as a string (\"18\"). Unset (the default): a new server is created on 18, and an existing server keeps the major version it runs now, so a module upgrade never upgrades a running server. Set a higher version than the server runs to upgrade it in place: the upgrade cannot be undone and the server is stopped while it runs, so follow \"Upgrading the PostgreSQL major version\" in the module's docs/data-plane.md first. A lower version than the server runs is refused at plan, because the provider would replace the server and destroy every Environment database on it; the way back from an upgrade is a point-in-time restore to a new server. Has no effect with external_database_url (BYO-DB)."

  validation {
    condition     = var.postgres_version == null || contains(["11", "12", "13", "14", "15", "16", "17", "18"], coalesce(var.postgres_version, "none"))
    error_message = "postgres_version must be a PostgreSQL major version the azurerm provider accepts for a flexible server, \"11\" to \"18\", as a string, or null (18 for a new server; an existing server keeps the version it runs)."
  }
}

variable "postgres_backup_retention_days" {
  type        = number
  default     = 7
  description = "Backup retention of the provisioned Postgres server (7-35 days)."

  validation {
    condition     = var.postgres_backup_retention_days >= 7 && var.postgres_backup_retention_days <= 35
    error_message = "postgres_backup_retention_days must be between 7 and 35."
  }

  # Production floor (ADR 0066): the 7-day dev default is too short for a production data
  # plane. Only bites on the provisioned starter server (BYO-DB owns its own retention).
  validation {
    condition     = var.mode != "production" || var.external_database_url != null || var.postgres_backup_retention_days >= 14
    error_message = "mode=production requires postgres_backup_retention_days >= 14 on the provisioned starter server (the 7-day default is dev-grade)."
  }
}

variable "postgres_geo_redundant_backup" {
  type        = bool
  default     = null
  description = "Geo-redundant backups for the provisioned Postgres server, which copy its backups to the Azure region paired with var.location. Unset (null), mode=production turns it on in regions where the module knows Azure supports it (Sweden Central today) and leaves it off elsewhere; evaluation installs leave it off. Set true or false to decide yourself. Before setting true, check that the paired region is inside the install's data-residency boundary. Azure accepts this setting only when the server is created, so the module applies it at creation only: changing it later does not change, or replace, an existing server. See the README, \"Where this module departs from Azure's recommended baseline\"."
}

variable "postgres_zone_redundant_ha" {
  type        = bool
  default     = false
  nullable    = false
  description = "Zone-redundant high availability for the provisioned Postgres server: a synchronous standby in another availability zone of the same region, which Azure fails over to with no data loss. False (the default) on every capacity_profile and in every mode, including production (ADR 0120, 2026-11-20 amendment): without it, a zone failure is recovered by a point-in-time restore, which Azure documents as up to 5 minutes of data loss and minutes to hours of downtime depending on the data's size. By default the install's Container Apps environments are not zone-redundant (environment_zone_redundant), so the standby protects the data more than it protects uptime; an install that must survive a zone failure turns on both. Turn it on for near-zero data loss, which the enterprise profile's recovery objectives assume (the plan warns when mode=production runs capacity_profile \"enterprise\" without it). It doubles the server's compute, needs a General Purpose or Memory Optimized postgres_sku_name (refused at plan on a burstable B_* SKU), and needs a region with availability zones. Turning it on or off updates the server in place but restarts it. Ignored with external_database_url, whose availability is yours."

  # Azure refuses zone-redundant HA on a burstable SKU at apply; refuse it at plan, judged on the
  # resolved SKU, which capacity_profile may have chosen. Production is left to the burstable-SKU
  # guard on postgres_sku_name, which already refuses any B_* SKU there.
  validation {
    condition     = var.mode == "production" || var.external_database_url != null || !var.postgres_zone_redundant_ha || !can(regex("^B_", local.postgres_sku_name))
    error_message = "postgres_zone_redundant_ha = true is refused on a burstable (B_*) postgres_sku_name: Azure does not offer HA on burstable SKUs. Set postgres_sku_name to a General Purpose (GP_*) or Memory Optimized (MO_*) SKU (or capacity_profile \"standard\" or \"enterprise\"), or leave postgres_zone_redundant_ha false."
  }
}

variable "postgres_private_dns_zone_id" {
  type        = string
  default     = null
  description = "Resource ID of an existing privatelink.postgres.database.azure.com private DNS zone (hub-and-spoke landing zones that centralize private DNS and deny zone creation in spokes). When set, the module creates no zone and no VNet link — linking this VNet to the central zone (or DINE policy) is the platform team's side. Null (default) creates a per-install zone + link."
}

variable "api_max_replicas" {
  type        = number
  default     = 1
  description = "Maximum api replicas. > 1 requires enable_redis: sessions must live in the redis registry to hold across replicas (ADR 0066), and so must the api's DPoP replay cache, which the api keeps in the same Redis on either redis_offering; the in-memory cache is allowed on one api replica only. The replay cache arrives with the first api release after v0.137.0. mode=production requires >= 2 (no single-replica production api). A capacity_profile does not raise it: with the floor of 2 that standard and enterprise set, set it to at least 2."

  validation {
    condition     = var.api_max_replicas == 1 || var.enable_redis
    error_message = "api_max_replicas > 1 requires enable_redis — the in-memory session registry cannot span replicas (ADR 0066)."
  }

  validation {
    condition     = var.api_max_replicas >= 1
    error_message = "api_max_replicas must be at least 1."
  }

  # No single-replica production api (ADR 0066): a lone replica is a single point of failure
  # and takes downtime on every revision roll. production already mandates enable_redis, so
  # scaling out is representable.
  validation {
    condition     = var.mode != "production" || var.api_max_replicas >= 2
    error_message = "mode=production requires api_max_replicas >= 2 (a single api replica is a single point of failure and takes downtime on every deploy); enable_redis is already required in production, so the multi-replica session registry is available."
  }
}

variable "api_min_replicas" {
  type        = number
  default     = null
  description = "Minimum api replicas. Unset (null), capacity_profile decides (2 for standard and enterprise, 1 for small), and with no profile it is 1, the earlier default. 0 enables scale-to-zero (ACA's default HTTP scale rule wakes the app on the next request) — a cost posture for idle installs. Costs of 0 without enable_redis: the in-memory session registry is dropped when the last replica stops (users re-login), and the in-process worker loop only polls while a replica is up, so async jobs stall until the next HTTP request."

  # Each check judges the resolved value (main.tf): the one set here, else the profile's.
  validation {
    condition     = coalesce(var.api_min_replicas, local.capacity.api_min_replicas) >= 0
    error_message = "api_min_replicas must be at least 0."
  }

  validation {
    condition     = coalesce(var.api_min_replicas, local.capacity.api_min_replicas) <= var.api_max_replicas
    error_message = "api_min_replicas (${coalesce(var.api_min_replicas, local.capacity.api_min_replicas)}, which capacity_profile sets when api_min_replicas is unset) must not exceed api_max_replicas. A capacity profile does not raise api_max_replicas: set it to at least ${coalesce(var.api_min_replicas, local.capacity.api_min_replicas)}, which above 1 needs enable_redis."
  }

  # No cold starts in production: a scaled-to-zero api takes seconds of wake latency on the
  # first request, and production already requires api_max_replicas >= 2.
  validation {
    condition     = var.mode != "production" || coalesce(var.api_min_replicas, local.capacity.api_min_replicas) >= 1
    error_message = "mode=production requires api_min_replicas >= 1 — scale-to-zero adds cold-start latency on the first request after idle."
  }
}

variable "frontend_min_replicas" {
  type        = number
  default     = null
  description = "Minimum frontend replicas. Unset (null), capacity_profile decides (2 for enterprise, 1 otherwise), and with no profile it is 1, the earlier default. 0 enables scale-to-zero (wakes on the next request) — a cost posture for idle installs. The frontend is stateless beyond its BFF session cookie handling, so the only cost of 0 is cold-start latency."

  # Each check judges the resolved value (main.tf): the one set here, else the profile's.
  validation {
    condition     = coalesce(var.frontend_min_replicas, local.capacity.frontend_min_replicas) >= 0
    error_message = "frontend_min_replicas must be at least 0."
  }

  validation {
    condition     = var.mode != "production" || coalesce(var.frontend_min_replicas, local.capacity.frontend_min_replicas) >= 1
    error_message = "mode=production requires frontend_min_replicas >= 1 — scale-to-zero adds cold-start latency on the first request after idle."
  }
}

variable "frontend_max_replicas" {
  type        = number
  default     = 3
  description = "Maximum frontend replicas. Container Apps adds replicas on HTTP load up to this number. The default of 3 is what every install had before this input existed, so an install that does not set it plans no change. Must be at least 1 and at least frontend_min_replicas (or the minimum capacity_profile sets); a profile does not raise it."

  validation {
    condition     = var.frontend_max_replicas >= 1
    error_message = "frontend_max_replicas must be at least 1."
  }

  validation {
    condition     = local.frontend_min_replicas <= var.frontend_max_replicas
    error_message = "frontend_min_replicas (${local.frontend_min_replicas}, which capacity_profile sets when frontend_min_replicas is unset) must not exceed frontend_max_replicas. A capacity profile does not raise frontend_max_replicas: set it to at least ${local.frontend_min_replicas}."
  }
}

# Per-app CPU and memory, keyed by the app's name rather than one flat input per app, so that
# a later input that runs more than one workers app can size each of them in this same map
# under its own name without renaming anything here.
variable "app_resources" {
  type = map(object({
    cpu    = optional(number)
    memory = optional(string)
  }))
  default     = {}
  description = <<-EOT
    CPU (vCPU) and memory per replica, by app: keys "api", "frontend" and "workers". An app that
    is not listed, and an attribute that is not set, keeps the size every app had before this
    input existed: 0.5 vCPU and 1Gi. Container Apps accepts CPU and memory only in the ratio
    1 vCPU : 2 GiB, from 0.25 vCPU / 0.5Gi to 2 vCPU / 4Gi in steps of 0.25 vCPU, so either
    attribute alone is enough and the other follows from it; set both and they must agree. For
    example, { api = { cpu = 1 } } runs the api at 1 vCPU / 2Gi, which is what the production
    example sets. Changing an app's size rolls that app to a new revision on the next apply.
  EOT

  validation {
    condition     = alltrue([for k in keys(var.app_resources) : contains(["api", "frontend", "workers"], k)])
    error_message = "app_resources keys must be \"api\", \"frontend\" or \"workers\"."
  }

  validation {
    condition = alltrue([
      for r in values(var.app_resources) : r.memory == null ? true : can(regex("^[0-9]+(\\.[0-9]+)?Gi$", r.memory))
    ])
    error_message = "app_resources memory must be a number of Gi, e.g. \"1Gi\" or \"1.5Gi\"."
  }

  # The combinations Container Apps accepts on the Consumption profile: 0.25 to 2 vCPU in
  # steps of 0.25, each with twice as many GiB. Refused here because Azure refuses any other
  # pair at apply, after the rest of the plan has already started to land.
  validation {
    condition = alltrue([
      # try(): Terraform 1.10 does not short-circuit || and &&, so a null memory must not
      # reach trimsuffix. A malformed memory is the format validation's to report.
      for r in values(var.app_resources) : (
        r.cpu == null ? true : contains([0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], r.cpu)
        ) && (
        try(contains([0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4], tonumber(trimsuffix(r.memory, "Gi"))), true)
      )
    ])
    error_message = "app_resources cpu must be one of 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75 or 2, and memory one of 0.5Gi to 4Gi in steps of 0.5Gi."
  }

  validation {
    condition = alltrue([
      for r in values(var.app_resources) :
      try(tonumber(trimsuffix(r.memory, "Gi")) == r.cpu * 2, true)
    ])
    error_message = "app_resources memory must be twice the cpu, in Gi: Container Apps accepts only the ratio 1 vCPU : 2 GiB (for example cpu = 1 with memory = \"2Gi\")."
  }
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags applied to every resource (merge the required governance tags here: cost-center, data-residency, deployment-model, owner, lifecycle)."
}

variable "aca_subnet_id" {
  type        = string
  default     = null
  description = "On an injected network (hub-and-spoke / landing zone), the id of the runtime subnet that aca-<name_prefix>, the runtime Container Apps environment, runs in: delegated to Microsoft.App/environments, and /23 or larger, the size aca-<name_prefix> is created on. Needed only while that environment exists: with retire_runtime_environment = true the install has no runtime environment, and private_endpoints_subnet_id with front_subnet_id, app_subnet_id and workers_subnet_id is the whole injected network, so a new install retired from its first apply leaves this unset. With an injected network the module creates no VNet, no subnets, and needs no network permissions outside this resource group — the platform team keeps ownership of the spoke. The plan refuses this without private_endpoints_subnet_id, and refuses private_endpoints_subnet_id without this while retire_runtime_environment is false. On a retired install it may stay set, and the module creates nothing on it; without it the module reads the install's virtual network from front_subnet_id instead. Leave it and private_endpoints_subnet_id unset and the module builds its own VNet from vnet_address_space."
}

variable "private_endpoints_subnet_id" {
  type        = string
  default     = null
  description = "Subnet for the Postgres, Key Vault, Redis and registry (registry_private_endpoint) private endpoints when joining an existing network. Setting it is what joins an existing network: required with aca_subnet_id, and on a retired install (retire_runtime_environment = true) set with front_subnet_id, app_subnet_id and workers_subnet_id alone. Leave its private endpoint network policies enabled if the network security group rules on it are to apply to the endpoints (docs/networking.md). Must not be a delegated subnet (the runtime or an environment subnet): a delegated subnet cannot hold private endpoints. A /28 holds every private endpoint the module creates."
}

variable "api_ingress_external" {
  type        = bool
  default     = false
  description = "Legacy request to publish ca-api beyond the Container App Environment; false by default. True is refused without edge in every mode: configure edge and use edge_url for clients outside the environment. With edge configured, true is ignored with a warning: ca-api stays internal in the aca environment, api_url is null, and the frontend's BFF and ca-edge call it internally. Remove this input or leave it false. With api_environment = \"app\", ca-api keeps its VNet-only HTTPS ingress and true is refused."
}

# Where ca-frontend, ca-edge and ca-api run (ADR 0120 §4-§5). The three move together or not at all. The callers reach the api by its short app name inside
# aca-<prefix>, and across environments over verified HTTPS to its name in the app environment;
# snet-app admits 443 only from snet-front (network.tf), so the front and app environments are
# the only other placement the network allows.

variable "frontend_environment" {
  type        = string
  default     = "aca"
  nullable    = false
  description = "The Container Apps environment ca-frontend runs in. \"aca\" (the default) is aca-<name_prefix>, as before; or \"front\", aca-<name_prefix>-front, together with edge_environment = \"front\" and api_environment = \"app\". Moving it REPLACES ca-frontend, with a wait of 180 seconds between deleting the old app and creating the new one so that Azure finishes the delete: its FQDN and frontend_url change, and with frontend_custom_domain set its certificate and custom domain are created again on the front environment, whose custom_domain_verification_id the asuid TXT record must then carry. On the front environment ca-frontend reads its vault secrets through the Key Vault private endpoint, which the module's private-endpoint NSG admits from the front subnet on 443 only; on an injected network the hub must admit it. Refused with egress_firewall, which forces egress on snet-aca only, and with registry_private_endpoint: ca-frontend pulls its image from the front subnet, which the private-endpoint NSG does not admit to the registry's endpoint."

  validation {
    condition     = contains(["aca", "front"], var.frontend_environment)
    error_message = "frontend_environment must be \"aca\" (aca-<name_prefix>) or \"front\" (aca-<name_prefix>-front): the frontend faces the callers, so it runs in no other environment."
  }

  # ADR 0120 §5 and its 2026-11-16 amendment open only the Key Vault endpoint to the front subnet.
  # The registry's endpoint has several addresses (the login server and a data endpoint per
  # geo-replica), so ca-frontend's image pull from the front subnet would be dropped.
  validation {
    condition     = var.frontend_environment != "front" || !var.registry_private_endpoint
    error_message = "frontend_environment = \"front\" cannot be combined with registry_private_endpoint = true: ca-frontend pulls its image from the front subnet, and the front subnet may reach only the Key Vault private endpoint, not the registry's, so the pull would fail and the new ca-frontend would never start. Keep frontend_environment = \"aca\", or leave registry_private_endpoint off."
  }
}

variable "edge_environment" {
  type        = string
  default     = "aca"
  nullable    = false
  description = "The Container Apps environment ca-edge runs in, with edge set. \"aca\" (the default) is aca-<name_prefix>, as before; or \"front\", aca-<name_prefix>-front, together with frontend_environment = \"front\" and api_environment = \"app\". Moving it REPLACES ca-edge, with a wait of 180 seconds between deleting the old app and creating the new one so that Azure finishes the delete, so its FQDN changes, and with edge_custom_domain set its certificate and custom domain are created again on the front environment. On the front environment the edge forwards to ca-api over HTTPS, verifying the api's certificate and hostname. Refused with egress_firewall."

  validation {
    condition     = contains(["aca", "front"], var.edge_environment)
    error_message = "edge_environment must be \"aca\" (aca-<name_prefix>) or \"front\" (aca-<name_prefix>-front): the edge faces the callers, so it runs in no other environment."
  }
}

variable "api_environment" {
  type        = string
  default     = "aca"
  nullable    = false
  description = "The Container Apps environment ca-api runs in. \"aca\" (the default) is aca-<name_prefix>, as before, where ca-frontend calls http://ca-api; or \"app\", aca-<name_prefix>-app, together with frontend_environment and edge_environment = \"front\". In the app environment, which is always internal, ca-api has VNet-only ingress (external on an internal environment) with plain HTTP refused, and ca-frontend and ca-edge call https://ca-api.<app environment default domain>, verifying its certificate. That name resolves through the app environment's private DNS zone; with environment_private_dns_enabled = false your hub must create it (the container_app_environments output). Moving it REPLACES ca-api, with a wait of 180 seconds between deleting the old app and creating the new one so that Azure finishes the delete, so its FQDN changes. Refused with api_ingress_external = true, and with egress_firewall."

  validation {
    condition     = contains(["aca", "app"], var.api_environment)
    error_message = "api_environment must be \"aca\" (aca-<name_prefix>) or \"app\" (aca-<name_prefix>-app)."
  }

  # The callers reach the api by its short app name only inside one environment, and snet-app
  # admits 443 only from snet-front: any other mix leaves a caller with no path to the api.
  validation {
    condition = (
      (var.frontend_environment == "aca" && var.edge_environment == "aca" && var.api_environment == "aca") ||
      (var.frontend_environment == "front" && var.edge_environment == "front" && var.api_environment == "app")
    )
    error_message = "frontend_environment, edge_environment and api_environment move together: leave all three \"aca\", or set frontend_environment = \"front\", edge_environment = \"front\" and api_environment = \"app\". ca-frontend and ca-edge reach ca-api by its app name inside aca-<name_prefix>, and over HTTPS from the front environment, the only subnet the app environment admits; any other mix leaves a caller with no path to the api."
  }

  # In the internal app environment `external` already means the VNet only. A public api there
  # would need a public environment, which the app environment never is.
  validation {
    condition     = var.api_environment != "app" || !var.api_ingress_external
    error_message = "api_ingress_external = true cannot be combined with api_environment = \"app\": the app environment is internal, so the api there is reachable from the VNet only, and ca-frontend and ca-edge are its callers. Leave api_ingress_external false, or keep api_environment = \"aca\"."
  }
}

variable "public_api_url" {
  type        = string
  default     = null
  description = "The api's public base URL, as an absolute https:// URL with no query string, fragment or credentials — edge_url or your own domain in front of ca-edge (\"https://api.example.com\"); a path prefix is allowed and trailing slashes are dropped. It is the address something OUTSIDE the install calls the api on: the frontend shows it in the catalog's Consume card, and the backend uses it to build the callback URL it hands an external pipeline step. Set as MASTERLY_PUBLIC_API_URL on ca-api, ca-workers and ca-frontend. The value is only usable when three things hold, and this module does not check them for you: edge provides the entry point (edge_url); edge_ingress_allowed_cidrs (falling back to ingress_allowed_cidrs) admits whoever calls the api — for an external pipeline step, the outbound addresses of the service that runs your code; and on an internal environment (aca_internal_load_balancer) \"external\" means reachable from the VNet, not from the internet, so the caller must be on the VNet or a network peered with it. Null (the default) sets nothing on any app, exactly as before this input existed."

  validation {
    condition     = var.public_api_url == null || can(regex("^https://[^/?#@[:space:]]+(/[^?#[:space:]]*)?$", var.public_api_url))
    error_message = "public_api_url must be an absolute https:// URL with no query string, fragment or credentials — for example \"https://api.example.com\" or \"https://ca-api.<environment default domain>\"."
  }
}

variable "front_door_id" {
  type        = string
  default     = null
  description = "The id of the Azure Front Door profile in front of ca-frontend: its resource_guid, which Front Door stamps on every request it relays as X-Azure-FDID and overwrites whatever a client sent (`az afd profile show -g <group> --profile-name <name> --query frontDoorId -o tsv`). Set, ca-frontend refuses with 403 FRONT_DOOR_REQUIRED every request that does not carry exactly this id, except the health probes' /api/healthz and /api/readyz. This is what makes an allowlist of Front Door's addresses mean YOUR Front Door: those addresses are shared by every profile in Azure. Set it only once every request reaches ca-frontend through that profile, or the app refuses its users. /.auth/* is answered by Container Apps' built-in authentication before the container, so it is not covered. Needs a frontend image that reads MASTERLY_FRONT_DOOR_ID (masterly-application-frontend, MAS-5188); an older image ignores it. It does not lock ca-edge: set edge.front_door_only = true as well when ca-edge is behind the same profile. Null (the default) sets nothing, exactly as before this input existed. See docs/networking.md, \"Behind a reverse proxy\"."

  validation {
    condition     = var.front_door_id == null || can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.front_door_id))
    error_message = "front_door_id must be a Front Door profile's id, a GUID such as 6c1a9f0e-2b4d-4e8a-9f3c-0d7e5b1a2c3f, or null."
  }
}

variable "frontend_ingress_external" {
  type        = bool
  default     = true
  description = "Whether the frontend has ingress beyond the Container App Environment itself. Leave TRUE in every topology a person signs into, including the VPN-only one: on an internal environment `external` means \"reachable from the VNet\", not \"reachable from the internet\". What makes an install private is aca_internal_load_balancer, not this. Set false only to hide the frontend from everything except other apps in the environment."
}

variable "aca_internal_load_balancer" {
  type        = bool
  default     = false
  description = "Give the Container App Environment an internal load balancer, so it has no public endpoint and its apps answer only inside the VNet — reached over VPN or ExpressRoute. THIS is the switch that makes an install private; frontend_ingress_external stays true. The environment's default domain must be resolvable privately (a private DNS zone for it, linked to the VNet); Azure does not do that for you. The same switch decides the front environment (aca-<name_prefix>-front, ADR 0120): internal when true, public when false. The app and workers environments are internal whatever it says, and environment_private_dns_enabled creates the private DNS of each new environment that is internal."
}

variable "private_dns_zone_links" {
  type = object({
    virtual_network_ids = list(string)
    zones               = optional(list(string))
  })
  default     = null
  description = "Link the private DNS zones the module creates to more virtual networks than the install's own, such as a hub VNet whose DNS resolver or firewall resolves names for the spoke. virtual_network_ids: the resource ids of those VNets. zones: which of the module's zones to link, by their key in the private_dns_zones output (environment-front, environment-app, environment-workers, environment-core, environment-outbound, environment-extension, postgres, key_vault, redis, registry, servicebus); null links every zone the install has. A key the install has no zone for links nothing. Each link has auto-registration off and is named pdzl-<name_prefix>-<zone key>-<8 hex characters of the VNet id>, in the zone's resource group. The principal that applies needs Microsoft.Network/virtualNetworks/join/action on each VNet (Network Contributor there, for instance). Azure refuses to link one VNet to two zones of the same name, so leave out of zones any privatelink zone your hub already links under that name (privatelink.vaultcore.azure.net, for one); the environment zones are named after each environment's own default domain and never collide. Null (the default) creates no link beyond the install's own VNet, as before."

  validation {
    condition = var.private_dns_zone_links == null ? true : alltrue([
      for id in var.private_dns_zone_links.virtual_network_ids :
      can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+$", id))
    ])
    error_message = "Each private_dns_zone_links.virtual_network_ids entry must be a virtual network resource id: /subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.Network/virtualNetworks/<name>."
  }

  validation {
    condition = var.private_dns_zone_links == null ? true : (
      length(distinct([for id in var.private_dns_zone_links.virtual_network_ids : lower(id)])) == length(var.private_dns_zone_links.virtual_network_ids)
    )
    error_message = "private_dns_zone_links.virtual_network_ids names the same virtual network twice; Azure allows one link per zone and VNet."
  }

  validation {
    condition = var.private_dns_zone_links == null ? true : alltrue([
      for z in coalesce(var.private_dns_zone_links.zones, []) : contains([
        "environment-front", "environment-app", "environment-workers", "environment-core",
        "environment-outbound", "environment-extension", "postgres", "key_vault", "redis",
        "registry", "servicebus",
      ], z)
    ])
    error_message = "private_dns_zone_links.zones may name only environment-front, environment-app, environment-workers, environment-core, environment-outbound, environment-extension, postgres, key_vault, redis, registry and servicebus (the keys of the private_dns_zones output)."
  }
}

variable "vnet_address_space" {
  type        = list(string)
  default     = ["10.20.0.0/16"]
  description = "Address space of the install's VNet. With a first prefix of /21 or larger, the runtime subnet (/23, the size the aca-<name_prefix> environment was created on; not created with retire_runtime_environment = true), the private-endpoint subnet (/24) and the front, app and workers environment subnets (a /24 each) are carved from it unless explicit subnet prefixes are set (aca_subnet_prefix, private_endpoints_subnet_prefix, front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix). With retire_runtime_environment = true there is no runtime subnet, and a first prefix of /22 to /24 is carved in quarters: front, app and workers in the first three, the private endpoints in the fourth unless private_endpoints_subnet_prefix places them elsewhere, for example in a /28 that is the VNet's second prefix (a /24 gives three /26 environment subnets; docs/networking.md, \"A /24 and a /28\"). A smaller first prefix needs explicit prefixes."

  # Deriving the subnets needs room to carve a /23 plus a /24 at the layout the module
  # uses; a first prefix smaller than /21 must bring explicit subnet prefixes instead. Without the
  # runtime subnet (retire_runtime_environment) a /22 to /24 is carved in quarters (main.tf), and a
  # smaller one needs the private-endpoint and the three environment prefixes.
  validation {
    condition = (
      (var.aca_subnet_prefix != null && var.private_endpoints_subnet_prefix != null) ||
      tonumber(split("/", var.vnet_address_space[0])[1]) <= 21 ||
      (var.retire_runtime_environment && (
        tonumber(split("/", var.vnet_address_space[0])[1]) <= 24 ||
        (var.private_endpoints_subnet_prefix != null && var.front_subnet_prefix != null)
      ))
    )
    error_message = "Subnets are derived from the first VNet prefix only when it is /21 or larger, or, with retire_runtime_environment = true and so no runtime subnet, /24 or larger. For a smaller address space (enterprise IPAM allocations), set aca_subnet_prefix (a /23 or larger, for aca-<name_prefix>) and private_endpoints_subnet_prefix explicitly; with retire_runtime_environment = true, private_endpoints_subnet_prefix with front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix instead."
  }
}

variable "aca_subnet_prefix" {
  type        = string
  default     = null
  description = "Explicit CIDR of the runtime subnet, snet-aca, that aca-<name_prefix> runs in: /23 or larger, the size that environment is created on, and inside vnet_address_space. Null (default) derives the first /23 of the first VNet prefix. Ignored with retire_runtime_environment = true: the install then has no runtime subnet, and the module creates none."
}

variable "private_endpoints_subnet_prefix" {
  type        = string
  default     = null
  description = "Explicit CIDR of the private-endpoints subnet, inside vnet_address_space and clear of every other subnet; a /28 holds every private endpoint the module creates. Null (default) derives the /24 at index 4 of the first VNet prefix, clear of the runtime /23, or, with retire_runtime_environment = true on a first prefix of /22 to /24, its last quarter."
}

# --- Environment subnets (ADR 0120) -------------------------------------------------------
# Three workload-profiles Container Apps environments, front, app and workers, each in a
# subnet of its own beside the runtime subnet. On a network the module builds they are carved
# from vnet_address_space; on an injected spoke they arrive as subnet ids. The validations
# below refuse a prefix Azure would refuse at apply and a partial set. Whether the prefixes lie
# inside the VNet and clear of every other subnet depends on the runtime and endpoint prefixes
# the module derives, so those two checks are preconditions on the VNet (network.tf).

variable "front_subnet_prefix" {
  type        = string
  default     = null
  description = "Explicit CIDR of the front environment's subnet, /27 or larger, inside vnet_address_space and clear of every other subnet. Set it with app_subnet_prefix and workers_subnet_prefix, or none of them. Null (default) derives a /24 from the first VNet prefix when it is /21 or larger (the /24 at index 5, beside the runtime /23 and the private-endpoint /24), or, with retire_runtime_environment = true on a first prefix of /22 to /24, its first quarter (a /26 of a /24); with a smaller VNet, or explicit runtime and private-endpoint prefixes that already cover that subnet, the module creates no environment subnets. Ignored when the network is injected (private_endpoints_subnet_id): set front_subnet_id instead."

  validation {
    condition = var.front_subnet_prefix == null || try(
      can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+$", var.front_subnet_prefix)) &&
      cidrhost(var.front_subnet_prefix, 0) == split("/", var.front_subnet_prefix)[0] &&
      tonumber(split("/", var.front_subnet_prefix)[1]) <= 27,
      false
    )
    error_message = "front_subnet_prefix must be an IPv4 CIDR of /27 or larger, written as its network address (for example \"10.20.5.0/24\"): a workload-profiles Container Apps environment needs at least a /27."
  }

  # The one check of the three together, here alone: validations that refer to each other in a
  # ring are a dependency cycle Terraform refuses.
  validation {
    condition     = contains([0, 3], length(compact([var.front_subnet_prefix, var.app_subnet_prefix, var.workers_subnet_prefix])))
    error_message = "front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix go together: set all three, or none. Each is the subnet of one Container Apps environment, and an install with some of them has nowhere to run the others."
  }
}

variable "app_subnet_prefix" {
  type        = string
  default     = null
  description = "Explicit CIDR of the app environment's subnet, /27 or larger, inside vnet_address_space and clear of every other subnet. Set it with front_subnet_prefix and workers_subnet_prefix, or none of them. Null (default) derives the /24 at index 6 of the first VNet prefix (or the second quarter, as front_subnet_prefix says), on the same terms as front_subnet_prefix. Its network security group admits HTTPS from the front subnet only, and the private-endpoint subnet admits it on the data-plane ports. Ignored when the network is injected (private_endpoints_subnet_id): set app_subnet_id instead."

  validation {
    condition = var.app_subnet_prefix == null || try(
      can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+$", var.app_subnet_prefix)) &&
      cidrhost(var.app_subnet_prefix, 0) == split("/", var.app_subnet_prefix)[0] &&
      tonumber(split("/", var.app_subnet_prefix)[1]) <= 27,
      false
    )
    error_message = "app_subnet_prefix must be an IPv4 CIDR of /27 or larger, written as its network address (for example \"10.20.6.0/24\"): a workload-profiles Container Apps environment needs at least a /27."
  }
}

variable "workers_subnet_prefix" {
  type        = string
  default     = null
  description = "Explicit CIDR of the workers environment's subnet, /27 or larger, inside vnet_address_space and clear of every other subnet. Set it with front_subnet_prefix and app_subnet_prefix, or none of them. Null (default) derives the /24 at index 7 of the first VNet prefix (or the third quarter, as front_subnet_prefix says), on the same terms as front_subnet_prefix. Its network security group admits only the Container Apps platform's own traffic, and the private-endpoint subnet admits it on the data-plane ports. Ignored when the network is injected (private_endpoints_subnet_id): set workers_subnet_id instead."

  validation {
    condition = var.workers_subnet_prefix == null || try(
      can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+$", var.workers_subnet_prefix)) &&
      cidrhost(var.workers_subnet_prefix, 0) == split("/", var.workers_subnet_prefix)[0] &&
      tonumber(split("/", var.workers_subnet_prefix)[1]) <= 27,
      false
    )
    error_message = "workers_subnet_prefix must be an IPv4 CIDR of /27 or larger, written as its network address (for example \"10.20.7.0/24\"): a workload-profiles Container Apps environment needs at least a /27."
  }
}

variable "front_subnet_id" {
  type        = string
  default     = null
  description = "On an injected network (private_endpoints_subnet_id), the id of the front environment's subnet: /27 or larger, delegated to Microsoft.App/environments, in the same virtual network as aca_subnet_id where that is set. Required, with app_subnet_id and workers_subnet_id, on an injected network without aca_subnet_id (retire_runtime_environment = true), where the module reads the install's virtual network from it. Set it with app_subnet_id and workers_subnet_id, or none of them; the three must be different subnets, and none of them aca_subnet_id or private_endpoints_subnet_id. The module attaches no network security group to it: docs/networking.md gives the inbound rules it should carry."

  # The full shape, because the module reads the install's virtual network from this id on a
  # retired injected network without aca_subnet_id (main.tf, network_anchor_subnet_id): a malformed
  # id there would leave the private DNS links with no network, or report a misleading same-VNet
  # error, instead of naming the input.
  validation {
    condition     = var.front_subnet_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.front_subnet_id))
    error_message = "front_subnet_id must be a subnet's resource ID: /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<name>."
  }
}

variable "app_subnet_id" {
  type        = string
  default     = null
  description = "On an injected network (private_endpoints_subnet_id), the id of the app environment's subnet: /27 or larger, delegated to Microsoft.App/environments, in the same virtual network as aca_subnet_id (or front_subnet_id without it). Set it with front_subnet_id and workers_subnet_id, or none of them. The module attaches no network security group to it: it should admit HTTPS from the front subnet only, and your private-endpoint subnet should admit it on the data-plane ports (docs/networking.md)."

  validation {
    condition     = var.app_subnet_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.app_subnet_id))
    error_message = "app_subnet_id must be a subnet's resource ID: /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<name>."
  }
}

variable "workers_subnet_id" {
  type        = string
  default     = null
  description = "On an injected network (private_endpoints_subnet_id), the id of the workers environment's subnet: /27 or larger, delegated to Microsoft.App/environments, in the same virtual network as aca_subnet_id (or front_subnet_id without it). Set it with front_subnet_id and app_subnet_id, or none of them. The module attaches no network security group to it: it should admit only the Container Apps platform's own traffic, and your private-endpoint subnet should admit it on the data-plane ports (docs/networking.md)."

  validation {
    condition     = var.workers_subnet_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.workers_subnet_id))
    error_message = "workers_subnet_id must be a subnet's resource ID: /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<name>."
  }
}

# --- Add-on environments (ADR 0120 §4) ---------------------------------------------------
# Two add-ons beside the front, app and workers environments, never a named profile.
# split_processing adds the core and outbound environments, extensions an extension environment of
# its own. Each is one more workload-profiles environment on a subnet of its own, created empty:
# which worker pools run where is a later change. They need the three baseline environments, and
# their refusals read the network the module derives, so they are preconditions (main.tf and
# network.tf) rather than validations here.

variable "split_processing" {
  type        = bool
  default     = false
  nullable    = false
  description = "Whether the install gets the core and outbound Container Apps environments (ADR 0120 §4), each on a subnet of its own beside the front, app and workers environments. False (the default) plans no change. True adds snet-core and snet-outbound with their network security groups on a network the module builds, or runs on core_subnet_id and outbound_subnet_id on an injected network, and the environments aca-<name_prefix>-core and aca-<name_prefix>-outbound, both internal. The private-endpoint subnet admits both on the data-plane ports; neither admits any caller. Core is meant for work that needs the database and Service Bus only, outbound for work that calls your targets and model endpoints through your firewall (docs/networking.md). No app or job runs in them yet, and the workers environment stays. They follow environment_zone_redundant. Needs the three baseline environments; on a network the module builds, core_subnet_prefix and outbound_subnet_prefix, or a first VNet prefix of /20 or larger."
}

variable "extensions" {
  type        = bool
  default     = false
  nullable    = false
  description = "Whether the install gets an extension Container Apps environment of its own (ADR 0120 §4 and §7, ADR 0122 §6.2), so extension code never shares an environment with Masterly's. False (the default) plans no change. True adds snet-extension with its network security group on a network the module builds, or runs on extension_subnet_id on an injected network, and the environment aca-<name_prefix>-extension, internal, with no certificate or Masterly identity. No allow rule the module writes names the extension subnet as a source: the private-endpoint subnet never admits it, nor do the app, workers, core and outbound subnets. On a network the module builds, the front and snet-aca NSGs deny it at priority 100 (deny-from-extension-subnet), and the ingress rule that admits VirtualNetwork on an internal install moves from 100 to 105 behind it (docs/networking.md). No app or job runs in it yet. It is never zone-redundant, whatever environment_zone_redundant says. Needs the three baseline environments; on a network the module builds, extension_subnet_prefix, or a first VNet prefix of /20 or larger."
}

variable "core_subnet_prefix" {
  type        = string
  default     = null
  description = "With split_processing, an explicit CIDR of the core environment's subnet, /27 or larger, inside vnet_address_space and clear of every other subnet. Null (default) derives the /24 at index 8 of the first VNet prefix when it is /20 or larger; with a smaller VNet, set it. Refused when split_processing is false. Ignored when the network is injected (private_endpoints_subnet_id): set core_subnet_id instead."

  validation {
    condition = var.core_subnet_prefix == null || try(
      can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+$", var.core_subnet_prefix)) &&
      cidrhost(var.core_subnet_prefix, 0) == split("/", var.core_subnet_prefix)[0] &&
      tonumber(split("/", var.core_subnet_prefix)[1]) <= 27,
      false
    )
    error_message = "core_subnet_prefix must be an IPv4 CIDR of /27 or larger, written as its network address (for example \"10.20.8.0/24\"): a workload-profiles Container Apps environment needs at least a /27."
  }
}

variable "outbound_subnet_prefix" {
  type        = string
  default     = null
  description = "With split_processing, an explicit CIDR of the outbound environment's subnet, /27 or larger, inside vnet_address_space and clear of every other subnet. Null (default) derives the /24 at index 9 of the first VNet prefix when it is /20 or larger; with a smaller VNet, set it. Refused when split_processing is false. Ignored when the network is injected (private_endpoints_subnet_id): set outbound_subnet_id instead."

  validation {
    condition = var.outbound_subnet_prefix == null || try(
      can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+$", var.outbound_subnet_prefix)) &&
      cidrhost(var.outbound_subnet_prefix, 0) == split("/", var.outbound_subnet_prefix)[0] &&
      tonumber(split("/", var.outbound_subnet_prefix)[1]) <= 27,
      false
    )
    error_message = "outbound_subnet_prefix must be an IPv4 CIDR of /27 or larger, written as its network address (for example \"10.20.9.0/24\"): a workload-profiles Container Apps environment needs at least a /27."
  }
}

variable "extension_subnet_prefix" {
  type        = string
  default     = null
  description = "With extensions, an explicit CIDR of the extension environment's subnet, /27 or larger, inside vnet_address_space and clear of every other subnet. Null (default) derives the /24 at index 10 of the first VNet prefix when it is /20 or larger; with a smaller VNet, set it. Refused when extensions is false. Ignored when the network is injected (private_endpoints_subnet_id): set extension_subnet_id instead."

  validation {
    condition = var.extension_subnet_prefix == null || try(
      can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+$", var.extension_subnet_prefix)) &&
      cidrhost(var.extension_subnet_prefix, 0) == split("/", var.extension_subnet_prefix)[0] &&
      tonumber(split("/", var.extension_subnet_prefix)[1]) <= 27,
      false
    )
    error_message = "extension_subnet_prefix must be an IPv4 CIDR of /27 or larger, written as its network address (for example \"10.20.10.0/24\"): a workload-profiles Container Apps environment needs at least a /27."
  }
}

variable "core_subnet_id" {
  type        = string
  default     = null
  description = "With split_processing on an injected network (private_endpoints_subnet_id), the id of the core environment's subnet: /27 or larger, delegated to Microsoft.App/environments, in the same virtual network as aca_subnet_id (or front_subnet_id without it). It must differ from every other subnet id. Set it with outbound_subnet_id. The module attaches no network security group to it: it should admit only the Container Apps platform's own traffic, and your private-endpoint subnet should admit it on the data-plane ports (docs/networking.md). Refused when split_processing is false."
}

variable "outbound_subnet_id" {
  type        = string
  default     = null
  description = "With split_processing on an injected network (private_endpoints_subnet_id), the id of the outbound environment's subnet: /27 or larger, delegated to Microsoft.App/environments, in the same virtual network as aca_subnet_id (or front_subnet_id without it). It must differ from every other subnet id. Set it with core_subnet_id. The module attaches no network security group to it: it should admit only the Container Apps platform's own traffic, and your private-endpoint subnet should admit it on the data-plane ports (docs/networking.md). Refused when split_processing is false."
}

variable "extension_subnet_id" {
  type        = string
  default     = null
  description = "With extensions on an injected network (private_endpoints_subnet_id), the id of the extension environment's subnet: /27 or larger, delegated to Microsoft.App/environments, in the same virtual network as aca_subnet_id (or front_subnet_id without it). It must differ from every other subnet id. The module attaches no network security group to it: it should admit only the Container Apps platform's own traffic, and no Masterly subnet, your private-endpoint subnet above all, may admit it (docs/networking.md). Refused when extensions is false."
}

# --- Async bus (ADR 0029) ---------------------------------------------------------
# Default off: the install runs the polling binding (the per-Environment Postgres queue is
# the bus), so no broker is provisioned or billed. Enable to provision an Azure Service Bus
# namespace + queue and flip the apps to the servicebus binding (managed-identity auth).

variable "enable_service_bus" {
  type        = bool
  default     = false
  description = "Provision Azure Service Bus and run the apps on the servicebus bus binding (ADR 0029). Off = the polling binding (Postgres queue), which needs no broker and runs air-gapped."
}

variable "servicebus_sku" {
  type        = string
  default     = null
  description = "Service Bus namespace SKU: Basic, Standard or Premium. Required when mode = \"production\" and enable_service_bus = true, with no default on purpose: changing an existing namespace to or from Premium replaces it (Azure does not convert a namespace between Premium and the other tiers in place), and the module cannot tell a new install from an existing one, so it asks rather than guesses. Premium is the recommendation in production: the namespace runs private, with public network access disabled and a private endpoint in the install's network, which is Azure's recommended baseline. It is provisioned at one messaging unit, billed at about $677 per month in Sweden Central. Standard (about $10 per month base charge) is the documented opt-down: it cannot host a private endpoint and keeps a public endpoint, a departure the README describes. Set Standard to keep an existing Standard namespace unchanged. Outside production, null means Standard. capacity_profile never chooses the tier: with capacity_profile = \"enterprise\", which is sized for Premium, and enable_service_bus = true, this input is required in every mode."

  validation {
    # coalesce() keeps the check total, so null reaches the second validation below instead of
    # failing here (Terraform does not short-circuit ||). The explicit != "" stops an empty
    # string, which is what an unset TF_VAR_ or a rendered template produces, from passing as
    # absent; redis_offering's validation explains the same pair of clauses at length.
    condition     = var.servicebus_sku != "" && contains(["Basic", "Standard", "Premium"], coalesce(var.servicebus_sku, "Standard"))
    error_message = "servicebus_sku must be Basic, Standard, or Premium."
  }

  validation {
    condition     = var.mode != "production" || !var.enable_service_bus || var.servicebus_sku != null
    error_message = "mode = \"production\" with enable_service_bus = true requires servicebus_sku. Set \"Premium\" (recommended): the namespace runs private, with public network access disabled and a private endpoint in the install's network, at about $677 per month per messaging unit in Sweden Central. Set \"Standard\" to opt down to a public endpoint (about $10 per month), and to keep an existing Standard namespace unchanged. Moving an existing namespace to or from Premium replaces it, together with its queue and role assignments."
  }

  # A profile never moves a namespace across Premium on its own: unset still means Standard
  # (main.tf), so a profile sized for another tier (enterprise, local.capacity_profiles) asks for
  # the tier instead of choosing it. The module cannot tell a new namespace from an existing one.
  validation {
    condition     = var.servicebus_sku != null || !var.enable_service_bus || local.capacity.servicebus_sku == "Standard"
    error_message = "capacity_profile = \"enterprise\" with enable_service_bus = true requires servicebus_sku. Premium is enterprise's tier: set servicebus_sku = \"Premium\" for a new namespace. Set servicebus_sku = \"Standard\" to keep an existing Standard namespace: moving a namespace to or from Premium replaces it, together with its queue and role assignments, so the profile does not choose the tier for you."
  }
}

variable "servicebus_private_dns_zone_id" {
  type        = string
  default     = null
  description = "Resource ID of an existing privatelink.servicebus.windows.net private DNS zone (hub-and-spoke landing zones that centralize private DNS and deny zone creation in spokes). When set, the module creates no zone and no VNet link — linking this VNet to the central zone (or DINE policy) is the platform team's side. Null (default) creates a per-install zone + link when the namespace runs private (Premium in production)."

  validation {
    condition     = var.servicebus_private_dns_zone_id == null || can(regex("(?i)/providers/Microsoft\\.Network/privateDnsZones/privatelink\\.servicebus\\.windows\\.net$", var.servicebus_private_dns_zone_id))
    error_message = "servicebus_private_dns_zone_id must be the resource ID of a private DNS zone named privatelink.servicebus.windows.net. A zone of any other name does not resolve the namespace's hostname to its private endpoint, and the apps would fail to reach the bus."
  }
}
