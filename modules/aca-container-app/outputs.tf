output "id" {
  value       = azurerm_container_app.this.id
  description = "Resource ID of the Container App."
}

output "name" {
  value       = azurerm_container_app.this.name
  description = "Name of the Container App."
}

# The environment the app is placed in, read off the resource so a test can pin which
# environment a root module put an app in. Known at plan: the caller passes it.
output "environment_id" {
  value       = azurerm_container_app.this.container_app_environment_id
  description = "Resource ID of the Container App Environment the app runs in."
}

# Memory per replica as configured, for the same reason the probe outputs exist: the root
# module's memory alert takes its threshold as a share of this, and a configured value is
# known at plan time, so a test can pin the arithmetic.
output "memory" {
  value       = var.memory
  description = "Memory per replica as configured (e.g. \"1Gi\")."
}

# CPU per replica as configured, beside memory, so a test can pin an app's size.
output "cpu" {
  value       = var.cpu
  description = "CPU cores per replica as configured."
}

# Scaling as configured: replica bounds, the termination grace period and the custom scale
# rules. Config values, known at plan time, for the same reason as the outputs around it: a
# test must be able to pin them, and `custom_scale_rule` is a dynamic block a test cannot read
# off the resource.
output "scale" {
  value = {
    min_replicas                     = var.min_replicas
    max_replicas                     = var.max_replicas
    termination_grace_period_seconds = var.termination_grace_period_seconds
    custom_scale_rules               = var.custom_scale_rules
  }
  description = "Replica bounds, termination grace period (null = Azure's default) and custom scale rules, as configured."
}

# Informational only. Do NOT wire app-to-app traffic to this: Azure has been observed to
# report an internal app's fqdn in the external form, and terraform reads it back as drift
# ("changed outside of Terraform"). Address another app in the same environment by `name`.
output "fqdn" {
  value       = try(azurerm_container_app.this.ingress[0].fqdn, null)
  description = "Ingress FQDN as Azure currently reports it. Null when ingress is disabled. Not stable enough to address the app with — use `name` for in-environment calls."
}

# Environment variable NAMES only, never their values: this exists so the module's posture is
# assertable in `terraform test` (does the dev binding carry its opt-in? does oidc not?), and a
# value here would put whatever a caller passed as plain env into state and test output.
output "env_names" {
  value       = sort(keys(var.env))
  description = "Names of the plain (non-secret) environment variables set on the container."
}

# A digest of each plain env value, by name: still never the value, for the same reason as
# env_names, but a test can tell that two apps, or one app on two install shapes, get the same env.
output "env_value_sha256" {
  value       = tomap({ for name, value in var.env : name => sha256(value) })
  description = "SHA-256 of each plain environment variable's value, by name. Never the value itself."
}

# Which app secret each secret-backed env var reads. Names only, as env_names.
output "env_secret_refs" {
  value       = var.env_secret_refs
  description = "Environment variables sourced from app secrets: env var name => secret name."
}

# Readiness posture as configured — the same reason env_names exists: `terraform test` must be
# able to assert the gate AND its tolerances, because a gate that outlasts nothing is worse
# than no gate. Config values, not resource attributes, so it stays known at plan time.
output "readiness_probe" {
  value = var.readiness_probe_path == null ? null : {
    path                    = var.readiness_probe_path
    port                    = local.probe_port
    initial_delay           = var.readiness_probe_initial_delay
    interval_seconds        = var.readiness_probe_interval_seconds
    timeout                 = var.readiness_probe_timeout
    failure_count_threshold = var.readiness_probe_failure_count_threshold
    success_count_threshold = var.readiness_probe_success_count_threshold
  }
  description = "The readiness gate as configured, or null when the app has none. A null tolerance means Azure's default applies."
}

# Liveness posture as configured, for the same reason: a liveness probe restarts the container
# when it fails, so its tolerances decide whether a slow moment becomes a restart, and a test
# has to be able to pin them.
output "liveness_probe" {
  value = var.liveness_probe_path == null ? null : {
    path                    = var.liveness_probe_path
    port                    = local.probe_port
    initial_delay           = var.liveness_probe_initial_delay
    interval_seconds        = var.liveness_probe_interval_seconds
    timeout                 = var.liveness_probe_timeout
    failure_count_threshold = var.liveness_probe_failure_count_threshold
  }
  description = "The liveness probe as configured, or null when the app has none. A null tolerance means Azure's default applies."
}

output "ingress_enabled" {
  # Whether the app has an ingress block at all, counted on the resource rather than the input,
  # so a test that pins an app as unreachable proves the block itself is absent.
  value       = length(azurerm_container_app.this.ingress) > 0
  description = "Whether the app has ingress. False when the app declares no ingress block."
}

output "ingress_external" {
  # Whether this app answers beyond the Container App Environment. A root that reasons about
  # who can reach an app — or a test that pins it — cannot read it off the resource, because
  # `ingress` is a dynamic block that is absent entirely on an app with no ingress.
  value       = var.ingress_enabled ? var.ingress_external : false
  description = "Whether the app has ingress beyond the environment. False when it has no ingress at all."
}

