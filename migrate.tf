# The migrate job (ADR 0120 §6; ADR 0065, 0086 and 0108 as amended 2026-10-23): what a new install
# in mode = "production" sets, where migrations is required. "start" keeps app-start migrations; "job" needs a backend
# release after v0.135.0.
# At install, migrate_start acknowledges execution start before the apps roll; readiness
# waits for schema stamps. CD owns image drift: update the job, start it, await success,
# then roll the apps to the same digest. The schedule picks up pending provisioning runs.
# Overlapping executions require the backend migration lock. See docs/data-plane.md, "The migrate job".
# The identity is attached only to the job: AcrPull and secret-scoped Secrets User, never
# vault-wide or other data-plane grants. The privileged BYO DSN stays in the ACA job secret, as
# do the job's DSNs on database_auth = "entra" (keyvault.tf, migrate_vault_secret_names).

variable "migrations" {
  type        = string
  default     = null
  description = "Where schema migrations run. \"job\" (recommended, and what examples/production sets): the migrate Container Apps job (caj-migrate) runs them as its own identity, id-<prefix>-migrate, the only Postgres administrator on the starter server, and ca-api and ca-workers get MASTERLY_MIGRATIONS=job and connect as the DML-only roles masterly_api and masterly_workers, so no Container App identity is a database administrator (ADR 0120 §6). \"start\": ca-api and ca-workers migrate at start and the module creates no migrate job; on the starter server with database_auth = \"entra\" ca-api alone migrates, and the api's identity, id-<prefix>-apps, is then the server's Entra administrator, a departure from ADR 0120 §6 that every production plan warns about, while ca-workers runs as its own identity and signs in as masterly_workers, which ca-api creates at start (an api image from v0.147.0, which the plan checks for a tagged image). Required in mode = \"production\", where no default is safe: \"job\" is right for a new install, while a running install on \"start\" must move its databases deliberately (see \"The migrate job\" in docs/data-plane.md). Unset outside production means \"start\". \"job\" requires mode = \"production\" and an api image from a backend release later than v0.135.0 (the plan checks a tagged image)."

  validation {
    # Not coalesce(): it skips "", which would then pass as unset.
    condition     = contains(["start", "job"], var.migrations == null ? "start" : var.migrations)
    error_message = "migrations must be \"start\" (the apps migrate at start) or \"job\" (the migrate job does; needs a backend release later than v0.135.0), or left unset outside mode = \"production\"."
  }

  validation {
    condition     = var.migrations != "job" || var.mode != "demo"
    error_message = "migrations = \"job\" cannot be used with mode = \"demo\": demo's control plane is in memory, so there is nothing for the job to migrate. Leave migrations unset or set \"start\" for demo, or use mode = \"production\"."
  }

  # Production states it. A default would have to tell a new install from a running one, and the
  # only way to do that at plan is a lookup that the deploying identity's read access can hide; a
  # running install on "start" read as new would then have its databases moved to the migrate job
  # by a default.
  validation {
    condition     = var.mode != "production" || var.migrations != null
    error_message = "mode = \"production\" requires migrations to be set. Set migrations = \"job\" for a new install (recommended: the migrate job is the only Postgres administrator, and no Container App identity is one, ADR 0120 §6). An install that already runs without caj-migrate is on \"start\": set migrations = \"start\" to keep it as it is, and move to \"job\" deliberately, following \"The migrate job\" in the module's docs/data-plane.md."
  }
}

locals {
  # The effective choice: the input, required in production, otherwise "start".
  migrations = var.migrations != null ? var.migrations : "start"
}

# The production departure, stated: an explicit "start" plans, and says what it keeps.
check "production_migrations_at_start" {
  assert {
    condition     = !(var.mode == "production" && var.migrations == "start")
    error_message = "migrations = \"start\" in mode = \"production\": ca-api runs the schema migrations, so on the starter server with database_auth = \"entra\" the api's identity (id-<prefix>-apps) stays the server's Entra administrator, a departure from ADR 0120 §6. ca-workers runs as its own identity (id-<prefix>-workers) there and signs in as masterly_workers, the DML-only role ca-api creates at start. Move to migrations = \"job\" (see \"The migrate job\" in docs/data-plane.md)."
  }
}

