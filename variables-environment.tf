# Inputs read by environment.tf: the Container App Environment's log workspace, the private DNS
# of the front, app and workers environments, and the retirement of aca-<prefix>.

# --- The install's Log Analytics workspace ---------------------------------------------
# The workspace accepts Microsoft Entra ID only: its shared keys authenticate nothing, and it
# takes no ingestion over the public network. The install's own logs and metrics reach it
# through diagnostic settings, which deliver inside Azure Monitor and need neither. These inputs
# choose who may query it from where, and how long it keeps what it holds.

variable "log_query_public_access" {
  type        = bool
  default     = true
  description = "Whether the install's Log Analytics workspace answers queries from the public network. True (the default) lets the Azure portal, the diagnostic bundle (scripts/diagnostic-bundle.sh) and your own tools query it from wherever they run. Every query is signed in with Microsoft Entra ID, because the workspace accepts no shared key: Log Analytics Reader on the workspace runs queries, which is what the diagnostic bundle needs, and Log Analytics Contributor also changes the workspace's settings. Set false to answer only queries that arrive through an Azure Monitor Private Link Scope (AMPLS). The module creates no AMPLS, because an AMPLS changes how every Azure Monitor endpoint resolves for the whole network that uses its private DNS zones, not only this workspace's, so it belongs to whoever owns that network. Before setting false: add the workspace to your AMPLS, give the AMPLS a private endpoint in a network your operators query from, with its privatelink DNS zones linked to that network, and run the diagnostic bundle from inside it. Ingestion over the public network is off whatever this says. The module does not place the workspace in a network security perimeter: an enforced perimeter decides which sources may send logs to the workspace and which may query it, including the diagnostic settings that deliver this install's logs, so its access rules have to be written for your whole estate, which only you can see. This setting, with an AMPLS you own, restricts queries without one. If you associate the workspace with a perimeter of your own, start it in transition mode and confirm the install's logs still arrive before you enforce it."
}

variable "log_retention_days" {
  type        = number
  default     = 30
  description = "Days the install's Log Analytics workspace keeps what it holds, for every table except AZKVAuditLogs (which follows security_log_retention_days): the apps' console and system logs, the data-plane resources' logs and the metrics the diagnostic settings send (30-730). Azure bills retention beyond the first 31 days per GB per month. Lowering it removes data older than the new window."

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730."
  }
}

variable "security_log_retention_days" {
  type        = number
  default     = 90
  description = "Days the install's Log Analytics workspace keeps the AZKVAuditLogs table, which holds the Key Vault audit events: every operation on the install's vault, successful or refused, with the identity that made it (30-730). It is set as the retention of that table alone, so the audit trail can be kept longer than the operational logs log_retention_days governs. The table exists in every workspace, so this is applied whether or not the install has a vault; it holds rows only when enable_key_vault and diagnostics (enable_diagnostics) are both on. Azure bills retention beyond the first 31 days per GB per month. Lowering it removes audit events older than the new window."

  validation {
    condition     = var.security_log_retention_days >= 30 && var.security_log_retention_days <= 730
    error_message = "security_log_retention_days must be between 30 and 730."
  }
}

# --- The front, app and workers environments (ADR 0120) --------------------------------
# One workload-profiles environment on each environment subnet. The app and workers environments
# are always internal, and the front is internal exactly when aca_internal_load_balancer is true.

variable "environment_private_dns_enabled" {
  type        = bool
  default     = true
  nullable    = false
  description = "Whether the module creates the private DNS that resolves the front, app and workers Container Apps environments, and core, outbound and extension with their add-ons, inside the VNet. True (the default): for each of them that is internal (app and workers always, the front when aca_internal_load_balancer is true), the module creates a private DNS zone in rg-<name_prefix>-aca named the environment's default domain, a wildcard (*) A record to the environment's static IP, and a link from the zone to the install's VNet (on an injected network, the VNet of aca_subnet_id, or of front_subnet_id without it) with auto-registration off. Without such a zone the apps in an internal environment cannot be reached by name. Set false when your platform team owns DNS: the module then creates no zone, record or link, and the container_app_environments output gives each environment's default_domain and static_ip_address for the records your hub creates. Azure assigns the default domain when it creates the environment, so the zone cannot be created ahead of the install."
}

