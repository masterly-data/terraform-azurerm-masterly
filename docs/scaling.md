# Scaling

How the install's apps scale, what each replica gets, and the connection budget the scale
limits imply.

## Scaling

`ca-api` defaults to a **single replica** — with the in-memory session registry a second
replica would drop sessions. `enable_redis` switches sessions to the redis registry and
unlocks `api_max_replicas > 1` (the module refuses the combination scale-out-without-Redis
at plan time). `enable_workers` moves the async-pipeline loop to its own `ca-workers` app; it, or
`worker_pools`, is required with `enable_key_vault`.
`frontend_max_replicas` (default 3, at least `frontend_min_replicas`) caps the frontend, which
Container Apps scales on HTTP load.

**Scale-to-zero** (`api_min_replicas = 0` / `frontend_min_replicas = 0`) is the idle-cost
posture for evaluation installs (the demo runs it): Container Apps stops the replicas when
idle and the default HTTP scale rule wakes them on the next request. The costs: cold-start
latency on the first request, in-memory sessions drop when the last api replica stops
(unless `enable_redis`), and, without the Key Vault and workers (the one shape where the api
runs the loop), the api's in-process worker loop only polls while a replica is up — async jobs
stall until the next request. Refused in `mode=production`. The workers
floor (`workers_min_replicas`) stays >= 1 by design: nothing HTTP-wakes an ingress-less
polling loop. `mode=production` refuses 0 there too.

One interaction to know about: the frontend's readiness probe calls the api, so on a
scaled-to-zero install the first wake also waits for an api replica. The probe's budget (485s
of continuous failure) is sized past any cold start we have measured, including a first apply
pulling the api image onto a cold node — so in practice this costs wake latency rather than an
activation. It also means the probe traffic holds the api up while a frontend replica exists:
the api idles down a few minutes after the frontend rather than alongside it.

The trade this makes, stated plainly: **the frontend's availability is now coupled to the api.**
If the api stays down longer than the budget, ACA pulls the frontend replicas out of rotation
and the install answers a bare `503` at `frontend_url` instead of loading the app. That is the
intended behaviour for a *misconfigured* install — a frontend that cannot reach its api is not
serving anything useful, and letting it look healthy is how two wiring faults ran for hours
undetected. But it also applies to a *healthy* install during a long backend outage, where the
app would otherwise have loaded and shown its degraded-data-plane banner. The gate is not
currently an input — it is fixed in the module — so if that trade is wrong for your
environment, raise it with us rather than editing a vendored copy.

### How `ca-workers` scales