variable "migrate_job_environment" {
  type        = string
  default     = "runtime"
  nullable    = false
  description = "With migrations = \"job\": which Container Apps environment the migrate job (caj-migrate) runs in. \"runtime\" (default): aca-<name_prefix> on snet-aca, where it has always run; the default plans no change. \"workers\": the workers environment of ADR 0120, aca-<name_prefix>-workers on snet-workers, internal and with no inbound caller (docs/networking.md, \"The environment subnets\"). The job keeps its identity, id-<prefix>-migrate, and its env and secrets, and a job has no ingress. Changing it replaces caj-migrate under the same name, with a wait of 180 seconds between deleting the old job and creating the new one, so that Azure finishes the delete: the new job starts on the module's api image, not the digest CD last rolled, so run CD's release again afterwards, and the apply starts one more execution of it (migrate_start). The plan refuses \"workers\" on an install without the workers environment (environment_subnet_ids has no workers subnet, as on an injected network without workers_subnet_id), and with egress_firewall set: egress_firewall attaches its route table to snet-aca only, so the environment subnets get no route table from it and the job's egress would bypass your firewall. On an injected network egress_firewall is refused anyway, so the plan cannot check forced tunnelling there: your platform team must attach the hub's route table (0.0.0.0/0 to the firewall) to workers_subnet_id before you set \"workers\", or the job's egress bypasses your firewall."

  validation {
    condition     = contains(["runtime", "workers"], var.migrate_job_environment)
    error_message = "migrate_job_environment must be \"runtime\" (aca-<name_prefix>; the default) or \"workers\" (the workers environment, aca-<name_prefix>-workers)."
  }

  # Read at plan: the environment keys depend on the subnet inputs only (environment.tf).
  validation {
    condition     = var.migrate_job_environment != "workers" || contains(local.container_app_environment_keys, "workers")
    error_message = "migrate_job_environment = \"workers\" needs the workers environment (aca-<name_prefix>-workers), and this install has none: environment_subnet_ids has no workers subnet. On an injected network set front_subnet_id, app_subnet_id and workers_subnet_id; on a network the module builds set front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix, or use a VNet of /21 or larger. Or keep migrate_job_environment = \"runtime\"."
  }

  # Until retirement egress_firewall routes snet-aca only (network.tf): a move off it would leave
  # forced tunnelling. Once retired it routes every environment subnet instead.
  validation {
    condition     = var.migrate_job_environment != "workers" || var.egress_firewall == null || var.retire_runtime_environment
    error_message = "migrate_job_environment = \"workers\" cannot be used with egress_firewall while aca-<name_prefix> runs: egress_firewall then attaches its route table to snet-aca only, so the environment subnets get no route table from egress_firewall and the migrate job's egress would bypass your firewall. Keep migrate_job_environment = \"runtime\" while egress_firewall is set, or remove egress_firewall, move every workload, set retire_runtime_environment = true and set egress_firewall again: on a retired install it routes every environment subnet."
  }
}

variable "migrate_job_schedule" {
  type        = string
  default     = "*/5 * * * *"
  description = "With migrations = \"job\": when the migrate job (caj-migrate) runs on its own, as a five-field cron expression in UTC. Each run picks up pending Environment provisioning once database access is ready, including any migrate_byo_database_secret_names grants. Default every five minutes. The job also runs once at install, and when CD starts it before a release rolls, whatever this says."

  validation {
    condition     = can(regex("^\\S+( \\S+){4}$", var.migrate_job_schedule))
    error_message = "migrate_job_schedule must be a five-field cron expression separated by single spaces, for example \"*/5 * * * *\" (every five minutes)."
  }
}

