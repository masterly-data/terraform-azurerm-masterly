# The opt-in worker pools (workers.tf, worker_pools; ADR 0102 A1, ADR 0120 §6): one Container App,
# ca-workers-<pool>, and one identity, id-<prefix>-workers-<pool>, per pool, each with its own row
# of grants (modules/worker-pool-grants). Off by default. This file runs on the polling binding;
# worker_pools_servicebus.tftest.hcl covers the pools' queues, Service Bus grants, scale rules and
# env on the Service Bus binding. The plan runs pin the default and the refusals; the run that
# applies pins each pool's identity, env, secret references and grants.
#
# The grants run applies, last in the file, for the reason workers_identity.tftest.hcl gives: the
# grants' scopes are computed, so at plan they are unknown on Terraform 1.10. Its identities are
# overridden there with a distinct principal per pool, and the vaults and role definitions with
# distinct ids, so a grant to the wrong pool, on the wrong vault or of the wrong role fails.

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

  # Each role the module defines gets an id of its own, so a grant names which one it is.
  override_resource {
    target = azurerm_role_definition.app_secrets
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000001"
    }
  }

  override_resource {
    target = azurerm_role_definition.signing_key_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000002"
    }
  }

  override_resource {
    target = azurerm_role_definition.signing_keys
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000003"
    }
  }

  override_resource {
    target = azurerm_role_definition.audit_head_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000004"
    }
  }

  # The delivery vault and its two roles (keyvault.tf), distinct from the others.
  override_resource {
    target = azurerm_key_vault.delivery
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3"
      vault_uri = "https://kvd-masterly-a1b2c3.vault.azure.net/"
    }
  }

  override_resource {
    target = azurerm_role_definition.delivery_writer
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000005"
    }
  }

  override_resource {
    target = azurerm_role_definition.delivery_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000006"
    }
  }

  # The erasure vault and its secret reader role (keyvault.tf), distinct from the others.
  override_resource {
    target = azurerm_key_vault.erasure
    values = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kve-masterly-a1b2c3"
      vault_uri = "https://kve-masterly-a1b2c3.vault.azure.net/"
    }
  }

  override_resource {
    target = azurerm_role_definition.erasure_secret_reader
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000007"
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
  enable_service_bus             = false
  email_acs_enabled              = true
  api_max_replicas               = 2
  postgres_sku_name              = "GP_Standard_D2ds_v5"
  postgres_zone_redundant_ha     = true
  postgres_backup_retention_days = 14
  migrations                     = "job"
  ingress_allowed_cidrs          = ["203.0.113.7/32"]

  worker_pools = {
    core        = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    integration = { min_replicas = 1, max_replicas = 2, cpu = 1, memory = "2Gi" }
  }
}

# The ACS resources' IDs are parsed by the provider; the role assignment needs only the scope.
override_module {
  target  = module.acs_email
  outputs = { communication_service_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly", endpoint = "https://acs-masterly.europe.communication.azure.com", sender_address = "DoNotReply@example.azurecomm.net" }
}

# AC: the default plans no pool, and ca-workers as before.
run "worker_pools_default_plans_no_pool" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools   = {}
    enable_workers = true
  }

  assert {
    condition = (
      length(module.worker_pool) == 0 &&
      length(module.worker_pool_identity) == 0 &&
      length(module.worker_pool_grants) == 0 &&
      length(local.worker_pools_env) == 0 &&
      length(local.worker_pool_vault_secret_refs) == 0 &&
      length(output.worker_pools_app_names) == 0 &&
      length(output.worker_pools_identity_principal_ids) == 0 &&
      length(module.workers) == 1
    )
    error_message = "With worker_pools = {} no pool app, pool identity or pool grant may be planned, and ca-workers must still be."
  }

  # The pools' health port reaches no other app, and ca-workers keeps its lack of a probe.
  assert {
    condition = (
      !contains(module.api.env_names, "MASTERLY_WORKER_HEALTH_PORT") &&
      !contains(module.workers[0].env_names, "MASTERLY_WORKER_HEALTH_PORT") &&
      module.workers[0].liveness_probe == null &&
      module.workers[0].readiness_probe == null
    )
    error_message = "MASTERLY_WORKER_HEALTH_PORT must be on the pool apps alone, and ca-workers must declare no probe."
  }

  # ca-api's probes keep their path, port and tolerances.
  assert {
    condition = (
      jsonencode(module.api.liveness_probe) == jsonencode({ path = "/healthz", port = 8001, initial_delay = 5, interval_seconds = 20, timeout = 10, failure_count_threshold = 24 }) &&
      jsonencode(module.api.readiness_probe) == jsonencode({ path = "/readyz", port = 8001, initial_delay = 5, interval_seconds = 10, timeout = 8, failure_count_threshold = 48, success_count_threshold = 1 })
    )
    error_message = "ca-api's probes must be unchanged."
  }
}

