# Operating an install

Three things an operator meets in the first days of an install: how long the first apply takes and
what to do when it stops part-way, when a changed secret reaches the running apps, and which
start-up warnings need no action.

The examples use `name_prefix = "masterly"`, so the resource groups are `rg-masterly-aca` and
`rg-masterly-data`, and the module is called as `module "masterly"`. Substitute your own.

## The first apply

### How long it takes

A first `mode = "production"` apply creates around a hundred resources. Plan on **15 to 30
minutes** when everything it depends on is reachable. Azure's own provisioning sets the pace, and
most of it runs in parallel. On a production-posture install applied from scratch on 2026-11-20
(105 resources, 16 minutes), the slowest were:

| Resource | Took |
|---|---|
| The starter Postgres flexible server | 10 minutes |
| Azure Managed Redis (`redis_offering = "managed"`) | 7 minutes |
| Each Container Apps environment (front, app, workers; in parallel) | 4 minutes |
| Each private endpoint | about 1 minute |
| Each Container App, once its environment exists and its image pulls | under 30 seconds |

Zone-redundant Postgres HA (`postgres_zone_redundant_ha`), a larger Redis SKU, and Azure Policy
in your subscription that acts on new resources (DNS records for private endpoints, diagnostic
settings) each add time.

### What makes it wait until it times out

A Container App is created only when its first revision is provisioned, and a private endpoint
only when Azure reports it connected. When something stops that, the apply does not fail at once:
the provider keeps waiting until its timeout for that resource (30 minutes for a Container App in
the `azurerm` provider, 60 for a private endpoint), and then fails with `context deadline
exceeded` or a polling error. The usual causes, all outside the module:

- **Egress blocked.** The environment cannot pull an image, or reach Microsoft Entra ID for its
  identities' tokens. Admit the destinations in
  [What your firewall must admit](networking.md#what-your-firewall-must-admit) first.
- **A Key Vault reference cannot be resolved.** The vault's name does not resolve to its private
  endpoint from the environment (the `privatelink.vaultcore.azure.net` zone is not linked to the
  spoke, or the hub's zone has no record yet), or a role assignment has not propagated yet.
- **A private endpoint waits on a policy or an approval.** A policy that creates the endpoint's
  DNS record, or a manual approval on the target, holds the endpoint in a pending state.

While the apply waits, the revision's state tells you which it is:

```sh
az containerapp revision list -n ca-frontend -g rg-masterly-aca \
  --query "[].{name:name, state:properties.provisioningState, running:properties.runningState}" -o table
```

and `ContainerAppSystemLogs` in the install's Log Analytics workspace names a failed image pull or
secret reference.

### Recovering when it timed out

A timeout can leave a resource that exists in Azure but not in Terraform's state: Azure finished
creating it after Terraform stopped waiting. The next apply then fails on it with

```
Error: A resource with the ID "/subscriptions/.../containerApps/ca-frontend" already exists - to be
managed via Terraform this resource needs to be imported into the State.
```

Fix the cause first (above), or the next attempt waits again. Then, for each resource the error
names, either:

- **Import it**, which keeps it. Add an `import` block to your root configuration with the
  address and ID the error gives, apply, and remove the block afterwards:

  ```hcl
  import {
    to = module.masterly.module.frontend.azurerm_container_app.this
    id = "/subscriptions/<subscription id>/resourceGroups/rg-masterly-aca/providers/Microsoft.App/containerApps/ca-frontend"
  }

  import {
    to = module.masterly.azurerm_private_endpoint.key_vault_delivery[0]
    id = "/subscriptions/<subscription id>/resourceGroups/rg-masterly-data/providers/Microsoft.Network/privateEndpoints/pe-masterly-kv-delivery"
  }
  ```

  The plan then shows the imported resource updated in place, if at all, and nothing replaced.
  `terraform import '<address>' '<id>'` does the same from the command line.
- **Delete it in Azure and apply again**, which creates it anew. This is safe for what holds no
  data, such as a Container App, a private endpoint or a role assignment. Never delete the
  Postgres server, the Key Vaults or Redis this way on an install that has data: import those.
  A Key Vault in production has purge protection, so a deleted one keeps its name for the
  retention period and cannot be created again under it.

Each resource in Azure but not in state fails the next apply with this error, one at a time if
they are independent; repeat until the apply completes.

## When a secret change takes effect

With `enable_key_vault` (required in production), each app holds its secrets as Key Vault
references without a version, to the vault's `install-<name>` secrets. A running replica reads a
reference's value when it starts, and keeps that value until it stops. Changing a secret, at its
input with `terraform apply` or directly in the vault, therefore changes nothing in a running
replica, and an apply that changes only a secret creates no new revision.

Azure checks a versionless reference for a newer version within 30 minutes and then restarts the
active revisions that use it in an environment variable
([Manage secrets in Azure Container Apps](https://learn.microsoft.com/azure/container-apps/manage-secrets#reference-secret-from-key-vault)).
Don't rely on that for a change that has to land now, such as a renewed licence on an install
that has turned read-only: restart the active revision of each app that holds the secret
yourself. Without `enable_key_vault` there is no such check at all: the apps hold the values
themselves, and a changed value reaches a running app only through a restart or a new revision.

The licence (`license_token`, the secret `license-token`) is held by `ca-api`, `ca-workers` and
each worker pool's `ca-workers-<pool>`. After `terraform apply` has written the new value, restart
every app that holds it:

```sh
RG=rg-masterly-aca
SECRET=license-token
for app in $(az containerapp list -g "$RG" --query "[].name" -o tsv); do
  az containerapp secret list -n "$app" -g "$RG" --query "[?name=='$SECRET'].name" -o tsv | grep -q . || continue
  for rev in $(az containerapp revision list -n "$app" -g "$RG" --query "[?properties.active].name" -o tsv); do
    az containerapp revision restart -n "$app" -g "$RG" --revision "$rev"
  done
done
```

`az containerapp secret list` lists names only; it never shows a value. The same loop serves any
other secret: set `SECRET` to its name (the names are in `main.tf`'s `secret_values`, such as
`oidc-client-secret` or `telemetry-client-secret`). A restart replaces each replica in turn; with
more than one replica the app keeps serving. `caj-migrate` needs no restart: each execution starts
a new replica, which reads the current value.

Rotate at the input, not only in the vault: the next `terraform apply` writes the value it holds
over a value changed directly in the vault. The session secret and the BFF shared secret have
rotation procedures of their own in the README
([Rotating the session secret](../README.md#rotating-the-session-secret),
[The BFF shared secret](../README.md#the-bff-shared-secret)), and a certificate behind
`frontend_custom_domain` or `edge_custom_domain` is read by the environment, not by an app, so it
needs no restart.

## Start-up warnings that need no action

### `MASTERLY_ACTIVITY_KEY_CERTIFICATES is unset`

`ca-api` and `ca-workers` log one warning at start (event `extensions.key_certificates_not_loaded`):

```
MASTERLY_ACTIVITY_KEY_CERTIFICATES is unset — every activity.run claim is refused until it holds the install bundle's Masterly key certificates
```

Leaving it unset is a supported state, and the module has no input for it. The setting holds the
certificates of the Masterly keys that sign native activities (ADR 0122): code shipped in the api
image and run as an `activity.run` job. In the api releases this module version names in
`MANIFEST.json`, no Masterly native activity is registered and nothing in the product starts such
a run, and install bundles do not carry the certificates. Without them the api starts and serves
normally; what is missing is only that an `activity.run` job, if one were started, would be
refused with an error naming this setting. A module release will add the input when a released api
ships a native activity and the bundle carries the certificates.
