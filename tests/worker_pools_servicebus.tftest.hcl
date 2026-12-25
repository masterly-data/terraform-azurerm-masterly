# The worker pools on the Service Bus binding (ADR 0102 A3): one queue per pool,
# masterly-jobs-<pool>-continuous_worker (main.tf), each pool's Data Receiver and Data Owner on its
# own queue alone and Data Sender on the namespace (modules/worker-pool-grants), a scale rule on its
# own queue as its own identity (workers.tf), the routing env on every publisher (main.tf) and a
# dead-letter alert per pool queue (diagnostics.tf). worker_pools.tftest.hcl covers the pools on the
# polling binding.
#
# With pools the apps identity, which ca-api runs as, holds Data Sender alone: ca-api runs no job
# loop, so its namespace-wide Data Receiver is not planned (main.tf). Without pools it keeps the
# Receiver wherever the loop runs as it.
#
# The grants run applies, last in the file, for the reason worker_pools.tftest.hcl gives: the
# grants' scopes are computed, so at plan they are unknown on Terraform 1.10. The namespace and every
# queue have distinct ids, and each pool identity a distinct principal, so a grant on the namespace,
# on masterly-jobs or on the other pool's queue fails.

mock_provider "azurerm" {
  source = "./tests/mocks/migrate"

  override_resource {
    target = azurerm_key_vault.this
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-a1b2c3"
      vault_uri = "https://kv-masterly-a1b2c3.vault.azure.net/"
    }
  }

  override_resource {
    target = azurerm_key_vault.audit
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kva-masterly-a1b2c3"
      vault_uri = "https://kva-masterly-a1b2c3.vault.azure.net/"
    }
  }

  # Diagnostics parse the managed Redis database ID.
  override_resource {
    target = azurerm_managed_redis.this
    values = {
      id               = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.Cache/redisEnterprise/redis-masterly-test"
      default_database = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.Cache/redisEnterprise/redis-masterly-test/databases/default" }
    }
  }

  override_resource {
    target = azurerm_key_vault.delivery
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3"
      vault_uri = "https://kvd-masterly-a1b2c3.vault.azure.net/"
    }
  }

  # The namespace and the jobs queue, each with an id of its own (the shared mock gives every queue
  # the same id). The pool queues are overridden per instance below.
  override_resource {
    target = azurerm_servicebus_namespace.this
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ServiceBus/namespaces/sb-masterly-a1b2c3"
    }
  }

  override_resource {
    target = azurerm_servicebus_queue.jobs
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ServiceBus/namespaces/sb-masterly-a1b2c3/queues/masterly-jobs"
    }
  }
}
mock_provider "random" {}
mock_provider "azapi" {}
mock_provider "time" {
  mock_resource "time_sleep" {
    defaults = {
      id = "2026-01-01T00:00:00Z"
    }
  }
}

variables {
  location       = "swedencentral"
  org_id         = "org_test"
  install_id     = "test"
  api_image      = "masterly.azurecr.io/release/api:v0.138.0"
  frontend_image = "masterly.azurecr.io/release/frontend:v0.0.0"
  acr_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-shared/providers/Microsoft.ContainerRegistry/registries/masterly"

  key_vault_deployer_ip_rules = ["203.0.113.7"]

  alert_email = "ops@example.com"

  builtin_auth_opt_out = { reason = "Test install: the platform sign-in gate is not under test in this file." }

  mode                           = "production"
  identity_binding               = "oidc"
  oidc_allowed_issuers           = "https://login.microsoftonline.com/aaa/v2.0"
  oidc_audience                  = "api-client-id"
  oidc_jwks_uri                  = "https://login.microsoftonline.com/organizations/discovery/v2.0/keys"
  oidc_client_id                 = "bff-client-id"
  oidc_client_secret             = "test-only"
  oidc_authority                 = "https://login.microsoftonline.com/organizations/v2.0"
  oidc_redirect_uri              = "https://app.example.com/api/auth/callback"
  license_token                  = "eyJ.fake.jwt"
  license_public_jwk             = jsonencode({ kty = "EC" })
  initial_owner_email            = "owner@example.com"
  enable_key_vault               = true
  enable_redis                   = true
  redis_offering                 = "managed"
  redis_auth                     = "entra"
  database_auth                  = "password"
  enable_workers                 = false
  enable_service_bus             = true
  servicebus_sku                 = "Standard"
  email_acs_enabled              = true
  api_max_replicas               = 2
  postgres_sku_name              = "GP_Standard_D2ds_v5"
  postgres_zone_redundant_ha     = true
  postgres_backup_retention_days = 14
  migrations                     = "job"
  ingress_allowed_cidrs          = ["203.0.113.7/32"]

  # Distinct from the default (0), so the pool alerts are shown to read the input.
  alert_servicebus_dead_letter_threshold = 3

  worker_pools = {
    core        = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    integration = { min_replicas = 1, max_replicas = 3, cpu = 1, memory = "2Gi" }
  }
}

