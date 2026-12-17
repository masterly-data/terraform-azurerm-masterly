# Where the application takes the Organization from: the install's one Organization, org_id, or each
# request (ADR 0139 §2, §4).
#
# With org_id set (every install of one Organization), the module sets MASTERLY_ORG_ID and the
# application serves that Organization alone. With org_id = null, the install serves many
# Organizations and binds one per request. That is an application setting, given through
# app_settings (app-settings.tf), and it must reach every backend app that runs, or one of them
# would start with no Organization at all. Preconditions on azurerm_resource_group.aca (main.tf)
# refuse the plan otherwise: they read app_settings and the roles that run, so as validations on
# var.org_id they would form a cycle with those inputs' own validations.
#
# The setting's name and its per-request value are the application's. scripts/check_runtime_env.py
# publishes them in RUNTIME_ENV.json (organization_binding), so the application's repository can
# check them against the settings it reads, as it checks every name the module sets.

locals {
  org_binding_setting     = "MASTERLY_ORG_BINDING"
  org_binding_per_request = "request"

  # Each backend role's values for the setting, matched in any letter case: the application's
  # settings loader ignores case, so masterly_org_binding is the same setting.
  org_binding_values = {
    for role in ["api", "workers", "migrate"] : role => [
      for name, value in var.app_settings[role].values : value if upper(name) == local.org_binding_setting
    ]
  }

  # The backend roles whose apps run: ca-api always; ca-workers and every worker pool; caj-migrate.
  org_binding_running_roles = concat(
    ["api"],
    var.enable_workers || local.worker_pools_enabled ? ["workers"] : [],
    local.migrate_job ? ["migrate"] : [],
  )

  # Running roles that do not set the per-request binding, exactly once.
  org_binding_missing = [
    for role in local.org_binding_running_roles : role
    if local.org_binding_values[role] != [local.org_binding_per_request]
  ]

  # Roles that set the per-request binding, running or not.
  org_binding_per_request_roles = [
    for role, values in local.org_binding_values : role if contains(values, local.org_binding_per_request)
  ]

  # The inputs that act for the install's one Organization: the application refuses each under the
  # per-request binding, because there it would act across every Organization on the install.
  # breakglass_secret_hash is sensitive; only whether it is set is read.
  org_install_wide_inputs = [
    for name, is_set in {
      org_name               = var.org_name != null
      initial_owner_email    = var.initial_owner_email != null
      breakglass_owner_email = var.breakglass_owner_email != null
      breakglass_secret_hash = nonsensitive(var.breakglass_secret_hash != null)
    } : name if is_set
  ]
}
