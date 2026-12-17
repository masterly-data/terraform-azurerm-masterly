# The runtime-environment manifest

[`RUNTIME_ENV.json`](../RUNTIME_ENV.json) is this module's machine-readable statement of which
environment variables it sets on each of the install's container apps — `ca-api`, `ca-workers`,
`ca-frontend` and `ca-serve` — and on the `caj-migrate` Container Apps job, by **name**. It carries no value: a value is per install, and several of
them are secrets.

It exists so that fact is written down once, by a program, and read everywhere. The application
images read their configuration from the environment at start, each application's repository
documents the contract its container reads, and the module is what wires an install's values to
those names. Three descriptions of one list, maintained by hand in three places, drift — and
drift here is silent: a name the module sets that no application reads lands on the container
and does nothing, and a name an application reads that nobody documented is one an operator of a
non-module install never learns to set. The manifest is what each application repository checks
its own code and runbook against, so the three descriptions cannot part quietly.

**It is generated, never edited.** `scripts/check_runtime_env.py --write` derives it from the
`.tf` files at the module root — the env a container receives is assembled from locals spread
over `main.tf`, `email.tf`, `entra-auth.tf`, `keyvault.tf`, `migrate.tf`, `redis.tf` and
`workers.tf` and merged into each app's `env` and `env_secret_refs` (for the job, into its
`dynamic "env"` blocks) — and the same script, without `--write`,
fails CI on every pull request where the committed file is not what the `.tf` files produce. A name that appears
only in a comment is not set and is not listed.


## Where to get it

The manifest lives at the repository root and ships with every tag, including the tarball an
air-gapped install receives.

| You want | Read |
|---|---|
| What the newest module sets | `https://raw.githubusercontent.com/masterly-data/terraform-azurerm-masterly/main/RUNTIME_ENV.json` |
| What one specific release sets | `https://raw.githubusercontent.com/masterly-data/terraform-azurerm-masterly/vX.Y.Z/RUNTIME_ENV.json` |
| A local checkout | `RUNTIME_ENV.json` at the root of the module |

Both are plain static files over HTTPS: no credential, no API token, no rate-limited API call.
Versions tagged before the manifest existed have no copy of it.


## The shape

```json
{
  "schema_version": 1,
  "module": "masterly-data/masterly/azurerm",
  "apps": {
    "ca-api": {
      "env": ["MASTERLY_MODE", "MASTERLY_REGION"],
      "env_secret_refs": ["MASTERLY_DATABASE_URL"]
    },
    "ca-frontend": {
      "env": ["MASTERLY_API_BASE_URL"],
      "env_secret_refs": []
    }
  }
}
```

The values above are illustrative. Read the real ones from the file; a name transcribed into
your own source is the defect this manifest exists to kill.

| Field | Type | Required | Meaning |
|---|---|---|---|
| `schema_version` | integer | yes | The version of *this shape*. `1` today. See "Compatibility". |
| `module` | string | yes | The Terraform Registry source, `namespace/name/provider` — the same value `MANIFEST.json` carries. |
| `apps` | object | yes | One entry per container app and Container Apps job the module can create, keyed by its name (`ca-api`, `ca-frontend`, `ca-serve`, `ca-workers`, `ca-workers-${each.key}`, `caj-migrate`, `caj-workers-${each.key}-rtc`). The worker pools' apps (`worker_pools`) share one entry, keyed by the name template `ca-workers-${each.key}` as the module writes it: `ca-workers-core` carries that list, and `ca-workers-integration` carries it without the install credential's names. The pools' run-to-completion jobs (`worker_pools.<pool>.run_to_completion`) share `caj-workers-${each.key}-rtc` in the same way. Sorted by key. |
| `apps[name].env` | array of strings | yes | Every variable name the module may set on that app as plain environment, sorted. Includes names set only under some inputs (see below) and names that are not `MASTERLY_`-prefixed, such as `AZURE_CLIENT_ID`. |
| `apps[name].env_secret_refs` | array of strings | yes | Every variable name the module may set on that app as a reference to a Container App secret, sorted. The value never appears in the app's template; the name is what the application reads. |
| `organization_binding` | object | no | The application setting the module requires on every backend app when `org_id = null`, and its value there: `setting` (`MASTERLY_ORG_BINDING`) and `per_request` (`request`). See "The Organization binding". |

Every one of these is enforced on each pull request by
[`scripts/check_runtime_env.py`](../scripts/check_runtime_env.py), which also proves that every
name in the diagnostic bundle's `ENV_VALUE_ALLOWLIST` (`scripts/diagnostic-bundle.sh`) is a name
the module sets somewhere — the bundle redacts every value not on that list, so a misspelt entry
is a value quietly missing from every bundle. That checker is itself checked: `--selftest` stages
deliberately broken module trees and asserts each is still rejected.


## What "sets" means

A name is listed when **any** input makes the module set it. `MASTERLY_OIDC_AUDIENCE` is set only
when `identity_binding = "oidc"`; `MASTERLY_REDIS_URL` only when Redis is enabled;
`MASTERLY_ORG_NAME` only when `org_name` is given. The manifest does not say which input, and it
does not say which names a particular install has — that is the install's own plan. It answers
one question: *is this a name the module can put on this app?* An application that reads a name
the manifest does not list must get it from somewhere other than this module; a name the
manifest lists that no application reads is a module defect.