`ca-workers` runs between `workers_min_replicas` (1 unless `capacity_profile` sets it, see
[Capacity profiles](#capacity-profiles)) and `workers_max_replicas` (default 1). What moves it between the two depends on the bus:

- **On the Service Bus binding** (`enable_service_bus = true`) the module adds an
  `azure-servicebus` scale rule on the jobs queue the workers receive from, with a target of
  `workers_scale_messages_per_replica` messages per replica (default **1**), between
  `workers_min_replicas` and `workers_max_replicas`. One message can carry thousands of records
  (an ingest batch is up to 5,000), so the cost is in records per message, not in messages: a
  target of 5 never scaled out for a few large batches. Set it to 5 for the earlier behaviour.
  Beside it the module adds a CPU rule, `workers_scale_cpu_percent` (default **70**, a whole
  number from 1 to 100), that adds a replica when the average CPU utilisation passes that
  percentage; `null` adds no CPU rule. The CPU rule uses no identity and no grant, and Container
  Apps' CPU scaler cannot scale to zero, so it never replaces the queue rule: with
  `workers_min_replicas = 0` the queue rule is still what wakes a replica. Both only have an effect
  while `workers_max_replicas` is above the minimum. The queue rule
  authenticates as the identity `ca-workers` runs as (`id-<prefix>-workers`, or the apps' managed
  identity on an install without the vault whose out-of-band pull grant would have to reach
  `id-<prefix>-workers` first), which the module grants
  **Azure Service Bus Data Owner** on the jobs queue alone, to let the scaler read the queue's message count. With the
  rule in place, `workers_min_replicas = 0` is a usable setting on this binding: the rule is what
  starts a worker when jobs arrive.
- **Not yet proven on a live install.** Three things about the Service Bus rule rest on Azure's
  documentation and have not yet been shown on a running install: that Data Owner at queue scope
  is enough for the scaler (if it is not, the grant moves to the namespace); that the scaler
  reaches a Premium namespace with public network access disabled, which is the production
  shape; and how quickly replicas are added and removed as the queue fills and drains. They are
  checked on a live install before the version that carries this rule is released, and this
  section will say what that showed.
- **On the polling binding** (the default) each Environment's queue lives in its own Postgres
  database and there is no single queue length to scale on, so `ca-workers` stays at
  `workers_min_replicas` whatever `workers_max_replicas` says. The module plans such a
  configuration but warns about it. Raise `workers_min_replicas` to run more workers there.

Jobs are claimed per Environment and job kind across all replicas: jobs of different kinds, or in
different Environments, run in parallel, and two jobs of the same kind in one Environment never
overlap. An extra replica adds throughput and never duplicates work.

A stopping worker (scale-in, a new revision, a restart) claims no new job and finishes the jobs
it is running. `workers_termination_grace_period_seconds` (default **600**, the most Container
Apps allows; 0-600) is how long it has before it is killed. A job cut off by a kill is retried
only after its lease expires, so a grace period long enough for your longest jobs is what keeps a
scale-in from delaying them. The cost is on the other side: a revision swap (a new image, a
changed setting) can wait up to that long for the old worker to stop.

### Worker pools

`worker_pools` splits the work `ca-workers` does into pools (ADR 0102 A1, ADR 0120 §6): one
Container App, `ca-workers-<pool>`, per entry, each running as its own user-assigned identity,
`id-<prefix>-workers-<pool>`, with its own row of grants. The keys are `core` and `integration`.

**Off by default, and not for use yet.** With `worker_pools = {}` (the default) the module plans
no pool app, identity or grant, and nothing changes. The input exists so that the pools can be
turned on and verified on a live install in a later change (MAS-4467); until then, keep
`ca-workers` (`enable_workers`). No mode makes pools the default.

What a pool is:

- **On the polling binding** (the default) a pool has no ingress, no Service Bus queue and no
  scale rule: it runs at its `min_replicas`, as `ca-workers` does on the polling binding.
- **On the Service Bus binding** (`enable_service_bus = true`) each pool has a queue of its own
  (ADR 0102 A3); see "Worker pools on Service Bus" below.
- **In place of `ca-workers`.** The pools own the job loop: `ca-api` gets
  `MASTERLY_INPROCESS_WORKER = "false"`, as with `enable_workers`, and `mode = "production"`
  accepts a non-empty `worker_pools` in place of `enable_workers = true`. `enable_key_vault`
  needs a workers process too, and the pools count as one.
- **The same env and secrets as `ca-workers`**, with the pool's own identity's client id as
  `AZURE_CLIENT_ID`, except that only `core` carries the install credential (see the table
  below). Each pool resolves every Key Vault reference, and pulls its image (unless
  `registry_identity_id` is set), as its own identity alone. With `migrations = "job"` each pool
  signs in to Postgres as `masterly_workers`, the role `ca-workers` would use.
- **Its image and command** default to the api image and
  `["python", "-m", "masterly_app.apps.worker_<pool>"]`; both can be set per pool. `min_replicas`,
  `max_replicas`, `cpu` and `memory` size each pool (the 1 vCPU : 2 GiB ratio below applies). The
  pool's `termination_grace_period_seconds` and environment are `ca-workers`' own
  (`workers_termination_grace_period_seconds`, `workers_environment`).
- **Health probes (ADR 0102 A6).** Each pool has an HTTP liveness probe on `/healthz` and a
  readiness probe on `/readyz`, both on container port 8001, and `MASTERLY_WORKER_HEALTH_PORT =
  "8001"` in its env (the backend's "Pool worker probes", `docs/deploy.md`). `ingress_enabled`
  stays `false`: the port is unauthenticated and nothing outside the replica reaches it.
  `/healthz` turns 503 when the pool's heartbeat is stale (90 s polling, 60 s Service Bus);
  `/readyz` checks the primary database and the control-plane store, up to 6 s per answer, so the
  readiness timeout is 8 s. Both budgets are 485 s of continuous failure (liveness 5 s + 24 × 20 s,
  readiness 5 s + 48 × 10 s), the same as `ca-api`, and there is no startup probe, so liveness
  covers a slow boot. A pool image or command override must run a backend release whose pool root
  answers on `MASTERLY_WORKER_HEALTH_PORT` (the release that ships the backend's
  `worker-health-port` change); an older image or a non-pool command fails liveness and restarts
  about every 485 s. The default pool image is the api image this module release pins, and the
  backend's `worker-health-port` change is not in a tagged release yet, so pools need a backend
  release that ships it and a module release that pins that image before they are turned on.
  `ca-workers` has no probe.
- **`max_replicas` is bounded by ADR 0102 A4.** Count every pool replica in the
  [connection budget](#connection-budget) as a `ca-workers` replica, at its `max_replicas`. On
  the polling binding a pool stays at `min_replicas`; on the Service Bus binding it scales up to
  `max_replicas` on its queue.

What each pool's identity is granted:

| Grant | `core` | `integration` |
|---|---|---|
| `AcrPull` on `acr_id` (an identity mode, `acr_id` set, no `registry_identity_id`) | yes | yes |
| Key Vault Secrets User on the main vault | yes | yes |
| The Redis access policy (`redis_auth = "entra"`) | yes | yes |
| The signing keys role on the main vault, on the audit vault and on the erasure vault | yes | no |
| The email sender role on the ACS resource (`email_acs_enabled`; no access keys, key rotation or delete) | no | yes |
| The install credential (licence refresh and fleet telemetry: `MASTERLY_TELEMETRY_CLIENT_ID`, `MASTERLY_TELEMETRY_URL`, `MASTERLY_LICENSE_ISSUER_URL` and the `telemetry-client-secret` reference) | yes | no |
| The delivery secrets reader role (`getSecret` alone) on the delivery vault | no | yes |
| The erasure secret reader role (`getSecret` alone) on the erasure vault | no | yes |
| Azure Service Bus Data Receiver and Data Owner on the pool's own queue (`enable_service_bus`) | yes | yes |
| Azure Service Bus Data Sender on the namespace (`enable_service_bus`) | yes | yes |
| Azure Service Bus Data Receiver and Data Owner on the pool's own `run_to_completion` queue (the pool's `run_to_completion` set) | if set | if set |

No pool gets the app secrets role, Key Vault Secrets Officer or Crypto Officer, the signing key
reader, audit head reader or delivery secrets writer role, any Service Bus role other than those
above, or any grant at a resource group's or subscription's scope. Unlike `ca-workers`, `core` holds no app secrets role, so
it cannot delete secrets.

**`core` holds nothing on the delivery vault** (ADR 0120 §6): only `integration` reads
delivery-target secrets, and with pools `ca-api`'s identity holds only the delivery secrets writer
role there (`setSecret` and `delete`). Every pool carries `MASTERLY_DELIVERY_KEYVAULT_URL`, as it
carries the rest of `ca-api`'s environment; a URL is not a grant. The protection takes effect only
once an application release writes delivery-target secrets to that vault (MAS-5815); until then they
remain in the main vault, where both pools hold Key Vault Secrets User. See
[identity.md](identity.md), "Delivery target vault".

**`core`'s signing keys role reaches the whole main vault.** The role carries `setSecret` and key
create and sign, scoped to the main vault, so `core` can set any secret there, not only the
erasure names. That residual is accepted until the erasure names move to a vault of their own
(MAS-4246). The module creates that vault, the erasure vault ([identity.md](identity.md),
"Erasure vault"), and grants the pools on it: `core` holds the signing keys role there, and
`integration` the erasure secret reader role, `getSecret` alone, so `integration` can neither sign
nor write there. The names move there only with an application release that reads
`MASTERLY_ERASURE_KEYVAULT_URL`, and `core`'s signing keys role on the main vault stays until an
application release reads the erasure vault. The Blob and model-endpoint grants follow in MAS-4692.

**Only `core` carries the install credential (ADR 0120 §6).** Licence refresh and the fleet
snapshot run there, so `integration` gets neither the credential's env nor its Key Vault
reference. Its Key Vault Secrets User is on the whole main vault, as the runtime-sealed secrets
need, but a role assignment condition limits it to the pool's own `install-*` secrets, so it
cannot read `install-telemetry-client-secret` either.

**Worker pools on Service Bus.** Off by default, as the pools are: with `worker_pools = {}` the
module plans no pool queue, grant, scale rule or alert, and sets no routing env, on either binding.
With `worker_pools` set and `enable_service_bus = true`:

- **A queue per pool.** Each pool gets `masterly-jobs-<pool>-continuous_worker` in the install's
  namespace, with the delivery settings of `masterly-jobs` (10 deliveries, dead-lettering on
  expiry, a 5-minute lock). The name comes from the application's queue template,
  `masterly-jobs-{pool}-{mode}`, with the mode `continuous_worker`. `masterly-jobs` stays.
- **Grants on its own queue alone.** Each pool's identity holds Azure Service Bus Data Receiver and
  Data Owner on its own queue, and Data Sender on the namespace. A pool can therefore publish a
  job's signal to any pool's queue, but cannot receive from, dead-letter, purge or manage another
  pool's queue or `masterly-jobs`. Data Owner is there for the scaler, as on `ca-workers`.
  Local (SAS) authentication stays off on the namespace.
- **`ca-api` sends only.** With pools, `ca-api` runs no job loop, so its identity
  (`id-<prefix>-apps`) holds Service Bus Data Sender on the namespace and nothing else there: the
  module plans no Data Receiver and no Data Owner for it, and it cannot receive from a pool's
  queue or `masterly-jobs`.
- **A scale rule on its own queue.** Each `ca-workers-<pool>` gets one `azure-servicebus` rule on
  its own queue, authenticated as its own identity, at `workers_scale_messages_per_replica`
  messages per replica, between the pool's `min_replicas` and `max_replicas`. No CPU rule is added.
  `mode = "production"` still requires `min_replicas >= 1`.
- **Routing env.** `ca-api` and every pool get `MASTERLY_SERVICEBUS_QUEUE_PER_POOL = "true"` and
  `MASTERLY_SERVICEBUS_QUEUE_TEMPLATE = "masterly-jobs-{pool}-{mode}"`, from the same module value
  the queue names come from. Each pool keeps its own `AZURE_CLIENT_ID`. Unless a pool sets
  `run_to_completion` (below), the module does not set `MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS`,
  so run-to-completion jobs go to the pool's `continuous_worker` queue too, and the pool's
  continuous worker runs them.
- **Needs api `v0.138.0` or later.** That is the first image that reads the two routing keys and
  routes per pool (MAS-4644, MAS-4645); an older image ignores them. Worker pools need
  `enable_key_vault`, with which the plan already refuses an `api_image` tagged below `v0.138.0`.
  The plan does not read a pool's own `image`, so keep one you set at that release or later.
- **A dead-letter alert per pool queue.** With diagnostics on, each pool queue gets
  `alert-<prefix>-servicebus-dead-letters-<pool>`, at `alert_servicebus_dead_letter_threshold`,
  beside the `masterly-jobs` alert.
- **Not yet proven on a live install** (MAS-4467): that Data Owner on the queue alone is enough
  for the scaler, as for `ca-workers` above (namespace scope is the fallback); that each pool
  scales on its own queue; and that a published job reaches the right pool's worker.

**Run-to-completion jobs (`run_to_completion`).** Off by default: a pool without it plans nothing
new. A job kind the application marks run-to-completion (a full rebuild, rematch or reindex, ADR
0102 A2) otherwise runs in one of the pool's continuous worker lanes for as long as it takes. Set
`run_to_completion` on a pool to run those kinds as an event-triggered Container Apps job instead:
one execution per signal, which claims one job, runs it and exits. Which kinds run to completion
is the application's routing table, not a module input. For each pool that sets it:

- **A queue.** `masterly-jobs-<pool>-run_to_completion`, from the same template with the mode
  `run_to_completion`, with the `continuous_worker` queue's delivery settings.
- **A job.** `caj-workers-<pool>-rtc`, in the pool's environment, running as the pool's identity
  (`id-<prefix>-workers-<pool>`) on the pool's image, env, secrets, Key Vault references and CA
  bundle, with the command `["python", "-m", "masterly_app.workers", "--run-one", "--pool",
  "<pool>"]`. Its event trigger has one `azure-servicebus` rule, on the pool's `run_to_completion`
  queue alone, authenticated as the pool's identity and never with a SAS or connection-string
  secret; the pool's app keeps scaling on its `continuous_worker` queue alone, so neither takes the
  other's signals. azurerm's job resource cannot set a scale rule's identity, so the module sets
  it with an `azapi_update_resource` on the job, rewritten whenever the job itself is updated.
  `max_executions` caps the executions running at once; `cpu` and `memory` default to the pool's.
  An execution does not retry: a failed run abandons its message, which Service Bus delivers again
  (up to 10 times, then dead-letters it).
- **Grants on that queue alone.** Azure Service Bus Data Receiver (the execution receives and
  settles its message) and Data Owner (the trigger reads the queue's length) for the pool's
  identity, on the `run_to_completion` queue alone, never the namespace. The pool's Data Sender on
  the namespace covers the sweep that signals the queue again. The job gets no role the pool does
  not have, and no pool gets the app secrets role.
- **Routing env.** `ca-api`, every pool and every such job get
  `MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS`, the pools that set `run_to_completion`, sorted and
  comma-separated (`core`, or `core,integration`). `ca-api` then sends those pools'
  run-to-completion signals to their `run_to_completion` queues, the pool's continuous worker
  leaves those jobs queued for the job, and its sweep signals that queue again. With no pool set the
  module writes no such env, and no app's environment changes.
- **Timeout.** `replica_timeout_in_seconds` is how long one execution may run, and must be greater
  than the job lease, 900 seconds (the application's default, which the module does not change):
  at or below it the lease could lapse under a running job and a second execution claim it. Size
  it to the longest run-to-completion job you expect.
- **Needs api `v0.138.0` or later.** That is the first image with `--run-one --pool` (MAS-4482)
  and the `MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS` routing (MAS-4481), the same release as pools.
  The plan already refuses an `api_image` tagged below `v0.138.0` with worker pools; it does not
  read a pool's own `image`, so keep one you set at that release or later.
- **Not yet proven on a live install**: that queue-scoped Data Owner is enough for a job's
  trigger, that the identity the azapi update sets survives Azure's own handling of the job, and
  that each execution consumes exactly one message. No alert watches the `run_to_completion` queue
  or failed executions yet.

**No per-pool app alerts yet.** The workers alerts (`diagnostics.tf`) watch `ca-workers`; with
pools in its place, no alert watches a pool's replicas or memory. Only the pool queues'
dead-letter alerts above are per pool.

**Not in the outbound allowlist yet.** The `outbound_allowlist` output lists `ca-workers`' hosts,
and leaves the control plane (`license_issuer_url`, `telemetry_url`) with `ca-api` when
`enable_workers` is off; it lists nothing for a pool. A firewall built from it can block a pool's
vault, database, email and Service Bus traffic. The pools do count where a workload is placed:
`retire_runtime_environment` is refused while they run on `aca-<prefix>`, a move to another
environment waits as `ca-workers`' does, and the zone-redundancy warning names a pool below two
replicas.

The plan refuses:

- `worker_pools` with `enable_workers = true`: `ca-workers` and the pools would both run the job
  loop;
- `worker_pools` with `database_auth = "entra"` on the module's Postgres server, under either
  `migrations` value: no Postgres login role exists for a pool's identity;
- `worker_pools` with `enable_key_vault = false`: each pool resolves its secrets from the vault;
- a pool whose `max_replicas` is below its `min_replicas`;
- a pool with `min_replicas` below 1 in `mode = "production"`: on the polling binding nothing
  wakes a pool from zero, and on the Service Bus binding that its scale rule does is not yet
  verified;
- a key other than `core` or `integration`;
- a pool's `run_to_completion` with `enable_service_bus = false`: on the polling binding there is
  no queue to trigger the job, so the pool's continuous worker runs those jobs;
- a `run_to_completion.replica_timeout_in_seconds` of 900 or less, the job lease;
- a `run_to_completion.max_executions` below 1.

If your images pull from a private registry as the module's identities, set `acr_id` or
`registry_identity_id`: a pool's identity is created in the same apply as its app, so an AcrPull
grant made out of band cannot be in place before the app's first pull.

### CPU and memory per replica

`app_resources` sizes each app's replicas, keyed by app name (`api`, `frontend`, `workers`). An
app that is not listed keeps 0.5 vCPU / 1Gi. Container Apps accepts only the ratio 1 vCPU : 2 GiB,
from 0.25 vCPU / 0.5Gi to 2 vCPU / 4Gi in steps of 0.25 vCPU, so either attribute alone is
enough; set both and they must agree, or the plan is refused:

```hcl
app_resources = {
  api     = { cpu = 1 }                   # 1 vCPU / 2Gi, what the production example sets
  workers = { cpu = 1.5, memory = "3Gi" } # both stated: they must be in the ratio
}
```

Changing an app's size rolls that app to a new revision on the next apply. The `workers-memory`
alert follows the workers' size: its threshold is a share of whatever memory the replica has.

### Connection budget

The api creates one database per Masterly Environment (ADR 0003), and each backend process
(`ca-api` replica, `ca-workers` replica) holds connection pools per Environment in use. Count them
against the server's `max_connections`, which the connections alert also measures.

`postgres_pgbouncer = true`, or `capacity_profile = "standard"` or `"enterprise"` with
`postgres_pgbouncer` unset, turns on the Flexible Server's built-in PgBouncer in transaction mode
(`pgbouncer.enabled = true`, `pgbouncer.pool_mode = TRANSACTION`,
`pgbouncer.max_prepared_statements = 100`). `MASTERLY_DATABASE_URL` then points at the pooler on
port 6432 and `MASTERLY_DATABASE_POOLER` is `transaction`. `MASTERLY_DATABASE_DIRECT_URL`
(secret `database-direct-url`, same server, role and `postgres` database) stays on 5432 for what a
transaction pooler cannot carry, such as creating an Environment's database. Under
`database_auth = "entra"` neither URL carries a password. Built-in PgBouncer is not offered on
burstable (`B_*`) SKUs, and the input is refused with `external_database_url`.

**Needs an api image that carries MAS-1615** (masterly-application-backend PR #488). An older image
ignores `MASTERLY_DATABASE_POOLER` and fails through the pooler. All three settings change in
one apply, so roll the api image first.

**Turning it off interrupts the database connection during the rollout.** When the module builds
the network, the apply on turn-on updates the endpoints' network security group to admit 6432 and
turns PgBouncer on before the apps roll to the :6432 URL. Setting `postgres_pgbouncer` back to
`false` keeps that order: the network security group drops 6432 first, and only then do `ca-api`
and `ca-workers` roll to a revision on 5432. Until the new revisions are healthy, the running ones
cannot open new connections to the pooler. PgBouncer itself is switched off only after the apps
have moved. Turn it off in a maintenance window. With injected subnets the 6432 rule is yours
(see [docs/networking.md](networking.md#network-security-baseline)): add it before turning
the input on, and remove it only after the apps have rolled to 5432.

Per process and Environment:

- Through the pooler (6432): the session pool, 5 + 10 (pool size plus overflow) = up to 15
  client connections. They share the pooler's server-side connections.
- Direct (5432): the direct pool, 1 + 4 = up to 5 connections, held on the server itself.

Multiply by `api` replicas (`api_max_replicas`), `ca-workers` replicas (`workers_max_replicas`) and
the Environments in use (at most the Environment limit your license grants, `engine_max`; it is a
license claim, not a module input):

    processes          = api replicas + workers replicas
    pooler clients     = processes x Environments x 15
    direct on 5432     = processes x Environments x 5
    pooler server side = (Environments + 1) x pgbouncer.default_pool_size (Azure's default: 50)

The pooler clients do not count against `max_connections`, but the pooler's own server-side
connections do. Each Environment is a separate database, so PgBouncer opens a separate server pool
for it, plus one for the install-level `postgres` database that `MASTERLY_DATABASE_URL` names.
Each pool holds up to `pgbouncer.default_pool_size` connections (the module does not set it; the
default is 50, and you can change it through `postgres_server_parameters`).

*Worked example, `GP_Standard_D2ds_v5`* (8 GiB, default `max_connections` 859): 3 api and 2
workers replicas make 5 processes; with 4 Environments that is 5 x 4 x 15 = 300 pooler client
connections and 5 x 4 x 5 = 100 direct connections. The 100 direct connections count against 859
in full, and so do the pooler's server-side connections: up to (4 + 1) x 50 = 250. Together up to
350 of 859. The 300 pooler clients themselves do not count, since PgBouncer multiplexes them.
Without the pooler the same install would open 5 x 4 x (15 + 5) = 400.

*Worked example, `B_Standard_B1ms`* (`max_connections` 50): there is no built-in PgBouncer, so
every connection is a server connection. 1 api and 1 workers replica make 2 processes; with 2
Environments that is 2 x 2 x (15 + 5) = 80, above 50. Use fewer Environments or replicas, or a
`GP_*` SKU with `postgres_pgbouncer = true`.

The connections alert keeps measuring the server's `max_connections`; it does not count pooler
clients.

## Capacity profiles

`capacity_profile` sizes the services an install already has, all at once (ADR 0120 §4). It
never changes the topology: it adds no app, environment or subnet, and it turns nothing on that
the install does not run.

| Profile | Postgres SKU | Built-in pooler | Service Bus tier | Minimum replicas api / frontend / workers |
|---|---|---|---|---|
| `small` (evaluation only) | `B_Standard_B1ms` | off | Standard | 1 / 1 / 1 |
| `standard` | `GP_Standard_D2ds_v5` | on | Standard | 2 / 1 / 1 |
| `enterprise` | `GP_Standard_D4ds_v5` | on | Premium (chosen by you, see below) | 2 / 2 / 2 |

**No profile turns on zone-redundant HA.** It is `postgres_zone_redundant_ha` alone, off by
default on every profile and in every mode (ADR 0120, 2026-11-20 amendment); see
[Zone-redundant HA](#zone-redundant-ha) below.

Each value resolves in this order: the input set explicitly (`postgres_sku_name`,
`postgres_pgbouncer`, `servicebus_sku`, `api_min_replicas`,
`frontend_min_replicas`, `workers_min_replicas`), then the profile's, then the input's earlier
default. Leaving `capacity_profile` unset (the default) therefore changes nothing on an existing
install: `B_Standard_B1ms`, no pooler, Service Bus Standard and minimum replicas 1 / 1 / 1,
as before. Every guard judges the resolved value, so `mode = "production"` refuses a burstable
SKU or a replica floor of 0 however it was reached. On the provisioned server, a burstable SKU set
explicitly under `standard` or `enterprise` is refused in any mode until the pooler is set off too
(`postgres_pgbouncer = false`), and `postgres_zone_redundant_ha = true` is refused on a burstable
SKU: Azure offers neither on burstable SKUs.

- **`small` is refused in `mode = "production"`**, whatever the other inputs say.
- **With `external_database_url`** the profile's Postgres values do not apply: there is no server
  to size and no built-in pooler, so the apps keep the URL you supplied. The replica floors still
  apply.
- **A profile does not raise a maximum.** `standard` and `enterprise` set an api floor of 2, so set
  `api_max_replicas` to at least 2, which needs `enable_redis`. `enterprise` sets a frontend floor
  of 2 (the default `frontend_max_replicas` of 3 covers it) and, with `enable_workers`, a workers
  floor of 2: set `workers_max_replicas` to at least 2. On the polling binding `ca-workers` stays
  at its minimum, so set `workers_max_replicas` equal to the floor there. The plan names each
  maximum that is below its floor.

### How enterprise reaches Service Bus Premium

No profile chooses a Service Bus tier. Moving an existing namespace to or from Premium replaces
it, together with its queue and role assignments, and the module cannot tell a new namespace from
an existing one. So with `servicebus_sku` unset, `small` and `standard` keep the earlier default,
Standard, and `enterprise` with `enable_service_bus = true` is refused at plan until you choose:
`servicebus_sku = "Premium"`, enterprise's tier, for a new namespace, or `"Standard"` to keep an
existing Standard namespace unchanged. `mode = "production"` requires `servicebus_sku` with Service
Bus on whatever the profile.

### Zone-redundant HA

`postgres_zone_redundant_ha = true` gives the starter Postgres server a synchronous standby in
another availability zone, which Azure fails over to in about two minutes with no data loss. It is
off by default on every profile and in `mode = "production"`, because by default the install's
Container Apps environments are not zone-redundant
([`environment_zone_redundant`](networking.md#zone-redundancy)): a zone failure can take the apps down whatever Postgres does,
so the standby protects the data more than it protects uptime, at twice the server's compute.

Without it, a zone failure is recovered by a point-in-time restore into another zone. Azure
documents up to 5 minutes of data loss, and downtime from minutes to hours depending on the data's
size. What that means for the profiles' recovery objectives (ADR 0120 §4):

| Profile | Objective (data loss / downtime) | Without HA |
|---|---|---|
| `small` | 1 hour / 24 hours | holds |
| `standard` | 15 minutes / 4 hours | data loss holds; downtime holds once a restore drill on your data's size fits 4 hours |
| `enterprise` | near zero / 1 hour | does not hold: set `postgres_zone_redundant_ha = true` |

`mode = "production"` with `capacity_profile = "enterprise"` and HA off plans, with a warning
(`enterprise_production_without_postgres_ha`). HA needs a General Purpose or Memory Optimized SKU
and a region with availability zones. With `external_database_url` the input is ignored: your
database's availability is yours.

**Upgrading from a version where `standard` or `enterprise` turned HA on.** An install that set
the profile and left `postgres_zone_redundant_ha` unset plans removing its standby (an in-place
update that restarts the server). Set `postgres_zone_redundant_ha = true` before upgrading to keep
it.

### Changing the profile on an existing install

- **The Postgres server is updated in place, never replaced.** A profile reaches only the SKU
  and the pooler parameters; it never reaches the server's name, version, administrator login,
  zone or geo-redundant backup, any of which would replace the server and its databases.
- **A SKU change, or turning HA on or off, restarts the server.** Both are in-place updates, but Azure
  restarts the server to apply them, so plan the change in a maintenance window.
- **The pooler needs an api image that carries MAS-1615.** Moving to `standard` or `enterprise`
  turns on the built-in PgBouncer unless `postgres_pgbouncer = false` is set, and the apps roll to
  the pooler on 6432 in the same apply (see [Connection budget](#connection-budget)). Roll the api
  image first, or keep the pooler off until you have.

### Recovery objectives

ADR 0120 §4 states a recovery point and recovery time objective per profile:

| Profile | RPO / RTO |
|---|---|
| `small` | 1 h / 24 h |
| `standard` | 15 min / 4 h |
| `enterprise` | near zero / 1 h |

**Unverified.** These are the objectives each profile is sized for with zone-redundant HA on, and,
for enterprise's downtime through a zone failure, with zone-redundant environments too; without HA,
see [Zone-redundant HA](#zone-redundant-ha). The restore and failover
drills that would show an install meeting them have not been run, and this section will say what
they showed once they have.
