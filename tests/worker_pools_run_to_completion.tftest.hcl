# The worker pools' run_to_completion jobs (ADR 0102 A2): per pool that sets run_to_completion, a
# queue masterly-jobs-<pool>-run_to_completion named from the backend's template (main.tf), an
# event-triggered job caj-workers-<pool>-rtc as the pool's identity (workers.tf), Data Receiver and
# Data Owner on that queue alone (modules/worker-pool-grants), and MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS
# on ca-api, every pool and every job (main.tf). Off by default: worker_pools_servicebus.tftest.hcl
# covers the pools without it.
#
# The grants run applies, last in the file, for the reason worker_pools_servicebus.tftest.hcl gives:
# the grants' scopes and the identity ids are computed, so at plan they are unknown on Terraform
# 1.10. The namespace and every queue have distinct ids, and each pool identity a distinct
# principal, so a grant on the namespace or on another queue fails.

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

  # The app secrets role gets an id of its own, so a grant of it is told apart.
  override_resource {
    target = azurerm_role_definition.app_secrets
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000001"
    }
  }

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

  # Pools on Service Bus, without run_to_completion: the default.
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

# Each queue's own id: the continuous_worker queues and the run_to_completion queues.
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

override_resource {
  target = azurerm_servicebus_queue.worker_pool_run_to_completion["core"]
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ServiceBus/namespaces/sb-masterly-a1b2c3/queues/masterly-jobs-core-run_to_completion"
  }
}

override_resource {
  target = azurerm_servicebus_queue.worker_pool_run_to_completion["integration"]
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ServiceBus/namespaces/sb-masterly-a1b2c3/queues/masterly-jobs-integration-run_to_completion"
  }
}

# --- Off by default -------------------------------------------------------------------------------

# AC: pools on Service Bus without run_to_completion plan no job, no run_to_completion queue and no
# routing key on any app.
run "worker_pools_run_to_completion_off_by_default" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  assert {
    condition = (
      length(azurerm_container_app_job.worker_pool_run_to_completion) == 0 &&
      length(azapi_update_resource.worker_pool_run_to_completion_trigger) == 0 &&
      length(azurerm_servicebus_queue.worker_pool_run_to_completion) == 0 &&
      length(local.worker_pools_run_to_completion) == 0 &&
      length(local.worker_pools_run_to_completion_queue_names) == 0 &&
      length(azurerm_container_app_job.migrate) == 1 &&
      azurerm_container_app_job.migrate[0].name == "caj-migrate" &&
      length(azurerm_servicebus_queue.worker_pool) == 2
    )
    error_message = "Without run_to_completion no caj-workers-<pool>-rtc job and no masterly-jobs-<pool>-run_to_completion queue may be planned; the pools' continuous_worker queues and caj-migrate stay."
  }

  assert {
    condition = alltrue([
      for names in concat(
        [module.api.env_names, module.frontend.env_names, keys(local.migrate_env)],
        [for app in values(module.worker_pool) : app.env_names],
      ) : !contains(names, "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS")
    ]) && length(local.worker_pools_run_to_completion_env) == 0 && length(module.worker_pool) == 2
    error_message = "Without run_to_completion neither ca-api nor any pool may carry MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS."
  }

  # Each pool's grants module plans no run_to_completion pair: one Receiver and one Data Owner, on
  # the continuous_worker queue, as before. Counted, as the scopes are unknown at plan: AcrPull, Key
  # Vault Secrets User and the three Service Bus roles each, with core's three signing keys grants and
  # integration's ACS email sender, delivery reader and erasure secret reader.
  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      length(module.worker_pool_grants[pool].role_assignments) == 8
    ])
    error_message = "Without run_to_completion each pool must hold exactly eight role assignments: no run_to_completion Receiver or Data Owner."
  }
}

# The same with no pools at all, where ca-workers runs the loop.
run "worker_pools_run_to_completion_off_without_pools" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools   = {}
    enable_workers = true
  }

  assert {
    condition = (
      length(azurerm_container_app_job.worker_pool_run_to_completion) == 0 &&
      length(azurerm_servicebus_queue.worker_pool_run_to_completion) == 0 &&
      !contains(module.api.env_names, "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS") &&
      !contains(module.workers[0].env_names, "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS")
    )
    error_message = "With worker_pools = {} no run_to_completion job or queue may be planned, and neither ca-api nor ca-workers may carry MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS."
  }
}