locals {
  # Everything in this file, the migrate identity, its grants and its Entra administrator exist
  # only with migrations = "job" (local.migrations, above: the input, or production's default).
  migrate_job = local.migrations == "job"

  # The migrate job's Postgres role: the migrate identity's Entra role on "entra" (its
  # administrator is in entra-auth.tf), masterly_admin on "password". Never local.database_role,
  # which is the apps'.
  migrate_database_role = local.migrate_job && local.database_entra ? module.migrate_identity[0].name : "masterly_admin"

  # On BYO-DB the admin DSN when one is given, else the same DSN the apps get. Only the job
  # carries either (migrate_secret_names).
  migrate_database_url = !local.migrate_job ? null : (
    var.external_database_url != null ? coalesce(var.external_database_admin_url, var.external_database_url) : module.postgres_connection_urls_migrate[0].pooler_url
  )

  # Null on BYO-DB, where the pooler is off (postgres_pgbouncer is refused) and the secret is never named.
  migrate_database_direct_url = !local.migrate_job || var.external_database_url != null ? null : module.postgres_connection_urls_migrate[0].direct_url

  migrate_secret_names = !local.migrate_job ? [] : concat(
    ["migrate-database-url"],
    local.postgres_pgbouncer ? ["migrate-database-direct-url"] : [],
    local.registry_secret_names,
    var.ca_bundle_pem != null ? ["ca-bundle-pem"] : [],
    # The licence, as ca-api gets it (backend_shared_secret_names): the job checks its sub claim
    # against MASTERLY_ORG_ID before it writes the Organization row, and skips the check without
    # one. Presence unmarked, never the value, as there.
    nonsensitive(var.license_token != null) ? ["license-token"] : [],
  )

  migrate_secrets = { for name in local.migrate_secret_names : name => local.secret_values[name] }

  # The DML-only login roles the job creates for ca-api and ca-workers (ADR 0120 §6), on the
  # starter server only: on BYO-DB the database is the customer's. Lowercase Postgres
  # identifiers, distinct from masterly_admin and from local.migrate_database_role. The job never
  # alters a role that already exists, so these names, the identities and the passwords below
  # must stay stable once applied.
  migrate_app_roles     = local.migrate_job && nonsensitive(var.external_database_url == null)
  migrate_api_role      = "masterly_api"
  migrate_workers_role  = "masterly_workers"
  migrate_app_passwords = local.migrate_app_roles && !local.database_entra && var.enable_key_vault

  # The vault secrets holding the app-role passwords (keyvault.tf). The job reads them by name
  # with its own identity; they are never an ACA secret, so never in migrate_secret_names.
  migrate_api_role_password_secret_name     = "install-migrate-api-role-password"
  migrate_workers_role_password_secret_name = "install-migrate-workers-role-password"

  # ca-serve's two login roles (ADR 0120 §2 and §6), where the app roles are made and ca-serve
  # runs (identity.tf, serve_app). masterly_serve only reads; masterly_serve_audit may only
  # INSERT into audit_events, audit_event_scopes and dbu_events (and use audit_chain_seq). Two
  # sessions, two credentials: on "entra" the read role is id-<prefix>-serve's and the audit role
  # id-<prefix>-serve-audit's (identity.tf); on "password" each has its own vault-held password.
  # Stable once applied, as the app roles are.
  migrate_serve_roles                           = local.migrate_app_roles && local.serve_app
  migrate_serve_role                            = "masterly_serve"
  migrate_serve_audit_role                      = "masterly_serve_audit"
  migrate_serve_passwords                       = local.migrate_serve_roles && !local.database_entra && var.enable_key_vault
  migrate_serve_role_password_secret_name       = "install-migrate-serve-role-password"
  migrate_serve_audit_role_password_secret_name = "install-migrate-serve-audit-role-password"

  migrate_env = merge(
    {
      MASTERLY_MODE = var.mode
    },
    var.org_id != null ? { MASTERLY_ORG_ID = var.org_id } : {},
    var.org_name != null ? { MASTERLY_ORG_NAME = var.org_name } : {},
    var.mode == "production" ? { MASTERLY_CONTROLPLANE_STORE = "postgres" } : {},
    # The licence verification key, as on ca-api (main.tf): public material, plain env. With the
    # licence (migrate_env_secret_refs) the job refuses an org_id the licence was not minted for,
    # before it writes cp_organizations (api v0.135.0 and later).
    var.license_public_jwk != null ? { MASTERLY_LICENSE_PUBLIC_JWK = var.license_public_jwk } : {},
    local.postgres_pgbouncer ? { MASTERLY_DATABASE_POOLER = "transaction" } : {},
    local.ca_bundle_env,
    local.private_egress_env,
    local.migrate_job && var.enable_key_vault ? {
      MASTERLY_SECRET_STORE = "keyvault"
      MASTERLY_KEYVAULT_URL = azurerm_key_vault.this[0].vault_uri
      AZURE_CLIENT_ID       = module.migrate_identity[0].client_id
    } : {},
    # The token is minted for the migrate identity, never the apps'.
    local.migrate_job && local.database_entra ? {
      MASTERLY_DATABASE_AUTH = "entra"
      AZURE_CLIENT_ID        = module.migrate_identity[0].client_id
    } : {},
    # The app roles, and how each signs in: its identity's object id on "entra", the name of its
    # password's vault secret on "password" (a reference, never the value).
    local.migrate_app_roles ? {
      MASTERLY_MIGRATE_API_ROLE     = local.migrate_api_role
      MASTERLY_MIGRATE_WORKERS_ROLE = local.migrate_workers_role
    } : {},
    local.migrate_app_roles && local.database_entra ? {
      MASTERLY_MIGRATE_API_ROLE_OBJECT_ID     = module.apps_identity.principal_id
      MASTERLY_MIGRATE_WORKERS_ROLE_OBJECT_ID = module.workers_identity[0].principal_id
    } : {},
    local.migrate_app_passwords ? {
      MASTERLY_MIGRATE_API_ROLE_PASSWORD_REF     = azurerm_key_vault_secret.migrate_api_role_password[0].name
      MASTERLY_MIGRATE_WORKERS_ROLE_PASSWORD_REF = azurerm_key_vault_secret.migrate_workers_role_password[0].name
    } : {},
    # ca-serve's read and audit roles, signed in the same two ways (MASTERLY_MIGRATE_SERVE_*).
    local.migrate_serve_roles ? {
      MASTERLY_MIGRATE_SERVE_ROLE       = local.migrate_serve_role
      MASTERLY_MIGRATE_SERVE_AUDIT_ROLE = local.migrate_serve_audit_role
    } : {},
    local.migrate_serve_roles && local.database_entra ? {
      MASTERLY_MIGRATE_SERVE_ROLE_OBJECT_ID       = module.serve_identity[0].principal_id
      MASTERLY_MIGRATE_SERVE_AUDIT_ROLE_OBJECT_ID = module.serve_audit_identity[0].principal_id
    } : {},
    local.migrate_serve_passwords ? {
      MASTERLY_MIGRATE_SERVE_ROLE_PASSWORD_REF       = azurerm_key_vault_secret.migrate_serve_role_password[0].name
      MASTERLY_MIGRATE_SERVE_AUDIT_ROLE_PASSWORD_REF = azurerm_key_vault_secret.migrate_serve_audit_role_password[0].name
    } : {},
  )

  migrate_env_secret_refs = merge(
    { MASTERLY_DATABASE_URL = "migrate-database-url" },
    local.postgres_pgbouncer ? { MASTERLY_DATABASE_DIRECT_URL = "migrate-database-direct-url" } : {},
    nonsensitive(var.license_token != null) ? { MASTERLY_LICENSE_TOKEN = "license-token" } : {},
  )
}

