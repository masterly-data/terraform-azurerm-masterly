# Extra application settings per role, passed through to the apps (ADR 0139 §2).
#
# For a setting the module has no input for: a plain value, or a reference to a secret in the
# install's own Key Vault, per role. They are merged after the module's own settings, and a name the
# module sets is refused rather than overridden, so the pass-through can add to an app's
# configuration and never change what the module decided. Unset (the default), every app plans
# exactly as before this input existed.

variable "app_settings" {
  type = object({
    api = optional(object({
      values            = optional(map(string), {})
      key_vault_secrets = optional(map(string), {})
    }), {})
    workers = optional(object({
      values            = optional(map(string), {})
      key_vault_secrets = optional(map(string), {})
    }), {})
    frontend = optional(object({
      values            = optional(map(string), {})
      key_vault_secrets = optional(map(string), {})
    }), {})
    migrate = optional(object({
      values            = optional(map(string), {})
      key_vault_secrets = optional(map(string), {})
    }), {})
  })
  default     = {}
  nullable    = false
  description = <<-EOT
    Extra environment variables for the apps, for settings the module has no input of its own for.
    Empty (the default) changes nothing. Four roles, each optional: api (ca-api), workers (ca-workers
    and every worker pool), frontend (ca-frontend) and migrate (caj-migrate, with migrations = "job").
    Each role takes:

    values: environment variable name => plain value. For settings that are not secret: the value is
    stored in the Container App's configuration as written, and anyone who can read the app can read
    it. Put a secret in key_vault_secrets instead.

    key_vault_secrets: environment variable name => the versionless id of a secret in the install's
    own Key Vault, https://<vault>.vault.azure.net/secrets/<name>, as azurerm_key_vault_secret's
    versionless_id gives it (create the secret with key_vault_id, an output of this module). The app
    holds a Key Vault reference, never the value, and resolves it as its own identity; the module
    grants that identity Key Vault Secrets User on that secret alone. A versionless id lets the app
    pick up a new version of the secret without an apply. The plan is refused for a secret in any
    other vault, for an id that names a version, without enable_key_vault, and for a secret the
    module itself keeps in the vault (install-*) or the application seals there at runtime
    (<name>-<ULID>), in any letter case, so no role can be given another role's credentials.

    A name may hold only letters, digits and underscores, and may not start with a digit. The plan
    is refused for a name the module sets on that role, in any letter case (RUNTIME_ENV.json lists
    them, per app), and
    for a name given in both values and key_vault_secrets. It is also refused for a role that does
    not run: workers without enable_workers and without worker_pools, and migrate without
    migrations = "job". Changing a role's settings rolls a new revision of its apps.
  EOT

  validation {
    condition = alltrue(flatten([
      for role, s in var.app_settings : [
        for name in concat(keys(s.values), keys(s.key_vault_secrets)) : can(regex("^[A-Za-z_][A-Za-z0-9_]*$", name))
      ]
    ]))
    error_message = "app_settings: each name must be an environment variable name: letters, digits and underscores, not starting with a digit."
  }

  validation {
    condition = alltrue([
      for role, s in var.app_settings : length(setintersection(keys(s.values), keys(s.key_vault_secrets))) == 0
    ])
    error_message = "app_settings: a name may be in a role's values or in its key_vault_secrets, not in both."
  }

  # Two names that differ only in case, or only in leading or trailing underscores, would map to one
  # Container App secret (app_settings_secret_name below).
  validation {
    condition = alltrue([
      for role, s in var.app_settings : length(distinct([for name in keys(s.key_vault_secrets) : trim(lower(replace(name, "_", "-")), "-")])) == length(s.key_vault_secrets)
    ])
    error_message = "app_settings: two key_vault_secrets names in one role may not differ only in letter case or in leading or trailing underscores."
  }

  validation {
    condition = alltrue(flatten([
      for role, s in var.app_settings : [
        for id in values(s.key_vault_secrets) : can(regex("^https://[0-9A-Za-z-]{3,24}\\.vault\\.[a-z0-9.-]+/secrets/[0-9A-Za-z-]{1,127}/?$", id))
      ]
    ]))
    error_message = "app_settings: each key_vault_secrets value must be a secret's versionless id in the install's Key Vault, https://<vault>.vault.azure.net/secrets/<name> (azurerm_key_vault_secret's versionless_id), with no version and nothing after the name."
  }

  # Threat: a role given another role's credentials. The vault holds two kinds of secrets no
  # reference may name: the module's own, install-<name> (keyvault.tf, azurerm_key_vault_secret.install,
  # and the migrate job's role passwords), and those the application seals at runtime,
  # <slug>-<ULID>. Key Vault names are case-insensitive, so both are matched in any case. Checked
  # here, on every reference, so no deduplication further down can hide one.
  validation {
    condition = alltrue(flatten([
      for role, s in var.app_settings : [
        for id in values(s.key_vault_secrets) : !can(regex("(?i)/secrets/install-[^/]*/?$", id)) && !can(regex("(?i)-[0-9a-hjkmnp-tv-z]{26}/?$", id))
      ]
    ]))
    error_message = "app_settings: a reference may not name a secret the module keeps in the vault (install-*) or one the application seals there at runtime (<name>-<ULID>): those hold other roles' credentials. Store the value under a name of your own."
  }

  # The Organization binding is checked against org_id at plan (organization-binding.tf), which a
  # Key Vault reference would hide; and it is not a secret.
  validation {
    condition = alltrue(flatten([
      for role, s in var.app_settings : [for name in keys(s.key_vault_secrets) : upper(name) != local.org_binding_setting]
    ]))
    error_message = "app_settings: ${local.org_binding_setting} is not a secret and is checked at plan against org_id: give it in values, not in key_vault_secrets."
  }

  validation {
    condition = var.enable_key_vault || alltrue([
      for role, s in var.app_settings : length(s.key_vault_secrets) == 0
    ])
    error_message = "app_settings: key_vault_secrets needs enable_key_vault = true. Without the install's Key Vault there is no vault to reference."
  }

  # Refused, not overridden: a name the module sets on the role's app. RUNTIME_ENV.json is
  # generated from these files and CI fails when it is stale (scripts/check_runtime_env.py), so it
  # lists every name the module can set, under any configuration, not only this one's. Compared
  # case-insensitively: an application whose settings loader ignores case would otherwise read
  # masterly_initial_owner_email as the module's MASTERLY_INITIAL_OWNER_EMAIL.
  validation {
    condition = alltrue(flatten([
      for role, apps in {
        api      = ["ca-api"]
        workers  = ["ca-workers", "ca-workers-$${each.key}"]
        frontend = ["ca-frontend"]
        migrate  = ["caj-migrate"]
        } : [
        for name in concat(keys(var.app_settings[role].values), keys(var.app_settings[role].key_vault_secrets)) :
        !contains([for n in flatten([
          for app in apps : concat(
            jsondecode(file("${path.module}/RUNTIME_ENV.json")).apps[app].env,
            jsondecode(file("${path.module}/RUNTIME_ENV.json")).apps[app].env_secret_refs,
          )
        ]) : upper(n)], upper(name))
      ]
    ]))
    error_message = "app_settings: a name the module sets on that role's app, in any letter case, is refused, not overridden. RUNTIME_ENV.json lists the names the module sets, per app; set the module's own input for that setting instead."
  }

  validation {
    condition     = length(var.app_settings.workers.values) + length(var.app_settings.workers.key_vault_secrets) == 0 || var.enable_workers || length(var.worker_pools) > 0
    error_message = "app_settings.workers needs ca-workers (enable_workers = true) or worker pools (worker_pools): no app runs the workers role, so its settings would reach nothing."
  }

  validation {
    condition     = length(var.app_settings.migrate.values) + length(var.app_settings.migrate.key_vault_secrets) == 0 || var.migrations == "job"
    error_message = "app_settings.migrate needs migrations = \"job\": without it there is no caj-migrate, so its settings would reach nothing."
  }
}