# The ACS resources' IDs are parsed by the provider; the role assignment needs only the scope.
override_module {
  target  = module.acs_email
  outputs = { communication_service_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly", endpoint = "https://acs-masterly.europe.communication.azure.com", sender_address = "DoNotReply@example.azurecomm.net" }
}

# Each pool queue's own id.
override_resource {
  target = azurerm_servicebus_queue.worker_pool["core"]
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ServiceBus/namespaces/sb-masterly-a1b2c3/queues/masterly-jobs-core-continuous_worker"
  }
}

override_resource {
  target = azurerm_servicebus_queue.worker_pool["integration"]
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ServiceBus/namespaces/sb-masterly-a1b2c3/queues/masterly-jobs-integration-continuous_worker"
  }
}

# --- Off by default -------------------------------------------------------------------------------

# AC: with worker_pools = {} on the Service Bus binding nothing per-pool plans, and ca-api's env
# carries no routing key. The masterly-jobs alert still plans, so the diagnostics gate is live here.
run "worker_pools_servicebus_none_without_pools" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools   = {}
    enable_workers = true
  }

  assert {
    condition = (
      length(azurerm_servicebus_queue.worker_pool) == 0 &&
      length(local.worker_pools_servicebus_queue_names) == 0 &&
      length(module.worker_pool_grants) == 0 &&
      length(module.worker_pool) == 0 &&
      length(azurerm_servicebus_queue.jobs) == 1
    )
    error_message = "With worker_pools = {} no pool queue, pool grant (Service Bus or other) or pool app may be planned; masterly-jobs must be."
  }

  assert {
    condition = (
      length(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool) == 0 &&
      length(azurerm_monitor_metric_alert.servicebus_dead_letters) == 1
    )
    error_message = "With worker_pools = {} no pool dead-letter alert may be planned, and the masterly-jobs one must be."
  }

  assert {
    condition = (
      !contains(module.api.env_names, "MASTERLY_SERVICEBUS_QUEUE_PER_POOL") &&
      !contains(module.api.env_names, "MASTERLY_SERVICEBUS_QUEUE_TEMPLATE") &&
      !contains(module.workers[0].env_names, "MASTERLY_SERVICEBUS_QUEUE_PER_POOL") &&
      !contains(module.workers[0].env_names, "MASTERLY_SERVICEBUS_QUEUE_TEMPLATE") &&
      length(local.worker_pools_servicebus_env) == 0
    )
    error_message = "With worker_pools = {} neither ca-api nor ca-workers may carry MASTERLY_SERVICEBUS_QUEUE_PER_POOL or MASTERLY_SERVICEBUS_QUEUE_TEMPLATE."
  }

  # ca-workers runs as its own identity here, so the Receiver is that identity's, as before.
  assert {
    condition = (
      length(azurerm_role_assignment.sb_sender) == 1 &&
      length(azurerm_role_assignment.sb_receiver) == 0 &&
      length(azurerm_role_assignment.sb_receiver_workers) == 1
    )
    error_message = "With worker_pools = {} and ca-workers on its own identity, the namespace Receiver must be ca-workers' identity's and the apps identity must keep Data Sender."
  }
}

