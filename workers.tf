# The dedicated workers app (ADR 0066 increment 3): the async-pipeline consume loop as its
# own Container App — same image and env contract as the api, command overridden to
# `python -m masterly_app.workers`, no ingress, no probes. Enabling it flips the api off
# the in-process loop (MASTERLY_INPROCESS_WORKER=false), so exactly one side owns it. The
# in-process loop is the dev/demo shape without the Key Vault: with the vault, ca-workers or the
# worker pools must run (enable_workers' validations).

variable "enable_workers" {
  type        = bool
  default     = false
  description = "Run the dedicated workers Container App and take the api off the in-process worker loop (ADR 0066); required with enable_key_vault = true and by mode=production, unless worker_pools runs the loop instead. Off = the api runs the loop in-process: the single-process dev/demo shape (ADR 0012), with the Key Vault off only. The audit checkpoint signer and the expired audit event sweep run in the workers process only, so the plan refuses enable_key_vault = true with enable_workers = false and worker_pools = {}, in every mode and for every api image. In production the api scales for request load, the pipeline for job load, independently."

  # Production runs the pipeline in its own app (ADR 0066): with a multi-replica api the
  # in-process loop would run on every replica; the dedicated workers app, or the worker pools'
  # apps, own the loop and scale independently of request traffic.
  validation {
    condition     = var.mode != "production" || var.enable_workers || length(var.worker_pools) > 0
    error_message = "mode=production requires enable_workers=true (or a non-empty worker_pools) — the async pipeline must run in a dedicated workers app, not in-process on the (multi-replica) api."
  }

  # The worker pools replace ca-workers; both would run the job loop. Stated here rather than on
  # worker_pools, whose validations the one above already reads.
  validation {
    condition     = !var.enable_workers || length(var.worker_pools) == 0
    error_message = "enable_workers = true cannot be used with worker_pools: the pools take the job loop over from ca-workers, and both would run it. Set enable_workers = false, or worker_pools = {}."
  }

  # The Key Vault store needs a workers process: the audit checkpoint signer and the expired
  # audit event sweep run there, never in ca-api's in-process loop, and an api release that
  # refuses MASTERLY_INPROCESS_WORKER=true with MASTERLY_SECRET_STORE=keyvault does not start in
  # this shape. Refused in every mode and for every api image (the owner's decision, 2026-12-14),
  # so the condition reads no image version: an older api signed no audit checkpoint in this
  # shape either, and a digest-only image has no version to read.
  validation {
    condition     = !var.enable_key_vault || var.enable_workers || length(var.worker_pools) > 0
    error_message = "enable_key_vault = true needs a workers process: set enable_workers = true (or a non-empty worker_pools), or set enable_key_vault = false. With enable_workers = false and worker_pools = {} the api would run the job loop in-process, where the audit checkpoint signer and the expired audit event sweep do not run."
  }
}

variable "workers_environment" {
  type        = string
  default     = "runtime"
  nullable    = false
  description = "Which Container Apps environment ca-workers runs in. \"runtime\" (default): aca-<name_prefix> on snet-aca, where it has always run; the default plans no change. \"workers\": the workers environment of ADR 0120, aca-<name_prefix>-workers on snet-workers, internal and with no inbound caller (docs/networking.md, \"The environment subnets\"). ca-workers keeps its identity, env, secrets and scale rule, and still has no ingress. Changing it replaces ca-workers under the same name, with a wait of 180 seconds between deleting the old app and creating the new one, so that Azure finishes the delete: the pipeline pauses until the new app's first replica runs, and the new app starts on the module's api image, not the digest CD last rolled, so run CD's release again afterwards. The plan refuses \"workers\" on an install without the workers environment (environment_subnet_ids has no workers subnet, as on an injected network without workers_subnet_id), and with egress_firewall set: egress_firewall attaches its route table to snet-aca only, so the environment subnets get no route table from it and ca-workers' egress would bypass your firewall. On an injected network egress_firewall is refused anyway, so the plan cannot check forced tunnelling there: your platform team must attach the hub's route table (0.0.0.0/0 to the firewall) to workers_subnet_id before you set \"workers\", or ca-workers' egress bypasses your firewall."

  validation {
    condition     = contains(["runtime", "workers"], var.workers_environment)
    error_message = "workers_environment must be \"runtime\" (aca-<name_prefix>; the default) or \"workers\" (the workers environment, aca-<name_prefix>-workers)."
  }

  # Read at plan: the environment keys depend on the subnet inputs only (environment.tf).
  validation {
    condition     = var.workers_environment != "workers" || contains(local.container_app_environment_keys, "workers")
    error_message = "workers_environment = \"workers\" needs the workers environment (aca-<name_prefix>-workers), and this install has none: environment_subnet_ids has no workers subnet. On an injected network set front_subnet_id, app_subnet_id and workers_subnet_id; on a network the module builds set front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix, or use a VNet of /21 or larger. Or keep workers_environment = \"runtime\"."
  }

  # Until retirement egress_firewall routes snet-aca only (network.tf): a move off it would leave
  # forced tunnelling. Once retired it routes every environment subnet instead.
  validation {
    condition     = var.workers_environment != "workers" || var.egress_firewall == null || var.retire_runtime_environment
    error_message = "workers_environment = \"workers\" cannot be used with egress_firewall while aca-<name_prefix> runs: egress_firewall then attaches its route table to snet-aca only, so the environment subnets get no route table from egress_firewall and ca-workers' egress would bypass your firewall. Keep workers_environment = \"runtime\" while egress_firewall is set, or remove egress_firewall, move every workload, set retire_runtime_environment = true and set egress_firewall again: on a retired install it routes every environment subnet."
  }
}

variable "workers_min_replicas" {
  type        = number
  default     = null
  description = "Minimum workers replicas (keep >= 1: the loop polls; scale-to-zero would stall the pipeline on the polling binding). Unset (null), capacity_profile decides (2 for enterprise, 1 otherwise), and with no profile it is 1, the earlier default. mode=production requires >= 1."

  # No stalled pipeline in production: ca-workers has no ingress, so nothing wakes a
  # scaled-to-zero workers app — every queued job would wait indefinitely. It is also the one
  # floor at which the workers no-replica alert stands down (diagnostics.tf), so a production
  # install at zero would stall with nothing reporting it. Judged on the resolved value
  # (main.tf), so a capacity profile cannot carry a zero floor past it either.
  validation {
    condition     = var.mode != "production" || coalesce(var.workers_min_replicas, local.capacity.workers_min_replicas) >= 1
    error_message = "mode=production requires workers_min_replicas >= 1 — ca-workers has no ingress, so nothing wakes it from zero and every queued job would wait indefinitely."
  }
}