variable "environment_zone_redundant" {
  type        = bool
  default     = false
  nullable    = false
  description = "Whether the front, app and workers Container Apps environments, and with split_processing the core and outbound environments, are zone-redundant: Azure spreads each environment's infrastructure and its apps' replicas across the region's availability zones, so an app keeps running when one zone fails (ADR 0120, 2026-11-20 amendment). The extension environment (extensions) never is. False (the default) plans no change. Azure fixes this when it creates an environment, so changing it on an existing install REPLACES all of these environments and every app in them: the apps' FQDNs change, a frontend or edge custom domain's certificate and binding are created again on the new front environment, whose new custom_domain_verification_id the asuid TXT record must carry before the apply, and the apps start on the module's images until CD's release runs again. Turn it on when you create an install, or plan the replacement in a maintenance window. It needs a region with availability zones, and an app needs at least two replicas to run in two zones: the plan warns (environment_zone_redundancy_needs_two_replicas) when ca-api, ca-frontend, ca-workers or a worker pool's app runs in one of these environments with a minimum below two (api_min_replicas, frontend_min_replicas, workers_min_replicas, or capacity_profile; a pool's own min_replicas in worker_pools). ca-edge is not counted: its minimum is fixed at one replica, so with edge set and edge_environment = \"front\" it can run in a single zone and stop with it until it scales out again; no input changes that today. It covers only these environments, not aca-<name_prefix>, so move the apps there (frontend_environment, edge_environment, api_environment, workers_environment). For an install that must survive a zone failure, set postgres_zone_redundant_ha too: the database is in one zone otherwise. Refused on an install without the three environments."

  # Read at plan: the environment keys depend on the subnet inputs only (environment.tf).
  validation {
    condition     = !var.environment_zone_redundant || length(setsubtract(["front", "app", "workers"], local.container_app_environment_keys)) == 0
    error_message = "environment_zone_redundant = true applies to the front, app and workers environments, and this install does not have all three: environment_subnet_ids is missing one or more of the front, app and workers subnets. On an injected network set front_subnet_id, app_subnet_id and workers_subnet_id; on a network the module builds set front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix, or use a VNet of /21 or larger. Or leave environment_zone_redundant false."
  }
}