# The production shape with pools and without ca-workers plans, takes ca-api off the job loop, and
# names each pool's app and identity. Planned without the per-pool overrides, so the identity names
# are the module's own.
run "worker_pools_in_production_without_ca_workers" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  assert {
    condition = (
      length(output.worker_pools_app_names) == 2 &&
      output.worker_pools_app_names["core"] == "ca-workers-core" &&
      output.worker_pools_app_names["integration"] == "ca-workers-integration" &&
      module.worker_pool_identity["core"].name == "id-masterly-workers-core" &&
      module.worker_pool_identity["integration"].name == "id-masterly-workers-integration" &&
      length(module.workers) == 0
    )
    error_message = "Each pool must plan ca-workers-<pool> and id-<prefix>-workers-<pool>, and no ca-workers."
  }

  # Threat: ca-api and a pool both run the job loop.
  assert {
    condition     = module.api.env_value_sha256["MASTERLY_INPROCESS_WORKER"] == sha256("false")
    error_message = "With worker pools, ca-api must have MASTERLY_INPROCESS_WORKER = \"false\": a pool owns the job loop."
  }

  # The pools count as a dedicated worker: the backend secrets are written, and with the app roles
  # each pool signs in as masterly_workers.
  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      contains(local.install_secret_names, "workers-database-url") &&
      contains(module.worker_pool[pool].vault_backed_secret_names, "workers-database-url") &&
      module.worker_pool[pool].env_secret_refs["MASTERLY_DATABASE_URL"] == "workers-database-url" &&
      length(module.worker_pool[pool].value_secret_names) == 0
    ])
    error_message = "Each pool must read the masterly_workers DSN (workers-database-url) from the vault, as ca-workers would, and carry no value secret."
  }

  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      module.worker_pool[pool].ingress_enabled == false &&
      length(module.worker_pool[pool].scale.custom_scale_rules) == 0 &&
      module.worker_pool[pool].scale.termination_grace_period_seconds == 600 &&
      module.worker_pool[pool].image == "masterly.azurecr.io/release/api:v0.138.0"
      ]) && (
      module.worker_pool["integration"].scale.min_replicas == 1 &&
      module.worker_pool["integration"].scale.max_replicas == 2 &&
      module.worker_pool["integration"].cpu == 1 &&
      module.worker_pool["integration"].memory == "2Gi"
    )
    error_message = "Each pool must have no ingress and no scale rule, ca-workers' grace period, the api image by default, and its own replica bounds and size."
  }

  # The pool root's health port (ADR 0102 A6; backend docs/deploy.md "Pool worker probes"):
  # liveness on /healthz, readiness on /readyz, both on 8001, and the env var that opens it.
  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      jsonencode(module.worker_pool[pool].liveness_probe) == jsonencode({ path = "/healthz", port = 8001, initial_delay = 5, interval_seconds = 20, timeout = 10, failure_count_threshold = 24 }) &&
      jsonencode(module.worker_pool[pool].readiness_probe) == jsonencode({ path = "/readyz", port = 8001, initial_delay = 5, interval_seconds = 10, timeout = 8, failure_count_threshold = 48, success_count_threshold = 1 }) &&
      module.worker_pool[pool].env_value_sha256["MASTERLY_WORKER_HEALTH_PORT"] == sha256("8001")
    ])
    error_message = "Each pool must probe /healthz (liveness) and /readyz (readiness) on 8001 and set MASTERLY_WORKER_HEALTH_PORT = \"8001\"."
  }

  # Threat: the health port is unauthenticated; no pool app that declares a probe has an ingress.
  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      (module.worker_pool[pool].liveness_probe == null && module.worker_pool[pool].readiness_probe == null) ||
      module.worker_pool[pool].ingress_enabled == false
    ])
    error_message = "A pool app with a probe must have no ingress block: its health port is unauthenticated."
  }

  # Threat: a slow /readyz (up to 6s) reads as a probe timeout.
  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      module.worker_pool[pool].readiness_probe.timeout >= 7 &&
      module.worker_pool[pool].readiness_probe.timeout <= module.worker_pool[pool].readiness_probe.interval_seconds
    ])
    error_message = "A pool's readiness timeout must be at least 7s and no greater than its interval."
  }

  # Threat: a restart loop while a pool boots or its heartbeat is late. Every liveness tolerance is
  # set, and the budget (initial delay + threshold x interval) is at least ca-api's 485s.
  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      module.worker_pool[pool].liveness_probe.initial_delay != null &&
      module.worker_pool[pool].liveness_probe.interval_seconds != null &&
      module.worker_pool[pool].liveness_probe.timeout != null &&
      module.worker_pool[pool].liveness_probe.failure_count_threshold != null &&
      module.worker_pool[pool].liveness_probe.initial_delay + module.worker_pool[pool].liveness_probe.failure_count_threshold * module.worker_pool[pool].liveness_probe.interval_seconds >= 485
    ])
    error_message = "A pool's liveness probe must set every tolerance and keep a budget of at least 485s."
  }
}

# The vault needs a workers process (workers.tf, enable_workers), and the pools are one: demo with
# the vault, the pools and no ca-workers plans, and ca-api is off the job loop and on the vault's
# store. Threat (over-reach): a guard that read enable_workers alone would refuse this shape.
run "worker_pools_with_the_vault_and_without_ca_workers_plan_in_demo" {
  command = plan

  variables {
    mode           = "demo"
    migrations     = "start"
    enable_workers = false
  }

  assert {
    condition = (
      length(module.workers) == 0 &&
      length(module.worker_pool) == 2 &&
      length(azurerm_key_vault.this) == 1 &&
      module.api.env_value_sha256["MASTERLY_INPROCESS_WORKER"] == sha256("false") &&
      module.api.env_value_sha256["MASTERLY_SECRET_STORE"] == sha256("keyvault")
    )
    error_message = "In demo with the vault and both pools, no ca-workers may be planned, both pools must be, and ca-api must have MASTERLY_INPROCESS_WORKER = \"false\" and MASTERLY_SECRET_STORE = \"keyvault\"."
  }
}

