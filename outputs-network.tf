# Outputs of network.tf: the environment subnets (ADR 0120 §4) and what each needs to reach (§5).

output "virtual_network_id" {
  value       = local.virtual_network_id
  description = "Resource ID of the install's virtual network: the one the module creates, or on an injected network the one the injected subnets belong to, read from aca_subnet_id (or front_subnet_id where aca_subnet_id is unset) rather than asked for, so it cannot disagree with them. For peering a hub to the install or linking your own private DNS zones to it. Null only on an injected network whose subnet id does not have the form /subscriptions/.../virtualNetworks/<name>/subnets/<name>."
}

output "environment_subnet_ids" {
  value       = local.env_subnet_ids
  description = "The ids of the front, app and workers environment subnets, as a map keyed front, app and workers: the subnets the module created, or front_subnet_id, app_subnet_id and workers_subnet_id on an injected network. With split_processing the map also has core and outbound, and with extensions extension (core_subnet_id, outbound_subnet_id and extension_subnet_id on an injected network). Each value is null when the install has no such subnet (a VNet smaller than /21 without explicit prefixes, or an injected network without the three ids)."
}

output "environment_subnet_prefixes" {
  value       = local.env_subnet_published_prefixes
  description = "The CIDRs of the front, app and workers environment subnets, as a map keyed front, app and workers, and with split_processing and extensions also core, outbound and extension. Each value is null when the module did not create the subnet, including on an injected network, where the prefixes are the platform team's and the module does not read them."
}

output "outbound_allowlist" {
  value       = local.outbound_allowlist
  description = "What each subnet's workloads reach outside the VNet, for your firewall to admit when you force egress through it (ADR 0120 §5). A map keyed by each environment the install has: aca (aca-<name_prefix> on snet-aca) until retire_runtime_environment retires it, and front, app and workers, core and outbound (split_processing) and extension (extensions) where their subnets exist. Each value is a list of entries: destination (an FQDN, possibly a leading wildcard, or an Azure service tag), kind (\"fqdn\" or \"service_tag\"), protocol (\"TCP\"), ports (a list of port numbers as strings), why (what reaches it and what fails when it is blocked) and source (the document or the input it comes from). Every subnet carries the Container Apps platform set and the image registry's hosts (unless registry_private_endpoint). The platform set is Microsoft Container Registry, Microsoft Entra ID, Azure Monitor, the hosts the environment's nodes download their components from and, for images in an Azure container registry, the AzureContainerRegistry and Storage.<region> service tags. Its service tags come from the NSG allow rules of Microsoft Learn's \"Securing a virtual network in Azure Container Apps\" and its FQDNs from the application rules of \"Azure Container Apps environment integration with Azure Firewall\", each as read on the date the entry's source names. ADR 0120 §5 adds Azure management. The rest sits only on the subnet where the workload that reaches it runs, so front never lists Postgres, Redis, Service Bus or Communication Services. The hosts of license_issuer_url and telemetry_url sit on ca-workers' subnet only with enable_workers = true, and on ca-api's without it: api images from v0.133.4 onward, including v0.138.0 recorded in MANIFEST.json, run the licence refresh and the fleet reports only in the process that runs the pipeline, which is ca-workers once it exists and ca-api otherwise. If you pin an older api_image, admit the two hosts from ca-api's subnet as well. ca-edge's image on Docker Hub (edge.image unset on an install whose apps have no registry block, or naming docker.io, index.docker.io or registry-1.docker.io) is listed as Docker Hub's three pull hosts, not as the name in the reference; its default on the install's registry (release/edge) adds no entry of its own. The Key Vault, Service Bus and Communication Services names are known after the first apply. If IdP discovery names a token endpoint on another host or port, admit it from ca-frontend's subnet too; the output includes only the hosts and ports of oidc_authority and oidc_jwks_uri. Destinations reached over a private endpoint in the VNet are not listed, and nor are the targets you configure in the application (webhooks, an SMTP relay, a BYO-DB Environment's database). The module adds no outbound NSG rule or route from it: docs/networking.md says how to use it. It holds hosts and ports only, never a URL's credentials."
}

output "private_dns_zones" {
  value       = local.private_dns_zones
  description = "The private DNS zones the module creates, each linked to the install's own VNet, as a map from a key known at plan to the zone's id and name: environment-<key> for each internal Container Apps environment with environment_private_dns_enabled (front when aca_internal_load_balancer is true, app and workers always, and core, outbound and extension with their add-ons; the zone is named after the environment's default domain and holds a wildcard A record to its static IP), and postgres, key_vault, redis, registry and servicebus where the install creates that zone for a private endpoint. A key is absent where the module creates no such zone, including when your hub owns the zone. Link a hub VNet to them with private_dns_zone_links, or read the ids here for links your network root creates."
}

output "private_dns_zone_link_ids" {
  value       = { for k, l in azurerm_private_dns_zone_virtual_network_link.extra : k => l.id }
  description = "The links private_dns_zone_links creates, keyed <zone key>|<VNet id as given>. Empty when private_dns_zone_links is null."
}