variable "workers_max_replicas" {
  type        = number
  default     = 1
  description = "Maximum workers replicas. ca-workers scales above workers_min_replicas only on the Service Bus binding (enable_service_bus = true), where a scale rule on the jobs queue targets workers_scale_messages_per_replica waiting messages per replica (default 1) and an optional CPU rule targets workers_scale_cpu_percent, up to this number. On the polling binding (the default) there is no queue length to scale on, so ca-workers stays at workers_min_replicas whatever this is set to. Jobs are claimed per Environment and job kind across all replicas: jobs of different kinds, or in different Environments, run in parallel, and two jobs of the same kind in one Environment never overlap, so an extra replica adds throughput and never duplicates work. A capacity_profile does not raise it: with enterprise's floor of 2, set it to at least 2."

  validation {
    condition     = !var.enable_workers || var.workers_max_replicas >= local.workers_min_replicas
    error_message = "workers_max_replicas must be at least workers_min_replicas (${local.workers_min_replicas}, which capacity_profile sets when workers_min_replicas is unset). A capacity profile does not raise workers_max_replicas: set it to at least ${local.workers_min_replicas}."
  }
}

variable "workers_scale_messages_per_replica" {
  type        = number
  default     = 1
  description = "Waiting messages on the jobs queue that each ca-workers replica is sized for, on the Service Bus binding (enable_service_bus = true); a whole number >= 1. A message is one Environment's drain signal but can carry thousands of records (an ingest batch is up to 5,000), so the cost is in records per message, not in messages: the default, 1, scales out for the few, large batches customers send. Set 5 for the earlier behaviour (with workers_scale_cpu_percent = null). It only has an effect while workers_max_replicas is above the minimum, and not on the polling binding, which has no scale rule."

  # Nullable on purpose: with nullable = false Terraform replaces an explicit null with the
  # default, so null would be accepted silently. Here it is refused by name. A conditional, not
  # ||, because Terraform before 1.12 evaluates both sides of ||.
  validation {
    condition     = var.workers_scale_messages_per_replica == null ? false : (var.workers_scale_messages_per_replica >= 1 && floor(var.workers_scale_messages_per_replica) == var.workers_scale_messages_per_replica)
    error_message = "workers_scale_messages_per_replica must be a whole number of messages, 1 or more."
  }
}

variable "workers_scale_cpu_percent" {
  type        = number
  default     = 70
  description = "Average CPU utilisation, in percent of the replica's CPU, above which ca-workers adds a replica, on the Service Bus binding (enable_service_bus = true); a whole number from 1 to 100. null adds no CPU rule. The rule sits beside the jobs-queue rule and needs no identity or grant. Container Apps' CPU scaler cannot scale to zero: with workers_min_replicas = 0 the queue rule still wakes a replica. It only has an effect while workers_max_replicas is above the minimum, and not on the polling binding, which has no scale rule."

  # A conditional, not ||: Terraform before 1.12 evaluates both sides of ||, and null >= 1 errors.
  validation {
    condition     = var.workers_scale_cpu_percent == null ? true : (var.workers_scale_cpu_percent >= 1 && var.workers_scale_cpu_percent <= 100 && floor(var.workers_scale_cpu_percent) == var.workers_scale_cpu_percent)
    error_message = "workers_scale_cpu_percent must be null (no CPU rule) or a whole number from 1 to 100."
  }
}

variable "workers_termination_grace_period_seconds" {
  type        = number
  default     = 600
  description = "Seconds a stopping ca-workers replica (scale-in, a new revision, a restart) has between the termination signal and a forced kill, 0-600. On the signal a worker claims no new job and finishes the jobs it is running, so the grace period is how long those jobs may still take. A job cut off by a forced kill is retried only once its lease expires. The default, 600, is the most Container Apps allows; 30 seconds is Azure's own default."

  validation {
    condition     = var.workers_termination_grace_period_seconds >= 0 && var.workers_termination_grace_period_seconds <= 600 && floor(var.workers_termination_grace_period_seconds) == var.workers_termination_grace_period_seconds
    error_message = "workers_termination_grace_period_seconds must be a whole number of seconds from 0 to 600."
  }
}