# With worker_pools = {} and migrations = "start" on "entra", ca-workers runs as its own identity.
# Its namespace-wide Data Receiver moves with it; the apps identity keeps Data Sender alone.
run "worker_pools_servicebus_workers_receiver_without_pools_on_start_entra" {
  command = plan

  # migrations = "start" in production plans, with the check's warning (migrate.tf).
  expect_failures = [check.production_migrations_at_start, check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools   = {}
    enable_workers = true
    migrations     = "start"
    database_auth  = "entra"
    api_image      = "masterly.azurecr.io/release/api:v0.147.0"
  }

  assert {
    condition = (
      local.workers_own_identity &&
      length(azurerm_role_assignment.sb_receiver) == 0 &&
      azurerm_role_assignment.sb_receiver_workers[0].role_definition_name == "Azure Service Bus Data Receiver" &&
      length(azurerm_role_assignment.sb_sender) == 1 &&
      length(azurerm_role_assignment.sb_receiver_workers) == 1
    )
    error_message = "With worker_pools = {} and start+Entra, ca-workers' own identity must hold the namespace-wide Service Bus Data Receiver, and the apps identity must keep Data Sender alone."
  }
}

run "worker_pools_servicebus_none_without_pools_on_the_polling_binding" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools       = {}
    enable_workers     = true
    enable_service_bus = false
    servicebus_sku     = null
  }

  assert {
    condition = (
      length(azurerm_servicebus_queue.worker_pool) == 0 &&
      length(module.worker_pool_grants) == 0 &&
      length(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool) == 0 &&
      !contains(module.api.env_names, "MASTERLY_SERVICEBUS_QUEUE_PER_POOL") &&
      !contains(module.api.env_names, "MASTERLY_SERVICEBUS_QUEUE_TEMPLATE")
    )
    error_message = "With worker_pools = {} on the polling binding no pool queue, pool grant or pool dead-letter alert may be planned, and ca-api may carry no per-pool routing key."
  }
}

# --- Pools on the Service Bus binding (plan) ------------------------------------------------------