# --- On for core alone (plan) ---------------------------------------------------------------------

run "worker_pools_run_to_completion_on_core" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 7200, max_executions = 2 }
      }
      integration = { min_replicas = 1, max_replicas = 3, cpu = 1, memory = "2Gi" }
    }
  }

  # AC: exactly one job and one queue, for core.
  assert {
    condition = (
      length(azurerm_container_app_job.worker_pool_run_to_completion) == 1 &&
      keys(azurerm_container_app_job.worker_pool_run_to_completion) == ["core"] &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].name == "caj-workers-core-rtc" &&
      length(azurerm_servicebus_queue.worker_pool_run_to_completion) == 1 &&
      keys(azurerm_servicebus_queue.worker_pool_run_to_completion) == ["core"] &&
      azurerm_servicebus_queue.worker_pool_run_to_completion["core"].name == "masterly-jobs-core-run_to_completion" &&
      azurerm_servicebus_queue.worker_pool_run_to_completion["core"].name == replace(replace(local.servicebus_queue_template, "{pool}", "core"), "{mode}", "run_to_completion")
    )
    error_message = "With run_to_completion on core alone there must be exactly one job, caj-workers-core-rtc, and one queue, masterly-jobs-core-run_to_completion, named from the queue template."
  }

  # The run_to_completion queue has the continuous_worker queues' delivery settings.
  assert {
    condition = (
      azurerm_servicebus_queue.worker_pool_run_to_completion["core"].max_delivery_count == 10 &&
      azurerm_servicebus_queue.worker_pool_run_to_completion["core"].dead_lettering_on_message_expiration == true &&
      azurerm_servicebus_queue.worker_pool_run_to_completion["core"].lock_duration == "PT5M"
    )
    error_message = "The run_to_completion queue must match the pool queues: max_delivery_count 10, dead-lettering on expiry, lock_duration PT5M."
  }

  # AC: the job runs one signal of core's to completion, with the input's timeout.
  assert {
    condition = (
      azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].command == tolist(["python", "-m", "masterly_app.workers", "--run-one", "--pool", "core"]) &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].replica_timeout_in_seconds == 7200 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].replica_retry_limit == 0 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].image == "masterly.azurecr.io/release/api:v0.138.0"
    )
    error_message = "caj-workers-core-rtc must run [\"python\",\"-m\",\"masterly_app.workers\",\"--run-one\",\"--pool\",\"core\"] on the pool's image, with replica_timeout_in_seconds from the input and no replica retry."
  }

  # One execution per signal, at most max_executions at once; cpu and memory default to the pool's.
  assert {
    condition = (
      length(azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config) == 1 &&
      length(azurerm_container_app_job.worker_pool_run_to_completion["core"].schedule_trigger_config) == 0 &&
      length(azurerm_container_app_job.worker_pool_run_to_completion["core"].manual_trigger_config) == 0 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].parallelism == 1 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].replica_completion_count == 1 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].min_executions == 0 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].max_executions == 2 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].cpu == 0.5 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].memory == "1Gi"
    )
    error_message = "caj-workers-core-rtc must be event-triggered, one execution per message (parallelism 1, completion count 1), from 0 to max_executions, at the pool's cpu and memory."
  }

  # AC: the job runs as the pool's identity, id-<prefix>-workers-core.
  assert {
    condition = (
      module.worker_pool_identity["core"].name == "id-masterly-workers-core" &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].identity[0].type == "UserAssigned" &&
      length(azurerm_container_app_job.worker_pool_run_to_completion["core"].identity[0].identity_ids) == 1
    )
    error_message = "caj-workers-core-rtc must run as one user-assigned identity, the core pool's (id-masterly-workers-core)."
  }

  # Threat: the job drains the continuous_worker queue. Its trigger has one rule, on the
  # run_to_completion queue alone, and each pool app's pool-queue rule still names its
  # continuous_worker queue alone.
  assert {
    condition = (
      azurerm_servicebus_queue.worker_pool_run_to_completion["core"].name != azurerm_servicebus_queue.worker_pool["core"].name &&
      length(azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].rules) == 1 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].rules[0].custom_rule_type == "azure-servicebus" &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].rules[0].metadata["queueName"] == "masterly-jobs-core-run_to_completion" &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].rules[0].metadata["queueName"] == azurerm_servicebus_queue.worker_pool_run_to_completion["core"].name &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].rules[0].metadata["messageCount"] == "1"
    )
    error_message = "caj-workers-core-rtc's trigger must have exactly one azure-servicebus rule, on masterly-jobs-core-run_to_completion, which must differ from the continuous_worker queue."
  }

  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      length(module.worker_pool[pool].scale.custom_scale_rules) == 1 &&
      module.worker_pool[pool].scale.custom_scale_rules[0].name == "pool-queue" &&
      module.worker_pool[pool].scale.custom_scale_rules[0].metadata["queueName"] == "masterly-jobs-${pool}-continuous_worker"
    ])
    error_message = "Each pool app's only scale rule must stay pool-queue, on its continuous_worker queue alone."
  }

  # AC (routing): one value, "core", on ca-api, both pools and the job; never ca-frontend.
  assert {
    condition = (
      module.api.env_value_sha256["MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS"] == sha256("core") &&
      module.worker_pool["core"].env_value_sha256["MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS"] == sha256("core") &&
      module.worker_pool["integration"].env_value_sha256["MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS"] == sha256("core") &&
      [
        for e in azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].env : e.value
        if e.name == "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS"
      ] == ["core"] &&
      !contains(module.frontend.env_names, "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS") &&
      !contains(keys(local.migrate_env), "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS")
    )
    error_message = "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS must be \"core\" on ca-api, ca-workers-core, ca-workers-integration and caj-workers-core-rtc, and absent from ca-frontend and caj-migrate."
  }

  # The job carries the pool's env and secret-sourced env, names and all.
  assert {
    condition = (
      toset([for e in azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].env : e.name if e.secret_name == null]) == toset(module.worker_pool["core"].env_names) &&
      toset([for e in azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].env : e.name if e.secret_name != null]) == toset(keys(local.worker_pools_env_secret_refs["core"]))
    )
    error_message = "caj-workers-core-rtc must carry exactly the core pool's env and secret-sourced env."
  }
}

