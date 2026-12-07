# The egress hosts of a Masterly install that do not depend on the install's other inputs, as data.
# No provider and no resources: a network root applied before the install exists (a hub firewall,
# a landing zone's egress policy) can call this module for the same entries the install's
# outbound_allowlist output carries, and the root module builds its platform set from it, so the
# two cannot drift.
#
#   module "masterly_egress" {
#     source          = "masterly-data/masterly/azurerm//modules/egress-hosts"
#     version         = "<the version your install pins>"
#     masterly_region = "eu"
#     location        = "swedencentral"
#   }
#
# Two parts:
#
#   - The Container Apps platform set: what every Container Apps environment needs to start a
#     replica, whatever runs in it. It is two lists on Microsoft Learn, as read on 2026-11-23: the
#     service tags are the NSG allow rules of "Securing a virtual network in Azure Container Apps",
#     and the FQDNs are the application rules of "Azure Container Apps environment integration
#     with Azure Firewall". Microsoft versions both, so every entry names its source: compare an
#     entry with the page before you rely on it.
#   - Masterly's control-plane hosts for the geo, from control-plane-hosts.json beside this file
#     (ADR 0147 §6). An install calls them only with license_issuer_url or telemetry_url set, and
#     then the host its install bundle's URL names; the root module warns at plan when that host is
#     not one of these. docs/networking.md's table of hosts per region is generated from the same
#     file (scripts/check_egress_hosts.py).
#
# What this module cannot know is everything that depends on the install's other inputs: the image
# registry, your identity provider, a BYO-DB server, the install's own Key Vault and Service Bus
# names. The install's outbound_allowlist output has those, per subnet.