locals {
  # The Container App secret that holds a reference: app-setting-<name>, lowercased with "_" as
  # "-" and no hyphen at either end, as Container App secret names allow. The prefix keeps it apart from the module's own.
  app_settings_secret_name = {
    for role, s in var.app_settings : role => {
      for name in keys(s.key_vault_secrets) : name => "app-setting-${trim(lower(replace(name, "_", "-")), "-")}"
    }
  }

  # Each role's plain values, for the app's env.
  app_settings_env = { for role, s in var.app_settings : role => s.values }

  # Each role's env entries that read a secret: env name => Container App secret name.
  app_settings_env_secret_refs = {
    for role, s in var.app_settings : role => {
      for name in keys(s.key_vault_secrets) : name => local.app_settings_secret_name[role][name]
    }
  }

  # A role's secret references for an app that runs as identity_id. Read per app below, because
  # ca-workers and each worker pool resolve the workers role's references as their own identities.
  app_settings_secret_refs = {
    for role, s in var.app_settings : role => {
      for name, id in s.key_vault_secrets : local.app_settings_secret_name[role][name] => trimsuffix(id, "/")
    }
  }

  # The identities each role's apps run as, keyed by a name that is the same for the same identity,
  # so a secret two roles share on one identity is granted once. ca-workers runs as the apps
  # identity where it has none of its own (local.workers_own_identity, workers.tf).
  app_settings_role_identities = {
    api      = { apps = module.apps_identity.principal_id }
    frontend = { frontend = module.frontend_identity.principal_id }
    workers = merge(
      var.enable_workers ? (local.workers_own_identity ? { workers = module.workers_identity[0].principal_id } : { apps = module.apps_identity.principal_id }) : {},
      { for pool in keys(local.worker_pools_planned) : "pool-${pool}" => module.worker_pool_identity[pool].principal_id },
    )
    migrate = local.migrate_job ? { migrate = module.migrate_identity[0].principal_id } : {}
  }

  # One grant per identity and secret: "<identity key>|<secret id, lowercased>". Keyed on the whole
  # id, not the secret's name, so two references that differ in their vault stay two entries and each
  # is held to the own-vault precondition; lowercased, as Key Vault compares names, so case variants
  # of one secret are one grant rather than two assignments at one scope. Known at plan: the roles'
  # identity keys and the caller's ids.
  app_settings_grants = merge(flatten([
    for role, s in var.app_settings : [
      for identity_key, principal_id in local.app_settings_role_identities[role] : [
        for id in values(s.key_vault_secrets) : {
          "${identity_key}|${lower(trimsuffix(id, "/"))}" = {
            principal_id = principal_id
            secret_name  = lower(regex("/secrets/([^/]+)/?$", id)[0])
            secret_id    = trimsuffix(id, "/")
          }
        }
      ]
    ]
  ])...)
}