# ADR 0120 §6: only core carries the install credential, as licence refresh and the fleet snapshot
# run there. Planned with all four install-credential inputs, which the preconditions require
# together.
run "worker_pools_install_credential_on_core_alone" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    license_issuer_url      = "https://cp.masterlydata.com/v1/licenses/refresh"
    telemetry_url           = "https://cp.masterlydata.com"
    telemetry_client_id     = "sa_01TEST"
    telemetry_client_secret = "s3cret"
  }

  # Threat: a compromised integration pool authenticates to Masterly's control plane as the install.
  assert {
    condition = length(setintersection(
      module.worker_pool["integration"].env_names,
      ["MASTERLY_TELEMETRY_CLIENT_ID", "MASTERLY_TELEMETRY_URL", "MASTERLY_LICENSE_ISSUER_URL"],
    )) == 0
    error_message = "ca-workers-integration must not carry MASTERLY_TELEMETRY_CLIENT_ID, MASTERLY_TELEMETRY_URL or MASTERLY_LICENSE_ISSUER_URL: only core holds the install credential."
  }

  assert {
    condition = (
      !contains(keys(module.worker_pool["integration"].env_secret_refs), "MASTERLY_TELEMETRY_CLIENT_SECRET") &&
      !contains(module.worker_pool["integration"].vault_backed_secret_names, "telemetry-client-secret") &&
      !contains(keys(module.worker_pool["integration"].secret_refs), "telemetry-client-secret")
    )
    error_message = "ca-workers-integration must not reference telemetry-client-secret, as a secret or as MASTERLY_TELEMETRY_CLIENT_SECRET: only core holds the install credential."
  }

  # Core keeps the credential and both URLs, with the input values.
  assert {
    condition = (
      module.worker_pool["core"].env_value_sha256["MASTERLY_TELEMETRY_CLIENT_ID"] == sha256("sa_01TEST") &&
      module.worker_pool["core"].env_value_sha256["MASTERLY_TELEMETRY_URL"] == sha256("https://cp.masterlydata.com") &&
      module.worker_pool["core"].env_value_sha256["MASTERLY_LICENSE_ISSUER_URL"] == sha256("https://cp.masterlydata.com/v1/licenses/refresh") &&
      module.worker_pool["core"].env_secret_refs["MASTERLY_TELEMETRY_CLIENT_SECRET"] == "telemetry-client-secret" &&
      contains(module.worker_pool["core"].vault_backed_secret_names, "telemetry-client-secret")
    )
    error_message = "ca-workers-core must carry the install credential: the client id, both URLs with the input values, and telemetry-client-secret as MASTERLY_TELEMETRY_CLIENT_SECRET."
  }

  # Threat: the filter drops more than the install credential (a DSN, the session or Redis secret),
  # and the integration pool fails at start.
  assert {
    condition = (
      jsonencode(module.worker_pool["integration"].env_names) == jsonencode(sort(setsubtract(
        module.worker_pool["core"].env_names,
        ["MASTERLY_TELEMETRY_CLIENT_ID", "MASTERLY_TELEMETRY_URL", "MASTERLY_LICENSE_ISSUER_URL"],
      ))) &&
      jsonencode(module.worker_pool["integration"].vault_backed_secret_names) == jsonencode(sort(setsubtract(
        module.worker_pool["core"].vault_backed_secret_names,
        ["telemetry-client-secret"],
      ))) &&
      jsonencode(sort(keys(module.worker_pool["integration"].env_secret_refs))) == jsonencode(sort(setsubtract(
        keys(module.worker_pool["core"].env_secret_refs),
        ["MASTERLY_TELEMETRY_CLIENT_SECRET"],
      )))
    )
    error_message = "ca-workers-integration's env, secrets and env secret references must equal core's minus exactly the install credential."
  }

  # ca-api keeps the credential, and the vault still writes its secret.
  assert {
    condition = (
      contains(local.install_secret_names, "telemetry-client-secret") &&
      module.api.env_secret_refs["MASTERLY_TELEMETRY_CLIENT_SECRET"] == "telemetry-client-secret" &&
      module.api.env_value_sha256["MASTERLY_TELEMETRY_CLIENT_ID"] == sha256("sa_01TEST")
    )
    error_message = "The vault must still write telemetry-client-secret, and ca-api must still carry the install credential."
  }
}

# Threat: the per-pool filter reaches ca-workers. Without pools, ca-workers and ca-api keep the
# install credential, and the vault still writes its secret.
run "worker_pools_unset_ca_workers_keeps_install_credential" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools            = {}
    enable_workers          = true
    license_issuer_url      = "https://cp.masterlydata.com/v1/licenses/refresh"
    telemetry_url           = "https://cp.masterlydata.com"
    telemetry_client_id     = "sa_01TEST"
    telemetry_client_secret = "s3cret"
  }

  assert {
    condition = alltrue([
      for app in [module.workers[0], module.api] :
      app.env_value_sha256["MASTERLY_TELEMETRY_CLIENT_ID"] == sha256("sa_01TEST") &&
      app.env_value_sha256["MASTERLY_TELEMETRY_URL"] == sha256("https://cp.masterlydata.com") &&
      app.env_value_sha256["MASTERLY_LICENSE_ISSUER_URL"] == sha256("https://cp.masterlydata.com/v1/licenses/refresh") &&
      app.env_secret_refs["MASTERLY_TELEMETRY_CLIENT_SECRET"] == "telemetry-client-secret" &&
      contains(app.vault_backed_secret_names, "telemetry-client-secret")
    ]) && contains(local.install_secret_names, "telemetry-client-secret")
    error_message = "Without pools, ca-workers and ca-api must carry the install credential (the client id, both URLs and telemetry-client-secret), and the vault must still write the secret."
  }
}

# A pool's image and command can be overridden.
run "worker_pools_image_and_command_override" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools = {
      core = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi", image = "masterly.azurecr.io/release/worker_core:v0.139.0", command = ["python", "-m", "masterly_app.apps.worker_core", "--once"] }
    }
  }

  assert {
    condition = (
      module.worker_pool["core"].image == "masterly.azurecr.io/release/worker_core:v0.139.0" &&
      jsonencode(module.worker_pool["core"].command) == jsonencode(["python", "-m", "masterly_app.apps.worker_core", "--once"]) &&
      length(module.worker_pool) == 1
    )
    error_message = "A pool's image and command inputs must reach its app."
  }
}