locals {
  adr_source = "ADR 0120 §5, the Container Apps platform set the module publishes for every subnet"

  # The platform set's two lists on Learn, by the kind of entry each gives.
  learn_source = {
    service_tag = "Microsoft Learn, Securing a virtual network in Azure Container Apps, NSG allow rules (https://learn.microsoft.com/azure/container-apps/firewall-integration#nsg-allow-rules), read 2026-11-23"
    fqdn        = "Microsoft Learn, Azure Container Apps environment integration with Azure Firewall, application rules (https://learn.microsoft.com/azure/container-apps/use-azure-firewall#application-rules), read 2026-11-23"
  }

  # Learn's region names are lowercase without spaces, as the location input usually is.
  location_key = var.location == null ? null : lower(replace(var.location, " ", ""))

  # Every subnet, whatever runs there: what the environment itself needs to start a replica.
  # The two registry service tags and login.microsoft.com are Learn's rows for images in an Azure
  # container registry and for Key Vault. They are listed whatever the install pulls from: ca-edge
  # can still pull edge.image from another Azure container registry, and a tag too many does not
  # stop a replica where a tag too few does.
  platform_list = concat(
    [
      { destination = "MicrosoftContainerRegistry", kind = "service_tag", why = "Microsoft Container Registry: Azure pulls the environment's own platform containers from it. Blocked, the environment provisions but no replica starts" },
      { destination = "AzureFrontDoor.FirstParty", kind = "service_tag", why = "Microsoft Container Registry's content delivery, which the MicrosoftContainerRegistry service tag depends on" },
      { destination = "mcr.microsoft.com", kind = "fqdn", why = "Microsoft Container Registry, for a firewall that admits by name" },
      { destination = "*.data.mcr.microsoft.com", kind = "fqdn", why = "Microsoft Container Registry's data endpoints, which serve the image layers" },
      { destination = "packages.aks.azure.com", kind = "fqdn", why = "Where the nodes under the environment download their own components. Learn lists it for every environment, whatever the apps use" },
      { destination = "acs-mirror.azureedge.net", kind = "fqdn", why = "Where the nodes under the environment download their own components, beside packages.aks.azure.com. Learn lists it for every environment, whatever the apps use" },
      { destination = "AzureActiveDirectory", kind = "service_tag", why = "Microsoft Entra ID: the managed identities get their tokens from it, for the registry pull, Key Vault references, and Postgres and Redis with database_auth = \"entra\"" },
      { destination = "login.microsoftonline.com", kind = "fqdn", why = "Microsoft Entra ID, for a firewall that admits by name" },
      { destination = "*.login.microsoftonline.com", kind = "fqdn", why = "Microsoft Entra ID's regional sign-in endpoints for managed identities" },
      { destination = "login.microsoft.com", kind = "fqdn", why = "Microsoft Entra ID's sign-in endpoint by its bare name, which Learn lists for pulls from an Azure container registry and for Key Vault. A rule for *.login.microsoft.com does not match it" },
      { destination = "*.login.microsoft.com", kind = "fqdn", why = "Microsoft Entra ID's sign-in endpoints for managed identities" },
      { destination = "*.identity.azure.net", kind = "fqdn", why = "The managed identity endpoints the environment's identities use" },
      { destination = "AzureMonitor", kind = "service_tag", why = "Azure Monitor: the environment sends the apps' console and system logs through it. Blocked, new rows stop arriving in ContainerAppConsoleLogs and ContainerAppSystemLogs while the apps keep serving" },
      { destination = "AzureContainerRegistry", kind = "service_tag", why = "Azure Container Registry, for a firewall or NSG that admits by service tag: the apps' images are pulled from an Azure container registry. Blocked, a new revision has no ready replica. Not needed while every image is pulled over a private endpoint (registry_private_endpoint = true) or from a registry of another kind" },
    ],
    local.location_key == null ? [] : [
      { destination = "Storage.${local.location_key}", kind = "service_tag", why = "Azure Storage in the install's region (Learn's Storage.<Region>, with the region as the location input names it, where Microsoft's list of service tags capitalises it): an Azure container registry serves its image layers from storage. Not needed where AzureContainerRegistry is not. A registry in another region serves its layers from that region's storage, which *.blob.core.windows.net in the registry's own entries covers by name" },
    ],
    # Learn's pages do not list Azure management for the environment itself: ADR 0120 §5 adds it
    # to the platform set, so these two name the ADR as their source and not a page.
    [
      { destination = "AzureResourceManager", kind = "service_tag", why = "Azure management (Azure Resource Manager), part of the Container Apps platform set ADR 0120 §5 publishes for every subnet", source = local.adr_source },
      { destination = "management.azure.com", kind = "fqdn", why = "Azure management (Azure Resource Manager), for a firewall that admits by name", source = local.adr_source },
    ],
  )

  platform_entries = {
    for e in local.platform_list : "${e.kind}:${e.destination}:443" => {
      destination = e.destination
      kind        = e.kind
      protocol    = "TCP"
      ports       = ["443"]
      why         = e.why
      source      = lookup(e, "source", local.learn_source[e.kind])
    }
  }

  # Masterly's control plane, per geo.
  control_plane = jsondecode(file("${path.module}/control-plane-hosts.json"))
  region        = try(local.control_plane.regions[var.masterly_region], { served = false, hosts = [] })
  port          = tostring(local.control_plane.port)

  license_issuer_hosts = [for h in local.region.hosts : h.license_issuer]
  telemetry_hosts      = [for h in local.region.hosts : h.telemetry]

  control_plane_entries = merge(
    {
      for h in local.region.hosts : "fqdn:${h.license_issuer}:${local.port}" => {
        destination = h.license_issuer
        kind        = "fqdn"
        protocol    = "TCP"
        ports       = [local.port]
        why         = h.bundles == "current" ? "Masterly's control plane (license_issuer_url): the daily licence refresh. After seven days without a successful refresh the install is read-only" : "Masterly's control plane (license_issuer_url) under the name an install bundle ${h.bundles} gives it, still served as an alias: the daily licence refresh"
        source      = local.control_plane.source
      }
    },
    {
      for h in local.region.hosts : "fqdn:${h.telemetry}:${local.port}" => {
        destination = h.telemetry
        kind        = "fqdn"
        protocol    = "TCP"
        ports       = [local.port]
        why         = h.bundles == "current" ? "Masterly's control plane (telemetry_url): fleet usage reports" : "Masterly's control plane (telemetry_url) under the name an install bundle ${h.bundles} gives it, still served as an alias: fleet usage reports"
        source      = local.control_plane.source
      }
    },
  )
}