# Key Vault Secrets User on each referenced secret alone, for each identity that resolves it:
# never on the vault, and never a write role. The scope is the secret's ARM id under the install's
# own vault, built from the vault's id, so a grant can never land on another vault.
resource "azurerm_role_assignment" "app_settings_secret_reader" {
  for_each = var.enable_key_vault ? local.app_settings_grants : {}

  scope                = "${azurerm_key_vault.this[0].id}/secrets/${each.value.secret_name}"
  role_definition_name = "Key Vault Secrets User"
  principal_id         = each.value.principal_id

  lifecycle {
    # The reference names the install's own vault: the host is the vault's own URI.
    precondition {
      condition     = startswith(lower(each.value.secret_id), "${lower(azurerm_key_vault.this[0].vault_uri)}secrets/")
      error_message = "app_settings: ${each.value.secret_id} is not a secret in the install's Key Vault (${azurerm_key_vault.this[0].vault_uri}). A reference may name only a secret in the install's own vault: create it there with the key_vault_id output."
    }

    # Not a secret the module keeps there (also refused by the variable's validation, by prefix):
    # those are other roles' credentials.
    precondition {
      condition     = !contains([for n in local.install_secret_names : "install-${n}"], each.value.secret_name) && !startswith(each.value.secret_name, "install-")
      error_message = "app_settings: ${each.value.secret_name} is a secret the module itself keeps in the vault, and may not be referenced through app_settings. Store the value under a name of your own."
    }
  }
}