variable "environment_infrastructure_resource_group_names" {
  type        = map(string)
  default     = {}
  nullable    = false
  description = "Names for the resource groups Azure creates for the infrastructure (the load balancer and public IP) of the workload-profiles Container Apps environments, keyed by environment: front, app and workers, and core, outbound and extension when their add-on is on. An environment the map does not name keeps Azure's name, ME_<environment>_<resource group>_<location>, which carries none of your tags; empty (the default) names none and plans no change. Set a name when a policy needs it before the apply, for example to exclude the group from a required-tags rule, or when a naming convention must cover it. Each name must be a new resource group, distinct from the others and from the install's own: Azure creates it, and refuses one that exists. aca-<name_prefix> cannot be named: Azure accepts a name only for a workload-profiles environment, and aca-<name_prefix> is not one, so a new install that must name every managed group sets retire_runtime_environment = true from its first apply and runs its apps in the front, app and workers environments. CREATE-TIME ONLY: Azure fixes the name when it creates an environment, so adding, changing or removing an entry for an existing environment REPLACES that environment and every app in it, with the consequences environment_zone_redundant lists (new FQDNs, custom-domain bindings created again, apps on the module's images until CD's release runs). Set it in an install's first apply, and do not change it afterwards."

  validation {
    condition     = !contains(keys(var.environment_infrastructure_resource_group_names), "aca")
    error_message = "environment_infrastructure_resource_group_names cannot name aca-<name_prefix>: Azure accepts a managed resource group name only for a workload-profiles environment, and aca-<name_prefix> is Consumption-only. Remove the \"aca\" key. To leave no managed group to Azure's naming, move the apps to the front, app and workers environments (frontend_environment, edge_environment, api_environment, workers_environment, migrate_job_environment) and set retire_runtime_environment = true; on a new install, set them in its first apply."
  }

  # Read at plan: the environment keys depend on the subnet and add-on inputs only (environment.tf).
  validation {
    condition     = length(setsubtract(keys(var.environment_infrastructure_resource_group_names), concat(["aca"], tolist(local.container_app_environment_keys)))) == 0
    error_message = "environment_infrastructure_resource_group_names names an environment this install does not create: ${join(", ", sort(tolist(setsubtract(keys(var.environment_infrastructure_resource_group_names), concat(["aca"], tolist(local.container_app_environment_keys))))))}. This install creates: ${join(", ", sort(tolist(local.container_app_environment_keys)))}. core and outbound exist only with split_processing, extension only with extensions, and front, app and workers only with their subnets."
  }

  validation {
    condition = alltrue([
      for name in values(var.environment_infrastructure_resource_group_names) :
      can(regex("^[-\\w._()]{1,90}$", name)) && !endswith(name, ".")
    ])
    error_message = "Each name in environment_infrastructure_resource_group_names must be a valid resource group name: 1 to 90 letters, digits, underscores, hyphens, periods and parentheses, not ending in a period."
  }

  validation {
    condition     = length(distinct([for n in values(var.environment_infrastructure_resource_group_names) : lower(n)])) == length(var.environment_infrastructure_resource_group_names)
    error_message = "Each environment needs a managed resource group of its own: the names in environment_infrastructure_resource_group_names must differ (Azure compares resource group names without case)."
  }

  validation {
    condition = !anytrue([
      for n in values(var.environment_infrastructure_resource_group_names) :
      contains([lower(local.rg_aca_name), lower(local.rg_data_name)], lower(n))
    ])
    error_message = "A name in environment_infrastructure_resource_group_names is one of the install's own resource groups (${local.rg_aca_name}, ${local.rg_data_name}). Azure creates each managed group itself and refuses a group that already exists: choose new names."
  }
}

# Removes aca-<prefix> once every workload has moved off it, and with it the runtime subnet: on a
# network the module builds, snet-aca, its NSG and the private-endpoint rule from it (network.tf);
# on an injected network, the need for aca_subnet_id (main.tf).
variable "retire_runtime_environment" {
  type        = bool
  default     = false
  nullable    = false
  description = "Whether to delete aca-<name_prefix>, the Container Apps environment the apps ran in before the front, app and workers environments, once nothing runs in it. False (the default) keeps it, and an upgrade plans no change to it. True deletes aca-<name_prefix> and its diagnostic setting, diag-<name_prefix>-aca-env, and the aca_environment_id output becomes null. Set it only after every move is applied, in the order docs/networking.md gives under \"Retiring the runtime environment\": ca-workers and caj-migrate to the workers environment (workers_environment and migrate_job_environment = \"workers\"), then ca-frontend, ca-edge and ca-api together (frontend_environment and edge_environment = \"front\", api_environment = \"app\"), which also moves the custom-domain certificates. The plan refuses true while any of these is still placed on aca-<name_prefix>, and names what is left; the migrate job is counted only with migrations = \"job\", ca-workers only with enable_workers, and the worker pools' apps (which follow workers_environment) only with worker_pools. Anything you created in aca-<name_prefix> yourself is not visible to the module: move or delete it first, because Azure deletes the environment with every app and job in it. The runtime subnet goes with it: on a network the module builds, the plan also deletes snet-aca, its network security group and the private-endpoint subnet's rule admitting it (Azure releases the subnet only once the environment's deletion completes, so a second apply may be needed); on an injected network, aca_subnet_id is no longer needed, and a new install retired from its first apply has no runtime subnet at all. Setting it back to false creates a new, empty aca-<name_prefix>, which needs a runtime subnet of /23 or larger again (aca_subnet_id, or room in vnet_address_space)."

  # The refusal while anything still runs in aca-<name_prefix> is a precondition on
  # azurerm_resource_group.aca (main.tf), not a validation here: it reads the environment layout,
  # which reads this input, and a validation that did would be a dependency cycle.
}