variable "worker_pools" {
  type = map(object({
    image        = optional(string)
    command      = optional(list(string))
    min_replicas = number
    max_replicas = number
    cpu          = number
    memory       = string
    run_to_completion = optional(object({
      replica_timeout_in_seconds = number
      max_executions             = number
      cpu                        = optional(number)
      memory                     = optional(string)
    }))
  }))
  default     = {}
  nullable    = false
  description = "Worker pools (ADR 0102, ADR 0120 §6): one Container App, ca-workers-<pool>, per entry, each running as its own identity, id-<prefix>-workers-<pool>, in the environment ca-workers would use (workers_environment). Keys: \"core\" and \"integration\". Off by default ({}), and not for use on a live install yet: pools take over the job loop from ca-api (MASTERLY_INPROCESS_WORKER=false) in place of ca-workers, and the application release that runs them is not yet verified. image defaults to the api image, command to [\"python\", \"-m\", \"masterly_app.apps.worker_<pool>\"]; min_replicas, max_replicas, cpu and memory size the app as app_resources does (1 vCPU : 2 GiB). Each pool's identity gets AcrPull on acr_id, Key Vault Secrets User on the main vault and its Redis access policy; core also gets the signing keys role on the main, audit and erasure vaults, and integration the ACS email sender role, the delivery secrets reader role (getSecret alone) on the delivery vault, on which core gets nothing, and the erasure secret reader role (getSecret alone) on the erasure vault. No pool gets the app secrets role. With enable_service_bus = true each pool gets its own queue, masterly-jobs-<pool>-continuous_worker, Azure Service Bus Data Receiver and Data Owner on that queue alone, Data Sender on the namespace, and a scale rule on its queue's length (workers_scale_messages_per_replica); ca-api and every pool then route each job's signal to its pool's queue (MASTERLY_SERVICEBUS_QUEUE_PER_POOL). On the polling binding a pool gets no queue, Service Bus role or scale rule. run_to_completion (optional, off by default: null plans nothing new) gives the pool an event-triggered Container Apps job for its run-to-completion kinds, such as a full rebuild (ADR 0102 A2), so that such a job does not hold one of the pool's worker lanes: a queue, masterly-jobs-<pool>-run_to_completion; a job, caj-workers-<pool>-rtc, in the pool's environment, running as the pool's identity on the pool's image and env with the command [\"python\", \"-m\", \"masterly_app.workers\", \"--run-one\", \"--pool\", \"<pool>\"], one execution per message on that queue, each claiming one job, running it and exiting; and Azure Service Bus Data Receiver and Data Owner for the pool's identity on that queue alone. ca-api, every pool and every such job then get MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS, the sorted, comma-separated pools that set it, which routes those kinds to the run_to_completion queue; without it a pool's continuous worker runs them itself. replica_timeout_in_seconds is how long one execution may run and must be greater than the job lease, 900 seconds; max_executions caps the executions running at once; cpu and memory default to the pool's. The trigger authenticates as the pool's identity, never with a SAS or connection-string secret. The plan refuses run_to_completion with enable_service_bus = false, where there is no queue to trigger the job (the polling binding: the pool's continuous worker runs those jobs), a replica_timeout_in_seconds of 900 or less, and a max_executions below 1. The plan refuses worker_pools with enable_workers, with database_auth = \"entra\" on the starter server, and without enable_key_vault; a pool with max_replicas below min_replicas; min_replicas below 1 in mode=production; and any other key. See docs/scaling.md, \"Worker pools\"."

  validation {
    condition     = alltrue([for pool in keys(var.worker_pools) : contains(["core", "integration"], pool)])
    error_message = "worker_pools keys must be \"core\" or \"integration\": the application ships a worker root for those two pools alone (masterly_app.apps.worker_core and worker_integration)."
  }

  validation {
    condition     = alltrue([for pool in values(var.worker_pools) : pool.max_replicas >= pool.min_replicas])
    error_message = "Each worker pool's max_replicas must be at least its min_replicas."
  }

  # As workers_min_replicas: a pool has no ingress and, on the polling binding, no scale rule, so
  # nothing wakes it from zero and every queued job would wait. On the Service Bus binding a pool
  # scales on its own queue, but whether that rule alone wakes it from zero is not yet verified on a
  # live install, so the rule holds on both bindings.
  validation {
    condition     = var.mode != "production" || alltrue([for pool in values(var.worker_pools) : pool.min_replicas >= 1])
    error_message = "mode=production requires each worker pool's min_replicas >= 1 — a pool has no ingress, and on the polling binding no scale rule, so nothing would wake it from zero and every queued job would wait indefinitely."
  }

  # The migrate job creates Postgres login roles for ca-api and ca-workers only (migrate.tf), so a
  # pool has no role to sign in as with an Entra token. nonsensitive() on database_entra alone, as
  # in workers_own_identity below.
  validation {
    condition     = length(var.worker_pools) == 0 || !nonsensitive(local.database_entra)
    error_message = "worker_pools cannot be used with database_auth = \"entra\" on the module's Postgres server yet: no Postgres login role exists for a pool's identity. Use database_auth = \"password\", or keep ca-workers (enable_workers = true, worker_pools = {})."
  }

  # Each pool resolves its secrets as Key Vault references with its own identity.
  validation {
    condition     = length(var.worker_pools) == 0 || var.enable_key_vault
    error_message = "worker_pools requires enable_key_vault = true: each pool resolves its secrets from the vault as its own identity."
  }

  # The run_to_completion job is triggered by its pool's run_to_completion queue, which exists only
  # on the Service Bus binding. `? :` rather than `||`, which Terraform before 1.12 evaluates on both
  # sides.
  validation {
    condition     = alltrue([for pool in values(var.worker_pools) : pool.run_to_completion == null ? true : var.enable_service_bus])
    error_message = "worker_pools.<pool>.run_to_completion requires enable_service_bus = true: the run_to_completion job is triggered by its pool's Service Bus queue, and the polling binding has none. On the polling binding leave run_to_completion unset; the pool's continuous worker runs those jobs."
  }

  # A replica timeout at or below the job lease would let the lease reaper requeue a job that is
  # still running, into a second, concurrent execution.
  validation {
    condition = alltrue([
      for pool in values(var.worker_pools) :
      pool.run_to_completion == null ? true : pool.run_to_completion.replica_timeout_in_seconds > local.worker_pool_job_lease_seconds
    ])
    error_message = "worker_pools.<pool>.run_to_completion.replica_timeout_in_seconds must be greater than the job lease, ${local.worker_pool_job_lease_seconds} seconds: at or below it, the lease could expire while the job still runs and a second execution would claim the same job."
  }

  validation {
    condition = alltrue([
      for pool in values(var.worker_pools) :
      pool.run_to_completion == null ? true : pool.run_to_completion.max_executions >= 1 && floor(pool.run_to_completion.max_executions) == pool.run_to_completion.max_executions
    ])
    error_message = "worker_pools.<pool>.run_to_completion.max_executions must be a whole number of at least 1: it caps the job's executions running at once."
  }
}

locals {
  # Merged into the api's env in main.tf when the workers app, or the worker pools, own the loop.
  workers_inprocess_env = var.enable_workers || local.worker_pools_enabled ? {
    MASTERLY_INPROCESS_WORKER = "false"
  } : {}

  # The workers scale on the jobs queue's length, and only on the Service Bus binding: the
  # polling binding keeps its queue in each Environment's Postgres database, where there is no
  # single length to measure, so on it ca-workers stays at workers_min_replicas.
  workers_scale_on_queue = var.enable_workers && var.enable_service_bus

  # Whether ca-workers runs as its own identity (id-<prefix>-workers, identity.tf): wherever it
  # exists, with one exception where it stays on the apps identity: an install without the Key
  # Vault that pulls from a registry as its identities and grants AcrPull out of band (acr_id null,
  # no token). There the identity would be created in the same apply that moves ca-workers to it,
  # before anyone could grant it AcrPull, and ca-workers could not pull. Through 0.26.0 every
  # install without the vault kept ca-workers on the apps identity; it moves now where the module
  # grants AcrPull itself (acr_id), pulls with a token, or pulls public images. An install with the
  # vault moved in 0.24.0, with the out-of-band grant made first, as its upgrade note says. With
  # registry_identity_id set nothing pulls as id-<prefix>-workers, so no grant has to reach it
  # first and it moves there too.
  # migrations = "start" with database_auth = "entra" on the starter server is no exception any
  # more: there ca-workers signs in as its own role, masterly_workers, which ca-api creates at start
  # (workers_role_at_start below).
  # Every `*_workers` grant and Redis policy counts on this, so an install without ca-workers gets
  # none of them.
  workers_pull_needs_a_manual_grant = !var.enable_key_vault && !local.registry_token_mode && var.acr_id == null && local.registry_server != "" && var.registry_identity_id == null
  workers_own_identity              = var.enable_workers && !local.workers_pull_needs_a_manual_grant

  # Whether ca-api creates ca-workers' database role at start: migrations = "start" with
  # database_auth = "entra" on the starter server (database_entra implies it), with ca-workers on
  # its own identity. ca-api, the server's Entra administrator there, creates masterly_workers as an
  # Entra principal for id-<prefix>-workers' object id at each start and grants it on the control
  # plane and on every Environment's database (MASTERLY_API_WORKERS_ROLE, main.tf; api v0.147.0
  # and later, identity.tf), and ca-workers signs in as that role, not as the administrator, with
  # MASTERLY_MIGRATIONS = "job" (workers_env, main.tf). nonsensitive() on database_entra alone, the
  # same narrow unmarking as main.tf's presence tests: whether a DSN was supplied is not the
  # secret, and a marked value here would hide which role ca-workers signs in as from every plan.
  workers_role_at_start = local.workers_own_identity && !local.migrate_job && nonsensitive(local.database_entra)

  # Whether ca-workers' env names its own identity's client id (workers_env, main.tf): where it runs
  # as its own identity and the api's env names one, which the Key Vault, Service Bus and Entra
  # bindings set (keyvault_env, servicebus_env, entra_auth_env). Without any of them nothing in the
  # env mints a token, and the api sets none either. Stated from the inputs rather than read from
  # local.api_env, which is sensitive: whether a key exists is not the secret, and a marked value
  # here would mark the whole env.
  workers_own_client_id = local.workers_own_identity && (var.enable_key_vault || var.enable_service_bus || nonsensitive(local.database_entra) || local.redis_entra)

  # Whether ca-workers signs in as its own database role, masterly_workers, with its own DSN
  # secrets: where the migrate job creates that role (migrate_app_roles) and ca-workers exists, and
  # where ca-api creates it at start (workers_role_at_start, above; on "entra", so the URLs carry
  # no password). Separate from the identity above, because that role and its URLs need the starter
  # server, which BYO-DB does not have: elsewhere ca-workers reads the shared database-url, through
  # its own identity where it has one (backend_vault_secret_refs, keyvault.tf). The worker pools
  # read the same DSNs as ca-workers would (the backend_* set), so they sign in as masterly_workers
  # too; they are refused on "entra" with the starter server, so never with the last term.
  workers_own_dsn = local.migrate_app_roles && var.enable_workers || local.migrate_app_roles && local.worker_pools_enabled || local.workers_role_at_start

  # The identity ca-workers runs as, pulls with, resolves its vault references with and scales
  # with: its own when workers_own_identity, the apps identity otherwise, as before.
  workers_identity_id = local.workers_own_identity ? module.workers_identity[0].id : module.apps_identity.id
}