# AC: the shape that worker_pools refused until now plans, with one queue per pool named from the
# backend's template, and the jobs queue's delivery settings.
run "worker_pools_servicebus_queue_per_pool" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  assert {
    condition = (
      length(azurerm_servicebus_queue.worker_pool) == 2 &&
      azurerm_servicebus_queue.worker_pool["core"].name == "masterly-jobs-core-continuous_worker" &&
      azurerm_servicebus_queue.worker_pool["integration"].name == "masterly-jobs-integration-continuous_worker" &&
      local.servicebus_queue_template == "masterly-jobs-{pool}-{mode}"
    )
    error_message = "Each pool must have one queue, masterly-jobs-<pool>-continuous_worker, from the template masterly-jobs-{pool}-{mode}."
  }

  assert {
    condition = alltrue([
      for q in values(azurerm_servicebus_queue.worker_pool) :
      q.max_delivery_count == 10 &&
      q.dead_lettering_on_message_expiration == true &&
      q.lock_duration == "PT5M"
    ])
    error_message = "Each pool queue must match masterly-jobs: max_delivery_count 10, dead-lettering on expiry, lock_duration PT5M."
  }

  # masterly-jobs and ca-api's MASTERLY_SERVICEBUS_QUEUE stay.
  assert {
    condition = (
      length(azurerm_servicebus_queue.jobs) == 1 &&
      azurerm_servicebus_queue.jobs[0].name == "masterly-jobs" &&
      module.api.env_value_sha256["MASTERLY_SERVICEBUS_QUEUE"] == sha256("masterly-jobs") &&
      module.api.env_value_sha256["MASTERLY_INPROCESS_WORKER"] == sha256("false")
    )
    error_message = "masterly-jobs and MASTERLY_SERVICEBUS_QUEUE must stay, and ca-api must stay off the job loop."
  }

  # Threat: ca-api's identity, off the job loop, can still drain every pool's queue. With pools it
  # holds Data Sender alone: no namespace-wide Receiver, and no Data Owner on masterly-jobs.
  assert {
    condition = (
      length(azurerm_role_assignment.sb_receiver) == 0 &&
      length(azurerm_role_assignment.sb_scaler) == 0 &&
      length(azurerm_role_assignment.sb_sender) == 1 &&
      azurerm_role_assignment.sb_sender[0].role_definition_name == "Azure Service Bus Data Sender" &&
      length(azurerm_role_assignment.sb_receiver_workers) + length(azurerm_role_assignment.sb_scaler_workers) == 0
    )
    error_message = "With worker pools on Service Bus the apps identity must hold Service Bus Data Sender alone: ca-api runs no job loop, so no namespace-wide Data Receiver and no queue Data Owner may be planned for it."
  }

  # Threat: SAS re-enabled to make the scaler work (ADR 0029).
  assert {
    condition     = azurerm_servicebus_namespace.this[0].local_auth_enabled == false
    error_message = "With worker pools on Service Bus the namespace must keep local_auth_enabled = false: managed identity only, no SAS."
  }

  # The routing env on ca-api and on each pool, from the same template local as the queue names.
  assert {
    condition = alltrue([
      for env in concat([module.api.env_value_sha256], [for app in values(module.worker_pool) : app.env_value_sha256]) :
      env["MASTERLY_SERVICEBUS_QUEUE_PER_POOL"] == sha256("true") &&
      env["MASTERLY_SERVICEBUS_QUEUE_TEMPLATE"] == sha256("masterly-jobs-{pool}-{mode}") &&
      env["MASTERLY_SERVICEBUS_QUEUE_TEMPLATE"] == sha256(local.servicebus_queue_template)
    ]) && length(module.worker_pool) == 2
    error_message = "ca-api and every pool must carry MASTERLY_SERVICEBUS_QUEUE_PER_POOL = \"true\" and MASTERLY_SERVICEBUS_QUEUE_TEMPLATE = the template the pool queues are named from."
  }

  # api v0.138.0 is the first image that reads the two routing keys (changelog.d/MAS-4707.md,
  # docs/scaling.md). Pools need the Key Vault, whose api image floor is that release, so the plan
  # refuses a tagged api image that would ignore the keys (identity.tf, api_image_floor; main.tf's
  # precondition). Compared as identity.tf compares versions, so a higher floor still passes.
  assert {
    condition = (
      sum([for i, p in split(".", coalesce(local.api_image_floor, "0.0.0")) : tonumber(p) * pow(1000000, 2 - i)]) >=
      sum([for i, p in split(".", "0.138.0") : tonumber(p) * pow(1000000, 2 - i)]) &&
      local.api_image_meets_floor
    )
    error_message = "With worker pools on Service Bus the api image floor must be v0.138.0 or later: the first image that reads MASTERLY_SERVICEBUS_QUEUE_PER_POOL and MASTERLY_SERVICEBUS_QUEUE_TEMPLATE."
  }

  # Run-to-completion kinds go to the continuous_worker queues: no app is told otherwise.
  assert {
    condition = alltrue([
      for names in concat(
        [module.api.env_names, module.frontend.env_names],
        [for app in values(module.worker_pool) : app.env_names],
        [for app in module.serve : app.env_names],
        [keys(local.migrate_env)],
      ) : !contains(names, "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS")
    ])
    error_message = "No app's env may carry MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS: run-to-completion kinds go to each pool's continuous_worker queue."
  }

  # The routing keys never reach ca-frontend, which publishes nothing.
  assert {
    condition = (
      !contains(module.frontend.env_names, "MASTERLY_SERVICEBUS_QUEUE_PER_POOL") &&
      !contains(module.frontend.env_names, "MASTERLY_SERVICEBUS_QUEUE_TEMPLATE")
    )
    error_message = "ca-frontend must carry no Service Bus routing key."
  }

  # A dead-letter alert per pool queue, as the masterly-jobs one, which stays.
  assert {
    condition = (
      length(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool) == 2 &&
      length(azurerm_monitor_metric_alert.servicebus_dead_letters) == 1 &&
      alltrue([
        for pool, queue in {
          core        = "masterly-jobs-core-continuous_worker"
          integration = "masterly-jobs-integration-continuous_worker"
        } :
        azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool[pool].name == "alert-masterly-servicebus-dead-letters-${pool}" &&
        azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool[pool].severity == 1 &&
        one(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool[pool].criteria).metric_name == "DeadletteredMessages" &&
        one(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool[pool].criteria).aggregation == "Maximum" &&
        one(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool[pool].criteria).threshold == 3 &&
        one(one(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool[pool].criteria).dimension).name == "EntityName" &&
        one(one(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool[pool].criteria).dimension).values == tolist([queue])
      ])
    )
    error_message = "Each pool queue must have its own dead-letter alert on its EntityName, at alert_servicebus_dead_letter_threshold, beside the masterly-jobs alert."
  }

  # Each pool's scale rule names its own queue on the module's namespace.
  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      length(module.worker_pool[pool].scale.custom_scale_rules) == 1 &&
      module.worker_pool[pool].scale.custom_scale_rules[0].custom_rule_type == "azure-servicebus" &&
      module.worker_pool[pool].scale.custom_scale_rules[0].metadata["queueName"] == "masterly-jobs-${pool}-continuous_worker" &&
      module.worker_pool[pool].scale.custom_scale_rules[0].metadata["messageCount"] == "1"
    ])
    error_message = "Each pool must have exactly one azure-servicebus scale rule, on its own queue, at workers_scale_messages_per_replica."
  }

  # Each pool's app waits for its queue and grants: the scale rule authenticates with them. Read
  # from the source, with comments stripped. The list is read up to its own closing line, as an
  # entry such as time_sleep.environment_move["workers"] carries a "]" of its own.
  assert {
    condition = alltrue([
      for a in ["azurerm_servicebus_queue.worker_pool", "module.worker_pool_grants"] :
      strcontains(replace(regex("(?s)depends_on = \\[(.*?)\\n  \\]", regex("(?s)\\nmodule \"worker_pool\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "${a},")
    ])
    error_message = "module.worker_pool must depend on the pool queues and on module.worker_pool_grants."
  }
}

# Diagnostics off: the pool queues and grants stay, the pool alerts go with the masterly-jobs one.
run "worker_pools_servicebus_alerts_follow_diagnostics" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    enable_diagnostics = false
  }

  assert {
    condition = (
      length(azurerm_monitor_metric_alert.servicebus_dead_letters_worker_pool) == 0 &&
      length(azurerm_monitor_metric_alert.servicebus_dead_letters) == 0 &&
      length(azurerm_servicebus_queue.worker_pool) == 2
    )
    error_message = "With diagnostics off no Service Bus dead-letter alert may be planned; the pool queues must still be."
  }
}

# --- Each pool's Service Bus grants and scale rule (applies) ---------------------------------------

run "worker_pools_servicebus_grants_scoped_to_own_queue" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  override_module {
    target  = module.apps_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-apps", principal_id = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", client_id = "aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-apps" }
  }

  override_module {
    target  = module.frontend_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-frontend", principal_id = "ffffffff-ffff-ffff-ffff-ffffffffffff", client_id = "ffffffff-ffff-ffff-ffff-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-frontend" }
  }

  override_module {
    target  = module.migrate_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-migrate", principal_id = "dddddddd-dddd-dddd-dddd-dddddddddddd", client_id = "dddddddd-dddd-dddd-dddd-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-migrate" }
  }

  override_module {
    target  = module.workers_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers", principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", client_id = "bbbbbbbb-bbbb-bbbb-bbbb-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers" }
  }

  override_module {
    target  = module.serve_identity
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-serve", principal_id = "5e5e5e5e-5e5e-5e5e-5e5e-5e5e5e5e5e5e", client_id = "5e5e5e5e-5e5e-5e5e-5e5e-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-serve" }
  }

  override_module {
    target  = module.worker_pool_identity["core"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core", principal_id = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", client_id = "c0c0c0c0-c0c0-c0c0-c0c0-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-core" }
  }

  override_module {
    target  = module.worker_pool_identity["integration"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-integration", principal_id = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a", client_id = "1a1a1a1a-1a1a-1a1a-1a1a-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-integration" }
  }

  # The overrides took: every scope below is distinct.
  assert {
    condition = length(distinct([
      azurerm_servicebus_namespace.this[0].id,
      azurerm_servicebus_queue.jobs[0].id,
      azurerm_servicebus_queue.worker_pool["core"].id,
      azurerm_servicebus_queue.worker_pool["integration"].id,
    ])) == 4
    error_message = "The namespace, masterly-jobs and each pool queue must have distinct ids in this run."
  }

  # Threat: one pool drains, dead-letters or purges another pool's signals. Every Receiver and Data
  # Owner assignment naming a pool's principal, in its own grants, the other pool's or the root's,
  # is on that pool's own queue: one of each, never the namespace, masterly-jobs or the other queue.
  assert {
    condition = alltrue([
      for pool, principal in { core = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", integration = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" } :
      sort([
        for ra in concat(
          module.worker_pool_grants["core"].role_assignments,
          module.worker_pool_grants["integration"].role_assignments,
        ) : "${ra.role_definition_name}|${ra.scope}" if ra.principal_id == principal && contains(["Azure Service Bus Data Receiver", "Azure Service Bus Data Owner"], ra.role_definition_name)
        ]) == sort([
        "Azure Service Bus Data Receiver|${azurerm_servicebus_queue.worker_pool[pool].id}",
        "Azure Service Bus Data Owner|${azurerm_servicebus_queue.worker_pool[pool].id}",
      ])
    ])
    error_message = "Each pool's identity must hold Azure Service Bus Data Receiver and Data Owner on its own queue alone: never the namespace, masterly-jobs or the other pool's queue."
  }

  assert {
    condition = length([
      for ra in concat(
        module.worker_pool_grants["core"].role_assignments,
        module.worker_pool_grants["integration"].role_assignments,
        ) : ra if contains(["Azure Service Bus Data Receiver", "Azure Service Bus Data Owner"], ra.role_definition_name) && (
        ra.scope == azurerm_servicebus_namespace.this[0].id ||
        ra.scope == azurerm_servicebus_queue.jobs[0].id ||
        ra.principal_id == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0" && ra.scope == azurerm_servicebus_queue.worker_pool["integration"].id ||
        ra.principal_id == "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" && ra.scope == azurerm_servicebus_queue.worker_pool["core"].id
      )
    ]) == 0
    error_message = "No pool's Receiver or Data Owner may be on the namespace, on masterly-jobs or on the other pool's queue."
  }

  # Threat: a pool gains a namespace-wide right beyond publishing. The only role any pool identity
  # holds at the namespace's scope, or at any scope that is not one of its namespace's queues, among
  # the Service Bus roles, is Data Sender on the namespace.
  assert {
    condition = alltrue([
      for pool, principal in { core = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", integration = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" } :
      [
        for ra in module.worker_pool_grants[pool].role_assignments : ra.role_definition_name
        if ra.scope == azurerm_servicebus_namespace.this[0].id
      ] == ["Azure Service Bus Data Sender"] &&
      length([
        for ra in module.worker_pool_grants[pool].role_assignments : ra
        if startswith(ra.role_definition_name, "Azure Service Bus") && ra.scope != azurerm_servicebus_namespace.this[0].id && ra.scope != azurerm_servicebus_queue.worker_pool[pool].id
      ]) == 0 &&
      length([for ra in module.worker_pool_grants[pool].role_assignments : ra if startswith(ra.role_definition_name, "Azure Service Bus")]) == 3 &&
      alltrue([for ra in module.worker_pool_grants[pool].role_assignments : ra.principal_id == principal])
    ])
    error_message = "The only namespace-scoped role a pool's identity may hold is Azure Service Bus Data Sender; its other two Service Bus roles must be on its own queue."
  }

  # No root grant (the apps' and ca-workers' Sender, Receiver and scaler roles) names a pool.
  assert {
    condition = length([
      for ra in concat(
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers,
        azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
      ) : ra if contains(["c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a"], ra.principal_id)
    ]) == 0
    error_message = "No root Service Bus role assignment may name a pool's identity."
  }

  # Threat: ca-api's identity, off the job loop, can still drain every pool's queue. Among every
  # Service Bus role assignment in the module, the root's and each pool's, the only one naming the
  # apps principal is Data Sender on the namespace: no Receiver or Data Owner at any scope.
  assert {
    condition = (
      [
        for ra in concat(
          azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers,
          azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
        ) : "${ra.role_definition_name}|${ra.scope}" if ra.principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
      ] == ["Azure Service Bus Data Sender|${azurerm_servicebus_namespace.this[0].id}"] &&
      length([
        for ra in concat(
          module.worker_pool_grants["core"].role_assignments,
          module.worker_pool_grants["integration"].role_assignments,
        ) : ra if ra.principal_id == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
      ]) == 0 &&
      length(azurerm_role_assignment.sb_receiver) == 0
    )
    error_message = "With worker pools the apps identity's only Service Bus role must be Data Sender on the namespace: it may hold no Data Receiver or Data Owner at any scope."
  }

  # Threat: a pool scales on another pool's load, or authenticates as another identity. Each pool's
  # one rule names the module's namespace, its own queue and its own identity.
  assert {
    condition = alltrue([
      for pool, id in {
        core        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core"
        integration = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-integration"
      } :
      length([for r in module.worker_pool[pool].scale.custom_scale_rules : r if r.custom_rule_type == "azure-servicebus"]) == 1 &&
      length(module.worker_pool[pool].scale.custom_scale_rules) == 1 &&
      module.worker_pool[pool].scale.custom_scale_rules[0].custom_rule_type == "azure-servicebus" &&
      module.worker_pool[pool].scale.custom_scale_rules[0].metadata["queueName"] == azurerm_servicebus_queue.worker_pool[pool].name &&
      module.worker_pool[pool].scale.custom_scale_rules[0].metadata["namespace"] == azurerm_servicebus_namespace.this[0].name &&
      module.worker_pool[pool].scale.custom_scale_rules[0].identity_id == id &&
      module.worker_pool[pool].scale.custom_scale_rules[0].identity_id == module.worker_pool_identity[pool].id
    ])
    error_message = "Each pool must have exactly one azure-servicebus scale rule, on the module's namespace and its own queue, as its own identity."
  }

  # Each pool names its own identity's client id, and ca-api the apps identity's; all three carry
  # the same routing env.
  assert {
    condition = (
      module.worker_pool["core"].env_value_sha256["AZURE_CLIENT_ID"] == sha256("c0c0c0c0-c0c0-c0c0-c0c0-cccccccccccc") &&
      module.worker_pool["integration"].env_value_sha256["AZURE_CLIENT_ID"] == sha256("1a1a1a1a-1a1a-1a1a-1a1a-cccccccccccc") &&
      module.api.env_value_sha256["AZURE_CLIENT_ID"] == sha256("aaaaaaaa-aaaa-aaaa-aaaa-cccccccccccc") &&
      alltrue([
        for app in ["api", "core", "integration"] :
        (app == "api" ? module.api.env_value_sha256 : module.worker_pool[app].env_value_sha256)["MASTERLY_SERVICEBUS_QUEUE_PER_POOL"] == sha256("true") &&
        (app == "api" ? module.api.env_value_sha256 : module.worker_pool[app].env_value_sha256)["MASTERLY_SERVICEBUS_QUEUE_TEMPLATE"] == sha256("masterly-jobs-{pool}-{mode}") &&
        !contains(app == "api" ? module.api.env_names : module.worker_pool[app].env_names, "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS")
      ])
    )
    error_message = "Each pool's AZURE_CLIENT_ID must be its own identity's client id, ca-api's the apps identity's, and all three must carry the same per-pool routing env and no MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS."
  }

  # Threat: SAS re-enabled to make the scaler work (ADR 0029).
  assert {
    condition     = azurerm_servicebus_namespace.this[0].local_auth_enabled == false
    error_message = "The namespace must keep local_auth_enabled = false."
  }
}
