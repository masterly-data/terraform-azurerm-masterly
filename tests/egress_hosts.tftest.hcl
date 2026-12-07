# modules/egress-hosts: the egress hosts that depend on no other input of an install, as data, for
# a network root applied before the install exists (MAS-6048 item 4). No provider, no resources.
# One run per geo the table names, and one for a geo it does not. The root module's own use of it
# is asserted in outbound_allowlist.tftest.hcl.

run "eu_returns_the_current_hosts_first_and_the_aliases" {
  command = plan

  module {
    source = "./modules/egress-hosts"
  }

  variables {
    masterly_region = "eu"
    location        = "Sweden Central"
  }

  assert {
    condition     = output.control_plane_served == true
    error_message = "A control plane serves eu."
  }

  assert {
    condition = (
      join(",", output.control_plane_license_issuer_hosts) == "eu.cp.masterlydata.com,cp.masterlydata.com" &&
      join(",", output.control_plane_telemetry_hosts) == "eu.telemetry.masterlydata.com,telemetry.masterlydata.com"
    )
    error_message = "eu's hosts are eu.cp and eu.telemetry, then the cp. and telemetry. aliases (ADR 0147 §6)."
  }

  assert {
    condition = (
      length(output.control_plane_entries) == 4 &&
      alltrue([for k, e in output.control_plane_entries : k == "fqdn:${e.destination}:443" && e.kind == "fqdn" && e.protocol == "TCP" && join(",", e.ports) == "443"])
    )
    error_message = "Each control-plane host is one fqdn entry on TCP 443, keyed as the install's outbound_allowlist keys it."
  }

  assert {
    condition     = contains(output.platform_service_tags, "Storage.swedencentral") && contains(output.platform_fqdns, "mcr.microsoft.com") && contains(output.platform_service_tags, "AzureResourceManager")
    error_message = "The platform set names the region's Storage tag (location normalised as the root module does), Microsoft Container Registry and Azure management."
  }
}

run "us_is_reserved_and_returns_no_hosts" {
  command = plan

  module {
    source = "./modules/egress-hosts"
  }

  variables {
    masterly_region = "us"
    location        = "eastus2"
  }

  assert {
    condition = (
      output.control_plane_served == false &&
      length(output.control_plane_license_issuer_hosts) == 0 &&
      length(output.control_plane_telemetry_hosts) == 0 &&
      length(output.control_plane_entries) == 0
    )
    error_message = "No control plane serves us yet: its hosts are reserved, not returned."
  }

  assert {
    condition     = contains(output.platform_service_tags, "Storage.eastus2")
    error_message = "The platform set does not depend on the geo."
  }
}

run "a_geo_without_a_table_returns_no_hosts" {
  command = plan

  module {
    source = "./modules/egress-hosts"
  }

  variables {
    masterly_region = "apac"
  }

  assert {
    condition     = output.control_plane_served == false && length(output.control_plane_entries) == 0
    error_message = "A geo this module version has no table for returns no control-plane hosts."
  }

  assert {
    condition     = !anytrue([for t in output.platform_service_tags : startswith(t, "Storage.")])
    error_message = "Without location the Storage.<region> entry is left out."
  }
}

run "an_uppercase_region_is_refused" {
  command = plan

  module {
    source = "./modules/egress-hosts"
  }

  variables {
    masterly_region = "EU"
  }

  expect_failures = [var.masterly_region]
}