# The scale rule reads the queue's message count, which the scaler's documentation says needs
# the Manage right. The data-plane Sender and Receiver roles in main.tf do not carry it; of the
# built-in roles only Azure Service Bus Data Owner does. It is granted on the jobs queue only, not
# on the namespace, so it reaches no other entity. That queue scope is enough is checked on a
# live install before the release that carries this rule; namespace scope is the fallback.
#
# The apps identity holds it only while ca-workers runs as that identity: with
# local.workers_own_identity the scale rule uses sb_scaler_workers below, and ca-api never needs
# Data Owner (ADR 0120). module.workers depends on this grant, so on an install where ca-workers
# moves to its own identity Terraform removes it only after updating ca-workers.
resource "azurerm_role_assignment" "sb_scaler" {
  count = local.workers_scale_on_queue && !local.workers_own_identity ? 1 : 0

  scope                = azurerm_servicebus_queue.jobs[0].id
  role_definition_name = "Azure Service Bus Data Owner"
  principal_id         = module.apps_identity.principal_id
}

# The same role on the same queue for ca-workers' own identity, which the scale rule then uses.
resource "azurerm_role_assignment" "sb_scaler_workers" {
  count = local.workers_own_identity && local.workers_scale_on_queue ? 1 : 0

  scope                = azurerm_servicebus_queue.jobs[0].id
  role_definition_name = "Azure Service Bus Data Owner"
  principal_id         = module.workers_identity[0].principal_id
}

check "workers_scale_on_the_polling_binding" {
  assert {
    condition     = !var.enable_workers || var.enable_service_bus || var.workers_max_replicas <= local.workers_min_replicas
    error_message = "workers_max_replicas is above workers_min_replicas, but ca-workers scales only on the Service Bus binding (enable_service_bus = true). On the polling binding it stays at workers_min_replicas."
  }
}

module "workers" {
  count  = var.enable_workers ? 1 : 0
  source = "./modules/aca-container-app"

  name                = "ca-workers"
  resource_group_name = azurerm_resource_group.aca.name
  # aca-<prefix>, or the workers environment with workers_environment = "workers". A change
  # replaces the app: Azure does not move a Container App between environments. The id is built in
  # environment.tf, where the move's wait (time_sleep.environment_move) reads it too.
  environment_id = local.workers_environment_id
  image          = local.api_image # the same image as the api; only the command differs

  acr_login_server           = local.registry_server
  user_assigned_identity_ids = [local.workers_identity_id]

  registry_username             = local.registry_username
  registry_password_secret_name = local.registry_password_secret_name
  registry_identity_id          = local.registry_identity_id

  ingress_enabled = false
  command         = ["python", "-m", "masterly_app.workers"]

  min_replicas = local.workers_min_replicas
  max_replicas = var.workers_max_replicas

  cpu    = local.app_resources.workers.cpu
  memory = local.app_resources.workers.memory

  termination_grace_period_seconds = var.workers_termination_grace_period_seconds

  # KEDA's Service Bus scaler, authenticated as ca-workers' managed identity (the namespace
  # refuses SAS). The queue, and its namespace by short name, are the ones the workers
  # receive from (MASTERLY_SERVICEBUS_QUEUE / MASTERLY_SERVICEBUS_NAMESPACE in main.tf).
  #
  # One message can carry thousands of records (an ingest batch is up to 5,000), so the cost is
  # in records per message, not in messages: the old target of five per replica never scaled out
  # for the few, large batches customers send (STG, 2026-11-20: four 5,000-record pushes queued
  # at most 4 messages, and one replica ran at 70-92% CPU). The target is the input
  # workers_scale_messages_per_replica (default 1). The optional CPU rule beside it
  # (workers_scale_cpu_percent) adds replicas when the work is in the records, not the queue.
  # The jobs-queue rule stays first (index 0). The CPU rule carries no identity and no secret:
  # it reads the replicas' own utilisation, so no grant is added, and ACA's CPU scaler cannot
  # scale to zero, so the queue rule remains what wakes a replica from workers_min_replicas = 0.
  custom_scale_rules = local.workers_scale_on_queue ? concat([{
    name             = "jobs-queue"
    custom_rule_type = "azure-servicebus"
    metadata = {
      namespace    = azurerm_servicebus_namespace.this[0].name
      queueName    = azurerm_servicebus_queue.jobs[0].name
      messageCount = tostring(var.workers_scale_messages_per_replica)
    }
    identity_id = local.workers_identity_id
    }],
    var.workers_scale_cpu_percent == null ? [] : [{
      name             = "cpu"
      custom_rule_type = "cpu"
      metadata = {
        type  = "Utilization"
        value = tostring(var.workers_scale_cpu_percent)
      }
      identity_id = null
  }]) : []

  # The full api env contract: build_services in the workers process reads the same
  # settings (identity, license, bus, secret store, redis) as the api. That includes the
  # CA bundle mount (MAS-446): SMTP/webhook/stream-push delivery runs here, so ca-workers
  # needs the same trusted CA the api does, at the same path. The exceptions: the BFF shared
  # secret authenticates the frontend's calls to the api, and ca-workers serves no request, so
  # it gets the backend_* set, which is the api's without it (main.tf); with its own identity
  # its AZURE_CLIENT_ID is its own (workers_env), and with its own role so are its DSNs
  # (workers-database-url).
  # app_settings.workers (app-settings.tf) last, beside the module's own names, which it may not repeat.
  env                = merge(local.workers_env, local.app_settings_env.workers)
  secrets            = local.backend_value_secrets
  secret_refs        = merge(local.backend_vault_secret_refs, { for name, id in local.app_settings_secret_refs.workers : name => { kv_secret_id = id, identity_id = local.workers_identity_id } })
  env_secret_refs    = merge(local.backend_env_secret_refs, local.app_settings_env_secret_refs.workers)
  secret_file_mounts = local.ca_bundle_secret_file_mounts

  tags = local.tags