output "ingress_allowed_ip_ranges" {
  # The CIDRs actually applied to this app's ingress. Exposed so a caller can PIN the
  # allowlist rather than the intent: asserting that a flag is set proves nothing about
  # whether the restrictions reached the app, and an empty list on an external app means
  # unrestricted in Azure.
  value       = [for r in var.ingress_allowed_ip_security_restrictions : r.ip_address_range]
  description = "CIDRs allowed to reach this app's ingress. Empty means unrestricted when the app is external."
}

# The image the app is created with, and how it pulls it. Same reason as the outputs around
# them: `registry` is a dynamic block, absent entirely when acr_login_server is empty, so which
# server an app pulls from, and whether with an identity or a username and its password secret,
# cannot be read off the resource in a test. The secret's NAME only, never its value.
output "image" {
  value       = var.image
  description = "The container image reference the app is created with."
}

# The container's command as configured, so a test can pin which process a worker app runs.
output "command" {
  value       = var.command
  description = "The container command the app runs, as configured (null = the image's entrypoint)."
}

output "registry" {
  value       = local.registry
  description = "The app's registry block as configured: server, and either the identity it pulls with or the username and the name of the secret holding the password. Null when the app has no registry block."
}

output "user_assigned_identity_ids" {
  # The identities actually attached to this app. Same reason as env_names and
  # ingress_external: which identity an app runs as is a security posture a test must be
  # able to pin, and it cannot be read off the resource — `identity` is a dynamic block
  # that is absent entirely on an app with none.
  value       = local.identity_ids
  description = "User-assigned managed identity resource IDs attached to the app: its own, then the pull identity (registry_identity_id) when it pulls as one. Empty when the app has none."
}

output "ingress_allow_insecure" {
  # Whether port 80 is served rather than redirected to 443. Same reason as the ones above:
  # `ingress` is a dynamic block, absent entirely on an app with no ingress, so a test that
  # pins the app's TLS posture cannot read it off the resource. False when there is no
  # ingress at all — nothing is served insecurely because nothing is served.
  value       = var.ingress_enabled ? var.ingress_allow_insecure : false
  description = "Whether the app serves plain HTTP instead of redirecting to HTTPS. False when it has no ingress at all."
}

# Secret POSTURE, never material — the same reason env_names exists. A test cannot read the
# `secret` blocks off the resource (they are dynamic, and the value-based ones are marked), so
# without these two the difference between "this app resolves its secrets from the vault" and
# "this app carries them in clear where any Contributor can list them" is unassertable.
output "value_secret_names" {
  value       = local.value_secret_names
  description = "Names of the VALUE-based Container App secrets — the material is stored in the app itself and is readable by any principal with containerApps/listSecrets. Empty is the hardened posture."
}

output "vault_backed_secret_names" {
  value       = sort(keys(var.secret_refs))
  description = "Names of the Container App secrets that hold a Key Vault reference rather than a value."
}

# Which identity each vault reference is resolved with. ACA reads a reference with the identity
# named on the SECRET, not merely one the app happens to carry, so this is the difference
# between an app that starts and one whose revision never provisions.
output "secret_ref_identity_ids" {
  value       = distinct(sort([for r in values(var.secret_refs) : r.identity_id]))
  description = "Distinct user-assigned identity resource IDs used to resolve this app's Key Vault references."
}

# Where each vault reference points, and the identity it is read with. Resource IDs, not values,
# the reason var.secret_refs is not sensitive: a test can catch a reference pointed at another secret.
output "secret_refs" {
  value       = var.secret_refs
  description = "Key Vault-backed Container App secrets: secret name => { kv_secret_id, identity_id }."
}

# Same reason as env_names and the secret-posture outputs above: `volume`, `init_container`
# and `volume_mounts` are dynamic blocks on the container app resource, not readable off it in
# a test, so without this a test cannot tell "this app has a CA bundle mounted at
# /mnt/secrets/ca-bundle" from "this app has no such mount" -- it can only see
# var.secret_file_mounts echoed back, which is the point: proving the map actually crossed the
# module boundary rather than being dropped in the caller's merge. Metadata only (mount path,
# file name, which SECRET NAME backs it) -- never the file's content, which
# var.secrets/var.secret_refs already keep out of a plan-readable output.
output "secret_file_mounts" {
  value       = var.secret_file_mounts
  description = "The secret-backed file mounts declared on this app (mount path, file name, and the secret name providing the content), by mount name. Empty when none are declared."
}

# Each init container's name, command, CPU and memory as planned, read off the resource, so a
# test can pin that none is left without resources (a missing cpu reaches Azure as 0 and is
# refused) and what each one runs. The command holds no secret: the content reaches the
# container through an environment variable.
output "init_containers" {
  value = [
    for c in azurerm_container_app.this.template[0].init_container : {
      name    = c.name
      command = c.command
      cpu     = c.cpu
      memory  = c.memory
    }
  ]
  description = "Name, command, CPU and memory of each init container, as planned."
}