# Legacy Redis must give each pool its own policy, just as managed Redis does in the apply run.
run "worker_pools_legacy_redis_policy_per_identity" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    redis_offering = "cache"
  }

  override_module {
    target  = module.worker_pool_identity["core"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core", principal_id = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", client_id = "c0c0c0c0-c0c0-c0c0-c0c0-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-core" }
  }

  override_module {
    target  = module.worker_pool_identity["integration"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-integration", principal_id = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a", client_id = "1a1a1a1a-1a1a-1a1a-1a1a-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-integration" }
  }

  assert {
    condition = alltrue([
      for pool, principal in { core = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", integration = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" } :
      length(module.worker_pool_grants[pool].redis_access_policy_object_ids) == 1 &&
      module.worker_pool_grants[pool].redis_access_policy_object_ids[0] == principal
    ])
    error_message = "On Azure Cache for Redis, each pool must receive exactly one access policy naming its own principal."
  }
}

run "worker_pools_without_optional_grants" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    acr_id            = null
    email_acs_enabled = false
    redis_auth        = "key"
  }

  assert {
    condition = (
      length(module.worker_pool_grants["core"].role_assignments) == 4 &&
      length(module.worker_pool_grants["integration"].role_assignments) == 3 &&
      module.worker_pool_grants["integration"].role_assignments[0].role_definition_name == "Key Vault Secrets User" &&
      alltrue([for grants in values(module.worker_pool_grants) : length(grants.redis_access_policy_object_ids) == 0])
    )
    error_message = "Without acr_id or ACS, and with key-based Redis, pools must retain only vault reads (integration's on the delivery and erasure vaults too) and core's three signing grants, with no Redis access policy."
  }
}

# Threat: a pool's vault-scope Secrets User (and core's signing keys role) reads another identity's
# install-* secret: ca-frontend's, ca-api's, the migrate job's, or, for integration, the install
# credential's telemetry-client-secret. Each condition names exactly the pool's own install-* names.
run "worker_pools_vault_grants_read_only_their_own_install_secrets" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    license_issuer_url      = "https://cp.masterlydata.com/v1/licenses/refresh"
    telemetry_url           = "https://cp.masterlydata.com"
    telemetry_client_id     = "sa_01TEST"
    telemetry_client_secret = "s3cret"
  }

  # The main vault's grants are the conditioned ones: Key Vault Secrets User on every pool, and core's
  # signing keys role. The audit, delivery and erasure vaults hold no install-* secret, so the grants
  # on them have no condition.
  assert {
    condition = (
      length([for ra in module.worker_pool_grants["core"].role_assignments : ra if ra.condition != null]) == 2 &&
      length([for ra in module.worker_pool_grants["integration"].role_assignments : ra if ra.condition != null]) == 1 &&
      alltrue(flatten([
        for pool, grants in module.worker_pool_grants : [
          for ra in grants.role_assignments : (
            ra.condition_version == "2.0" &&
            sort(flatten(regexall("StringEquals 'install-([a-z0-9-]+)'", ra.condition))) == sort(local.worker_pools_secret_names[pool])
          ) if ra.condition != null
        ]
      ]))
    )
    error_message = "Every pool's Secrets User and core's signing keys grant must carry a version 2.0 condition naming exactly the pool's own install-* secrets."
  }

  assert {
    condition = (
      !contains(local.worker_pools_secret_names["integration"], local.install_credential_secret_name) &&
      contains(local.worker_pools_secret_names["core"], local.install_credential_secret_name) &&
      length([for ra in module.worker_pool_grants["core"].role_assignments : ra if strcontains(coalesce(ra.condition, "-"), "secrets/setSecret/action")]) == 1 &&
      length([for ra in module.worker_pool_grants["integration"].role_assignments : ra if strcontains(coalesce(ra.condition, "-"), "secrets/setSecret/action")]) == 0
    )
    error_message = "integration's condition must not admit the install credential's secret while core's does, and only core's signing keys grant, which holds setSecret, refuses install-* writes."
  }
}

# A supplied pull identity suppresses pool AcrPull grants even when acr_id is set.
run "worker_pools_shared_registry_identity" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    registry_identity_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-shared/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-registry-pull"
  }

  assert {
    condition = (
      length(module.worker_pool_grants["core"].role_assignments) == 4 &&
      length(module.worker_pool_grants["integration"].role_assignments) == 4 &&
      alltrue([
        for pool in values(module.worker_pool) :
        pool.registry.identity == var.registry_identity_id &&
        length(pool.user_assigned_identity_ids) == 2 &&
        pool.user_assigned_identity_ids[1] == var.registry_identity_id
      ])
    )
    error_message = "With registry_identity_id, pools must attach and pull with that identity and receive no AcrPull grant on their own identities."
  }
}

# --- Install-shape refusals ------------------------------------------------------------------------

# Production refusal runs use the gate so only the intended variable refusal can fail. worker_pools
# with enable_service_bus is accepted: worker_pools_servicebus.tftest.hcl plans it.

# In demo, where an explicit "start" plans without production's warning about it.
run "worker_pools_refused_with_entra_database_and_migrations_at_start" {
  command = plan

  variables {
    mode          = "demo"
    database_auth = "entra"
    migrations    = "start"
  }

  expect_failures = [var.worker_pools]
}

run "worker_pools_refused_with_entra_database_and_the_migrate_job" {
  command = plan

  variables {
    database_auth        = "entra"
    migrations           = "job"
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.worker_pools]
}

# Production requires the vault, so the vault-off shape is a demo one.
run "worker_pools_refused_without_the_key_vault" {
  command = plan

  variables {
    mode             = "demo"
    enable_key_vault = false
    migrations       = null
  }

  expect_failures = [var.worker_pools]
}