  depends_on = [
    # The :6432 URL must not reach a revision before PgBouncer listens and the NSG admits it.
    azurerm_postgresql_flexible_server_configuration.pgbouncer,
    azurerm_network_security_group.private_endpoints,
    azurerm_private_endpoint.postgres,
    azurerm_private_dns_zone_virtual_network_link.postgres,
    azurerm_private_endpoint.redis,
    azurerm_private_dns_zone_virtual_network_link.redis,
    azurerm_private_endpoint.key_vault,
    azurerm_private_dns_zone_virtual_network_link.key_vault,
    azurerm_private_endpoint.key_vault_audit,
    azurerm_private_endpoint.key_vault_delivery,
    azurerm_private_endpoint.key_vault_erasure,
    azurerm_role_assignment.kv_app_secrets,
    # app_settings' Key Vault references resolve as this app's identity: its grants first.
    azurerm_role_assignment.app_settings_secret_reader,
    azurerm_role_assignment.sb_sender,
    # On an install where ca-workers moves to its own identity, the first two edges also make
    # Terraform remove the apps identity's Receiver and scaler grant only after this app's update,
    # and on one moving to migrations = "job" the third does the same for its Entra
    # administrator: keep them.
    azurerm_role_assignment.sb_receiver,
    azurerm_role_assignment.sb_scaler,
    azurerm_postgresql_flexible_server_active_directory_administrator.apps,
    azurerm_managed_redis_access_policy_assignment.apps,
    azurerm_redis_cache_access_policy_assignment.apps,
    # Where ca-workers ran as the apps identity with the vault, the signing keys grant it created
    # and signed with. It has no instance now (keyvault.tf); the edge stays, with the two below, so
    # that an upgrade from that shape removes each grant only after this app's update.
    azurerm_role_assignment.kv_signing_keys,
    # The same on the audit vault (keyvault.tf), for the audit checkpoint key and head.
    azurerm_role_assignment.audit_kv_signing_keys,
    # And the delivery vault's reader grant (keyvault.tf), for the delivery jobs it runs.
    azurerm_role_assignment.delivery_kv_reader,
    # Its own identity's grants, when it runs as it.
    azurerm_role_assignment.acr_pull_workers,
    azurerm_role_assignment.kv_app_secrets_workers,
    azurerm_role_assignment.kv_signing_keys_workers,
    azurerm_role_assignment.audit_kv_signing_keys_workers,
    azurerm_role_assignment.delivery_kv_reader_workers,
    # The signing keys grant on the erasure vault, for the erasure job (keyvault.tf).
    azurerm_role_assignment.erasure_kv_signing_keys_workers,
    azurerm_role_assignment.sb_sender_workers,
    azurerm_role_assignment.sb_receiver_workers,
    azurerm_role_assignment.sb_scaler_workers,
    azurerm_role_assignment.acs_email_sender_workers,
    azurerm_managed_redis_access_policy_assignment.workers,
    azurerm_redis_cache_access_policy_assignment.workers,
    azurerm_private_endpoint.servicebus,
    azurerm_private_dns_zone_virtual_network_link.servicebus,
    # MASTERLY_MIGRATIONS = job, as on the api (migrate.tf).
    azapi_resource_action.migrate_start,
    # With migrations = "start" and database_auth = "entra", ca-api creates ca-workers' role,
    # masterly_workers, at start (workers_role_at_start): this app's update follows ca-api's, so its
    # new revision does not ask for the role well before ca-api's has started. Terraform waits for
    # ca-api's update, not for its start; a ca-workers replica that starts first restarts until the
    # role exists. Every shape gets the edge (depends_on cannot be conditional); it only orders the
    # two apps' updates, and this module has no data source for it to defer.
    module.api,
    # With egress_firewall, the first pull takes the firewall's route, as on the api (main.tf).
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    # In the workers environment, its subnet's NSG is in place first, as for the environment.
    azurerm_subnet_network_security_group_association.environment,
    time_sleep.environment_move["workers"],
  ]
}

output "workers_app_name" {
  value       = var.enable_workers ? module.workers[0].name : null
  description = "Container App name of the workers (null when the api runs the loop in-process)."
}

# --- Worker pools (ADR 0102 A1, ADR 0120 §6) ------------------------------------------------------
#
# One Container App and one identity per pool, each with its own row of grants, in place of
# ca-workers. Off by default: with worker_pools = {} nothing below plans. On the Service Bus binding
# each pool also has its own queue (main.tf), receives and scales on it alone, and its queue has a
# dead-letter alert (diagnostics.tf); no pool has an app alert of its own yet (diagnostics.tf
# watches ca-workers).

locals {
  worker_pools_enabled = length(var.worker_pools) > 0

  # The pools the modules below plan. worker_pools is refused without the vault; this keeps such a
  # plan to that one refusal, rather than failing first on the vault's absent index.
  worker_pools_planned = var.enable_key_vault ? var.worker_pools : {}

  # Each pool runs the backend's own root for it (masterly_app.apps.worker_<pool>) on the api image,
  # unless the pool names its own image or command.
  worker_pools_resolved = {
    for pool, spec in var.worker_pools : pool => {
      image   = spec.image != null ? spec.image : local.api_image
      command = spec.command != null ? spec.command : ["python", "-m", "masterly_app.apps.worker_${pool}"]
    }
  }

  # The job lease: how long a claimed job stays the claimant's before the lease reaper requeues it.
  # This is the application's default (job_lease_seconds, 900 seconds), which the module does not
  # override (it sets no MASTERLY_JOB_LEASE_SECONDS). A run_to_completion job's replica timeout must
  # exceed it (the refusal on worker_pools above), so that no execution still running loses its job
  # to a second one.
  worker_pool_job_lease_seconds = 900

  # The pools with a run_to_completion job (ADR 0102 A2), each with its run_to_completion settings.
  # Only on the Service Bus binding, where the plan otherwise refuses run_to_completion, so such a
  # plan stops at that one refusal.
  worker_pools_run_to_completion = var.enable_service_bus ? {
    for pool, spec in local.worker_pools_planned : pool => spec.run_to_completion
    if spec.run_to_completion != null
  } : {}
}

module "worker_pool_identity" {
  source   = "./modules/user-assigned-identity"
  for_each = local.worker_pools_planned

  name                = "id-${var.name_prefix}-workers-${each.key}"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# Each pool's grants (modules/worker-pool-grants), each modelled on its ca-workers sibling: AcrPull,
# Key Vault Secrets User on the main vault and the Redis access policy for every pool; the signing
# keys role on the main, audit and erasure vaults for core alone; the ACS email sender role, the
# delivery vault's reader role and the erasure vault's secret reader role (getSecret) for integration
# alone, so the core pool holds nothing on the delivery vault and integration can neither sign nor
# write on the erasure vault (ADR 0120 §6 and its erasure amendment). On the Service Bus binding,
# Data Receiver and Data Owner on the pool's own queue alone and Data Sender on the namespace (ADR
# 0102 §1, A3). The switches are known at plan; the refusals on worker_pools guarantee the vault.
module "worker_pool_grants" {
  source   = "./modules/worker-pool-grants"
  for_each = local.worker_pools_planned