# --- On for both pools (plan) ---------------------------------------------------------------------

run "worker_pools_run_to_completion_on_both_pools" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 3600, max_executions = 1 }
      }
      integration = {
        min_replicas      = 1, max_replicas = 3, cpu = 1, memory = "2Gi"
        run_to_completion = { replica_timeout_in_seconds = 901, max_executions = 3, cpu = 2, memory = "4Gi" }
      }
    }
  }

  # AC: two jobs and two run_to_completion queues, one per pool.
  assert {
    condition = (
      length(azurerm_container_app_job.worker_pool_run_to_completion) == 2 &&
      length(azurerm_servicebus_queue.worker_pool_run_to_completion) == 2 &&
      alltrue([
        for pool in ["core", "integration"] :
        azurerm_container_app_job.worker_pool_run_to_completion[pool].name == "caj-workers-${pool}-rtc" &&
        azurerm_servicebus_queue.worker_pool_run_to_completion[pool].name == "masterly-jobs-${pool}-run_to_completion" &&
        azurerm_container_app_job.worker_pool_run_to_completion[pool].template[0].container[0].command == tolist(["python", "-m", "masterly_app.workers", "--run-one", "--pool", pool]) &&
        length(azurerm_container_app_job.worker_pool_run_to_completion[pool].event_trigger_config[0].scale[0].rules) == 1 &&
        azurerm_container_app_job.worker_pool_run_to_completion[pool].event_trigger_config[0].scale[0].rules[0].metadata["queueName"] == "masterly-jobs-${pool}-run_to_completion"
      ])
    )
    error_message = "With run_to_completion on both pools there must be two jobs, caj-workers-<pool>-rtc, and two queues, masterly-jobs-<pool>-run_to_completion, each job triggered by its own pool's queue."
  }

  # The job's own cpu and memory where the input sets them; each pool's max_executions and timeout.
  assert {
    condition = (
      azurerm_container_app_job.worker_pool_run_to_completion["integration"].template[0].container[0].cpu == 2 &&
      azurerm_container_app_job.worker_pool_run_to_completion["integration"].template[0].container[0].memory == "4Gi" &&
      azurerm_container_app_job.worker_pool_run_to_completion["integration"].replica_timeout_in_seconds == 901 &&
      azurerm_container_app_job.worker_pool_run_to_completion["integration"].event_trigger_config[0].scale[0].max_executions == 3 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].replica_timeout_in_seconds == 3600 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].max_executions == 1
    )
    error_message = "Each job must take its pool's replica_timeout_in_seconds and max_executions, and run_to_completion's cpu and memory where set."
  }

  # The pool list is sorted and comma-separated, the same on every app and job.
  assert {
    condition = alltrue(concat(
      [for env in concat([module.api.env_value_sha256], [for app in values(module.worker_pool) : app.env_value_sha256]) : env["MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS"] == sha256("core,integration")],
      [for job in values(azurerm_container_app_job.worker_pool_run_to_completion) : [for e in job.template[0].container[0].env : e.value if e.name == "MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS"] == ["core,integration"]],
    ))
    error_message = "With both pools set, MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS must be \"core,integration\" on ca-api, every pool and every job."
  }
}

