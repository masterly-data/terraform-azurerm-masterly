# Vendored from masterly-platform-iac/modules/aca-env-consumption, as a workload-profiles
# environment (ADR 0120 §4-§5): the front, app and workers environments of the root module.
# SELF-HOSTED EXTENSION: VNet integration (infrastructure_subnet_id) is required, not optional —
# the install runs in its own VNet so the data plane can be private-endpoint-only.
#
# A module of its own rather than a switch on aca-env-consumption: that module freezes
# workload_profile under ignore_changes, and a lifecycle block cannot be conditional, so an
# environment that declares its profile cannot share the resource with one that does not. This
# module ignores nothing: workload_profile is declared, and infrastructure_resource_group_name is
# either set by the caller or left to Azure, which the provider tolerates (see the attribute).

locals {
  # The Consumption profile only. Azure adds this profile itself to an environment on a delegated
  # subnet; declaring it keeps a plan from trying to strip it, without the workload_profile
  # ignore_changes the sibling module needs. Dedicated profiles are not offered yet.
  workload_profiles = [
    {
      name                  = "Consumption"
      workload_profile_type = "Consumption"
    },
  ]
}

resource "azurerm_container_app_environment" "this" {
  name                = var.name
  resource_group_name = var.resource_group_name
  location            = var.location

  # SELF-HOSTED EXTENSION: logs go through Azure Monitor, not straight to a workspace. The
  # caller attaches a diagnostic setting to this environment (the root module's
  # azurerm_monitor_diagnostic_setting.environment), which writes the resource-specific
  # ContainerAppConsoleLogs / ContainerAppSystemLogs tables. The provider refuses
  # log_analytics_workspace_id alongside "azure-monitor", which is why this module takes no
  # workspace.
  logs_destination = "azure-monitor"

  # SELF-HOSTED EXTENSION: create-time only — changing it REPLACES the environment (and with it
  # the apps' FQDNs). A workload-profiles environment accepts a /27 or larger, delegated to
  # Microsoft.App/environments.
  infrastructure_subnet_id       = var.infrastructure_subnet_id
  internal_load_balancer_enabled = var.internal_load_balancer_enabled

  # SELF-HOSTED EXTENSION: peer-to-peer encryption inside the environment. azurerm sets both
  # `peerAuthentication.mtls.enabled` and `peerTrafficConfiguration.encryption.enabled` from this
  # one bool, and refreshes state from the first only; modules/aca-env-consumption/main.tf has
  # the detail and the az query that checks the second.
  mutual_tls_enabled = var.mutual_tls_enabled

  # SELF-HOSTED EXTENSION: spread the environment and its apps' replicas across the region's
  # availability zones. CREATE-TIME ONLY: Azure fixes it when it creates the environment, so
  # changing it REPLACES the environment and every app in it.
  zone_redundancy_enabled = var.zone_redundancy_enabled

  # SELF-HOSTED EXTENSION: the name of the managed resource group Azure creates for the
  # environment's infrastructure (its load balancer and public IP). CREATE-TIME ONLY: the attribute
  # is ForceNew, so setting, changing or removing a name on an existing environment REPLACES it.
  # Null (the default) leaves the name to Azure, ME_<env>_<rg>_<location>, and plans no change on
  # an existing environment: azurerm suppresses the diff when the configured value is empty and
  # the environment declares a workload_profile, which this module always does (verified in the
  # provider's container_app_environment schema at v5.8.0 and v5.16.0). A change between two names
  # is not suppressed. That is why this module, unlike aca-env-consumption, needs no ignore_changes
  # on it, and why it declares the Consumption profile rather than leaving it to Azure.
  infrastructure_resource_group_name = var.infrastructure_resource_group_name

  # SELF-HOSTED EXTENSION: user-assigned identities on the environment itself, which it uses
  # to read certificates from Key Vault (the root's custom-domain.tf, when the frontend and the
  # edge run on the front environment). Empty by default, which renders no block, so an
  # environment without them plans exactly as before.
  dynamic "identity" {
    for_each = length(var.identity_ids) > 0 ? [1] : []
    content {
      type         = "UserAssigned"
      identity_ids = var.identity_ids
    }
  }

  dynamic "workload_profile" {
    for_each = local.workload_profiles
    content {
      name                  = workload_profile.value.name
      workload_profile_type = workload_profile.value.workload_profile_type
    }
  }

  tags = var.tags
}