  principal_id    = module.worker_pool_identity[each.key].principal_id
  identity_name   = module.worker_pool_identity[each.key].name
  assignment_name = "masterly-workers-${each.key}"

  acr_pull = local.acr_pull_own_identities
  acr_id   = var.acr_id

  key_vault_id           = azurerm_key_vault.this[0].id
  secrets_user_condition = local.worker_pool_install_secret_conditions[each.key].secrets_user

  signing_keys                    = each.key == "core"
  signing_keys_condition          = each.key == "core" ? local.worker_pool_install_secret_conditions[each.key].signing_keys : null
  signing_keys_role_definition_id = each.key == "core" ? azurerm_role_definition.signing_keys[0].role_definition_resource_id : null
  audit_key_vault_id              = each.key == "core" ? azurerm_key_vault.audit[0].id : null

  acs_email                = each.key == "integration" && var.email_acs_enabled
  communication_service_id = each.key == "integration" && var.email_acs_enabled ? module.acs_email[0].communication_service_id : null
  acs_email_sender_role_definition_id = (
    each.key == "integration" && var.email_acs_enabled ? azurerm_role_definition.acs_email_sender[0].role_definition_resource_id : null
  )

  delivery_reader                    = each.key == "integration"
  delivery_key_vault_id              = each.key == "integration" ? azurerm_key_vault.delivery[0].id : null
  delivery_reader_role_definition_id = each.key == "integration" ? azurerm_role_definition.delivery_reader[0].role_definition_resource_id : null

  # The erasure vault: core's signing keys role (signing_keys above) and integration's getSecret.
  erasure_key_vault_id                     = contains(["core", "integration"], each.key) ? azurerm_key_vault.erasure[0].id : null
  erasure_secret_reader                    = each.key == "integration"
  erasure_secret_reader_role_definition_id = each.key == "integration" ? azurerm_role_definition.erasure_secret_reader[0].role_definition_resource_id : null

  managed_redis    = local.redis_entra && local.use_managed_redis
  managed_redis_id = local.redis_entra && local.use_managed_redis ? azurerm_managed_redis.this[0].id : null
  legacy_redis     = local.redis_entra && local.use_legacy_redis
  redis_cache_id   = local.redis_entra && local.use_legacy_redis ? azurerm_redis_cache.this[0].id : null

  service_bus              = var.enable_service_bus
  service_bus_namespace_id = var.enable_service_bus ? azurerm_servicebus_namespace.this[0].id : null
  service_bus_queue_id     = var.enable_service_bus ? azurerm_servicebus_queue.worker_pool[each.key].id : null

  # The pool's run_to_completion job's pair, on that job's queue alone (ADR 0102 A2).
  run_to_completion          = contains(keys(local.worker_pools_run_to_completion), each.key)
  run_to_completion_queue_id = contains(keys(local.worker_pools_run_to_completion), each.key) ? azurerm_servicebus_queue.worker_pool_run_to_completion[each.key].id : null
}

module "worker_pool" {
  source   = "./modules/aca-container-app"
  for_each = local.worker_pools_planned

  name                = "ca-workers-${each.key}"
  resource_group_name = azurerm_resource_group.aca.name
  environment_id      = local.workers_environment_id
  image               = local.worker_pools_resolved[each.key].image

  # The pool's own identity alone: it runs as it, pulls with it unless registry_identity_id is
  # set, and resolves its Key Vault references with it (worker_pool_vault_secret_refs, keyvault.tf).
  acr_login_server           = local.registry_server
  user_assigned_identity_ids = [module.worker_pool_identity[each.key].id]

  registry_username             = local.registry_username
  registry_password_secret_name = local.registry_password_secret_name
  registry_identity_id          = local.registry_identity_id

  ingress_enabled = false
  command         = local.worker_pools_resolved[each.key].command

  # The pool root's health port (ADR 0102 A6; backend docs/deploy.md "Pool worker probes"):
  # GET /healthz is 200, or 503 once the heartbeat is stale (90s polling, 60s Service Bus);
  # GET /readyz checks the primary database and the control-plane store, up to 6s per answer. The
  # port is unauthenticated and opens only after the schema and ring checks pass, so the app
  # keeps ingress_enabled = false above: nothing outside the replica can reach it, and a test pins
  # that. MASTERLY_WORKER_HEALTH_PORT (main.tf, worker_pools_env) must name the same port.
  #
  # A pool image or command override must run a backend release whose pool root answers on that
  # port, or liveness fails for ever and the replica restarts about every 485s.
  probe_port           = 8001
  liveness_probe_path  = "/healthz"
  readiness_probe_path = "/readyz"

  # Readiness: the timeout clears the backend's 6s worst case (5s per dependency plus 1s slack),
  # so a slow 503 is never read as a probe timeout, and stays within the interval. On an app with
  # no ingress it gates revision activation, not traffic; the 2026-08-31 ca-api ActivationFailed
  # (main.tf, module.api) is what an Azure-default 1s timeout does. Budget: 5 + 48 x 10 = 485s.
  readiness_probe_initial_delay           = 5
  readiness_probe_interval_seconds        = 10
  readiness_probe_timeout                 = 8
  readiness_probe_failure_count_threshold = 48
  readiness_probe_success_count_threshold = 1

  # Liveness restarts the replica, and there is no startup probe: it alone covers boot (schema and
  # ring checks run before the port opens) and a late heartbeat (60-90s bound). Restart budget:
  # 5 + 24 x 20 = 485s of continuous failure, the same as ca-api.
  liveness_probe_initial_delay           = 5
  liveness_probe_interval_seconds        = 20
  liveness_probe_timeout                 = 10
  liveness_probe_failure_count_threshold = 24

  min_replicas = each.value.min_replicas
  max_replicas = each.value.max_replicas

  cpu    = each.value.cpu
  memory = each.value.memory

  termination_grace_period_seconds = var.workers_termination_grace_period_seconds

  # On the Service Bus binding, KEDA's Service Bus scaler on the pool's own queue, authenticated as
  # the pool's own identity (the namespace refuses SAS), which holds Data Owner on that queue alone
  # (modules/worker-pool-grants), as ca-workers' jobs-queue rule above. No CPU rule: a pool's
  # target is its queue's length. On the polling binding a pool has no scale rule.
  custom_scale_rules = var.enable_service_bus ? [{
    name             = "pool-queue"
    custom_rule_type = "azure-servicebus"
    metadata = {
      namespace    = azurerm_servicebus_namespace.this[0].name
      queueName    = azurerm_servicebus_queue.worker_pool[each.key].name
      messageCount = tostring(var.workers_scale_messages_per_replica)
    }
    identity_id = module.worker_pool_identity[each.key].id
  }] : []