# The app roles' passwords on database_auth = "password", held in the vault (keyvault.tf) for the
# job to read when it creates the roles. No keepers: the job never alters an existing role, so a
# regenerated password would silently differ from the one in the database.
resource "random_password" "migrate_api_role" {
  count = local.migrate_app_passwords ? 1 : 0

  length  = 32
  special = false # as postgres_admin: URL-safe in a DSN
}

resource "random_password" "migrate_workers_role" {
  count = local.migrate_app_passwords ? 1 : 0

  length  = 32
  special = false
}

# ca-serve's two role passwords, the same way: no keepers, each in its own vault secret and its
# own DSN secret, nowhere else.
resource "random_password" "migrate_serve_role" {
  count = local.migrate_serve_passwords ? 1 : 0

  length  = 32
  special = false
}

resource "random_password" "migrate_serve_audit_role" {
  count = local.migrate_serve_passwords ? 1 : 0

  length  = 32
  special = false
}

resource "azurerm_container_app_job" "migrate" {
  count = local.migrate_job ? 1 : 0

  name                = "caj-migrate"
  location            = var.location
  resource_group_name = azurerm_resource_group.aca.name
  # aca-<prefix>, or the workers environment with migrate_job_environment = "workers". A change
  # replaces the job, and so starts it once more (migrate_start). The id is built in
  # environment.tf, where the move's wait (time_sleep.environment_move) reads it too.
  container_app_environment_id = local.migrate_job_environment_id

  # An execution that has not finished in 30 minutes is stopped; the next one starts over.
  replica_timeout_in_seconds = 1800
  replica_retry_limit        = 0

  # Its own identity, and the caller's pull identity (registry_identity_id) when it pulls with one.
  identity {
    type         = "UserAssigned"
    identity_ids = local.registry_server != "" && local.registry_username == null && local.registry_identity_id != null ? [module.migrate_identity[0].id, local.registry_identity_id] : [module.migrate_identity[0].id]
  }

  schedule_trigger_config {
    cron_expression          = var.migrate_job_schedule
    parallelism              = 1
    replica_completion_count = 1
  }

  # The apps' registry block (modules/aca-container-app), with the migrate identity, or the
  # caller's pull identity when registry_identity_id is set.
  dynamic "registry" {
    for_each = local.registry_server == "" ? [] : [1]
    content {
      server               = local.registry_server
      identity             = local.registry_username == null ? (local.registry_identity_id != null ? local.registry_identity_id : module.migrate_identity[0].id) : null
      username             = local.registry_username
      password_secret_name = local.registry_password_secret_name
    }
  }

  dynamic "secret" {
    for_each = local.migrate_value_secrets
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "secret" {
    for_each = local.migrate_vault_secret_refs
    content {
      name                = secret.key
      identity            = secret.value.identity_id
      key_vault_secret_id = secret.value.kv_secret_id
    }
  }

  # app_settings.migrate's Key Vault references (app-settings.tf), resolved as the job's identity.
  dynamic "secret" {
    for_each = local.app_settings_secret_refs.migrate
    content {
      name                = secret.key
      identity            = module.migrate_identity[0].id
      key_vault_secret_id = secret.value
    }
  }

  template {
    # The CA bundle mount the apps get (main.tf, ca_bundle_secret_file_mounts): the job connects
    # to the same database and must trust the same CA.
    dynamic "volume" {
      for_each = local.ca_bundle_secret_file_mounts
      content {
        name         = "${volume.key}-vol"
        storage_type = "EmptyDir"
      }
    }

    dynamic "init_container" {
      for_each = local.ca_bundle_secret_file_mounts
      content {
        name  = "${init_container.key}-init"
        image = local.api_image
        # Set explicitly: with no cpu or memory the provider sends cpu 0, which the Container Apps
        # API refuses (ContainerAppInvalidCpuResource), so the job could not be created on an
        # install with ca_bundle_pem. The smallest valid pair; it writes one file and exits.
        cpu    = 0.25
        memory = "0.5Gi"
        # The last printf logs one fixed line, never the content, once the file is written
        # (see modules/aca-container-app/main.tf).
        command = ["/bin/sh", "-c", "umask 077 && cat /etc/ssl/certs/ca-certificates.crt > \"${init_container.value.mount_path}/${init_container.value.file_name}\" && printf '%s\n' \"$MASTERLY_FILE_CONTENT\" >> \"${init_container.value.mount_path}/${init_container.value.file_name}\" && printf '%s\n' \"${init_container.key}-init: wrote ${init_container.value.mount_path}/${init_container.value.file_name}\""]

        env {
          name        = "MASTERLY_FILE_CONTENT"
          secret_name = init_container.value.secret_name
        }

        volume_mounts {
          name = "${init_container.key}-vol"
          path = init_container.value.mount_path
        }
      }
    }

    container {
      name    = "migrate"
      image   = local.api_image
      command = ["python", "-m", "masterly_app.apps.migrate"]
      cpu     = 0.5
      memory  = "1Gi"

      dynamic "env" {
        for_each = local.migrate_env
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.migrate_env_secret_refs
        content {
          name        = env.key
          secret_name = env.value
        }
      }

      # app_settings.migrate (app-settings.tf), after the module's own names, which it may not repeat.
      dynamic "env" {
        for_each = local.app_settings_env.migrate
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.app_settings_env_secret_refs.migrate
        content {
          name        = env.key
          secret_name = env.value
        }
      }

      dynamic "volume_mounts" {
        for_each = local.ca_bundle_secret_file_mounts
        content {
          name = "${volume_mounts.key}-vol"
          path = volume_mounts.value.mount_path
        }
      }
    }
  }

  tags = local.tags

  lifecycle {
    # As on the apps (modules/aca-container-app): CD owns the running image, Terraform seeds it
    # on create and then ignores drift, so CD can move the job to a release's digest and run it
    # before it rolls ca-api and ca-workers. Azure back-fills "Consumption" in a VNet-integrated
    # environment.
    ignore_changes = [template[0].container[0].image, workload_profile_name]
  }

  # The grants must land before the first pull and the first secret read, as on the frontend
  # (main.tf): the job depends on its identity, not on the role assignments on it.
  depends_on = [
    azurerm_role_assignment.acr_pull_migrate,
    azurerm_role_assignment.kv_secrets_user_migrate,
    azurerm_role_assignment.kv_byo_database_reader_migrate,
    azurerm_role_assignment.kv_secrets_user_migrate_api_role_password,
    azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password,
    azurerm_role_assignment.kv_secrets_user_migrate_serve_role_password,
    azurerm_role_assignment.kv_secrets_user_migrate_serve_audit_role_password,
    # app_settings' Key Vault references resolve as this app's identity: its grants first.
    azurerm_role_assignment.app_settings_secret_reader,
    azurerm_private_endpoint.registry,
    azurerm_private_dns_zone_virtual_network_link.registry,
    azurerm_private_endpoint.key_vault,
    azurerm_private_dns_zone_virtual_network_link.key_vault,
    # With egress_firewall, the first pull takes the firewall's route, as on the apps (main.tf).
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    # In the workers environment, its subnet's NSG is in place first, as for the environment.
    azurerm_subnet_network_security_group_association.environment,
    time_sleep.environment_move["migrate"],
  ]
}

# What replaces the start action: the resolved api image, after the channel and api_image. A new
# value starts one more execution, on the image the job runs (CD's, once it has rolled one).
resource "terraform_data" "migrate_image" {
  count = local.migrate_job ? 1 : 0

  input = local.api_image
}

# Starts one execution of the job at apply (Microsoft.App/jobs start): at install, before the
# apps are created, and again when the job is replaced (a new id, as on a move between
# environments, migrate_job_environment).
resource "azapi_resource_action" "migrate_start" {
  count = local.migrate_job ? 1 : 0

  type        = "Microsoft.App/jobs@2026-07-01"
  resource_id = azurerm_container_app_job.migrate[0].id
  action      = "start"
  method      = "POST"

  # The execution connects at once: the database, its network path and, on "entra", the
  # migrate identity's administrator must exist first.
  depends_on = [
    azurerm_postgresql_flexible_server_configuration.pgbouncer,
    azurerm_network_security_group.private_endpoints,
    azurerm_private_endpoint.postgres,
    azurerm_private_dns_zone_virtual_network_link.postgres,
    azurerm_postgresql_flexible_server_active_directory_administrator.migrate,
  ]

  lifecycle {
    replace_triggered_by = [terraform_data.migrate_image, azurerm_container_app_job.migrate[count.index].id]
  }
}

output "migrate_job_name" {
  value       = one(azurerm_container_app_job.migrate[*].name)
  description = "Name of the migrate Container Apps job (caj-migrate), in the apps resource group, with migrations = \"job\"; null otherwise. `az containerapp job execution list` shows its runs."
}
