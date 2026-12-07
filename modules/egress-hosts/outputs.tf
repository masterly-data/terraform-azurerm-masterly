output "platform_entries" {
  value       = local.platform_entries
  description = "The Container Apps platform set every subnet of the install needs, as a map from a stable key (<kind>:<destination>:<port>) to an entry: destination (an FQDN, possibly with a leading *., or an Azure service tag), kind (\"fqdn\" or \"service_tag\"), protocol (\"TCP\"), ports (a list of port numbers as strings), why (what needs it and what fails when it is blocked) and source (the Microsoft Learn page or ADR it comes from, with the date it was read). The same entries, by the same keys, as every subnet's list in the install's outbound_allowlist output. Storage.<region> is included only when location is set."
}

output "platform_fqdns" {
  value       = sort([for e in values(local.platform_entries) : e.destination if e.kind == "fqdn"])
  description = "The FQDNs of platform_entries alone, sorted: for a firewall application rule that admits by name, on TCP 443."
}

output "platform_service_tags" {
  value       = sort([for e in values(local.platform_entries) : e.destination if e.kind == "service_tag"])
  description = "The Azure service tags of platform_entries alone, sorted: for a network rule or an NSG that admits by service tag, on TCP 443."
}

output "control_plane_served" {
  value       = local.region.served
  description = "Whether a Masterly control plane serves masterly_region today. False for a reserved geo (us) and for a geo this module version has no table for: its hosts are then empty, and an install there runs with license_issuer_url and telemetry_url unset."
}

output "control_plane_license_issuer_hosts" {
  value       = local.license_issuer_hosts
  description = "The hosts license_issuer_url names for masterly_region, the current name first and then each older name still served as an alias (a bundle minted before 2026-11-16 names cp.masterlydata.com). Empty when control_plane_served is false. Admit the one your install bundle's URL names, or all of them, on TCP 443."
}

output "control_plane_telemetry_hosts" {
  value       = local.telemetry_hosts
  description = "The hosts telemetry_url names for masterly_region, ordered as control_plane_license_issuer_hosts. Empty when control_plane_served is false."
}

output "control_plane_entries" {
  value       = local.control_plane_entries
  description = "control_plane_license_issuer_hosts and control_plane_telemetry_hosts as outbound_allowlist entries, by the same keys (fqdn:<host>:443) and with the same fields as platform_entries. The install lists the one host each URL names, on the subnet where the licence refresh runs: the workers environment's with enable_workers, ca-api's without it."
}