# Stated on enable_workers, whose production validation already reads worker_pools.
run "worker_pools_refused_with_ca_workers" {
  command = plan

  variables {
    enable_workers       = true
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
  }

  expect_failures = [var.enable_workers]
}

# --- Pool-field refusals ---------------------------------------------------------------------------

run "worker_pools_refuse_max_replicas_below_min_replicas" {
  command = plan

  variables {
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    worker_pools = {
      core = { min_replicas = 2, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    }
  }

  expect_failures = [var.worker_pools]
}

run "worker_pools_refuse_zero_min_replicas_in_production" {
  command = plan

  variables {
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    worker_pools = {
      core = { min_replicas = 0, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    }
  }

  expect_failures = [var.worker_pools]
}

run "worker_pools_refuse_a_pool_other_than_core_or_integration" {
  command = plan

  variables {
    builtin_auth_opt_out = null
    builtin_auth = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "22222222-2222-2222-2222-222222222222"
    }
    builtin_auth_client_secret = "test-only-not-a-secret"
    worker_pools = {
      ai = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
    }
  }

  expect_failures = [var.worker_pools]
}

# --- Placement bookkeeping -------------------------------------------------------------------------

# Threat: aca-<prefix> deleted from under a running pool. With the apps moved and the pools left on
# the runtime environment, the retire refusal names the pools, and a move of the pools waits as
# ca-workers' does.
run "worker_pools_on_the_runtime_environment_block_its_retirement" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    frontend_environment = "front"
    edge_environment     = "front"
    api_environment      = "app"
  }

  assert {
    condition     = contains(local.runtime_environment_workloads, "the worker pools' apps (worker_pools with workers_environment = \"runtime\")")
    error_message = "With the apps moved, the retire refusal must name the worker pools still on aca-<prefix>."
  }

  assert {
    condition     = contains(keys(local.environment_move_workloads), "worker_pools")
    error_message = "The pools must have their own environment move wait."
  }
}

# Threat: zone redundancy believed to protect a pool that runs one replica in one zone.
run "worker_pools_count_in_the_zone_redundancy_warning" {
  command = plan

  variables {
    environment_zone_redundant = true
    frontend_environment       = "front"
    edge_environment           = "front"
    api_environment            = "app"
    workers_environment        = "workers"
    worker_pools = {
      core        = { min_replicas = 1, max_replicas = 1, cpu = 0.5, memory = "1Gi" }
      integration = { min_replicas = 2, max_replicas = 2, cpu = 1, memory = "2Gi" }
    }
  }

  expect_failures = [check.environment_zone_redundancy_needs_two_replicas, check.builtin_auth_opted_out_in_production]

  assert {
    condition = (
      contains(local.zone_redundant_single_replica_apps, "ca-workers-core (worker_pools.core.min_replicas = 1)") &&
      length([for app in local.zone_redundant_single_replica_apps : app if startswith(app, "ca-workers-integration")]) == 0
    )
    error_message = "The zone redundancy warning must name a pool below two replicas in the workers environment, and not a pool at two."
  }

  # Off aca-<prefix>, the pools no longer stand in the way of its retirement.
  assert {
    condition     = length([for w in local.runtime_environment_workloads : w if strcontains(w, "worker pools")]) == 0
    error_message = "With workers_environment = \"workers\" the retire refusal must not name the pools."
  }
}

# The identities output's worker_pools entry: one key per pool, each the pool identity's id, name,
# principal id and client id (outputs-identity.tf). The other roles are asserted in
# identifier_outputs.tftest.hcl.
run "identities_output_has_one_entry_per_pool" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  override_module {
    target  = module.worker_pool_identity["core"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core", principal_id = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", client_id = "c0c0c0c0-c0c0-c0c0-c0c0-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-core" }
  }

  override_module {
    target  = module.worker_pool_identity["integration"]
    outputs = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-integration", principal_id = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a", client_id = "1a1a1a1a-1a1a-1a1a-1a1a-cccccccccccc", tenant_id = "00000000-0000-0000-0000-000000000000", name = "id-masterly-workers-integration" }
  }

  assert {
    condition = (
      toset(keys(output.identities.worker_pools)) == toset(keys(var.worker_pools)) &&
      toset(keys(output.identities.worker_pools)) == toset(["core", "integration"])
    )
    error_message = "identities.worker_pools must have one key per worker_pools pool."
  }

  assert {
    condition = alltrue([
      for pool in ["core", "integration"] :
      output.identities.worker_pools[pool].id == module.worker_pool_identity[pool].id &&
      output.identities.worker_pools[pool].name == module.worker_pool_identity[pool].name &&
      output.identities.worker_pools[pool].principal_id == module.worker_pool_identity[pool].principal_id &&
      output.identities.worker_pools[pool].client_id == module.worker_pool_identity[pool].client_id &&
      output.identities.worker_pools[pool].principal_id == output.worker_pools_identity_principal_ids[pool]
    ])
    error_message = "Each identities.worker_pools entry must be its pool identity's id, name, principal id and client id."
  }

  assert {
    condition = (
      output.identities.worker_pools["core"].principal_id == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0" &&
      output.identities.worker_pools["integration"].principal_id == "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a"
    )
    error_message = "Each pool's entry must carry its own identity, not another pool's."
  }
}

# Without worker_pools, the entry is an empty map.
run "identities_output_has_no_pool_entry_without_pools" {
  command         = plan
  expect_failures = [check.builtin_auth_opted_out_in_production]

  variables {
    worker_pools   = {}
    enable_workers = true
  }

  assert {
    condition     = length(module.worker_pool_identity) == 0 && length(output.identities.worker_pools) == 0
    error_message = "Without worker_pools, identities.worker_pools must be empty."
  }
}