`ca-api` and `ca-workers` carry mostly the same list: the workers container runs the same
image with a different command and reads the same settings. So does each worker pool's app
(`ca-workers-${each.key}`), with its own identity's client id as `AZURE_CLIENT_ID`; the shared
entry is `core`'s list, and every other pool carries it without the install credential
(`MASTERLY_TELEMETRY_CLIENT_ID`, `MASTERLY_TELEMETRY_URL`, `MASTERLY_LICENSE_ISSUER_URL` and
`MASTERLY_TELEMETRY_CLIENT_SECRET`, ADR 0120 §6). Two role settings only `ca-api` carries:
`MASTERLY_API_WORKERS_ROLE` and `MASTERLY_API_WORKERS_ROLE_OBJECT_ID` name the role it creates for
`ca-workers` at start with `migrations = "start"` on `database_auth = "entra"`, and the backend
refuses them on `ca-workers`, which then runs with `MASTERLY_MIGRATIONS=job`.

A pool's run-to-completion job
(`caj-workers-${each.key}-rtc`, created only for a pool that sets `run_to_completion`) carries its
pool's list exactly, as it runs as the pool with `--run-one`. `MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS`
(the pools with such a job, sorted and comma-separated) is set on `ca-api`, every pool and every
such job only when at least one pool sets `run_to_completion`; it is listed on `ca-workers` too
because `ca-workers` reads `ca-api`'s list, though `ca-workers` and the pools never run together.
With it, `ca-api` publishes that pool's run-to-completion signals to the pool's own queue,
`masterly-jobs-<pool>-run_to_completion` (from the same `MASTERLY_SERVICEBUS_QUEUE_TEMPLATE`), and the
pool's continuous worker leaves those jobs to the job. The pool's identity gets Azure Service Bus
Data Receiver and Data Owner on that queue alone. The job's `replica_timeout_in_seconds` must be
greater than the 900-second job lease, and the plan refuses `run_to_completion` with
`enable_service_bus = false`, as the polling binding has no queue to trigger it.
See [scaling.md](scaling.md), "Worker pools".

Another name is `ca-api`'s alone, though the manifest lists it under `ca-workers`,
`ca-workers-${each.key}` and `caj-workers-${each.key}-rtc` too:
`MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL`, the recovery window's expiry, which the module sets on
`ca-api` only with `builtin_auth_api` (so while `MASTERLY_L1_TOKEN_REQUIRED` is on) and while
`builtin_auth_recovery_until` is open
([identity](identity.md#recovery-fallback-turning-the-gates-off-builtin_auth_recovery_until)).
The api reads it from v0.146.0; an older api image does not.
`ca-workers` and every worker pool copy the api's env with that name filtered out
(`workers_env` and `worker_pools_env` in `main.tf`); run-to-completion jobs inherit their pool's
filtered environment. The generator reads the `.tf` text and does not follow the filter, so it
lists the name wherever `local.api_env` is copied.

`caj-migrate` runs the same image too, with its install context, database settings and Key Vault
binding for BYO-DB connections. The module creates `caj-migrate`, and sets `MASTERLY_MIGRATIONS`
on `ca-api` and `ca-workers`, with `migrations = "job"`. With `migrations = "start"` on
`database_auth = "entra"`, `ca-workers` alone also receives `MASTERLY_MIGRATIONS=job` when
it uses its own role; `ca-api` keeps migrating at start. The manifest lists names set by either shape.


## The Organization binding

With `org_id` set, the module sets `MASTERLY_ORG_ID` on `ca-api`, `ca-workers`, every worker pool's
app and `caj-migrate`, and the application serves that one Organization. With `org_id = null`, the
install serves many Organizations and the application takes the Organization from each request.
The module then sets no `MASTERLY_ORG_ID`. Instead it requires the setting named in
`organization_binding.setting`, with the value `organization_binding.per_request`, in
`app_settings` on every backend role that runs, and refuses the plan otherwise.

That setting is the application's, not the module's: the module never sets it itself, so no app's
`env` lists it. `organization_binding` publishes the name and value the module checks for, so an
application can check them against the settings it reads, the same way it checks the names in
`apps`.


## Compatibility

**Stable while `schema_version` is `1`.** Every field in the table above keeps its name, its type
and its meaning. `apps` stays an object keyed by app name; each app keeps `env` and
`env_secret_refs` as sorted arrays of names.

**May appear without a `schema_version` bump — parse permissively:**

- new names in either array (that is the point of the file);
- new apps under `apps`, if the module ever ships another container;
- new top-level keys, and new keys inside an app entry.

Ignore keys you do not recognise, and do not assume `apps` has a fixed number of members.

**Will not happen without a `schema_version` bump:** renaming, removing or retyping any field in
the table; an array becoming an object; a value appearing beside a name.

So the one compatibility check a consumer owes itself is:

```python
if manifest["schema_version"] != 1:
    raise SystemExit("RUNTIME_ENV.json speaks schema %s; this tool understands 1"
                     % manifest["schema_version"])
```

Refuse loudly rather than guessing.


## Consuming it

The application repositories vendor this file — copy it in with a script, commit it beside a
record of the commit and digest it came from, and check their own code and runbook against the
committed copy on every pull request, with no network and no checkout of this module. A copy is
behind the moment this module changes what it sets, so each of them also asks this public file,
on a schedule, whether their copy is still current, and re-vendors when it is not. Which is to
say: a change here that adds, renames or drops a name is not finished until the application that
reads it has adopted the new manifest, and its own check is what says so.

Which names a running install actually carries, and with what values, is a question for the
install itself:

```bash
az containerapp show --name ca-api --resource-group rg-masterly-<install>-aca \
  --query "properties.template.containers[0].env[].name" -o tsv
```