# --- With a CA bundle (plan) ----------------------------------------------------------------------

# The job's init container logs one fixed line once the bundle is written, as the apps' does.
run "worker_pools_run_to_completion_announces_the_ca_bundle" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    ca_bundle_pem = "-----BEGIN CERTIFICATE-----\nMIIBtest\n-----END CERTIFICATE-----\n"
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 7200, max_executions = 2 }
      }
    }
  }

  assert {
    condition = (
      length(azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].init_container) == 1 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].init_container[0].command == tolist(["/bin/sh", "-c", "umask 077 && cat /etc/ssl/certs/ca-certificates.crt > \"/mnt/secrets/ca-bundle/ca-bundle.pem\" && printf '%s\n' \"$MASTERLY_FILE_CONTENT\" >> \"/mnt/secrets/ca-bundle/ca-bundle.pem\" && printf '%s\n' \"ca-bundle-init: wrote /mnt/secrets/ca-bundle/ca-bundle.pem\""])
    )
    error_message = "The run_to_completion job's ca-bundle-init command must write the bundle and then one fixed line to stdout, never the content."
  }
}

# --- Refusals -------------------------------------------------------------------------------------

# Threat: a replica timeout at or below the 900-second lease lets the reaper requeue a running job
# into a second execution.
run "worker_pools_run_to_completion_refuses_timeout_at_the_lease" {
  command = plan

  # As worker_pools.tftest.hcl's production refusals: the gate on, so only the intended variable
  # refusal can fail.
  variables {
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 900, max_executions = 1 }
      }
    }
  }

  expect_failures = [var.worker_pools]
}

# One second over the lease plans.
run "worker_pools_run_to_completion_timeout_over_the_lease_plans" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 901, max_executions = 1 }
      }
    }
  }

  assert {
    condition = (
      local.worker_pool_job_lease_seconds == 900 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].replica_timeout_in_seconds == 901
    )
    error_message = "A replica_timeout_in_seconds of 901, one second over the 900-second lease, must plan."
  }

  # Each refusal's message names the input and the reason. Read from the source.
  assert {
    condition = (
      strcontains(file("${path.module}/workers.tf"), "error_message = \"worker_pools.<pool>.run_to_completion.replica_timeout_in_seconds must be greater than the job lease, ") &&
      strcontains(file("${path.module}/workers.tf"), "error_message = \"worker_pools.<pool>.run_to_completion requires enable_service_bus = true: the run_to_completion job is triggered by its pool's Service Bus queue, and the polling binding has none.")
    )
    error_message = "Each run_to_completion refusal must name worker_pools.<pool>.run_to_completion and the reason."
  }
}

run "worker_pools_run_to_completion_refused_on_the_polling_binding" {
  command = plan

  variables {
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    enable_service_bus         = false
    servicebus_sku             = null
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 3600, max_executions = 1 }
      }
    }
  }

  expect_failures = [var.worker_pools]
}

run "worker_pools_run_to_completion_refuses_zero_executions" {
  command = plan

  variables {
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 3600, max_executions = 0 }
      }
    }
  }

  expect_failures = [var.worker_pools]
}

# --- Grants, identity and trigger authentication (applies) -----------------------------------------