  # ca-workers' env contract, with the pool's own AZURE_CLIENT_ID (worker_pools_env, main.tf), and
  # its secrets: the backend_* set, so the masterly_workers DSNs where the app roles exist. Core
  # alone carries the install credential (its client id, the telemetry and licence-refresh URLs,
  # and telemetry-client-secret), as licence refresh and the fleet snapshot run there (ADR 0120
  # §6). Every input is the pool's own; its value secrets are always empty, as the pools need the
  # vault.
  # app_settings.workers (app-settings.tf) last, resolved as the pool's own identity.
  env                = merge(local.worker_pools_env[each.key], local.app_settings_env.workers)
  secrets            = local.worker_pool_value_secrets[each.key]
  secret_refs        = merge(local.worker_pool_vault_secret_refs[each.key], { for name, id in local.app_settings_secret_refs.workers : name => { kv_secret_id = id, identity_id = module.worker_pool_identity[each.key].id } })
  env_secret_refs    = merge(local.worker_pools_env_secret_refs[each.key], local.app_settings_env_secret_refs.workers)
  secret_file_mounts = local.ca_bundle_secret_file_mounts

  tags = local.tags

  # module.workers' list, the pools' own move wait (environment.tf), and the pool's own grants and
  # queue: its scale rule authenticates with its Data Owner grant, which must exist first.
  depends_on = [
    azurerm_postgresql_flexible_server_configuration.pgbouncer,
    azurerm_network_security_group.private_endpoints,
    azurerm_private_endpoint.postgres,
    azurerm_private_dns_zone_virtual_network_link.postgres,
    azurerm_private_endpoint.redis,
    azurerm_private_dns_zone_virtual_network_link.redis,
    azurerm_private_endpoint.key_vault,
    azurerm_private_dns_zone_virtual_network_link.key_vault,
    azurerm_private_endpoint.key_vault_audit,
    azurerm_private_endpoint.key_vault_delivery,
    azurerm_private_endpoint.key_vault_erasure,
    azurerm_role_assignment.kv_app_secrets,
    # app_settings' Key Vault references resolve as this app's identity: its grants first.
    azurerm_role_assignment.app_settings_secret_reader,
    azurerm_role_assignment.sb_sender,
    azurerm_role_assignment.sb_receiver,
    azurerm_role_assignment.sb_scaler,
    azurerm_postgresql_flexible_server_active_directory_administrator.apps,
    azurerm_managed_redis_access_policy_assignment.apps,
    azurerm_redis_cache_access_policy_assignment.apps,
    azurerm_role_assignment.kv_signing_keys,
    azurerm_role_assignment.audit_kv_signing_keys,
    azurerm_role_assignment.delivery_kv_reader,
    azurerm_role_assignment.acr_pull_workers,
    azurerm_role_assignment.kv_app_secrets_workers,
    azurerm_role_assignment.kv_signing_keys_workers,
    azurerm_role_assignment.audit_kv_signing_keys_workers,
    azurerm_role_assignment.delivery_kv_reader_workers,
    azurerm_role_assignment.sb_sender_workers,
    azurerm_role_assignment.sb_receiver_workers,
    azurerm_role_assignment.sb_scaler_workers,
    azurerm_role_assignment.acs_email_sender_workers,
    azurerm_managed_redis_access_policy_assignment.workers,
    azurerm_redis_cache_access_policy_assignment.workers,
    azurerm_private_endpoint.servicebus,
    azurerm_private_dns_zone_virtual_network_link.servicebus,
    azapi_resource_action.migrate_start,
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    azurerm_subnet_network_security_group_association.environment,
    time_sleep.environment_move["workers"],
    time_sleep.environment_move["worker_pools"],
    module.worker_pool_grants,
    azurerm_servicebus_queue.worker_pool,
  ]
}

# --- Run-to-completion jobs (ADR 0102 A2) ----------------------------------------------------------
#
# A pool with run_to_completion set gets an event-triggered Container Apps job beside its app. Each
# message on the pool's run_to_completion queue starts one execution, which receives that one
# signal, claims and runs its job under the normal lease, settles the message and exits
# (`--run-one`): exit 0 when the job succeeded, was deferred or there was nothing to claim, 1 when
# it failed. So a full rebuild, rematch or reindex holds no lane of the pool's continuous worker.
# Which kinds run to completion is the application's routing table, never this module's.
#
# The job is the pool's in every other respect: its identity, image, env, secrets, vault references
# and CA bundle, as module.worker_pool gets them. Its trigger reads the run_to_completion queue
# alone, and the pool's app still scales on its continuous_worker queue alone (pool-queue above), so
# neither takes the other's signals (ADR 0102 A3).

locals {
  # Each job's one trigger rule: KEDA's Service Bus scaler on the pool's run_to_completion queue, on
  # the module's namespace, one execution per message. The job (azurerm) and its identity patch
  # (azapi) below both write it from here, so the two cannot disagree on the queue.
  worker_pool_run_to_completion_rules = {
    for pool in keys(local.worker_pools_run_to_completion) : pool => {
      name = "rtc-queue"
      type = "azure-servicebus"
      metadata = {
        namespace    = azurerm_servicebus_namespace.this[0].name
        queueName    = azurerm_servicebus_queue.worker_pool_run_to_completion[pool].name
        messageCount = "1"
      }
    }
  }

  # How often the trigger reads the queue's length, in seconds: Azure's default.
  worker_pool_run_to_completion_polling_seconds = 30
}

resource "azurerm_container_app_job" "worker_pool_run_to_completion" {
  for_each = local.worker_pools_run_to_completion

  name                         = "caj-workers-${each.key}-rtc"
  location                     = var.location
  resource_group_name          = azurerm_resource_group.aca.name
  container_app_environment_id = local.workers_environment_id

  # An execution still running at the timeout is stopped. It must outlast the job lease (the refusal
  # on worker_pools), so the lease never lapses under a running job. No retry: a failed --run-one
  # abandons its message, which Service Bus delivers again (up to the queue's max_delivery_count),
  # starting a new execution.
  replica_timeout_in_seconds = each.value.replica_timeout_in_seconds
  replica_retry_limit        = 0

  # The pool's own identity, and the caller's pull identity (registry_identity_id) when it pulls
  # with one, as modules/aca-container-app attaches them.
  identity {
    type         = "UserAssigned"
    identity_ids = local.registry_server != "" && local.registry_username == null && local.registry_identity_id != null ? [module.worker_pool_identity[each.key].id, local.registry_identity_id] : [module.worker_pool_identity[each.key].id]
  }

  # KEDA's Service Bus scaler on the pool's run_to_completion queue alone. One execution per message.
  # The rule carries no authentication secret: it authenticates as the pool's identity, which holds
  # Data Owner on that queue alone (modules/worker-pool-grants), and the identity is set by
  # azapi_update_resource.worker_pool_run_to_completion_trigger below, as azurerm's job rule has no
  # identity argument. Both read the one rule in local.worker_pool_run_to_completion_rules.
  event_trigger_config {
    parallelism              = 1
    replica_completion_count = 1

    scale {
      min_executions              = 0
      max_executions              = each.value.max_executions
      polling_interval_in_seconds = local.worker_pool_run_to_completion_polling_seconds

      rules {
        name             = local.worker_pool_run_to_completion_rules[each.key].name
        custom_rule_type = local.worker_pool_run_to_completion_rules[each.key].type
        metadata         = local.worker_pool_run_to_completion_rules[each.key].metadata
      }
    }
  }

  # The pool's registry block (modules/aca-container-app): its own identity, or the caller's pull
  # identity when registry_identity_id is set.
  dynamic "registry" {
    for_each = local.registry_server == "" ? [] : [1]
    content {
      server               = local.registry_server
      identity             = local.registry_username == null ? (local.registry_identity_id != null ? local.registry_identity_id : module.worker_pool_identity[each.key].id) : null
      username             = local.registry_username
      password_secret_name = local.registry_password_secret_name
    }
  }

  # Exactly the pool's secrets: its value secrets (always empty, as the pools need the vault) and
  # its Key Vault references, resolved as the pool's identity.
  dynamic "secret" {
    for_each = local.worker_pool_value_secrets[each.key]
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "secret" {
    for_each = local.worker_pool_vault_secret_refs[each.key]
    content {
      name                = secret.key
      identity            = secret.value.identity_id
      key_vault_secret_id = secret.value.kv_secret_id
    }
  }

  template {
    # The CA bundle mount the pool gets (main.tf, ca_bundle_secret_file_mounts), written by an init
    # container as modules/aca-container-app writes it.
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
        image = local.worker_pools_resolved[each.key].image
        # Set explicitly: with no cpu or memory the provider sends cpu 0, which the Container Apps
        # API refuses (ContainerAppInvalidCpuResource). The smallest valid pair; it writes one
        # file and exits.
        cpu    = 0.25
        memory = "0.5Gi"
        # The last printf logs one fixed line, never the content, once the file is written
        # (see modules/aca-container-app/main.tf).
        command = [
          "/bin/sh", "-c",
          init_container.value.prepend_image_ca_bundle ? (
            "umask 077 && cat /etc/ssl/certs/ca-certificates.crt > \"${init_container.value.mount_path}/${init_container.value.file_name}\" && printf '%s\n' \"$MASTERLY_FILE_CONTENT\" >> \"${init_container.value.mount_path}/${init_container.value.file_name}\" && printf '%s\n' \"${init_container.key}-init: wrote ${init_container.value.mount_path}/${init_container.value.file_name}\""
            ) : (
            "umask 077 && printf '%s\n' \"$MASTERLY_FILE_CONTENT\" > \"${init_container.value.mount_path}/${init_container.value.file_name}\" && printf '%s\n' \"${init_container.key}-init: wrote ${init_container.value.mount_path}/${init_container.value.file_name}\""
          )
        ]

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
      name    = "workers-${each.key}-rtc"
      image   = local.worker_pools_resolved[each.key].image
      command = ["python", "-m", "masterly_app.workers", "--run-one", "--pool", each.key]
      cpu     = each.value.cpu != null ? each.value.cpu : var.worker_pools[each.key].cpu
      memory  = each.value.memory != null ? each.value.memory : var.worker_pools[each.key].memory

      # The pool's env (worker_pools_env, main.tf), with its own AZURE_CLIENT_ID and
      # MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS, and its secret-sourced env. MASTERLY_WORKER_HEALTH_PORT
      # comes with it; the job has no ingress and no probe, so nothing reads that port.
      dynamic "env" {
        for_each = local.worker_pools_env[each.key]
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.worker_pools_env_secret_refs[each.key]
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
    # As on the apps and caj-migrate: CD owns the running image, Terraform seeds it on create and
    # then ignores drift. Azure back-fills "Consumption" in a VNet-integrated environment.
    ignore_changes = [template[0].container[0].image, workload_profile_name]
  }

  # module.worker_pool's list: the trigger authenticates with the queue-scoped Data Owner grant
  # (module.worker_pool_grants), and the first pull and secret read need the pool's other grants.
  depends_on = [
    azurerm_postgresql_flexible_server_configuration.pgbouncer,
    azurerm_network_security_group.private_endpoints,
    azurerm_private_endpoint.postgres,
    azurerm_private_dns_zone_virtual_network_link.postgres,
    azurerm_private_endpoint.redis,
    azurerm_private_dns_zone_virtual_network_link.redis,
    azurerm_private_endpoint.key_vault,
    azurerm_private_dns_zone_virtual_network_link.key_vault,
    azurerm_private_endpoint.key_vault_audit,
    azurerm_private_endpoint.key_vault_delivery,
    azurerm_private_endpoint.key_vault_erasure,
    azurerm_private_endpoint.servicebus,
    azurerm_private_dns_zone_virtual_network_link.servicebus,
    azapi_resource_action.migrate_start,
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    azurerm_subnet_network_security_group_association.environment,
    time_sleep.environment_move["worker_pools"],
    module.worker_pool_grants,
    azurerm_servicebus_queue.worker_pool_run_to_completion,
  ]
}

# The job's trigger rule authenticates as the pool's identity. azurerm's job resource has no
# argument for a scale rule's identity (the app's custom_scale_rule has identity_id; the job's rules
# block does not), and the namespace refuses SAS, so the rule's identity is set here, on the job the
# resource above created: azapi reads the job, replaces its event trigger with the same one whose
# rule names the pool's identity, never an authentication secret, and writes the job back. That
# read-and-write keeps every other setting, as the job's secrets are all Key Vault references (a
# pool's value secrets are always empty, as the pools need the vault). azurerm does not read a
# rule's identity, so it plans no change for it; but its own update of the job writes the rule
# without one, so any update or replacement of the job replaces this resource too
# (replace_triggered_by), which writes the identity again in the same apply.
resource "azapi_update_resource" "worker_pool_run_to_completion_trigger" {
  for_each = local.worker_pools_run_to_completion

  type        = "Microsoft.App/jobs@2026-07-01"
  resource_id = azurerm_container_app_job.worker_pool_run_to_completion[each.key].id

  body = {
    properties = {
      configuration = {
        triggerType = "Event"
        eventTriggerConfig = {
          parallelism            = 1
          replicaCompletionCount = 1
          scale = {
            minExecutions   = 0
            maxExecutions   = each.value.max_executions
            pollingInterval = local.worker_pool_run_to_completion_polling_seconds
            rules = [merge(local.worker_pool_run_to_completion_rules[each.key], {
              identity = module.worker_pool_identity[each.key].id
            })]
          }
        }
      }
    }
  }

  lifecycle {
    replace_triggered_by = [azurerm_container_app_job.worker_pool_run_to_completion[each.key]]
  }

  # The scaler reads the queue with the Data Owner grant, which must exist before the rule names
  # the identity.
  depends_on = [module.worker_pool_grants]
}

output "worker_pools_app_names" {
  value       = { for pool, app in module.worker_pool : pool => app.name }
  description = "Container App name of each worker pool, keyed by pool (ca-workers-<pool>). Empty with worker_pools = {}."
}

output "worker_pools_identity_principal_ids" {
  value       = { for pool, identity in module.worker_pool_identity : pool => identity.principal_id }
  description = "Object (principal) id of each worker pool's identity, id-<prefix>-workers-<pool>, keyed by pool. Empty with worker_pools = {}."
}