# --- Each pool's identity and grants (applies) ----------------------------------------------------

run "worker_pools_each_run_as_their_own_identity_with_their_own_grants" {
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

  override_module {
    target  = module.acs_email
    outputs = { communication_service_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly", endpoint = "https://acs-masterly.europe.communication.azure.com", sender_address = "DoNotReply@example.azurecomm.net" }
  }

  # Both pools, and no ca-workers.
  assert {
    condition = (
      module.worker_pool["core"].name == "ca-workers-core" &&
      module.worker_pool["integration"].name == "ca-workers-integration" &&
      length(module.workers) == 0 &&
      module.worker_pool["core"].ingress_enabled == false &&
      module.worker_pool["integration"].ingress_enabled == false &&
      output.worker_pools_identity_principal_ids["core"] == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0" &&
      output.worker_pools_identity_principal_ids["integration"] == "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a"
    )
    error_message = "worker_pools must deploy ca-workers-core and ca-workers-integration, with no ingress, in place of ca-workers."
  }

  # Threat: a pool resolves Key Vault references or pulls images as another identity. Each pool
  # carries its own identity alone, pulls with it, resolves every reference with it and names its
  # client id; and runs its own backend root.
  assert {
    condition = alltrue([
      for pool, id in {
        core        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-core"
        integration = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-masterly-workers-integration"
      } :
      length(module.worker_pool[pool].user_assigned_identity_ids) == 1 &&
      module.worker_pool[pool].user_assigned_identity_ids[0] == id &&
      module.worker_pool[pool].registry.identity == id &&
      length(module.worker_pool[pool].secret_refs) > 0 &&
      alltrue([for ref in values(module.worker_pool[pool].secret_refs) : ref.identity_id == id]) &&
      jsonencode(module.worker_pool[pool].command) == jsonencode(["python", "-m", "masterly_app.apps.worker_${pool}"])
    ])
    error_message = "Each pool must run as, pull with and resolve every Key Vault reference with its own identity alone, and run python -m masterly_app.apps.worker_<pool>."
  }

  assert {
    condition = (
      module.worker_pool["core"].env_value_sha256["AZURE_CLIENT_ID"] == sha256("c0c0c0c0-c0c0-c0c0-c0c0-cccccccccccc") &&
      module.worker_pool["integration"].env_value_sha256["AZURE_CLIENT_ID"] == sha256("1a1a1a1a-1a1a-1a1a-1a1a-cccccccccccc")
    )
    error_message = "Each pool's AZURE_CLIENT_ID must be its own identity's client id."
  }

  # Threat: a pool other than core forges an erasure listing or moves the audit mark. The signing
  # keys role goes to core on the main, audit and erasure vaults; integration holds no signing keys,
  # signing key reader or audit head reader role, and nothing on the audit vault.
  assert {
    condition = (
      length([for ra in module.worker_pool_grants["core"].role_assignments : ra if
        ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-a1b2c3" &&
        ra.role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000003" &&
        ra.principal_id == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0"
      ]) == 1 &&
      length([for ra in module.worker_pool_grants["core"].role_assignments : ra if
        ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kva-masterly-a1b2c3" &&
        ra.role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000003" &&
        ra.principal_id == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0"
      ]) == 1 &&
      length([for ra in module.worker_pool_grants["core"].role_assignments : ra if
        ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kve-masterly-a1b2c3" &&
        ra.role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000003" &&
        ra.principal_id == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0"
      ]) == 1
    )
    error_message = "The core pool's identity must hold the signing keys role on the main vault, on the audit vault and on the erasure vault."
  }

  # Threat: the erasure vault's grants spread. Of the pools' grants, the erasure secret reader role is
  # integration's, on the erasure vault, once, and core holds it nowhere.
  assert {
    condition = [
      for ra in concat(
        module.worker_pool_grants["core"].role_assignments,
        module.worker_pool_grants["integration"].role_assignments,
      ) : "${ra.principal_id}|${ra.scope}"
      if ra.role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000007"
      ] == [
      "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kve-masterly-a1b2c3",
    ]
    error_message = "Of the pools, only integration's identity may hold the erasure secret reader role, once, on the erasure vault alone."
  }

  assert {
    condition = length([
      for ra in concat(
        module.worker_pool_grants["core"].role_assignments,
        module.worker_pool_grants["integration"].role_assignments,
        ) : ra if ra.principal_id == "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" && (
        contains([
          "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000002",
          "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000003",
          "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000004",
        ], ra.role_definition_id) ||
        ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kva-masterly-a1b2c3" ||
        startswith(ra.scope, "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kva-masterly-a1b2c3/")
      )
    ]) == 0
    error_message = "The integration pool's identity must hold no signing keys, signing key reader or audit head reader role, and nothing on the audit vault."
  }

  # Every grant the module makes outside the pools' own module names neither pool principal, so no
  # root grant (the app secrets, signing, audit, Service Bus or ACS roles of ca-api and ca-workers)
  # reaches a pool.
  assert {
    condition = length([
      for ra in concat(
        azurerm_role_assignment.acr_pull, azurerm_role_assignment.acr_pull_frontend, azurerm_role_assignment.acr_pull_migrate, azurerm_role_assignment.acr_pull_workers, azurerm_role_assignment.acr_pull_serve, azurerm_role_assignment.acr_pull_edge,
        azurerm_role_assignment.frontend_certificate_reader, azurerm_role_assignment.edge_certificate_reader,
        azurerm_role_assignment.sb_sender, azurerm_role_assignment.sb_receiver, azurerm_role_assignment.sb_sender_workers, azurerm_role_assignment.sb_receiver_workers, azurerm_role_assignment.sb_scaler, azurerm_role_assignment.sb_scaler_workers,
        azurerm_role_assignment.kv_app_secrets, azurerm_role_assignment.kv_app_secrets_workers, azurerm_role_assignment.kv_signing_key_reader, azurerm_role_assignment.kv_signing_keys, azurerm_role_assignment.kv_signing_keys_workers,
        azurerm_role_assignment.audit_kv_signing_key_reader, azurerm_role_assignment.audit_kv_head_reader, azurerm_role_assignment.audit_kv_signing_keys, azurerm_role_assignment.audit_kv_signing_keys_workers,
        values(azurerm_role_assignment.kv_secrets_officer_deployer), values(azurerm_role_assignment.kv_secrets_user_frontend), values(azurerm_role_assignment.app_settings_secret_reader), values(azurerm_role_assignment.kv_secrets_user_migrate),
        azurerm_role_assignment.kv_secrets_user_migrate_api_role_password, azurerm_role_assignment.kv_secrets_user_migrate_workers_role_password, azurerm_role_assignment.kv_secrets_user_serve, azurerm_role_assignment.kv_secrets_user_edge,
        values(azurerm_role_assignment.kv_byo_database_reader_migrate), values(azurerm_role_assignment.kv_secrets_reader),
        azurerm_role_assignment.acs_email_sender, azurerm_role_assignment.acs_email_sender_workers,
        azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers,
        azurerm_role_assignment.erasure_kv_signing_key_reader, azurerm_role_assignment.erasure_kv_secret_reader, azurerm_role_assignment.erasure_kv_signing_keys_workers,
      ) : ra if contains(["c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a"], ra.principal_id)
    ]) == 0
    error_message = "No role assignment outside modules/worker-pool-grants may name a pool's identity."
  }

  # Threat (ADR 0120 §6): a core compromise reads delivery-target credentials. No role assignment
  # the module makes, in the root or in either pool's grants, names the core pool's principal on the
  # delivery vault or carries a delivery role for it; core's grants module plans no delivery grant.
  assert {
    condition = (
      length([
        for ra in concat(
          module.worker_pool_grants["core"].role_assignments,
          module.worker_pool_grants["integration"].role_assignments,
          [for ra in concat(azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers) : { scope = ra.scope, role_definition_name = ra.role_definition_name, role_definition_id = ra.role_definition_id, principal_id = ra.principal_id }],
          ) : ra if ra.principal_id == "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0" && (
          ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3" ||
          startswith(ra.scope, "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3/") ||
          contains([
            "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000005",
            "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000006",
          ], ra.role_definition_id)
        )
      ]) == 0 &&
      length(module.worker_pool_grants["core"].role_assignments) == 5
    )
    error_message = "The core pool's identity must hold no role on the delivery vault and no delivery role anywhere, and its grants module must plan no delivery grant."
  }

  # The integration pool holds the delivery reader role (getSecret alone) on the delivery vault, once.
  assert {
    condition = (
      [for ra in module.worker_pool_grants["integration"].role_assignments : "${ra.principal_id}|${ra.role_definition_id}"
        if ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3"
      ] == ["1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000006"] &&
      toset(azurerm_role_definition.delivery_reader[0].permissions[0].data_actions) == toset(["Microsoft.KeyVault/vaults/secrets/getSecret/action"])
    )
    error_message = "The integration pool's identity must hold the delivery reader role, getSecret alone, on the delivery vault, and nothing else there."
  }

  # Threat: the internet-facing api reads delivery credentials. With the pools running the job loop,
  # ca-api's identity holds the writer role alone on the delivery vault: setSecret and delete.
  assert {
    condition = (
      length(azurerm_role_assignment.delivery_kv_reader) == 0 &&
      length(azurerm_role_assignment.delivery_kv_reader_workers) == 0 &&
      [
        for ra in concat(azurerm_role_assignment.delivery_kv_writer, azurerm_role_assignment.delivery_kv_reader, azurerm_role_assignment.delivery_kv_reader_workers) :
        "${ra.scope}|${ra.role_definition_id}|${ra.principal_id}"
        ] == [
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000005|aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
      ] &&
      toset(azurerm_role_definition.delivery_writer[0].permissions[0].data_actions) == toset(["Microsoft.KeyVault/vaults/secrets/setSecret/action", "Microsoft.KeyVault/vaults/secrets/delete"]) &&
      length(azurerm_role_definition.delivery_writer[0].permissions[0].actions) == 0
    )
    error_message = "With worker pools, ca-api's identity must hold only the delivery writer role (setSecret and delete) on the delivery vault, and no delivery reader grant may exist in the root."
  }

  # The delivery vault's URL reaches ca-api and the integration pool (and, as a URL and not a grant,
  # the core pool through api_env) and is in ca-workers' contract; never ca-frontend or caj-migrate.
  assert {
    condition = (
      local.worker_pools_env["integration"]["MASTERLY_DELIVERY_KEYVAULT_URL"] == "https://kvd-masterly-a1b2c3.vault.azure.net/" &&
      contains(module.worker_pool["integration"].env_names, "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      local.api_env["MASTERLY_DELIVERY_KEYVAULT_URL"] == "https://kvd-masterly-a1b2c3.vault.azure.net/" &&
      local.workers_env["MASTERLY_DELIVERY_KEYVAULT_URL"] == "https://kvd-masterly-a1b2c3.vault.azure.net/" &&
      !contains(keys(local.frontend_env), "MASTERLY_DELIVERY_KEYVAULT_URL") &&
      !contains(keys(local.migrate_env), "MASTERLY_DELIVERY_KEYVAULT_URL")
    )
    error_message = "MASTERLY_DELIVERY_KEYVAULT_URL must be the delivery vault's URI on ca-api, ca-workers and the integration pool, and absent from ca-frontend and caj-migrate."
  }

  # The pools are updated only after the delivery vault's private endpoint exists (the integration
  # pool's own grant is in module.worker_pool_grants, which the list names last). Read from the
  # source, with comments stripped.
  assert {
    condition = alltrue([
      for a in ["azurerm_private_endpoint.key_vault_delivery", "azurerm_role_assignment.delivery_kv_reader", "azurerm_role_assignment.delivery_kv_reader_workers"] :
      strcontains(replace(regex("(?s)depends_on = \\[([^\\]]*)\\]", regex("(?s)\\nmodule \"worker_pool\" \\{.*?\\n\\}\\n", file("${path.module}/workers.tf")))[0], "/#[^\\n]*/", ""), "${a},")
    ])
    error_message = "module.worker_pool must depend on the delivery vault's private endpoint and on the root's delivery reader grants."
  }

  # Threat: a pool gets vault-wide write it does not need. No pool holds the app secrets role, Key
  # Vault Secrets Officer or Crypto Officer, and integration's only Key Vault roles are Secrets User on
  # the main vault, the delivery reader on the delivery vault and the erasure secret reader on the
  # erasure vault.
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
    error_message = "No pool's identity may hold the app secrets role, Key Vault Secrets Officer, Crypto Officer or Administrator."
  }

  assert {
    condition = [
      for ra in module.worker_pool_grants["integration"].role_assignments : ra.role_definition_name == "Key Vault Secrets User" ? "${ra.role_definition_name}|${ra.scope}" : "${ra.role_definition_name}|${ra.role_definition_id}|${ra.scope}"
      if strcontains(ra.scope, "/providers/Microsoft.KeyVault/")
      ] == [
      "Key Vault Secrets User|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-a1b2c3",
      "(assigned by id)|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000006|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kvd-masterly-a1b2c3",
      "(assigned by id)|/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/a99a5ec1-0000-4000-8000-000000000007|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kve-masterly-a1b2c3",
    ]
    error_message = "The integration pool's identity must hold exactly three Key Vault roles: Key Vault Secrets User, the delivery reader role and the erasure secret reader role."
  }

  # Threat: a pool gets more than ADR 0120 §6 gives. Each pool holds AcrPull on acr_id, Key Vault
  # Secrets User on the main vault and its Redis access policy; core adds the three signing keys
  # grants and integration the ACS sender role, the delivery reader and the erasure secret reader,
  # and nothing else: on the polling binding no Service Bus role, and no grant at a resource group's
  # or a subscription's scope.
  assert {
    condition = alltrue([
      for pool, principal in { core = "c0c0c0c0-c0c0-c0c0-c0c0-c0c0c0c0c0c0", integration = "1a1a1a1a-1a1a-1a1a-1a1a-1a1a1a1a1a1a" } :
      alltrue([for ra in module.worker_pool_grants[pool].role_assignments : ra.principal_id == principal]) &&
      length([for ra in module.worker_pool_grants[pool].role_assignments : ra if
        ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-shared/providers/Microsoft.ContainerRegistry/registries/masterly" && ra.role_definition_name == "AcrPull"
      ]) == 1 &&
      length([for ra in module.worker_pool_grants[pool].role_assignments : ra if
        ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-data/providers/Microsoft.KeyVault/vaults/kv-masterly-a1b2c3" && ra.role_definition_name == "Key Vault Secrets User"
      ]) == 1 &&
      length(module.worker_pool_grants[pool].redis_access_policy_object_ids) == 1 &&
      module.worker_pool_grants[pool].redis_access_policy_object_ids[0] == principal
    ])
    error_message = "Each pool's identity must hold AcrPull on acr_id, Key Vault Secrets User on the main vault and its own Redis access policy, and every grant in its module must name it."
  }

  assert {
    condition = (
      length(module.worker_pool_grants["core"].role_assignments) == 5 &&
      length(module.worker_pool_grants["integration"].role_assignments) == 5 &&
      alltrue([
        for ra in concat(
          module.worker_pool_grants["core"].role_assignments,
          module.worker_pool_grants["integration"].role_assignments,
        ) :
        !startswith(ra.role_definition_name, "Azure Service Bus") &&
        !can(regex("(?i)^/subscriptions/[^/]+(/resourceGroups/[^/]+)?/?$", ra.scope))
      ])
    )
    error_message = "A pool's identity must hold only its listed grants (core five, integration five with the delivery reader and the erasure secret reader): on the polling binding no Service Bus role, and nothing at a resource group's or a subscription's scope."
  }

  # Threat: ACS spreads. With email_acs_enabled, integration alone of the pools holds the sender role.
  assert {
    condition = (
      length([for ra in module.worker_pool_grants["integration"].role_assignments : ra if
        ra.role_definition_id == azurerm_role_definition.acs_email_sender[0].role_definition_resource_id &&
        ra.scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.Communication/communicationServices/acs-masterly"
      ]) == 1 &&
      length([for ra in module.worker_pool_grants["core"].role_assignments : ra if
        ra.role_definition_id == azurerm_role_definition.acs_email_sender[0].role_definition_resource_id || strcontains(ra.scope, "/providers/Microsoft.Communication/")
      ]) == 0
    )
    error_message = "Only the integration pool's identity may hold the ACS email sender role."
  }

  # The pools' grant module makes exactly the eleven role assignments these assertions and
  # worker_pools_servicebus.tftest.hcl's (the three Service Bus roles) name: one added there must
  # be added here too, as the root's count guards (workers_identity, audit_vault, serve) hold the
  # root to its list.
  assert {
    condition     = length(regexall("resource \"azurerm_role_assignment\"", join("\n", [for f in fileset("${path.module}/modules/worker-pool-grants", "*.tf") : file("${path.module}/modules/worker-pool-grants/${f}")]))) == 11
    error_message = "A role assignment was added to or removed from modules/worker-pool-grants: assert it in this file."
  }
}