run "worker_pools_run_to_completion_grants_and_trigger" {
  command         = apply
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools = {
      core = {
        min_replicas      = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi"
        run_to_completion = { replica_timeout_in_seconds = 7200, max_executions = 2 }
      }
      integration = { min_replicas = 1, max_replicas = 3, cpu = 1, memory = "2Gi" }
    }
  }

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
      azurerm_servicebus_queue.worker_pool_run_to_completion["core"].id,
    ])) == 5
    error_message = "The namespace, masterly-jobs and each pool queue must have distinct ids in this run."
  }

  # AC: the job runs as id-masterly-workers-core alone.
  assert {
    condition = (
      toset(azurerm_container_app_job.worker_pool_run_to_completion["core"].identity[0].identity_ids) == toset(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core"]) &&
      one(azurerm_container_app_job.worker_pool_run_to_completion["core"].registry).identity == module.worker_pool_identity["core"].id &&
      [for e in azurerm_container_app_job.worker_pool_run_to_completion["core"].template[0].container[0].env : e.value if e.name == "AZURE_CLIENT_ID"] == ["c0c0c0c0-c0c0-c0c0-c0c0-cccccccccccc"]
    )
    error_message = "caj-workers-core-rtc must run as, pull as and name AZURE_CLIENT_ID of the core pool's identity, id-masterly-workers-core, alone."
  }

  # Threat: the job's identity reaches beyond its queue. The core pool's Receiver and Data Owner
  # are on its continuous_worker queue and on its run_to_completion queue, one of each on each, and
  # nowhere else; the integration pool's do not touch the run_to_completion queue.
  assert {
    condition = (
      sort([
        for ra in module.worker_pool_grants["core"].role_assignments : "${ra.role_definition_name}|${ra.scope}"
        if contains(["Azure Service Bus Data Receiver", "Azure Service Bus Data Owner"], ra.role_definition_name)
        ]) == sort([
        "Azure Service Bus Data Receiver|${azurerm_servicebus_queue.worker_pool["core"].id}",
        "Azure Service Bus Data Owner|${azurerm_servicebus_queue.worker_pool["core"].id}",
        "Azure Service Bus Data Receiver|${azurerm_servicebus_queue.worker_pool_run_to_completion["core"].id}",
        "Azure Service Bus Data Owner|${azurerm_servicebus_queue.worker_pool_run_to_completion["core"].id}",
      ]) &&
      length([
        for ra in module.worker_pool_grants["integration"].role_assignments : ra
        if ra.scope == azurerm_servicebus_queue.worker_pool_run_to_completion["core"].id
      ]) == 0
    )
    error_message = "The core pool's identity must hold Data Receiver and Data Owner on its run_to_completion queue alone, beside its continuous_worker queue pair; no other pool may hold a role on that queue."
  }

  # No new namespace-scope assignment: the only namespace-scoped role a pool holds is still Data
  # Sender, and no root grant names a pool's identity.
  assert {
    condition = alltrue([
      for pool, principal in { core = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", integration = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" } :
      [
        for ra in module.worker_pool_grants[pool].role_assignments : ra.role_definition_name
        if ra.scope == azurerm_servicebus_namespace.this[0].id
      ] == ["Azure Service Bus Data Sender"] &&
      alltrue([for ra in module.worker_pool_grants[pool].role_assignments : ra.principal_id == principal])
      ]) && length([
      for ra in concat(
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers,
        azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
      ) : ra if contains(["c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a"], ra.principal_id)
    ]) == 0
    error_message = "A pool's only namespace-scoped role must stay Azure Service Bus Data Sender, and no root Service Bus grant may name a pool's identity."
  }

  # Threat: the job runs with more than the pool's grants. No pool holds the app secrets role or a
  # vault-wide write role.
  assert {
    condition = length([
      for ra in concat(
        module.worker_pool_grants["core"].role_assignments,
        module.worker_pool_grants["integration"].role_assignments,
        ) : ra if(
        ra.role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000001" ||
        contains(["Key Vault Secrets Officer", "Key Vault Crypto Officer", "Key Vault Administrator"], ra.role_definition_name)
      )
    ]) == 0
    error_message = "No pool's identity, and so no run_to_completion job, may hold the app secrets role, Key Vault Secrets Officer, Crypto Officer or Administrator."
  }

  # Threat: a secret in the trigger. The job's one rule carries no authentication secret; the azapi
  # patch on that job, the only other writer of its trigger, writes the same one rule with the
  # pool's identity and no `auth`; and the namespace keeps SAS off.
  assert {
    condition = (
      length(azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].rules[0].authentication) == 0 &&
      azurerm_container_app_job.worker_pool_run_to_completion["core"].event_trigger_config[0].scale[0].rules[0].metadata["namespace"] == azurerm_servicebus_namespace.this[0].name &&
      length(azapi_update_resource.worker_pool_run_to_completion_trigger) == 1 &&
      azapi_update_resource.worker_pool_run_to_completion_trigger["core"].type == "Microsoft.App/jobs@2026-07-01" &&
      azapi_update_resource.worker_pool_run_to_completion_trigger["core"].resource_id == azurerm_container_app_job.worker_pool_run_to_completion["core"].id &&
      length(azapi_update_resource.worker_pool_run_to_completion_trigger["core"].body.properties.configuration.eventTriggerConfig.scale.rules) == 1 &&
      azapi_update_resource.worker_pool_run_to_completion_trigger["core"].body.properties.configuration.eventTriggerConfig.scale.rules[0].identity == module.worker_pool_identity["core"].id &&
      azapi_update_resource.worker_pool_run_to_completion_trigger["core"].body.properties.configuration.eventTriggerConfig.scale.rules[0].identity == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core" &&
      azapi_update_resource.worker_pool_run_to_completion_trigger["core"].body.properties.configuration.eventTriggerConfig.scale.rules[0].metadata.queueName == azurerm_servicebus_queue.worker_pool_run_to_completion["core"].name &&
      azapi_update_resource.worker_pool_run_to_completion_trigger["core"].body.properties.configuration.eventTriggerConfig.scale.rules[0].metadata.namespace == azurerm_servicebus_namespace.this[0].name &&
      sort(keys(azapi_update_resource.worker_pool_run_to_completion_trigger["core"].body.properties.configuration.eventTriggerConfig.scale.rules[0])) == sort(["identity", "metadata", "name", "type"]) &&
      azurerm_servicebus_namespace.this[0].local_auth_enabled == false
    )
    error_message = "caj-workers-core-rtc's trigger must carry no authentication secret: its one rule, on its run_to_completion queue and the module's namespace, must authenticate as the core pool's identity alone, and the namespace must keep SAS off."
  }

  # The identity patch is written again whenever the job is updated, and only after the grants.
  # Read from the source, with comments stripped.
  assert {
    condition = (
      strcontains(regex("(?s)\\nresource \"azapi_update_resource\" \"worker_pool_run_to_completion_trigger\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")), "replace_triggered_by = [azurerm_container_app_job.worker_pool_run_to_completion[each.key]]") &&
      strcontains(regex("(?s)\\nresource \"azapi_update_resource\" \"worker_pool_run_to_completion_trigger\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")), "depends_on = [module.worker_pool_grants]")
    )
    error_message = "The trigger's identity patch must be replaced with every update of its job, and depend on module.worker_pool_grants."
  }

  # The job's secrets are exactly the pool's Key Vault references, resolved as the pool's identity;
  # none is a Service Bus connection string or SAS key.
  assert {
    condition = (
      sort([for s in azurerm_container_app_job.worker_pool_run_to_completion["core"].secret : s.name]) == sort(keys(local.worker_pool_vault_secret_refs["core"])) &&
      alltrue([for s in azurerm_container_app_job.worker_pool_run_to_completion["core"].secret : s.identity == module.worker_pool_identity["core"].id && s.key_vault_secret_id != null]) &&
      length([
        for s in azurerm_container_app_job.worker_pool_run_to_completion["core"].secret : s.name
        if length(regexall("(?i)servicebus|service-bus|connection|sas", s.name)) > 0
      ]) == 0
    )
    error_message = "caj-workers-core-rtc's secrets must be exactly the core pool's Key Vault references, resolved as its identity, with no Service Bus connection string or SAS key."
  }

  # The job waits for the pool's grants and its queue: its trigger authenticates with the Data
  # Owner grant. Read from the source, with comments stripped.
  assert {
    condition = alltrue([
      for a in ["module.worker_pool_grants", "azurerm_servicebus_queue.worker_pool_run_to_completion"] :
      strcontains(replace(regex("(?s)depends_on = \\[(.*?)\\n  \\]", regex("(?s)\\nresource \"azurerm_container_app_job\" \"worker_pool_run_to_completion\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "${a},")
    ])
    error_message = "caj-workers-<pool>-rtc must depend on module.worker_pool_grants and on its run_to_completion queue."
  }
}
