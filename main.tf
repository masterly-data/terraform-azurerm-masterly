# The Masterly self-hosted install (Layer 5): one region-pinned install of the product
# application — the same images every deployment model runs (ADR 0002/0018).
#
# Shape: VNet-integrated ACA environment + api (internal ingress) + frontend (public
# ingress, optional IP allowlist) + the data plane — either the provisioned starter
# Postgres Flexible Server (private-endpoint-only) or the customer's own database via
# external_database_url (BYO-DB, ADR 0065; the api provisions one database per Masterly
# Environment at first touch either way, ADR 0003). Identity is dev (evaluation,
# allowlist-required) or the customer's OIDC IdP (ADR 0024); the license JWT (ADR 0013)
# arrives as an input. Secrets are born here or arrive as sensitive inputs and live as
# Container App secrets, or as Key Vault references with enable_key_vault; nothing
# per-install is baked into images.
#
# Opt-in subsystems, off by default: Key Vault (keyvault.tf), Redis (redis.tf), the
# dedicated workers app (workers.tf), customer-owned email (email.tf), the registry's private
# endpoint (registry.tf), the Service Bus transport (below) and ca-frontend's custom domain with
# a Key Vault certificate (custom-domain.tf). mode=production requires the first three. The
# observability surface (diagnostics.tf) is on by default in mode=production and off otherwise.
#
# This file holds the core every other file reads (the shared locals, the per-install suffix,
# the licence check and the two resource groups), the starter Postgres server, the Service Bus
# and the api and frontend Container Apps. The network, the environment, the identities and the
# auth boundary each have a file of their own: network.tf (VNet, subnets, network security
# groups, the Postgres private DNS zone), environment.tf (the workspace and the Container Apps
# environment), identity.tf (the apps' identities, the registry and image defaults, AcrPull) and
# auth.tf (the session and BFF secrets and the identity provider's endpoints).
#
# Deliberately deferred: the per-install Entra identity of ADR 0020.
# The calls the install can make to Masterly's control plane (licence refresh, usage
# reporting) are opt-in and authenticate with the install credential from the bundle, not
# with that identity. The README's "Deliberately deferred" section is the list of record.

locals {
  rg_aca_name  = "rg-${var.name_prefix}-aca"
  rg_data_name = "rg-${var.name_prefix}-data"

  # ADR 0039: every resource carries the Install + Organization identity (cost attribution,
  # the Org-level Install registry). Tag changes apply in-place — no resource replacement.
  # With org_id = null the install serves many Organizations, so no single org-id tag is true.
  tags = merge(
    var.tags,
    { "install-id" = var.install_id },
    var.org_id != null ? { "org-id" = var.org_id } : {},
  )

  # Subnet layout: derived from the first VNet prefix (the /16-default layout the demo
  # runs: first /23 for the runtime, the /24 at index 4 for private endpoints) unless
  # explicit prefixes are supplied (enterprise IPAM allocations smaller than /21).
  #
  # The runtime subnet (snet-aca) exists only while aca-<prefix> does: with
  # retire_runtime_environment the module neither derives nor creates it, and aca_subnet_prefix is
  # ignored. A retired install whose first VNet prefix is /22 to /24 and which sets no environment
  # prefixes is carved in quarters instead (small_vnet_layout): front, app and workers in the first
  # three, and the private endpoints in the fourth unless private_endpoints_subnet_prefix puts them
  # elsewhere (a /24 gives four /26s). No install planned before this rule could be in that state:
  # a retired install already had its three environment subnets, and with a VNet that small they
  # were explicit prefixes.
  vnet_prefix_bits  = tonumber(split("/", var.vnet_address_space[0])[1])
  runtime_subnet    = !var.retire_runtime_environment
  small_vnet_layout = var.retire_runtime_environment && local.vnet_prefix_bits > 21 && local.vnet_prefix_bits <= 24
  aca_subnet_prefix = !local.runtime_subnet ? null : var.aca_subnet_prefix != null ? var.aca_subnet_prefix : (
    cidrsubnet(var.vnet_address_space[0], 23 - local.vnet_prefix_bits, 0)
  )
  private_endpoints_subnet_prefix = var.private_endpoints_subnet_prefix != null ? var.private_endpoints_subnet_prefix : (
    local.small_vnet_layout ? cidrsubnet(var.vnet_address_space[0], 2, 3) :
    cidrsubnet(var.vnet_address_space[0], 24 - local.vnet_prefix_bits, 4)
  )

  # The environment subnets (ADR 0120 §4-§5): front, app and workers, one workload-profiles
  # Container Apps environment each, beside snet-aca and the endpoints subnet. Explicit prefixes
  # win. With none set, a first VNet prefix of /21 or larger derives the /24s at index 5, 6 and
  # 7, which are clear of the derived runtime /23 (index 0) and endpoints /24 (index 4). A
  # smaller VNet, or explicit legacy prefixes that already cover those /24s, derives nothing:
  # an existing install keeps planning, and sets the three prefixes to add the subnets. A retired
  # install on a /22 to /24 takes the quarters of small_vnet_layout above.
  env_subnet_prefix_inputs = {
    front   = var.front_subnet_prefix
    app     = var.app_subnet_prefix
    workers = var.workers_subnet_prefix
  }
  env_subnet_prefixes_given = length(compact(values(local.env_subnet_prefix_inputs))) > 0
  env_subnet_candidates = local.env_subnet_prefixes_given ? local.env_subnet_prefix_inputs : local.small_vnet_layout ? {
    front   = cidrsubnet(var.vnet_address_space[0], 2, 0)
    app     = cidrsubnet(var.vnet_address_space[0], 2, 1)
    workers = cidrsubnet(var.vnet_address_space[0], 2, 2)
    } : local.vnet_prefix_bits > 21 ? local.env_subnet_prefix_inputs : {
    front   = cidrsubnet(var.vnet_address_space[0], 24 - local.vnet_prefix_bits, 5)
    app     = cidrsubnet(var.vnet_address_space[0], 24 - local.vnet_prefix_bits, 6)
    workers = cidrsubnet(var.vnet_address_space[0], 24 - local.vnet_prefix_bits, 7)
  }

  # The add-on environment subnets (ADR 0120 §4): core and outbound with split_processing, extension
  # with extensions. Kept apart from the baseline three, whose all-or-none rules stay as they are,
  # and never derived without their add-on, so an install with both off plans no change. With an
  # add-on on, an explicit prefix wins; with none, a first VNet prefix of /20 or larger derives the
  # /24 at index 8, 9 or 10, clear of the derived layout above. A key with neither is null, and the
  # plan refuses it (network.tf) rather than leave the add-on without its subnet.
  add_on_keys = concat(var.split_processing ? ["core", "outbound"] : [], var.extensions ? ["extension"] : [])
  add_on_subnet_prefix_inputs = {
    core      = var.core_subnet_prefix
    outbound  = var.outbound_subnet_prefix
    extension = var.extension_subnet_prefix
  }
  add_on_subnet_index = { core = 8, outbound = 9, extension = 10 }
  add_on_subnet_candidates = local.inject_network ? {} : {
    for k in local.add_on_keys : k => (
      local.add_on_subnet_prefix_inputs[k] != null ? local.add_on_subnet_prefix_inputs[k] :
      local.vnet_prefix_bits <= 20 ? cidrsubnet(var.vnet_address_space[0], 24 - local.vnet_prefix_bits, local.add_on_subnet_index[k]) : null
    )
  }
  add_on_subnets_missing = [for k, p in local.add_on_subnet_candidates : k if p == null]

  # Every subnet the module would carve, and which of them overlap another. Terraform has no
  # CIDR-contains function: two prefixes overlap exactly when their network addresses agree at
  # the shorter of their two lengths, and a prefix lies inside another when it is at least as
  # long and agrees with it at the other's length. A malformed prefix counts as neither; the
  # variable's own validation reports it.
  subnet_layout = {
    for k, p in merge(
      { aca = local.aca_subnet_prefix, private_endpoints = local.private_endpoints_subnet_prefix },
      local.env_subnet_candidates,
      local.add_on_subnet_candidates,
    ) : k => p if p != null
  }
  subnet_layout_overlaps = toset(flatten([
    for a, pa in local.subnet_layout : [
      for b, pb in local.subnet_layout : a
      if a != b && try(
        cidrhost("${cidrhost(pa, 0)}/${min(tonumber(split("/", pa)[1]), tonumber(split("/", pb)[1]))}", 0) ==
        cidrhost("${cidrhost(pb, 0)}/${min(tonumber(split("/", pa)[1]), tonumber(split("/", pb)[1]))}", 0),
        false
      )
    ]
  ]))
  env_subnets_outside_vnet = toset([
    for k, p in local.env_subnet_candidates : k
    if p != null && !anytrue([
      for v in var.vnet_address_space : try(
        tonumber(split("/", p)[1]) >= tonumber(split("/", v)[1]) &&
        cidrhost("${cidrhost(p, 0)}/${split("/", v)[1]}", 0) == cidrhost(v, 0),
        false
      )
    ])
  ])
  add_on_subnets_outside_vnet = toset([
    for k, p in local.add_on_subnet_candidates : k
    if p != null && !anytrue([
      for v in var.vnet_address_space : try(
        tonumber(split("/", p)[1]) >= tonumber(split("/", v)[1]) &&
        cidrhost("${cidrhost(p, 0)}/${split("/", v)[1]}", 0) == cidrhost(v, 0),
        false
      )
    ])
  ])

  # Created only when the module owns the network and all three prefixes are known and clear of
  # every other subnet. Partial explicit prefixes are refused by the variables' validations,
  # and clashing ones by the VNet's preconditions (network.tf); derived ones that would clash
  # are simply not created.
  create_env_subnets = (
    !local.inject_network &&
    length(compact(values(local.env_subnet_candidates))) == 3 &&
    length(setintersection(local.subnet_layout_overlaps, ["front", "app", "workers"])) == 0 &&
    length(local.env_subnets_outside_vnet) == 0
  )
  # The add-on subnets on the same terms, and only beside the three: an add-on whose subnets cannot
  # be made is refused at plan (network.tf and main.tf), never left half-built.
  create_add_on_subnets = (
    local.create_env_subnets &&
    length(local.add_on_subnets_missing) == 0 &&
    length(setintersection(local.subnet_layout_overlaps, local.add_on_keys)) == 0 &&
    length(local.add_on_subnets_outside_vnet) == 0
  )
  env_subnet_prefixes = merge(
    { for k, p in local.env_subnet_candidates : k => p if local.create_env_subnets },
    { for k, p in local.add_on_subnet_candidates : k => p if local.create_add_on_subnets },
  )

  # --- Network: create the VNet, or join one the platform team already owns -------------
  # Three topologies the module has to serve without a fork (docs/networking.md):
  #   1. public ingress behind an IP allowlist   — the default; module owns the VNet
  #   2. private ingress, reached over VPN/ER    — internal LB, no public endpoint
  #   3. hub-and-spoke landing zone              — subnets injected, module owns no network
  # Injection is all-or-nothing: a half-injected network is a topology nobody asked for and
  # every combination of it would need its own test matrix.
  #
  # Either subnet id marks an injected network. aca_subnet_id names the runtime subnet, which a
  # retired install (retire_runtime_environment) no longer needs, so there private_endpoints_subnet_id
  # and the front, app and workers subnet ids are the whole injected network. The preconditions on
  # azurerm_resource_group.aca refuse aca_subnet_id without private_endpoints_subnet_id always, and
  # the reverse while aca-<prefix> still runs.
  inject_network = var.aca_subnet_id != null || var.private_endpoints_subnet_id != null

  # null once retired on a network the module builds: no snet-aca is created then, and
  # module.aca_env, the one reader, has no instance.
  aca_subnet_id               = local.inject_network ? var.aca_subnet_id : one(azurerm_subnet.aca[*].id)
  private_endpoints_subnet_id = local.inject_network ? var.private_endpoints_subnet_id : azurerm_subnet.private_endpoints[0].id

  # Private DNS links need the VNet, and an injected subnet id already carries it:
  # /subscriptions/../virtualNetworks/<vnet>/subnets/<subnet>. Derived rather than asked
  # for, so the two can never disagree. From aca_subnet_id where it is set, as it always was, so an
  # install that keeps it plans no change; without it, from front_subnet_id, which a retired
  # injected install sets and which the preconditions hold to the same network. null only on an
  # injected network that has neither, which those preconditions refuse.
  network_anchor_subnet_id = var.aca_subnet_id != null ? var.aca_subnet_id : var.front_subnet_id
  virtual_network_id = local.inject_network ? try(
    regex("(?i)^(.*)/subnets/[^/]+$", local.network_anchor_subnet_id)[0], null
  ) : azurerm_virtual_network.this[0].id

  # The environment subnets on an injected spoke: all three or none, beside aca_subnet_id
  # (preconditions on azurerm_resource_group.aca). Compared case-insensitively, as Azure
  # compares resource ids.
  env_subnet_id_inputs = {
    front   = var.front_subnet_id
    app     = var.app_subnet_id
    workers = var.workers_subnet_id
  }
  env_subnet_ids_given = compact(values(local.env_subnet_id_inputs))

  # The add-on subnets on an injected spoke: core_subnet_id and outbound_subnet_id with
  # split_processing, extension_subnet_id with extensions. They count among the injected ids, so
  # the uniqueness and same-VNet preconditions cover them as well.
  add_on_subnet_id_inputs = {
    core      = var.core_subnet_id
    outbound  = var.outbound_subnet_id
    extension = var.extension_subnet_id
  }
  add_on_subnet_ids_given = compact(values(local.add_on_subnet_id_inputs))
  injected_subnet_ids = [
    for id in concat(compact([var.aca_subnet_id, var.private_endpoints_subnet_id]), local.env_subnet_ids_given, local.add_on_subnet_ids_given) : lower(id)
  ]

  # What the outputs publish: the subnets' ids and prefixes, null where the install has no such
  # subnet or, on an injected spoke, where the module cannot know the prefix. The add-on keys appear
  # only with their add-on on.
  env_subnet_ids = merge(
    {
      for k in ["front", "app", "workers"] : k => (
        local.inject_network ? local.env_subnet_id_inputs[k] :
        local.create_env_subnets ? azurerm_subnet.environment[k].id : null
      )
    },
    {
      for k in local.add_on_keys : k => (
        local.inject_network ? local.add_on_subnet_id_inputs[k] :
        local.create_add_on_subnets ? azurerm_subnet.environment[k].id : null
      )
    },
  )
  env_subnet_published_prefixes = {
    for k in concat(["front", "app", "workers"], local.add_on_keys) : k => try(local.env_subnet_prefixes[k], null)
  }

  # --- Data residency: check the promise against where the resources actually land ------
  # `location` (an Azure region) and `masterly_region` (a Masterly geo, ADR 0022) were
  # independent inputs that nothing reconciled, so an install could sit in Sweden and declare
  # itself "us" — or, on the old ["eu","us"] default for allowed_regions, accept a "us"
  # Environment whose data lands in Sweden. Region pinning is a promise customers repeat in
  # contracts and auditors read back, so it is checked rather than trusted.
  #
  # UK and Switzerland are deliberately ABSENT, not forgotten: neither is in the EU, and
  # whether either satisfies an "eu" residency commitment is a legal question this module
  # must not answer by omission. Declare it with location_geo and own the decision.
  location_geo_map = {
    swedencentral      = "eu"
    westeurope         = "eu"
    northeurope        = "eu"
    germanywestcentral = "eu"
    francecentral      = "eu"
    norwayeast         = "eu"
    polandcentral      = "eu"
    italynorth         = "eu"
    spaincentral       = "eu"
    eastus             = "us"
    eastus2            = "us"
    centralus          = "us"
    northcentralus     = "us"
    southcentralus     = "us"
    westcentralus      = "us"
    westus             = "us"
    westus2            = "us"
    westus3            = "us"
  }
  # Azure accepts "Sweden Central" and "swedencentral" interchangeably.
  location_key = lower(replace(var.location, " ", ""))
  install_geo  = var.location_geo != null ? var.location_geo : lookup(local.location_geo_map, local.location_key, null)

  # --- Geo-redundant backup on the starter Postgres server ------------------------------
  # Whether Azure Database for PostgreSQL flexible server offers geo-redundant backup in a
  # region, from Microsoft's regions table:
  # https://learn.microsoft.com/azure/postgresql/overview#azure-regions
  #
  # Only regions whose answer has been checked against that table are listed. A region that
  # is absent is treated as unsupported, so the production default leaves geo-redundant
  # backup off there rather than turning on a setting Azure might refuse at apply; set
  # postgres_geo_redundant_backup = true to turn it on yourself. Checked 2026-09-25:
  #   - swedencentral: supported. Its pair, Sweden South, is in Sweden, inside the "eu" geo.
  #     Premium SSD v2 storage does not offer geo-redundant backup in Sweden Central; this
  #     module provisions Premium SSD, which does.
  #   - polandcentral, spaincentral: not supported; the table lists no geo-redundant backup
  #     for either region.
  # Adding a region here changes the production default only for servers created after the
  # change; an existing server keeps what it was created with (see the server's lifecycle).
  postgres_geo_backup_supported = {
    swedencentral = true
    polandcentral = false
    spaincentral  = false
  }

  # The customer's explicit choice wins. Unset, production turns geo-redundant backup on
  # wherever the region supports it, and evaluation installs leave it off.
  postgres_geo_redundant_backup = (
    var.postgres_geo_redundant_backup != null
    ? var.postgres_geo_redundant_backup
    : var.mode == "production" && lookup(local.postgres_geo_backup_supported, local.location_key, false)
  )

  # The customer's explicit choice wins. Unset, production turns storage autogrow on, because a
  # full disk makes the server read-only and stops every write; evaluation installs leave it off.
  postgres_auto_grow = var.postgres_auto_grow != null ? var.postgres_auto_grow : var.mode == "production"

  # The servers of this install's data resource group, found by name. Empty on a new install.
  # Separate from entra-auth.tf's existing_postgres lookup, which is skipped when database_auth
  # is "password" and which the authentication preconditions read.
  existing_postgres_storage_lookup = [
    for r in flatten(data.azurerm_resources.postgres_storage[*].resources) : r
    if lower(r.resource_group_name) == lower(local.rg_data_name) && startswith(r.name, "psql-${var.name_prefix}-")
  ]

  # Never plan less storage than the server holds. With autogrow on, Azure grows the disk past
  # postgres_storage_mb, and a configured value below the real size would plan a shrink, which
  # Azure refuses and the provider answers by replacing the server and its databases. Raising
  # postgres_storage_mb above the real size still grows the disk.
  postgres_storage_mb = max(
    var.postgres_storage_mb,
    try(data.azurerm_postgresql_flexible_server.existing[0].storage_mb, 0),
  )

  # The major version the existing server runs now, null on a new install. Read from the same
  # server lookup as the storage size.
  postgres_existing_version = try(data.azurerm_postgresql_flexible_server.existing[0].version, null)

  # The major version the server is planned at (ADR 0161). The customer's explicit choice wins.
  # Unset, an existing server keeps the version it runs now, so a module release never upgrades a
  # running server, and a new server is created on 18. coalesce also skips an empty string, which
  # is what an unreadable version would be.
  postgres_version = coalesce(var.postgres_version, local.postgres_existing_version, "18")

  # True when postgres_version asks for a lower major version than the existing server runs: the
  # server's downgrade precondition refuses that plan.
  postgres_version_downgrade = (
    var.postgres_version != null && local.postgres_existing_version != null
    ? try(tonumber(var.postgres_version) < tonumber(local.postgres_existing_version), false)
    : false
  )

  # One install is one data plane in one location, so the only geo whose data it can hold is
  # its own. Defaulting to that makes the safe configuration the automatic one.
  allowed_regions = var.allowed_regions != null ? var.allowed_regions : [var.masterly_region]

  # The ports the install's private endpoints actually answer on, and the whole of what the
  # endpoints subnet admits: Postgres (5432), Key Vault (443), Azure Cache for Redis over TLS
  # (6380) and Azure Managed Redis (10000, its documented default). A private Service Bus
  # namespace adds AMQP over TLS (5671), the transport the apps' Service Bus client uses; its
  # AMQP-over-WebSockets fallback is on 443, which is already admitted.
  #
  # The managed offering's port is read from the database rather than trusted to be that
  # default. The ARM contract says the database port "defaults to an available port", which is
  # not a guarantee — a rule naming only 10000 would cut the session registry off on an
  # install that got anything else, and it would fail as a connection timeout at boot rather
  # than as anything that names a firewall.
  private_endpoint_ports = distinct(concat(
    ["443", "5432", "6380", "10000"],
    local.use_managed_redis ? [tostring(azurerm_managed_redis.this[0].default_database[0].port)] : [],
    local.servicebus_private ? ["5671"] : [],
    # The server's built-in PgBouncer listens on 6432 of the same private endpoint.
    local.postgres_pgbouncer ? ["6432"] : [],
  ))

  # Data plane seam (ADR 0065): BYO-DB when the customer supplies a DSN, otherwise the
  # provisioned starter server.
  provision_postgres = var.external_database_url == null
  # A landing zone may centralize the privatelink zone (postgres_private_dns_zone_id);
  # only create one when we provision the server and none is injected.
  create_postgres_dns  = local.provision_postgres && var.postgres_private_dns_zone_id == null
  postgres_dns_zone_id = local.provision_postgres ? (var.postgres_private_dns_zone_id != null ? var.postgres_private_dns_zone_id : azurerm_private_dns_zone.postgres[0].id) : null

  # Service Bus (ADR 0029). Private endpoints are a Premium-only feature on Service Bus, so
  # the namespace runs private exactly when it is Premium in production: public network
  # access Disabled, reached over a private endpoint in the endpoints subnet. Outside
  # production it keeps public access, as Key Vault does, for ease of evaluation.
  #
  # servicebus_sku has no default: production refuses it unset when Service Bus is enabled
  # (the variable's validation), and everywhere else unset means Standard, which is what the
  # variable defaulted to before, so those installs plan no change.
  servicebus_sku         = coalesce(var.servicebus_sku, "Standard")
  servicebus_premium     = var.enable_service_bus && local.servicebus_sku == "Premium"
  servicebus_private     = local.servicebus_premium && var.mode == "production"
  create_servicebus_dns  = local.servicebus_private && var.servicebus_private_dns_zone_id == null
  servicebus_dns_zone_id = local.servicebus_private ? (var.servicebus_private_dns_zone_id != null ? var.servicebus_private_dns_zone_id : azurerm_private_dns_zone.servicebus[0].id) : null

  # Capacity profiles (ADR 0120 §4): capacity_profile sizes the services an install already has
  # and never changes its topology. docs/scaling.md lists the values and what each profile is for.
  # servicebus_sku here is the tier the profile is sized for, not one it applies: no profile
  # resolves Premium on its own, because moving an existing namespace to or from Premium replaces
  # it (servicebus_sku's validation refuses enterprise with Service Bus on and no tier chosen).
  capacity_profiles = {
    small = {
      postgres_sku_name     = "B_Standard_B1ms"
      postgres_pgbouncer    = false
      servicebus_sku        = "Standard"
      api_min_replicas      = 1
      frontend_min_replicas = 1
      workers_min_replicas  = 1
    }
    standard = {
      postgres_sku_name     = "GP_Standard_D2ds_v5"
      postgres_pgbouncer    = true
      servicebus_sku        = "Standard"
      api_min_replicas      = 2
      frontend_min_replicas = 1
      workers_min_replicas  = 1
    }
    enterprise = {
      postgres_sku_name     = "GP_Standard_D4ds_v5"
      postgres_pgbouncer    = true
      servicebus_sku        = "Premium"
      api_min_replicas      = 2
      frontend_min_replicas = 2
      workers_min_replicas  = 2
    }
  }

  # With capacity_profile unset, each input's default from before profiles existed, so an install
  # that sets no profile plans no change.
  capacity_profile_unset = {
    postgres_sku_name     = "B_Standard_B1ms"
    postgres_pgbouncer    = false
    servicebus_sku        = "Standard"
    api_min_replicas      = 1
    frontend_min_replicas = 1
    workers_min_replicas  = 1
  }

  # lookup() rather than an index: a refused capacity_profile ("" or a misspelling) is reported
  # by the variable's validation, not by a second error here.
  capacity = lookup(local.capacity_profiles, coalesce(var.capacity_profile, "unset"), local.capacity_profile_unset)

  # Each sized input resolves as: the value set explicitly, else the profile's, else the earlier
  # default. Every consumer reads these, never the variables, and each variable's validation
  # repeats the same resolution from capacity and capacity_postgres (variables-core.tf). The profile's
  # Postgres values apply to the starter server only: with external_database_url there is no
  # server to size and no built-in pooler, so the pooler is on there only when postgres_pgbouncer
  # is set true, which its validation refuses. nonsensitive() on the presence test alone, as for
  # the server's configurations below: a marked value could not drive for_each.
  capacity_postgres          = nonsensitive(local.provision_postgres) ? local.capacity : local.capacity_profile_unset
  postgres_sku_name          = var.postgres_sku_name != null ? var.postgres_sku_name : local.capacity_postgres.postgres_sku_name
  postgres_pgbouncer         = var.postgres_pgbouncer != null ? var.postgres_pgbouncer : local.capacity_postgres.postgres_pgbouncer
  postgres_zone_redundant_ha = var.postgres_zone_redundant_ha # not sized by a profile (ADR 0120, 2026-11-20 amendment)
  api_min_replicas           = var.api_min_replicas != null ? var.api_min_replicas : local.capacity.api_min_replicas
  frontend_min_replicas      = var.frontend_min_replicas != null ? var.frontend_min_replicas : local.capacity.frontend_min_replicas
  workers_min_replicas       = var.workers_min_replicas != null ? var.workers_min_replicas : local.capacity.workers_min_replicas
}

# A stable per-install suffix for the globally-unique Postgres server name.
resource "random_string" "install" {
  length  = 6
  lower   = true
  upper   = false
  special = false
}

# --- The licence and the api image it will be verified by (ADR 0013, amended 2026-10-06) --
# A licence's signed header states the lowest claims version an api build may hold and still
# verify it. A re-issued licence applied here reaches the application's startup check directly,
# so the plan answers that question first, against the api_image pinned below and the claims
# version this module's own MANIFEST.json records for it — offline, with no registry call. The
# refusal is the precondition on the first resource group.
module "license_claims_floor" {
  source = "./modules/license-claims-floor"

  license_token = var.license_token
  api_image     = local.api_image
  manifest      = local.release_manifest
}

# --- Resource groups (customer naming: rg-masterly-<purpose>) -----------------

resource "azurerm_resource_group" "aca" {
  name     = local.rg_aca_name
  location = var.location
  tags     = local.tags

  # The first resource of the install, so a residency mismatch is refused at plan — before
  # any resource exists, and long before an Environment records a region it cannot honour.
  lifecycle {
    # The Organization binding (organization-binding.tf), checked here rather than on var.org_id
    # because it reads app_settings and the roles that run, whose own checks read other inputs.
    # Threat: a backend app that starts with neither an Organization nor the per-request binding, or
    # with the binding on some apps and not others, so they disagree on whose data a request touches.
    precondition {
      condition     = var.org_id != null || length(local.org_binding_missing) == 0
      error_message = "org_id = null needs app_settings.<role>.values.${local.org_binding_setting} = \"${local.org_binding_per_request}\", set once, on every backend role that runs. Missing or different on: ${join(", ", local.org_binding_missing)}. Set org_id instead for an install that serves one Organization."
    }

    precondition {
      condition     = var.org_id == null || length(local.org_binding_per_request_roles) == 0
      error_message = "org_id names the install's one Organization, so ${local.org_binding_setting} = \"${local.org_binding_per_request}\" is refused (set on: ${join(", ", local.org_binding_per_request_roles)}). Remove it, or set org_id = null for an install that serves many Organizations."
    }

    # Threat: the bootstrap owner or break-glass acting across every Organization on the install.
    precondition {
      condition     = var.org_id != null || length(local.org_install_wide_inputs) == 0
      error_message = "org_id = null refuses ${join(", ", local.org_install_wide_inputs)}: each acts for the install's one Organization, and with the Organization taken from each request it would act for all of them. Unset them."
    }

    precondition {
      condition     = local.install_geo != null
      error_message = "This module does not know which Masterly geo the Azure location \"${var.location}\" belongs to, so it cannot check the install's data-residency claim. Set location_geo to the geo whose residency this location actually satisfies (\"eu\" or \"us\") — a deliberate statement, because for locations outside the EU and the US (UK, Switzerland, and others) that is a legal question, not a lookup."
    }

    precondition {
      condition     = local.install_geo == null || local.install_geo == var.masterly_region
      error_message = "Data-residency mismatch: this install declares masterly_region = \"${var.masterly_region}\", but every resource is created in Azure location \"${var.location}\", which is geo \"${local.install_geo == null ? "unknown" : local.install_geo}\". The declared geo is what customers are told and what the app stamps on usage records; the location is where the data actually sits. Change one to match the other — or, if this location genuinely satisfies that residency commitment, say so explicitly with location_geo."
    }

    # The api image is new enough for the grants and migrations this module configures
    # (identity.tf, api_image_floor). A reference with no readable tag warns instead.
    precondition {
      condition     = local.api_image_meets_floor
      error_message = "The api image is v${coalesce(local.api_image_version, "?")}, older than this install needs: v${coalesce(local.api_image_floor, "?")} or later (${local.api_image_floor_reason}). Set api_image to that release or later, or leave it unset for the release channel's image."
    }

    # Threat: a widened or mistyped trusted issuer. Auth 1.0 trusts one issuer, the install's
    # Entra tenant (ADR 0117, 2026-11-11 amendment); a second entry, another identity provider or
    # a multitenant authority would let tokens from outside the install bind to its accounts.
    precondition {
      condition     = var.trusted_issuer == null || local.oidc_entra_tenant != null
      error_message = "trusted_issuer trusts exactly one issuer, the install's Entra tenant: oidc_allowed_issuers must be the single entry https://login.microsoftonline.com/<tenant GUID>/v2.0, with no comma. Set oidc_tenant_id (which sets it) and leave oidc_allowed_issuers unset, or leave trusted_issuer unset."
    }

    # Threat: keys from anywhere but that tenant. A token signed by a key the api was pointed at
    # would verify, whoever signed it. An issuer with no tenant is the precondition above's to
    # refuse, so one mistake gives one error.
    precondition {
      condition     = var.trusted_issuer == null || local.oidc_entra_tenant == null || local.oidc_jwks_uri == local.oidc_entra_expected_jwks_uri
      error_message = "trusted_issuer checks tokens against the keys at oidc_jwks_uri, which must be the trusted tenant's own: https://login.microsoftonline.com/<the tenant in oidc_allowed_issuers>/discovery/v2.0/keys. Set oidc_tenant_id (which sets it) and leave oidc_jwks_uri unset, or leave trusted_issuer unset."
    }

    # External API access requires an edge entry point. The app environment refuses this
    # input separately because its ingress is VNet-only.
    precondition {
      condition     = local.api_in_app_environment ? true : (!var.api_ingress_external || local.edge_enabled)
      error_message = "api_ingress_external = true without edge would publish ca-api without an edge entry point. Set edge, and point the Python SDK and other clients outside the environment at the edge_url output (/v1 and /mcp under it reach ca-api). Set api_ingress_external = false to keep ca-api internal."
    }

    precondition {
      condition     = !local.api_published || (length(var.ingress_allowed_cidrs) > 0 && !local.allowlist_admits_everyone.ingress)
      error_message = "api_ingress_external = true with an empty ingress_allowed_cidrs, or one that admits every address (0.0.0.0/0, or ranges that together cover the whole IPv4 space), would publish /v1 to the whole internet: an empty list means UNRESTRICTED in Azure, not deny-all. The api holds no session of its own — it trusts a bearer token — so it is the surface least able to survive being open. Name the CIDRs that may reach it."
    }

    # Licence refresh and fleet telemetry are separate features that share one input: the
    # install credential (telemetry_client_id / telemetry_client_secret, named for the report
    # that first used it). So the guards are stated per FEATURE — each feature refuses to be
    # switched on without the credential it authenticates with — and neither feature's input
    # is required by the other. Stated that way, a customer who set only license_issuer_url is
    # told about licence refresh and never about a report they did not ask for.
    precondition {
      condition     = var.license_issuer_url == null || (var.telemetry_client_id != null && var.telemetry_client_secret != null)
      error_message = "license_issuer_url requires the install credential, telemetry_client_id and telemetry_client_secret (both from your install bundle): licence refresh authenticates as the install service account, and the application keeps refresh OFF without it, so the URL alone produces an install that looks configured and never refreshes. telemetry_url is NOT required — refresh does not turn on usage reporting."
    }

    precondition {
      condition     = var.telemetry_url == null || (var.telemetry_client_id != null && var.telemetry_client_secret != null)
      error_message = "telemetry_url requires the install credential, telemetry_client_id and telemetry_client_secret (both from your install bundle): the report authenticates as the install service account, and the application gates reporting on the URL AND the client id, so the URL alone produces an install that looks configured and reports nothing. Set the credential beside it, or leave telemetry_url unset."
    }

    precondition {
      condition     = (var.telemetry_client_id == null) == (var.telemetry_client_secret == null)
      error_message = "telemetry_client_id and telemetry_client_secret go together: they are one install credential, and half of it authenticates nothing. Set both, or neither."
    }

    precondition {
      condition     = var.telemetry_client_id == null || var.license_issuer_url != null || var.telemetry_url != null
      error_message = "telemetry_client_id and telemetry_client_secret are set, but neither feature that uses them is: the install credential authenticates licence refresh (license_issuer_url) and fleet telemetry (telemetry_url), and on its own it does nothing. Set the input for the feature you want, or leave the credential unset."
    }

    # retire_runtime_environment (variables-environment.tf). Azure deletes an environment with
    # everything in it, so nothing the module places there may be left:
    # local.runtime_environment_workloads (environment.tf) lists what still is.
    precondition {
      condition     = !var.retire_runtime_environment || length(local.runtime_environment_workloads) == 0
      error_message = "retire_runtime_environment = true would delete aca-<name_prefix> while these still run in it: ${join("; ", local.runtime_environment_workloads)}. Move them first, in the order docs/networking.md gives under \"Retiring the runtime environment\", apply, and then set retire_runtime_environment = true; or keep it false."
    }

    # An injected network is private_endpoints_subnet_id and the environment subnets, plus
    # aca_subnet_id while aca-<prefix> still runs. Each half is refused without the other: the
    # runtime subnet alone leaves the private endpoints nowhere, and the endpoints alone leave
    # aca-<prefix> nowhere to run until retire_runtime_environment removes it.
    precondition {
      condition     = var.aca_subnet_id == null || var.private_endpoints_subnet_id != null
      error_message = "aca_subnet_id needs private_endpoints_subnet_id beside it: either the module builds the whole network, or the platform team supplies the subnets. Half of an injected network is a topology nobody asked for."
    }

    precondition {
      condition     = var.private_endpoints_subnet_id == null || var.aca_subnet_id != null || var.retire_runtime_environment
      error_message = "private_endpoints_subnet_id is set without aca_subnet_id, and aca-<name_prefix>, the runtime Container Apps environment, still runs (retire_runtime_environment = false): it needs its subnet, delegated to Microsoft.App/environments. Set aca_subnet_id, or, once every workload runs in the front, app and workers environments, set retire_runtime_environment = true, after which the install needs no runtime subnet."
    }

    precondition {
      condition     = !local.inject_network || var.aca_subnet_id != null || length(local.env_subnet_ids_given) == 3
      error_message = "An injected network without aca_subnet_id (retire_runtime_environment = true) runs everything in the front, app and workers environments, so it needs front_subnet_id, app_subnet_id and workers_subnet_id beside private_endpoints_subnet_id."
    }

    precondition {
      condition     = var.aca_subnet_id == null || var.aca_subnet_id != var.private_endpoints_subnet_id
      error_message = "aca_subnet_id and private_endpoints_subnet_id must be different subnets: the ACA subnet is delegated to Microsoft.App/environments, and Azure refuses private endpoints in a delegated subnet."
    }

    # The environment subnets on an injected spoke (ADR 0120 §5). Each one is a trust boundary
    # of its own, so a subnet named for two of them, or for the runtime or endpoints subnet,
    # would collapse two boundaries into one.
    precondition {
      condition     = length(local.env_subnet_ids_given) == 0 || length(local.env_subnet_ids_given) == 3
      error_message = "front_subnet_id, app_subnet_id and workers_subnet_id go together: set all three, or none. Each is the subnet of one Container Apps environment, and an install with some of them has nowhere to run the others."
    }

    precondition {
      condition     = length(local.env_subnet_ids_given) == 0 || local.inject_network
      error_message = "front_subnet_id, app_subnet_id and workers_subnet_id join an existing network, so they need private_endpoints_subnet_id beside them (and aca_subnet_id until retire_runtime_environment = true). On a network the module builds, set front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix instead."
    }

    precondition {
      condition     = length(distinct(local.injected_subnet_ids)) == length(local.injected_subnet_ids)
      error_message = "front_subnet_id, app_subnet_id and workers_subnet_id must be three different subnets, and none of them may be aca_subnet_id or private_endpoints_subnet_id: each environment's subnet carries its own inbound rules, and private endpoints cannot sit in a delegated subnet. The same holds for core_subnet_id, outbound_subnet_id and extension_subnet_id: each must differ from every other subnet id."
    }

    # A conditional, not `||`: Terraform before 1.12 evaluates both operands of `||`, and
    # lower(null) would then error instead of leaving the precondition above to refuse it. The
    # anchor is aca_subnet_id, or front_subnet_id on a retired install without it (main.tf locals).
    precondition {
      condition = !local.inject_network || local.network_anchor_subnet_id == null ? true : alltrue([
        for id in concat(local.env_subnet_ids_given, local.add_on_subnet_ids_given) :
        lower(try(regex("(?i)^(.*)/subnets/[^/]+$", id)[0], id)) == lower(try(regex("(?i)^(.*)/subnets/[^/]+$", local.network_anchor_subnet_id)[0], local.network_anchor_subnet_id))
      ])
      error_message = "front_subnet_id, app_subnet_id and workers_subnet_id (and core_subnet_id, outbound_subnet_id and extension_subnet_id where set) must be subnets of the same virtual network as aca_subnet_id, or, without aca_subnet_id, as front_subnet_id: the install's private DNS zones are linked to that network, and its private endpoints answer only to callers that resolve them."
    }

    # The add-on environments (ADR 0120 §4). Their inputs mean nothing without the add-on, and an
    # add-on means nothing without the subnets it runs on, so each half is refused without the other.
    precondition {
      condition = (
        (var.split_processing || alltrue([for v in [var.core_subnet_prefix, var.outbound_subnet_prefix, var.core_subnet_id, var.outbound_subnet_id] : v == null])) &&
        (var.extensions || (var.extension_subnet_prefix == null && var.extension_subnet_id == null))
      )
      error_message = "core_subnet_prefix, outbound_subnet_prefix, core_subnet_id and outbound_subnet_id are the subnets of split_processing, and extension_subnet_prefix and extension_subnet_id that of extensions: set split_processing or extensions to true, or leave its subnet inputs unset."
    }

    precondition {
      condition     = length(local.add_on_subnet_ids_given) == 0 || local.inject_network
      error_message = "core_subnet_id, outbound_subnet_id and extension_subnet_id join an existing network, so they need private_endpoints_subnet_id beside them (and aca_subnet_id until retire_runtime_environment = true). On a network the module builds, set core_subnet_prefix, outbound_subnet_prefix and extension_subnet_prefix instead, or let a VNet of /20 or larger derive them."
    }

    precondition {
      condition = !local.inject_network || (
        (!var.split_processing || (var.core_subnet_id != null && var.outbound_subnet_id != null)) &&
        (!var.extensions || var.extension_subnet_id != null)
      )
      error_message = "On an injected network (private_endpoints_subnet_id) split_processing needs core_subnet_id and outbound_subnet_id, and extensions needs extension_subnet_id: the module creates no subnet there, and each add-on environment needs one of its own. Set the ids, or leave the add-on off."
    }

    # Read from the environment keys, which are known at plan. On a network the module builds, an
    # add-on subnet that overlaps another also removes the baseline subnet it overlaps from the
    # plan; the VNet's precondition names that overlap (network.tf), so it is not reported twice.
    precondition {
      condition = (
        length(local.add_on_keys) == 0 ||
        length(setsubtract(["front", "app", "workers"], local.container_app_environment_keys)) == 0 ||
        length(setintersection(local.subnet_layout_overlaps, local.add_on_keys)) > 0
      )
      error_message = "split_processing and extensions add environments beside the front, app and workers environments, and this install does not have all three: environment_subnet_ids is missing one or more of them. On an injected network set front_subnet_id, app_subnet_id and workers_subnet_id; on a network the module builds set front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix, or use a VNet of /21 or larger. Or leave split_processing and extensions false."
    }

    # Read from the environment keys, which are known at plan, never from a subnet id.
    precondition {
      condition = alltrue([
        for placement in [var.frontend_environment, var.edge_environment, var.api_environment] :
        placement == "aca" || contains(local.container_app_environment_keys, placement)
      ])
      error_message = "frontend_environment, edge_environment and api_environment name the front and app environments, and this install has none: they exist only beside the three environment subnets, which the module derives from vnet_address_space or front_subnet_prefix, app_subnet_prefix and workers_subnet_prefix, or which an injected network supplies as front_subnet_id, app_subnet_id and workers_subnet_id. Give the install those subnets, or leave all three \"aca\"."
    }

    precondition {
      condition     = var.frontend_ingress_external || !var.aca_internal_load_balancer
      error_message = "aca_internal_load_balancer with frontend_ingress_external = false leaves the frontend reachable from nothing outside the environment — not over VPN either. On an internal environment `external` already means \"reachable from the VNet only\", so leave frontend_ingress_external true."
    }

    # The licence must be one the pinned api image can verify. Checked only when the manifest
    # records the image's tag; see modules/license-claims-floor for what passes unchecked.
    precondition {
      condition     = !module.license_claims_floor.refused
      error_message = coalesce(module.license_claims_floor.message, "The licence cannot run on the pinned api image.")
    }

    precondition {
      condition     = local.install_geo == null || alltrue([for r in local.allowed_regions : r == local.install_geo])
      error_message = "allowed_regions is ${jsonencode(local.allowed_regions)}, but this install has exactly one data plane, in geo \"${local.install_geo == null ? "unknown" : local.install_geo}\". Permitting any other geo would let someone create an Environment that claims a residency this install cannot honour: its data would land in \"${var.location}\" regardless. Leave allowed_regions unset to permit exactly this install's geo."
    }
  }
}

resource "azurerm_resource_group" "data" {
  name     = local.rg_data_name
  location = var.location
  tags     = local.tags
}

# --- Data plane: the starter Postgres Flexible Server (skipped on BYO-DB) --------
# DB-per-Environment lives INSIDE this server: the api's tenancy seam creates
# masterly_dp_<environment> databases at first touch (ADR 0003). With
# external_database_url set (ADR 0065) none of this exists — the customer's own
# Postgres is the data plane and its networking is theirs.

resource "random_password" "postgres_admin" {
  count = local.provision_postgres ? 1 : 0

  length  = 32
  special = false # keeps the DSN URL-safe
}

# The install's existing server, if any, read for its real storage size (local.postgres_storage_mb)
# and the major version it runs (local.postgres_version).
# The listing runs first because reading a server that does not exist is an error.
data "azurerm_resources" "postgres_storage" {
  count = local.provision_postgres ? 1 : 0

  type = "Microsoft.DBforPostgreSQL/flexibleServers"
}

data "azurerm_postgresql_flexible_server" "existing" {
  count = length(local.existing_postgres_storage_lookup) > 0 ? 1 : 0

  name                = local.existing_postgres_storage_lookup[0].name
  resource_group_name = local.rg_data_name
}

resource "azurerm_postgresql_flexible_server" "this" {
  count = local.provision_postgres ? 1 : 0

  name                = "psql-${var.name_prefix}-${random_string.install.result}"
  resource_group_name = azurerm_resource_group.data.name
  location            = var.location

  # Unset postgres_version keeps an existing server's major version and creates a new one on 18
  # (local.postgres_version). Raising it upgrades the server in place: the provider sends the new
  # version in an update, which Azure runs as an in-place major version upgrade with the server
  # stopped. Lowering it would make the provider REPLACE the server, so the precondition below
  # refuses that plan. create_mode is left unset (Default), which needs a version at creation;
  # local.postgres_version is never null.
  version  = local.postgres_version
  sku_name = local.postgres_sku_name

  # Never below the real size (local.postgres_storage_mb). Grown storage cannot be shrunk.
  storage_mb = local.postgres_storage_mb

  # Unset tier sends null, which keeps the provider's computed value.
  auto_grow_enabled = local.postgres_auto_grow
  storage_tier      = var.postgres_storage_tier

  # Password or Microsoft Entra ID (entra-auth.tf). Both are changed in place on an existing
  # server; neither replaces it.
  #
  # The administrator login is set only while password authentication is on, because Azure
  # refuses one at creation when it is off. On an existing server that moves to "entra" the
  # login is left alone rather than cleared: it is Optional + Computed, so null here is no
  # change, and changing it from one name to another would REPLACE the server.
  #
  # The password follows the server rather than the choice (entra-auth.tf, "The generated admin
  # password"): a server that holds the generated password keeps being sent it, on "entra" too,
  # because the provider would send a change to null as an empty password. So replacing
  # random_password.postgres_admin changes the server's password and the connection URL in the
  # same apply. Only a server created on "entra" is sent none.
  administrator_login    = local.database_entra ? null : "masterly_admin"
  administrator_password = local.postgres_admin_password_held ? random_password.postgres_admin[0].result : null

  authentication {
    active_directory_auth_enabled = local.database_entra
    password_auth_enabled         = !local.database_entra
    tenant_id                     = local.database_entra ? data.azurerm_client_config.current.tenant_id : null
  }

  zone                          = null
  public_network_access_enabled = false # reachable only via the private endpoint

  backup_retention_days        = var.postgres_backup_retention_days
  geo_redundant_backup_enabled = local.postgres_geo_redundant_backup

  dynamic "high_availability" {
    for_each = local.postgres_zone_redundant_ha ? [1] : []
    content {
      mode = "ZoneRedundant"
    }
  }

  # The authentication this server was last applied with, which is what a later plan with
  # database_auth unset reads back, and whether it holds the generated admin password
  # (entra-auth.tf). A tag change is in place.
  tags = merge(local.tags, {
    (local.auth_tag)           = local.database_auth
    (local.admin_password_tag) = local.postgres_admin_password_held ? "generated" : "none"
  })

  # An in-place major version upgrade runs inside an update, and the provider's default update
  # timeout is one hour. This is a provisional allowance for the upgrade, to be resized from the
  # time a rehearsed upgrade of a production-shaped install takes. A timeout change plans no
  # change to the server.
  timeouts {
    update = "3h"
  }

  lifecycle {
    # A lower major version than the server runs is never applied (ADR 0161). Azure has no
    # in-place downgrade, so the provider would plan to destroy the server and create a new,
    # empty one.
    precondition {
      condition     = !local.postgres_version_downgrade
      error_message = "postgres_version = \"${coalesce(var.postgres_version, "unset")}\" is lower than the PostgreSQL major version this install's server runs (${coalesce(local.postgres_existing_version, "unknown")}). Azure cannot downgrade a server in place, so the provider would REPLACE it: it would destroy the server and every Environment database on it, and create a new, empty server. The module refuses that plan. Remove postgres_version, or set it to the version the server runs, to keep the server as it is. To return to the state before an upgrade, restore the server to a new server from a point in time before the upgrade (Azure point-in-time restore), as docs/data-plane.md describes."
    }

    # A production departure is an explicit input (ADR 0066, amended 2026-09-24): an existing
    # server still on its password is never flipped by a default, and never kept on it silently.
    precondition {
      condition     = !(var.mode == "production" && var.database_auth == null && local.recorded_database_auth == "password")
      error_message = "This install's Postgres server authenticates with the masterly_admin password, and database_auth is unset. In mode = \"production\" this module now defaults to Microsoft Entra ID authentication, but it will not switch a running server on its own: every object in its databases is owned by masterly_admin, and the apps cannot use them as their Entra identity until ownership has moved. Choose explicitly. Set database_auth = \"password\" to keep the password (nothing changes; it is a documented departure from Azure's recommended baseline), or follow \"Moving an existing install to Microsoft Entra authentication\" in the module's docs/data-plane.md and then set database_auth = \"entra\"."
    }

    # Both of these are ASSIGNED BY AZURE at creation and absent from this configuration, so
    # without ignoring them every later plan proposes setting them to null — and Azure refuses:
    #
    #   Error: an existing `high_availability.0.standby_availability_zone` can only be changed
    #   when exchanged with the zone specified in `zone`
    #
    # `zone` was already ignored here. `standby_availability_zone` was not, and it is inside the
    # dynamic high_availability block, which is why it was easy to miss — a ZoneRedundant server
    # gets a standby zone whether or not the configuration mentions one.
    #
    # The consequence was total: the FIRST apply succeeds, and every apply after it fails. The
    # documented production bring-up is two applies, so a customer could not even finish the
    # install, let alone upgrade. Found on the first production rehearsal, 2026-09-01.
    #
    # geo_redundant_backup_enabled is ignored for a different reason: Azure accepts it only when
    # the server is created, so the provider replaces the server to change it, and replacing it
    # destroys the server and every Environment database on it. The production default depends
    # on the region and the mode, so a module upgrade or a changed input could otherwise plan
    # that replacement on an existing install. Ignoring it means the value is used once, at
    # creation, and an existing server keeps what it was created with. To change it on an
    # existing server, restore the server to a new one with the setting you want.
    #
    # administrator_password is deliberately NOT ignored: a replaced random_password has to reach
    # the server, or the apps would roll onto a connection URL whose password Azure never got.
    ignore_changes = [
      zone,
      high_availability[0].standby_availability_zone,
      geo_redundant_backup_enabled,
    ]
  }
}

# The enterprise profile's recovery objectives (ADR 0120 §4: near-zero data loss, an hour of
# downtime) assume the zone-redundant standby, which no profile turns on (2026-11-20 amendment).
# A warning, not a refusal: running without it is the customer's choice, made knowingly.
check "enterprise_production_without_postgres_ha" {
  assert {
    condition     = !(var.mode == "production" && var.capacity_profile == "enterprise" && nonsensitive(local.provision_postgres) && !local.postgres_zone_redundant_ha)
    error_message = "capacity_profile = \"enterprise\" in mode = \"production\" runs the starter Postgres server without zone-redundant HA. The enterprise profile's recovery objectives (near-zero data loss, an hour of downtime) assume it: without it, a zone failure is recovered by a point-in-time restore, with up to 5 minutes of data loss and downtime that grows with the data's size. Set postgres_zone_redundant_ha = true to meet them, or accept a restore's objectives. The 1-hour downtime through a zone failure also needs the apps in zone-redundant environments (environment_zone_redundant), at two replicas or more."
  }
}

# What the server writes to its own error log (ADR 0080, amendment of 2026-09-10). That log
# reaches the install's workspace through the diagnostic setting in diagnostics.tf, and from
# there the diagnostic bundle, so it should say what failed without repeating the values
# involved:
#
#   * log_error_verbosity = TERSE drops the DETAIL:, HINT: and CONTEXT: lines from the log's
#     text. DETAIL: is where a unique or foreign-key violation prints the conflicting key values,
#     and a check or not-null violation the whole failing row. TERSE does not keep those values
#     out of the workspace: Azure sends them there in columns of their own (Detail, DetailLog and
#     Context). What empties those columns is the workspace transformation rule in diagnostics.tf.
#   * log_parameter_max_length_on_error = 0 keeps a failing statement's bound parameter values
#     out of the log.
#   * log_parameter_max_length = 0 does the same for any statement logged for another reason,
#     such as log_min_duration_statement.
#
# log_min_error_statement stays at Postgres's default, so a failing statement's text is still
# logged: it is very often the whole diagnosis, and the apps send their values as bound
# parameters, which the two settings above keep out. A statement that carries a literal value
# in its text still logs it.
#
# All three are dynamic parameters: Azure applies them without restarting the server.
locals {
  postgres_log_parameters = {
    log_error_verbosity               = "TERSE"
    log_parameter_max_length_on_error = "0"
    log_parameter_max_length          = "0"
  }

  # The parameters the module owns when postgres_pgbouncer is on. max_prepared_statements must
  # be above 0 for asyncpg's prepared statements to survive transaction pooling; the value is
  # documented on the variable.
  postgres_pgbouncer_parameters = {
    "pgbouncer.enabled"                 = "true"
    "pgbouncer.pool_mode"               = "TRANSACTION"
    "pgbouncer.max_prepared_statements" = "100"
  }
}

resource "azurerm_postgresql_flexible_server_configuration" "log" {
  # nonsensitive() on the presence test alone: whether external_database_url was supplied is
  # not the secret, and a marked value cannot drive for_each.
  for_each = nonsensitive(local.provision_postgres) ? local.postgres_log_parameters : {}

  name      = each.key
  server_id = azurerm_postgresql_flexible_server.this[0].id
  value     = each.value

  # After the server's Entra administrators: Azure runs one operation at a time on a flexible
  # server, and a parameter write sent while an administrator is being written fails with
  # ServerIsBusy, which stops a first apply halfway. Parameter writes among themselves are already
  # serialized by the provider.
  depends_on = [
    azurerm_postgresql_flexible_server_active_directory_administrator.apps,
    azurerm_postgresql_flexible_server_active_directory_administrator.migrate,
  ]
}

# The operator's own parameters (postgres_server_parameters), in a resource of their own so the
# log parameters above keep their state addresses. The variable refuses the keys of
# local.postgres_log_parameters and any entry on BYO-DB; the gate below is the second line.
resource "azurerm_postgresql_flexible_server_configuration" "operator" {
  for_each = nonsensitive(local.provision_postgres) ? var.postgres_server_parameters : {}

  name      = each.key
  server_id = azurerm_postgresql_flexible_server.this[0].id
  value     = each.value

  # After the server's Entra administrators, as "log" above.
  depends_on = [
    azurerm_postgresql_flexible_server_active_directory_administrator.apps,
    azurerm_postgresql_flexible_server_active_directory_administrator.migrate,
  ]
}

# Azure's built-in PgBouncer in transaction mode (postgres_pgbouncer), in a resource of its own
# so the "log" and "operator" state addresses stay unchanged. The variable refuses a burstable
# SKU, BYO-DB and operator-set pgbouncer.* keys; the gate below is the second line.
resource "azurerm_postgresql_flexible_server_configuration" "pgbouncer" {
  for_each = nonsensitive(local.provision_postgres) && local.postgres_pgbouncer ? local.postgres_pgbouncer_parameters : {}

  name      = each.key
  server_id = azurerm_postgresql_flexible_server.this[0].id
  value     = each.value

  # After the server's Entra administrators, as "log" above.
  depends_on = [
    azurerm_postgresql_flexible_server_active_directory_administrator.apps,
    azurerm_postgresql_flexible_server_active_directory_administrator.migrate,
  ]
}

# The server's only network presence: a private endpoint in the install's VNet. The
# private DNS zone maps the server's FQDN to this endpoint, so the application DSN is
# identical to the public-path one.
resource "azurerm_private_endpoint" "postgres" {
  count = local.provision_postgres ? 1 : 0

  name                = "pe-${var.name_prefix}-postgres"
  resource_group_name = azurerm_resource_group.data.name
  location            = var.location
  subnet_id           = local.private_endpoints_subnet_id

  private_service_connection {
    name                           = "psc-${var.name_prefix}-postgres"
    private_connection_resource_id = azurerm_postgresql_flexible_server.this[0].id
    subresource_names              = ["postgresqlServer"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "postgres"
    private_dns_zone_ids = [local.postgres_dns_zone_id]
  }

  tags = local.tags
}

moved {
  from = random_password.postgres_admin
  to   = random_password.postgres_admin[0]
}

moved {
  from = azurerm_postgresql_flexible_server.this
  to   = azurerm_postgresql_flexible_server.this[0]
}

moved {
  from = azurerm_private_endpoint.postgres
  to   = azurerm_private_endpoint.postgres[0]
}

# --- Async bus: Azure Service Bus (optional; ADR 0029) ---------------------------
# Default off — the install runs the polling binding (the Postgres queue is the bus), so
# nothing here is provisioned or billed. When enabled, a namespace + queue are created and
# the app identity is granted data-plane send + receive (managed identity only; SAS off).

resource "azurerm_servicebus_namespace" "this" {
  count = var.enable_service_bus ? 1 : 0

  name                = "sb-${var.name_prefix}-${random_string.install.result}"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  sku                 = local.servicebus_sku
  local_auth_enabled  = false # managed identity only — no SAS connection strings (ADR 0029)

  # Premium is sized in messaging units and the service refuses a Premium namespace with
  # none, so the module states one unit and one partition (an ordinary, non-partitioned
  # namespace). Basic and Standard take neither and are given 0, the provider's own default
  # for both arguments, so an existing Basic or Standard namespace plans no change here.
  capacity                     = local.servicebus_premium ? 1 : 0
  premium_messaging_partitions = local.servicebus_premium ? 1 : 0

  # Stated rather than left to the provider's default. Every azurerm version this module
  # supports already defaults to 1.2, so this changes nothing on an install today; it keeps
  # the floor a property of the module, visible in review, instead of a provider default.
  minimum_tls_version = "1.2"

  # In production on Premium the namespace has no public network presence: public network
  # access is Disabled and the apps reach it over the private endpoint below, which is what
  # Azure's recommended baseline asks for (Azure Policy cbd11fd3-3002-4907-b6c8-579f0e700e13).
  # Disabling public access does not affect Terraform: the queue and the role assignments are
  # management-plane (ARM) operations, which a namespace's network settings do not govern.
  #
  # On Basic or Standard, and outside production, public network access stays enabled.
  # Private endpoints are a Premium-only feature on Service Bus, and IP rules would leave
  # public access enabled and need a stable source address, which the environment the apps run
  # in (aca-<prefix>) does not have unless egress_firewall routes its traffic through the
  # customer's firewall. The README section "Where this module departs from Azure's recommended
  # baseline" says what that costs in posture.
  public_network_access_enabled = !local.servicebus_private

  tags = local.tags
}

resource "azurerm_servicebus_queue" "jobs" {
  count = var.enable_service_bus ? 1 : 0

  name         = "masterly-jobs"
  namespace_id = azurerm_servicebus_namespace.this[0].id

  # At-least-once delivery with idempotent handlers (ADR 0029): redeliver on failure,
  # dead-letter past the max delivery count rather than dropping work.
  max_delivery_count                   = 10
  dead_lettering_on_message_expiration = true

  # How long a worker holds a received message before Service Bus hands it to another
  # receiver. Five minutes is the most Azure allows; left unset it would be Azure's default of
  # one minute. The worker renews the lock for as long as a drain runs (api images v0.133.12
  # and later), so this is the margin after a failed renewal, not a cap on how long a drain
  # may take: a renewal that fails ends renewal for that message, and the message then
  # redelivers once this duration lapses.
  lock_duration = "PT5M"
}

# One queue per worker pool (ADR 0102 A3), so a pool's worker never takes another pool's signals.
# The application names a pool's queue from one template, MASTERLY_SERVICEBUS_QUEUE_TEMPLATE, with
# exactly the placeholders {pool} and {mode}; a pool's worker receives on its continuous_worker
# queue, and for a pool not named in MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS the run-to-completion
# kinds are sent there too. A pool with run_to_completion set (workers.tf) also has a
# run_to_completion queue, which its event-triggered job alone receives from (ADR 0102 A2). The
# queue names below and the env the apps read (worker_pools_servicebus_env, further down) all come
# from this one local, so they cannot drift. In an HCL string only "${" and "%{" start a template,
# so these braces are literal.
locals {
  servicebus_queue_template = "masterly-jobs-{pool}-{mode}"

  worker_pools_servicebus_queue_names = {
    for pool in keys(local.worker_pools_planned) :
    pool => replace(replace(local.servicebus_queue_template, "{pool}", pool), "{mode}", "continuous_worker")
  }

  worker_pools_run_to_completion_queue_names = {
    for pool in keys(local.worker_pools_run_to_completion) :
    pool => replace(replace(local.servicebus_queue_template, "{pool}", pool), "{mode}", "run_to_completion")
  }
}

# The same delivery settings as the jobs queue above.
resource "azurerm_servicebus_queue" "worker_pool" {
  for_each = var.enable_service_bus ? local.worker_pools_servicebus_queue_names : {}

  name         = each.value
  namespace_id = azurerm_servicebus_namespace.this[0].id

  max_delivery_count                   = 10
  dead_lettering_on_message_expiration = true
  lock_duration                        = "PT5M"
}

# A pool's run_to_completion queue, with the same delivery settings. Only the pool's
# run_to_completion job receives from it (workers.tf); the job renews the message's lock while it
# runs, so PT5M is the margin after a failed renewal here too. Empty unless a pool sets
# run_to_completion, which the plan refuses off the Service Bus binding.
resource "azurerm_servicebus_queue" "worker_pool_run_to_completion" {
  for_each = local.worker_pools_run_to_completion_queue_names

  name         = each.value
  namespace_id = azurerm_servicebus_namespace.this[0].id

  max_delivery_count                   = 10
  dead_lettering_on_message_expiration = true
  lock_duration                        = "PT5M"
}

# The apps' managed identity sends (publish), and receives only where the job loop runs as it
# (ca-api in-process, or ca-workers on the apps identity): the two least-privilege data-plane roles
# rather than Data Owner. It keeps Sender alone in the two shapes where another identity runs the
# loop:
# - ca-workers on its own identity (local.workers_own_identity, workers.tf), which holds the
#   Receiver below (ADR 0120);
# - worker_pools set (local.worker_pools_enabled, workers.tf): ca-api is off the loop
#   (MASTERLY_INPROCESS_WORKER = "false") and each pool receives on its own queue as its own
#   identity (ADR 0102 A3). A namespace-wide Receiver here would let ca-api's identity drain every
#   pool's queue.
# ca-api, ca-workers and the pool apps depend on sb_receiver, so on an install where the loop moves
# to another identity Terraform removes it only after updating them.
resource "azurerm_role_assignment" "sb_sender" {
  count = var.enable_service_bus ? 1 : 0

  scope                = azurerm_servicebus_namespace.this[0].id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = module.apps_identity.principal_id
}

resource "azurerm_role_assignment" "sb_receiver" {
  count = var.enable_service_bus && !local.workers_own_identity && !local.worker_pools_enabled ? 1 : 0

  scope                = azurerm_servicebus_namespace.this[0].id
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = module.apps_identity.principal_id
}

# The same two roles for ca-workers' own identity, when it runs as it.
resource "azurerm_role_assignment" "sb_sender_workers" {
  count = local.workers_own_identity && var.enable_service_bus ? 1 : 0

  scope                = azurerm_servicebus_namespace.this[0].id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = module.workers_identity[0].principal_id
}

resource "azurerm_role_assignment" "sb_receiver_workers" {
  count = local.workers_own_identity && var.enable_service_bus ? 1 : 0

  scope                = azurerm_servicebus_namespace.this[0].id
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = module.workers_identity[0].principal_id
}

# Private DNS + endpoint (production on Premium only): the namespace's public hostname
# resolves to the private endpoint inside the VNet, so MASTERLY_SERVICEBUS_NAMESPACE and the
# hostname the apps connect to are unchanged. Skipped when a central zone is injected
# (servicebus_private_dns_zone_id).
resource "azurerm_private_dns_zone" "servicebus" {
  count = local.create_servicebus_dns ? 1 : 0

  name                = "privatelink.servicebus.windows.net"
  resource_group_name = azurerm_resource_group.aca.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "servicebus" {
  count = local.create_servicebus_dns ? 1 : 0

  name                = "pdzl-${var.name_prefix}-servicebus"
  private_dns_zone_id = azurerm_private_dns_zone.servicebus[0].id
  virtual_network_id  = local.virtual_network_id
  tags                = local.tags
}

resource "azurerm_private_endpoint" "servicebus" {
  count = local.servicebus_private ? 1 : 0

  name                = "pe-${var.name_prefix}-servicebus"
  resource_group_name = azurerm_resource_group.data.name
  location            = var.location
  subnet_id           = local.private_endpoints_subnet_id

  private_service_connection {
    name                           = "psc-${var.name_prefix}-servicebus"
    private_connection_resource_id = azurerm_servicebus_namespace.this[0].id
    subresource_names              = ["namespace"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "servicebus"
    private_dns_zone_ids = [local.servicebus_dns_zone_id]
  }

  tags = local.tags
}

locals {
  # The install-level DSN (ADR 0003): the customer's own database on BYO-DB (ADR 0065),
  # otherwise the provisioned starter server's admin connection: the masterly_admin login and
  # its password, or — on database_auth = "entra" — the apps' identity's Entra role with no
  # password at all, since the api presents a token instead (entra-auth.tf).
  #
  # With postgres_pgbouncer the URL points at the built-in PgBouncer on 6432 (transaction pool);
  # database_direct_url is the same server, role and database on 5432 for what a transaction
  # pooler cannot carry (CREATE DATABASE, migrations).
  # The starter server's URLs are composed in modules/postgres-connection-urls from these.
  database_pooler_port = local.postgres_pgbouncer ? "6432" : "5432"
  database_direct_port = "5432"
  database_auth_mode   = local.database_entra ? "entra" : "password"
  database_role        = local.database_entra ? local.database_entra_role : "masterly_admin"

  database_url = var.external_database_url != null ? var.external_database_url : module.postgres_connection_urls[0].pooler_url

  # Null on BYO-DB, where postgres_pgbouncer is refused and the secret is never named.
  database_direct_url = var.external_database_url != null ? null : module.postgres_connection_urls[0].direct_url
}

module "postgres_connection_urls" {
  source = "./modules/postgres-connection-urls"
  count  = local.provision_postgres ? 1 : 0

  server_fqdn = azurerm_postgresql_flexible_server.this[0].fqdn
  auth_mode   = local.database_auth_mode
  role        = local.database_role
  password    = local.database_entra ? null : random_password.postgres_admin[0].result
  pooler_port = local.database_pooler_port
  direct_port = local.database_direct_port
}

# The migrate job's own URLs (migrate.tf): the same server and ports, with the migrate
# identity's Entra role on "entra" and masterly_admin, as today, on "password".
module "postgres_connection_urls_migrate" {
  source = "./modules/postgres-connection-urls"
  count  = local.migrate_job && local.provision_postgres ? 1 : 0

  server_fqdn = azurerm_postgresql_flexible_server.this[0].fqdn
  auth_mode   = local.database_auth_mode
  role        = local.migrate_database_role
  password    = local.database_entra ? null : random_password.postgres_admin[0].result
  pooler_port = local.database_pooler_port
  direct_port = local.database_direct_port
}

# The backend apps' own URLs with migrations = "job" on the starter server: each app signs in as
# the DML-only role the migrate job creates for it (migrate.tf, ADR 0120 §6). On "entra" the role
# is bound to the app's identity and the URL carries no password; on "password" it carries that
# role's generated password, and reaches the app only inside its own vault secret ("job" requires
# mode = production, which requires the vault). The roles exist only if the api image's migrate
# role creates them, which no release up to v0.135.0 does; docs/data-plane.md's upgrade note gates "job"
# on such a release, and the module cannot check the image.
module "postgres_connection_urls_api" {
  source = "./modules/postgres-connection-urls"
  count  = local.migrate_app_roles ? 1 : 0

  server_fqdn = azurerm_postgresql_flexible_server.this[0].fqdn
  auth_mode   = local.database_auth_mode
  role        = local.migrate_api_role
  password    = local.database_entra ? null : random_password.migrate_api_role[0].result
  pooler_port = local.database_pooler_port
  direct_port = local.database_direct_port
}

module "postgres_connection_urls_workers" {
  source = "./modules/postgres-connection-urls"
  count  = local.workers_own_dsn ? 1 : 0

  server_fqdn = azurerm_postgresql_flexible_server.this[0].fqdn
  auth_mode   = local.database_auth_mode
  role        = local.migrate_workers_role
  password    = local.database_entra ? null : random_password.migrate_workers_role[0].result
  pooler_port = local.database_pooler_port
  direct_port = local.database_direct_port
}

# ca-serve's two URLs, with its roles (migrate.tf, migrate_serve_roles): the read pool signs in as
# masterly_serve and the audit pool as masterly_serve_audit, never the other way round (ADR 0120
# §2). Each carries its own role's password on "password", and reaches ca-serve only inside its own
# vault secret. ca-serve reads only the pooler URL, in ca-api's form; it gets no direct URL.
module "postgres_connection_urls_serve" {
  source = "./modules/postgres-connection-urls"
  count  = local.migrate_serve_roles ? 1 : 0

  server_fqdn = azurerm_postgresql_flexible_server.this[0].fqdn
  auth_mode   = local.database_auth_mode
  role        = local.migrate_serve_role
  password    = local.database_entra ? null : random_password.migrate_serve_role[0].result
  pooler_port = local.database_pooler_port
  direct_port = local.database_direct_port
}

module "postgres_connection_urls_serve_audit" {
  source = "./modules/postgres-connection-urls"
  count  = local.migrate_serve_roles ? 1 : 0

  server_fqdn = azurerm_postgresql_flexible_server.this[0].fqdn
  auth_mode   = local.database_auth_mode
  role        = local.migrate_serve_audit_role
  password    = local.database_entra ? null : random_password.migrate_serve_audit_role[0].result
  pooler_port = local.database_pooler_port
  direct_port = local.database_direct_port
}

locals {
  # Null without the app roles (the workers' also without ca-workers), where the secrets below
  # are never named.
  api_database_url            = one(module.postgres_connection_urls_api[*].pooler_url)
  api_database_direct_url     = one(module.postgres_connection_urls_api[*].direct_url)
  workers_database_url        = one(module.postgres_connection_urls_workers[*].pooler_url)
  workers_database_direct_url = one(module.postgres_connection_urls_workers[*].direct_url)
  serve_database_url          = one(module.postgres_connection_urls_serve[*].pooler_url)
  serve_audit_database_url    = one(module.postgres_connection_urls_serve_audit[*].pooler_url)

  # ca-serve's two DSN secrets, read and audit, with its roles; it carries no other DSN.
  serve_database_secret_names = local.migrate_serve_roles ? ["serve-database-url", "serve-audit-database-url"] : []
  serve_env_secret_refs = local.migrate_serve_roles ? {
    MASTERLY_DATABASE_URL             = "serve-database-url"
    MASTERLY_SERVE_AUDIT_DATABASE_URL = "serve-audit-database-url"
  } : {}

  # The secret each backend app reads its DSN (and, with postgres_pgbouncer, its direct DSN) from:
  # its own with the app roles, the shared install-level one otherwise, as before.
  api_database_secret_name            = local.migrate_app_roles ? "api-database-url" : "database-url"
  api_database_direct_secret_name     = local.migrate_app_roles ? "api-database-direct-url" : "database-direct-url"
  workers_database_secret_name        = local.workers_own_dsn ? "workers-database-url" : "database-url"
  workers_database_direct_secret_name = local.workers_own_dsn ? "workers-database-direct-url" : "database-direct-url"

  # The shared DSN secrets no app's env names with the app roles. They stay in the vault
  # (install_secret_names, keyvault.tf), because the revisions running before an upgrade to
  # migrations = "job" still reference them until their replacements are ready.
  shared_database_secret_names = concat(["database-url"], local.postgres_pgbouncer ? ["database-direct-url"] : [])

  # ca-api keeps their Container App secret definitions too, as vault references no env names
  # (api_vault_secret_refs, keyvault.tf): its revision from before the upgrade still resolves
  # them while the new one waits for the migrate job. ca-workers keeps none: identities belong to
  # the app too, and it now runs only as id-<prefix>-workers (workers.tf), so its old revision
  # cannot sign in as before whatever secrets stay. "job" requires the
  # vault, so these are never value secrets.
  api_retained_secret_names = local.migrate_app_roles && var.enable_key_vault ? local.shared_database_secret_names : []
}

locals {
  # Identity (ADR 0024): the binding plus, on oidc, the backend's token-verification
  # config. The BFF client half lives on the frontend below; the client secret and the
  # break-glass hash travel as Container App secrets, never plain env.
  identity_env = merge(
    { MASTERLY_IDENTITY_BINDING = var.identity_binding },
    var.identity_binding == "oidc" ? {
      MASTERLY_OIDC_ALLOWED_ISSUERS = local.oidc_allowed_issuers
      MASTERLY_OIDC_AUDIENCE        = local.oidc_audience
      MASTERLY_OIDC_JWKS_URI        = local.oidc_jwks_uri
    } : {},
    # The trusted issuer of external tokens (auth.tf), only with trusted_issuer set; its validation
    # has already refused it without the oidc binding.
    local.trusted_issuers_json != null ? { MASTERLY_TRUSTED_ISSUERS = local.trusted_issuers_json } : {},
    local.breakglass_owner_email != null ? { MASTERLY_BREAKGLASS_OWNER_EMAIL = local.breakglass_owner_email } : {},
  )

  # The servicebus binding when enabled (ADR 0029). DefaultAzureCredential resolves the
  # app's user-assigned identity via AZURE_CLIENT_ID.
  servicebus_env = var.enable_service_bus ? {
    MASTERLY_BUS_BINDING          = "servicebus"
    MASTERLY_SERVICEBUS_NAMESPACE = azurerm_servicebus_namespace.this[0].name
    MASTERLY_SERVICEBUS_QUEUE     = azurerm_servicebus_queue.jobs[0].name
    AZURE_CLIENT_ID               = module.apps_identity.client_id
  } : {}

  # With worker pools on the Service Bus binding, every publisher (ca-api and each pool) sends a
  # job's signal to the queue of the pool that runs it, and each pool receives on its own
  # (ADR 0102 A3). The template is the one the pool queues are named from, above.
  # MASTERLY_SERVICEBUS_QUEUE stays: it names masterly-jobs, which the module keeps.
  worker_pools_servicebus_env = var.enable_service_bus && local.worker_pools_enabled ? {
    MASTERLY_SERVICEBUS_QUEUE_PER_POOL = "true"
    MASTERLY_SERVICEBUS_QUEUE_TEMPLATE = local.servicebus_queue_template
  } : {}

  # The pools with a run_to_completion job (ADR 0102 A2), comma-separated and sorted. ca-api then
  # sends those pools' run-to-completion signals to their run_to_completion queues, each pool's
  # continuous worker leaves those jobs queued for its job, and its sweep re-signals that queue. The
  # same value reaches ca-api, every pool and every job (all through api_env), so no publisher and
  # no receiver disagrees on where a kind goes. Unset when no pool sets run_to_completion: an install
  # that does not opt in plans exactly as before.
  worker_pools_run_to_completion_env = length(local.worker_pools_run_to_completion) > 0 ? {
    MASTERLY_WORKER_RUN_TO_COMPLETION_POOLS = join(",", sort(keys(local.worker_pools_run_to_completion)))
  } : {}

  # Install identity + mode (ADR 0039/0066): org/install ids are cross-checked against
  # the license sub claim in production; allowed_regions gates Environment creation in
  # every mode.
  install_env = merge(
    {
      MASTERLY_MODE            = var.mode
      MASTERLY_REGION          = var.masterly_region
      MASTERLY_INSTALL_ID      = var.install_id
      MASTERLY_ALLOWED_REGIONS = join(",", local.allowed_regions)
    },
    # Null when the Organization comes from each request (organization-binding.tf).
    var.org_id != null ? { MASTERLY_ORG_ID = var.org_id } : {},
    var.org_name != null ? { MASTERLY_ORG_NAME = var.org_name } : {},
    var.initial_owner_email != null ? { MASTERLY_INITIAL_OWNER_EMAIL = var.initial_owner_email } : {},
    # The durable control-plane store (Environments/memberships survive restarts).
    var.mode == "production" ? { MASTERLY_CONTROLPLANE_STORE = "postgres" } : {},
    # Demo's in-memory control plane seeds these beside its fixtures at every start. Written
    # only when the list is non-empty: an empty list is the absence of the setting, so an
    # install that does not set it plans exactly as before. demo_environments is refused off
    # mode = "demo", and the migrate job exists only on mode = "production" (migrate.tf), so
    # the job's own env never needs it.
    length(var.demo_environments) > 0 ? {
      MASTERLY_DEMO_ENVIRONMENTS = join(",", var.demo_environments)
    } : {},
  )

  # The egress guard's install-wide posture (SSRF; core/egress in the api image). The guard
  # refuses a customer-configured outbound target that resolves to a private or reserved
  # address on mode=production, which is what a BYO-DB Environment on a private network runs
  # into; the allowlist names the ranges it may connect into instead. Each variable is written
  # only when its input is set: an empty list and a false flag are the ABSENCE of a setting,
  # leaving the application's own mode-gated posture (demo allows, production refuses) exactly
  # as it is, so upgrading to a version that has these inputs changes nothing for an install
  # that does not set them. This is the durable form of the setting — a value put on the app
  # out of band with `az containerapp update` is removed again by the next apply, because the
  # module owns the container's environment and deliberately does not ignore drift in it.
  # The two are never both written: allowed_private_egress_cidrs refuses that at plan.
  private_egress_env = merge(
    length(var.allowed_private_egress_cidrs) > 0 ? {
      MASTERLY_ALLOWED_PRIVATE_EGRESS_CIDRS = join(",", var.allowed_private_egress_cidrs)
    } : {},
    var.allow_private_egress ? { MASTERLY_ALLOW_PRIVATE_EGRESS = "true" } : {}, # deprecated
  )

  # The api's public base URL (ADR 0092): the address something outside the install calls the
  # api on. One setting under one name for all three apps — the frontend shows it in the
  # catalog's Consume card, the api and the workers build an external step's callback URL from
  # it. Written only when the input is set, like the egress allowlist above: unset is the
  # absence of a setting, so an install that does not set it plans exactly as before. Trailing
  # slashes are dropped so that appending "/v1/..." never yields a double slash.
  public_api_url_env = var.public_api_url != null ? {
    MASTERLY_PUBLIC_API_URL = replace(var.public_api_url, "/\\/+$/", "")
  } : {}

  # Trusting a private CA (MAS-446): the allowlist above says WHERE the application may
  # connect; this says whether it TRUSTS what answers there. A CA bundle is file-shaped, not
  # env-shaped, so it rides the secret-backed file mount below (modules/aca-container-app
  # secret_file_mounts — an EmptyDir volume plus an init container, since the provider has no
  # Secret-backed volume type; see that module's main.tf) rather than a value straight in env.
  # It gets the same durability guarantee every other part of the container's template
  # already has here: Terraform owns it, and ignore_changes carves out only the image and
  # workload_profile_name. The single env var lives here because both apps need to know the
  # PATH the file landed at.
  ca_bundle_mount_dir  = "/mnt/secrets/ca-bundle"
  ca_bundle_file_name  = "ca-bundle.pem"
  ca_bundle_mount_path = "${local.ca_bundle_mount_dir}/${local.ca_bundle_file_name}"

  ca_bundle_env = var.ca_bundle_pem != null ? {
    SSL_CERT_FILE = local.ca_bundle_mount_path
  } : {}

  # One mount, named after the app secret that holds the bundle's content — reused verbatim on
  # ca-workers so the mount is identical on both apps that read SSL_CERT_FILE.
  #
  # prepend_image_ca_bundle = true: the file this produces is ADDITIVE, not a replacement.
  # ca_bundle_pem is meant to carry only the customer's own internal CA(s) -- typically a
  # kilobyte or two -- not a copy of the public roots the image already trusts. Without this,
  # SSL_CERT_FILE would point at a file containing ONLY var.ca_bundle_pem's content, and every
  # other outbound TLS call the install makes (telemetry, licence refresh, ACS email) would
  # start failing certificate verification the moment the apply landed, because those targets
  # present publicly-trusted certificates the customer's bundle knows nothing about. It also
  # keeps ca_bundle_pem itself small enough to live in a Key Vault secret (Azure's documented
  # 25 KB maximum) on a production install, where enable_key_vault is required -- the image's
  # own bundle is a couple hundred KB on its own and never needs to travel through Key Vault to
  # get here, since the init container reads it straight off its own filesystem.
  ca_bundle_secret_file_mounts = var.ca_bundle_pem != null ? {
    "ca-bundle" = {
      mount_path              = local.ca_bundle_mount_dir
      file_name               = local.ca_bundle_file_name
      secret_name             = "ca-bundle-pem"
      prepend_image_ca_bundle = true
    }
  } : {}

  api_env = merge(
    local.install_env,
    local.identity_env,
    local.workload_trust_env, # the L1 token's trust (builtin-auth.tf), empty unless ca-api's gate is on
    # The recovery window's expiry (builtin-auth.tf), empty unless ca-api's gate is on and the
    # window open; ca-api's alone, filtered out of workers_env and worker_pools_env below.
    local.builtin_auth_recovery_env,
    local.private_egress_env, # the egress guard's allowlist (and deprecated override), empty unless set
    local.public_api_url_env, # the api's public base URL, empty unless set
    local.ca_bundle_env,      # SSL_CERT_FILE, pointed at the mounted bundle, empty unless set
    # The origin the BFF calls ca-api on, which every session's DPoP proof must name. From the first
    # api release after v0.137.0 sessions are DPoP-bound, and on mode = "demo" or "production" an
    # api without this refuses every session's proof with 401, so nobody can sign in through the
    # frontend (service-account callers send no proof). Shared with local.frontend_env's
    # MASTERLY_API_BASE_URL so the two cannot disagree; ca-workers reads it too and ignores it.
    { MASTERLY_DPOP_INTERNAL_ORIGIN = local.api_internal_origin },
    local.servicebus_env,
    local.worker_pools_servicebus_env,        # per-pool queues (ADR 0102 A3), empty unless pools run on Service Bus
    local.worker_pools_run_to_completion_env, # pools with a run_to_completion job (ADR 0102 A2), empty unless set
    local.acs_email_env,                      # ACS endpoint + sender auto-wired when email is enabled (ADR 0040)
    local.keyvault_env,                       # durable secret store when the Key Vault is enabled (ADR 0066)
    local.redis_env,                          # redis session registry when Redis is enabled (ADR 0066)
    local.entra_auth_env,                     # Entra token authentication to Postgres / Redis, empty unless "entra"
    local.workers_inprocess_env,              # the api hands the loop to ca-workers when enabled (ADR 0066)
    local.install_credential_env,             # the install credential, shared by refresh and telemetry
    local.telemetry_env,                      # usage reporting to the control plane, off unless configured
    local.license_refresh_env,                # daily licence refresh from the control plane (ADR 0074), off unless configured
    # The license verification key (ADR 0013) is public material — plain env.
    var.license_public_jwk != null ? { MASTERLY_LICENSE_PUBLIC_JWK = var.license_public_jwk } : {},
    # The backup horizon an erasure's completion record states (ADR 0081): how long a
    # deleted record can still exist in the starter server's backups. Set only when this
    # module provisions the database, because only then does it know the retention. On
    # BYO-DB it stays unset and the record says your own backup policy governs.
    local.provision_postgres ? {
      MASTERLY_ERASURE_BACKUP_RETENTION_DAYS = tostring(var.postgres_backup_retention_days)
    } : {},
    # Transaction pooling (MAS-1615): the backend needs to be told, or it fails through the pooler.
    local.postgres_pgbouncer ? { MASTERLY_DATABASE_POOLER = "transaction" } : {},
    # With migrations = "job", migrations run in the migrate job (migrate.tf, ADR 0120) and the
    # api and the workers only check the schema stamps. Unset otherwise: the image's own default,
    # migrating at start, as before.
    local.migrate_job ? { MASTERLY_MIGRATIONS = "job" } : {},
    # The deployment switches this install has deployed, in the order given; unset when empty.
    length(var.deployed_switches) > 0 ? { MASTERLY_DEPLOYED_SWITCHES = join(",", var.deployed_switches) } : {},
  )

  # ca-api's env: the contract above and, with migrations = "start" and database_auth = "entra"
  # (local.workers_role_at_start, workers.tf), the role it creates for ca-workers at start: its
  # name, and id-<prefix>-workers' object id, the Entra principal it is created for. ca-api migrates
  # at start there, so it gets no MASTERLY_MIGRATIONS. Never in api_env, which ca-workers reads:
  # the backend refuses these two under MASTERLY_MIGRATIONS = "job", which ca-workers runs with.
  api_workers_role_env = local.workers_role_at_start ? {
    MASTERLY_API_WORKERS_ROLE           = local.migrate_workers_role
    MASTERLY_API_WORKERS_ROLE_OBJECT_ID = module.workers_identity[0].principal_id
  } : {}

  # ca-workers reads the api's env contract (workers.tf). Where it runs as its own identity
  # (local.workers_own_identity, workers.tf), its AZURE_CLIENT_ID, which the Key Vault, Service Bus
  # and Entra settings above set to the apps identity's, is that identity's instead. Merged last,
  # so it is the only value. Where ca-api creates its role at start (local.workers_role_at_start),
  # ca-workers signs in as that DML-only role and leaves the migrations to ca-api, so it runs with
  # MASTERLY_MIGRATIONS = "job": it only checks the schema stamps.
  # The recovery window's expiry is ca-api's alone (builtin-auth.tf):
  # ca-workers serves no request, so it never carries it. The filter reads names only.
  workers_env = merge(
    {
      for name, value in local.api_env : name => value
      if !contains(local.builtin_auth_recovery_env_names, name)
    },
    local.workers_own_client_id ? { AZURE_CLIENT_ID = module.workers_identity[0].client_id } : {},
    local.workers_role_at_start ? { MASTERLY_MIGRATIONS = "job" } : {},
  )

  # Each worker pool (workers.tf) reads the same contract, with its own identity's client id as
  # AZURE_CLIENT_ID. Unconditional: the pools need the vault, whose settings name a client id.
  # Only core carries the install credential and the two control-plane URLs (ADR 0120 §6):
  # licence refresh and the fleet snapshot run there, and no other pool authenticates as the
  # install. No pool carries the recovery window's expiry, as ca-workers does not. The filter
  # reads names only, so the map stays unmarked.
  worker_pools_env = {
    for pool in keys(local.worker_pools_planned) : pool => merge(
      {
        for name, value in local.api_env : name => value
        if !contains(local.builtin_auth_recovery_env_names, name) &&
        (pool == "core" || !contains(local.install_credential_env_names, name))
      },
      { AZURE_CLIENT_ID = module.worker_pool_identity[pool].client_id },
      # The pool root's health port (ADR 0102 A6), the port module.worker_pool probes. Pools only:
      # ca-api, ca-serve and ca-workers do not open it.
      { MASTERLY_WORKER_HEALTH_PORT = "8001" },
    )
  }

  # --- The install's secret material -----------------------------------------------
  #
  # Named first, valued second, and deliberately in that order: everything downstream —
  # which app carries which secret, what gets written to the vault, what the plan shows —
  # is driven by the NAME lists, which are plain strings. Deriving those lists from the
  # value maps instead would make `for_each` and every precondition operate on a
  # sensitive collection, which Terraform refuses outright.
  #
  # One catalogue of values, indexed only by a name that one of the lists below admits.
  # Entries whose input is unset are simply never named (indexing an absent name is a
  # plan-time error, which is the guard).
  secret_values = {
    "database-url"            = local.database_url
    "database-direct-url"     = local.database_direct_url
    "session-secret"          = random_password.session_secret.result
    "session-secret-previous" = var.session_secret_previous
    "bff-shared-secret"       = random_password.bff_shared_secret.result
    "bff-dpop-key-a"          = one(tls_private_key.bff_dpop_key_a[*].private_key_pem_pkcs8)
    "bff-dpop-key-b"          = one(tls_private_key.bff_dpop_key_b[*].private_key_pem_pkcs8)
    "registry-password"       = local.registry_password
    "redis-url"               = local.redis_url # embeds the access key on redis_auth = "key" (ADR 0066)
    "license-token"           = var.license_token
    "breakglass-secret-hash"  = var.breakglass_secret_hash
    "telemetry-client-secret" = var.telemetry_client_secret
    "oidc-client-secret"      = var.oidc_client_secret
    # Built-in auth's client secret (builtin-auth.tf), under the name Azure gives it.
    "microsoft-provider-authentication-secret" = var.builtin_auth_client_secret
    # Not confidential (see ca_bundle_pem's description) — it travels through the SAME
    # Container App secret plumbing as everything else here only because that plumbing is
    # also how a value reaches the file mount below (secret_file_mounts, MAS-446), not
    # because it needs hiding.
    "ca-bundle-pem" = var.ca_bundle_pem

    # The migrate job's own DSNs (migrate.tf), named only in migrate_secret_names: never in the
    # backend_*, api_* or frontend_* lists, so no Container App carries them.
    "migrate-database-url"        = local.migrate_database_url
    "migrate-database-direct-url" = local.migrate_database_direct_url

    # Each backend app's own DSNs with the app roles: the api's named only in api_secret_names,
    # the workers' only in backend_secret_names, so neither app carries the other's.
    "api-database-url"            = local.api_database_url
    "api-database-direct-url"     = local.api_database_direct_url
    "workers-database-url"        = local.workers_database_url
    "workers-database-direct-url" = local.workers_database_direct_url

    # ca-serve's read and audit DSNs (serve_database_secret_names), named only in its own refs
    # (serve_vault_secret_refs, keyvault.tf): no other app carries them.
    "serve-database-url"       = local.serve_database_url
    "serve-audit-database-url" = local.serve_audit_database_url
  }

  # Credential-based image pull (ADR 0067): in the token mode the SP secret rides on every app
  # that pulls; the identity modes carry none.
  registry_secret_names = local.registry_token_mode ? ["registry-password"] : []

  # The secrets ca-workers carries, which builds the same services from the same settings as
  # ca-api (workers.tf): its DSNs, then the set both backend processes share
  # (backend_shared_secret_names).
  backend_secret_names = concat(
    [local.workers_database_secret_name, "session-secret"],
    # The direct (non-pooled) DSN, named only with the pooler: local.postgres_pgbouncer is a plain bool.
    local.postgres_pgbouncer ? [local.workers_database_direct_secret_name] : [],
    local.backend_shared_secret_names,
  )

  # nonsensitive() on the PRESENCE tests, not on any value: `var.license_token != null` is a
  # bool derived from a sensitive variable, so Terraform marks it, and a marked list cannot
  # drive for_each (the vault writes) or a precondition. Whether a licence was supplied is not
  # the secret — the same narrow unmarking, for the same reason, as redis_url_wired.
  backend_shared_secret_names = concat(
    # Only while a rotation is in flight; unset is the steady state (see the variable).
    nonsensitive(var.session_secret_previous != null) ? ["session-secret-previous"] : [],
    local.registry_secret_names,
    local.redis_secret_names,
    nonsensitive(var.license_token != null) ? ["license-token"] : [],
    nonsensitive(var.breakglass_secret_hash != null) ? ["breakglass-secret-hash"] : [],
    local.install_credential_configured ? ["telemetry-client-secret"] : [],
    var.ca_bundle_pem != null ? ["ca-bundle-pem"] : [],
  )

  # Each worker pool's secrets: ca-workers' set, without the install credential's secret outside
  # core (ADR 0120 §6, as worker_pools_env). The vault still writes it, for ca-api and core.
  worker_pools_secret_names = {
    for pool in keys(local.worker_pools_planned) : pool => [
      for name in local.backend_secret_names : name
      if pool == "core" || name != local.install_credential_secret_name
    ]
  }

  # The api carries its own DSNs (the same as ca-workers' without the app roles) and the shared
  # set, and adds the BFF shared secret, which belongs to the api and the frontend alone
  # (random_password.bff_shared_secret). ca-workers serves no request, so it does not get it.
  api_secret_names = concat(
    [local.api_database_secret_name, "session-secret"],
    local.postgres_pgbouncer ? [local.api_database_direct_secret_name] : [],
    local.backend_shared_secret_names,
    ["bff-shared-secret"],
    local.builtin_auth_secret_names,
  )

  # The BFF shared secret on every install. On oidc the frontend is also the confidential BFF
  # client: its client secret is used only server-side at token exchange. The BFF's DPoP key
  # slots (auth.tf) belong to the frontend alone.
  frontend_secret_names = concat(
    ["bff-shared-secret"],
    local.registry_secret_names,
    var.identity_binding == "oidc" ? ["oidc-client-secret"] : [],
    local.builtin_auth_secret_names,
    local.bff_dpop_key_secret_names,
  )

  backend_secrets  = { for name in local.backend_secret_names : name => local.secret_values[name] }
  api_secrets      = { for name in local.api_secret_names : name => local.secret_values[name] }
  frontend_secrets = { for name in local.frontend_secret_names : name => local.secret_values[name] }

  # The env ca-workers reads from its secrets: its own DSNs and the shared set. The api's names
  # its own DSNs and adds the BFF shared secret below.
  backend_env_secret_refs = merge(
    { MASTERLY_DATABASE_URL = local.workers_database_secret_name },
    local.postgres_pgbouncer ? { MASTERLY_DATABASE_DIRECT_URL = local.workers_database_direct_secret_name } : {},
    local.backend_shared_env_secret_refs,
  )

  # Each worker pool's env from its secrets: ca-workers' map, without the install credential's
  # secret outside core (ADR 0120 §6, as worker_pools_secret_names).
  worker_pools_env_secret_refs = {
    for pool in keys(local.worker_pools_planned) : pool => {
      for name, secret in local.backend_env_secret_refs : name => secret
      if pool == "core" || secret != local.install_credential_secret_name
    }
  }

  backend_shared_env_secret_refs = merge(
    { MASTERLY_SESSION_SECRET = "session-secret" },
    # nonsensitive() on the PRESENCE test alone, as above: whether a rotation is in flight is
    # not the secret, and it is what decides whether the api is told to accept a second key.
    nonsensitive(var.session_secret_previous != null) ? {
      MASTERLY_SESSION_SECRET_PREVIOUS = "session-secret-previous"
    } : {},
    local.redis_secret_refs,
    var.license_token != null ? { MASTERLY_LICENSE_TOKEN = "license-token" } : {},
    var.breakglass_secret_hash != null ? { MASTERLY_BREAKGLASS_SECRET_HASH = "breakglass-secret-hash" } : {},
    local.install_credential_configured ? { MASTERLY_TELEMETRY_CLIENT_SECRET = "telemetry-client-secret" } : {},
  )

  api_env_secret_refs = merge(
    { MASTERLY_DATABASE_URL = local.api_database_secret_name },
    local.postgres_pgbouncer ? { MASTERLY_DATABASE_DIRECT_URL = local.api_database_direct_secret_name } : {},
    local.backend_shared_env_secret_refs,
    { MASTERLY_BFF_SHARED_SECRET = "bff-shared-secret" },
  )

  # The same name on the frontend, from the same generated value: the two apps agree on it
  # because one apply sets both.
  frontend_env_secret_refs = merge(
    { MASTERLY_BFF_SHARED_SECRET = "bff-shared-secret" },
    var.identity_binding == "oidc" ? { MASTERLY_OIDC_CLIENT_SECRET = "oidc-client-secret" } : {},
    local.bff_dpop_key_env_secret_refs,
  )

  # The install credential (telemetry_client_id / _secret) is the install service account
  # that authenticates BOTH licence refresh and fleet telemetry, so it reaches the apps
  # whenever it is set — the preconditions refuse it set without a feature that uses it.
  install_credential_configured = var.telemetry_client_id != null

  # What the install credential puts in an app: the client id, the two control-plane URLs it
  # authenticates to, and its secret. Only core among the worker pools carries them (ADR 0120 §6).
  install_credential_env_names = [
    "MASTERLY_TELEMETRY_CLIENT_ID",
    "MASTERLY_TELEMETRY_URL",
    "MASTERLY_LICENSE_ISSUER_URL",
  ]
  install_credential_secret_name = "telemetry-client-secret"

  install_credential_env = local.install_credential_configured ? {
    MASTERLY_TELEMETRY_CLIENT_ID = var.telemetry_client_id
  } : {}

  # Fleet telemetry: the application gates reporting (the usage ledger and the install
  # snapshot) on the URL AND the client id, so the URL is the switch. Without it the
  # credential can be present for licence refresh and nothing is reported.
  telemetry_configured = var.telemetry_url != null && local.install_credential_configured

  telemetry_env = local.telemetry_configured ? {
    MASTERLY_TELEMETRY_URL = var.telemetry_url
  } : {}

  # Licence refresh (ADR 0074): the URL is the only refresh-specific input — the credential is
  # the install service account above, which the precondition requires alongside it. The
  # application additionally requires a verifiable licence (license_token + license_public_jwk)
  # before it switches refresh on. telemetry_url plays no part in it.
  license_refresh_configured = var.license_issuer_url != null && local.install_credential_configured

  license_refresh_env = local.license_refresh_configured ? {
    MASTERLY_LICENSE_ISSUER_URL = var.license_issuer_url
  } : {}
}

# --- Per-app CPU and memory (app_resources) -----------------------------------------
#
# Either attribute alone determines the other, because Container Apps accepts only the ratio
# 1 vCPU : 2 GiB (the variable's validations refuse any other pair). An app that is not
# listed gets 0.5 vCPU / 1Gi, the size every app ran at before the input existed, so an
# install that does not set it plans no change to any app's size.
locals {
  app_resources = {
    for app in ["api", "frontend", "workers"] : app => {
      cpu = coalesce(
        try(var.app_resources[app].cpu, null),
        try(tonumber(trimsuffix(var.app_resources[app].memory, "Gi")) / 2, null),
        0.5,
      )
      memory = coalesce(
        try(var.app_resources[app].memory, null),
        try("${var.app_resources[app].cpu * 2}Gi", null),
        "1Gi",
      )
    }
  }
}

# Whether an allowlist admits every IPv4 address. The guards that require an allowlist
# (identity_binding = "dev", builtin_auth_recovery_until, a published api and ca-edge) refuse an
# empty list, which Azure reads as unrestricted, and they refuse a list that admits everyone for
# the same reason: 0.0.0.0/0, or ranges that add up to the whole address space, such as
# 0.0.0.0/1 with 128.0.0.0/1. Each IPv4 entry is reduced to its network (a bare address is a /32)
# and dropped when another entry contains it, so what remains does not overlap and the sizes add
# up exactly: duplicates and nested ranges never count twice. Both inputs accept IPv4 entries
# only (their validations), so every entry is counted; the filter below only keeps an invalid
# entry from adding a second error to the one its validation reports.
locals {
  allowlists = {
    ingress = var.ingress_allowed_cidrs
    edge    = local.edge_allowed_cidrs
  }

  allowlist_networks = {
    for list, cidrs in local.allowlists : list => distinct([
      for c in cidrs : cidrsubnet(strcontains(c, "/") ? c : "${c}/32", 0, 0)
      if can(cidrnetmask(strcontains(c, "/") ? c : "${c}/32"))
    ])
  }

  allowlist_admits_everyone = {
    for list, networks in local.allowlist_networks : list => sum(concat([0], [
      for a in networks : pow(2, 32 - tonumber(split("/", a)[1])) if !anytrue([
        for b in networks : b != a
        && tonumber(split("/", b)[1]) <= tonumber(split("/", a)[1])
        && cidrsubnet("${cidrhost(a, 0)}/${split("/", b)[1]}", 0, 0) == b
      ])
    ])) >= pow(2, 32)
  }
}

# --- The api (internal ingress: only the frontend's BFF reaches it) ---------------

module "api" {
  source = "./modules/aca-container-app"

  name                = "ca-api"
  resource_group_name = azurerm_resource_group.aca.name
  environment_id      = local.api_environment_id
  image               = local.api_image

  acr_login_server           = local.registry_server
  user_assigned_identity_ids = [module.apps_identity.id]

  registry_username             = local.registry_username
  registry_password_secret_name = local.registry_password_secret_name
  registry_identity_id          = local.registry_identity_id

  # Internal in the runtime environment: the frontend's BFF and ca-edge call the api there.
  # Clients outside it use edge_url; api_ingress_external cannot publish ca-api beside edge.
  #
  # In the app environment (api_environment = "app") it is always external: the environment is
  # internal, so external means the VNet only, and it is what lets ca-frontend and ca-edge in
  # the front environment reach it. api_ingress_external = true is refused there.
  ingress_external    = local.api_in_app_environment ? true : local.api_published
  ingress_target_port = 8001

  # Plain HTTP is allowed only while the api is unreachable from outside the environment.
  #
  # `allowInsecure` is one app-wide flag — Azure has no way to say "HTTPS-only for callers
  # outside, plain HTTP for the hop inside" — so it has to follow the wider of the two
  # surfaces. Left true on a published api it would leave port 80 answering, without a
  # redirect, for allowlisted callers holding a BEARER TOKEN: an allowlist bounds who can
  # reach it, not what a network in between can read, and the token is the whole credential.
  #
  # False means Azure's edge proxy redirects http:// to https:// (301) instead of serving it.
  # Ingress settings apply to every revision at once and generate no new revision, so this
  # costs no roll on an existing install.
  #
  # The in-environment hop is not left plaintext in exchange: module.aca_env encrypts it at
  # the environment level (mutual_tls_enabled), which is why MASTERLY_API_BASE_URL below
  # stays http://ca-api rather than moving to https:// — an app-name call cannot present a
  # hostname the environment's certificate matches, so https://ca-api would fail
  # verification. Azure encrypts that hop underneath the http:// scheme instead.
  #
  # In the app environment the callers are in another environment and call https://, so plain
  # HTTP is never served there.
  ingress_allow_insecure = local.api_in_app_environment ? false : !local.api_published

  # The SAME allowlist the frontend gets. Until api_ingress_external existed this list was
  # frontend-only, which was fine while the api was unreachable — exposing it without also
  # narrowing it would have shipped a wide-open /v1 as the price of SDK access, which is a
  # worse problem than the one being solved. Empty stays UNRESTRICTED (Azure's semantics),
  # so a plan-time guard below refuses external api ingress with an empty list.
  ingress_allowed_ip_security_restrictions = local.api_published ? [
    for index, cidr in var.ingress_allowed_cidrs : {
      name             = "allow-${index}"
      ip_address_range = cidr
      action           = "Allow"
    }
  ] : []

  # Defaults to a single replica: with the in-memory session registry a second replica
  # would drop sessions mid-flight. api_max_replicas > 1 requires enable_redis
  # (validation on the variable). min 0 = scale-to-zero cost posture (validations on
  # the variable spell out what an idle stop drops).
  min_replicas = local.api_min_replicas
  max_replicas = var.api_max_replicas

  cpu    = local.app_resources.api.cpu
  memory = local.app_resources.api.memory

  # app_settings (app-settings.tf) last, beside the module's own names, which it may not repeat.
  env                = merge(local.api_env, local.api_workers_role_env, local.app_settings_env.api)
  secrets            = local.api_value_secrets
  secret_refs        = merge(local.api_vault_secret_refs, { for name, id in local.app_settings_secret_refs.api : name => { kv_secret_id = id, identity_id = module.apps_identity.id } })
  env_secret_refs    = merge(local.api_env_secret_refs, local.app_settings_env_secret_refs.api)
  secret_file_mounts = local.ca_bundle_secret_file_mounts

  liveness_probe_path  = "/healthz"
  readiness_probe_path = "/readyz"

  # These five reverse an earlier decision, and the reversal was paid for in production.
  #
  # The api used to keep Azure's probe defaults deliberately: setting tolerances re-renders its
  # container template, which rolls the api once on every live install's next apply. That cost
  # is real. It is also bounded, visible in the plan, and one-time.
  #
  # The cost of the other side was not bounded. A DECLARED probe defaults to a 1s timeout and 3
  # failures — far tighter than the 5s/48 that apply when no probe is declared — and /readyz
  # opens Postgres, Redis, and Key Vault behind private endpoints. On 2026-08-31 the v0.133.0
  # roll produced ca-api--0000135 ActivationFailed, holding 100% of traffic with zero replicas
  # while the previous revision logged "Probe of Readiness failed with timeout in 1 seconds"
  # 71 times running. The demo api was down. Nothing about that was specific to the demo:
  # mode=production requires api_max_replicas >= 2, so every replica start runs the same race
  # against a cold database, and a customer's first apply is its worst case.
  #
  # The frontend block below already states the principle this violates — "declaring an HTTP
  # readiness probe is not the safe half of a trade". The api declares one. It needed the same
  # treatment, and the template-churn argument was the wrong thing to optimise.
  #
  # Budget: 5 + 48 x 10 = 485s of CONTINUOUS failure before the replica is pulled, matching the
  # frontend so a cold api cannot outlive the gate waiting on it. revision_mode is Single and
  # ACA shifts traffic only after readiness succeeds, so a genuinely broken revision still never
  # serves — the threshold governs restart timing, not correctness.
  readiness_probe_initial_delay           = 5
  readiness_probe_interval_seconds        = 10
  readiness_probe_timeout                 = 8
  readiness_probe_failure_count_threshold = 48
  readiness_probe_success_count_threshold = 1

  # Liveness asks only "is the process alive", and a failure restarts it, so its budget is
  # generous: a slow moment must never restart a healthy process. The api does not listen until
  # its startup (including control-plane migrations) completes, so this budget also covers a
  # slow start. 5 + 24 x 20 = 485s, the same as readiness, so neither probe is the tighter one.
  liveness_probe_initial_delay           = 5
  liveness_probe_interval_seconds        = 20
  liveness_probe_timeout                 = 10
  liveness_probe_failure_count_threshold = 24

  tags = local.tags

  # The api connects at boot (readyz): the private endpoints + DNS must exist first, and the
  # Service Bus role grants must land before the in-process worker opens a receiver.
  depends_on = [
    # app_settings' Key Vault references resolve as this app's identity: its grants first.
    azurerm_role_assignment.app_settings_secret_reader,
    # The :6432 URL must not reach a revision before PgBouncer listens and the NSG admits it.
    azurerm_postgresql_flexible_server_configuration.pgbouncer,
    azurerm_network_security_group.private_endpoints,
    azurerm_private_endpoint.postgres,
    azurerm_private_dns_zone_virtual_network_link.postgres,
    azurerm_private_endpoint.redis,
    azurerm_private_dns_zone_virtual_network_link.redis,
    azurerm_private_endpoint.key_vault,
    azurerm_private_dns_zone_virtual_network_link.key_vault,
    azurerm_private_endpoint.key_vault_audit,
    azurerm_private_endpoint.key_vault_delivery,
    azurerm_private_endpoint.key_vault_erasure,
    # With registry_private_endpoint, the first image pull already takes the private path.
    azurerm_private_endpoint.registry,
    azurerm_private_dns_zone_virtual_network_link.registry,
    # The app secrets grant exists before this app's update; on an upgrade it replaces the
    # Secrets Officer grant at the same address (keyvault.tf).
    azurerm_role_assignment.kv_app_secrets,
    # Key read for the signing keys' public half. On an upgrade it replaces the Crypto Officer grant
    # at the same address (keyvault.tf), so this app is updated only after the new grant exists.
    azurerm_role_assignment.kv_signing_key_reader,
    # Its read of the audit checkpoint key and head (keyvault.tf, the audit vault), and the signing
    # keys grant there, which ca-workers needed while it ran as the apps identity with the vault and
    # which has no instance now (keyvault.tf).
    azurerm_role_assignment.audit_kv_signing_key_reader,
    azurerm_role_assignment.audit_kv_head_reader,
    azurerm_role_assignment.audit_kv_signing_keys,
    # Its write grant on the delivery vault, and the read grant there where delivery jobs run as
    # the apps identity (keyvault.tf).
    azurerm_role_assignment.delivery_kv_writer,
    azurerm_role_assignment.delivery_kv_reader,
    # Its reads on the erasure vault: a signing key's public half, and the suppression key and mark
    # (keyvault.tf).
    azurerm_role_assignment.erasure_kv_signing_key_reader,
    azurerm_role_assignment.erasure_kv_secret_reader,
    azurerm_role_assignment.sb_sender,
    azurerm_role_assignment.sb_receiver,
    # With worker pools on Service Bus the api sends to the pools' queues, which its env names by
    # template rather than by reference: they exist before a revision publishes to them.
    azurerm_servicebus_queue.worker_pool,
    # On "entra" the api authenticates as its identity at boot, so the database role and the
    # Redis access policy must exist before a revision starts. On an install where ca-workers
    # moves to its own identity, or worker pools take the job loop over, the same edges make
    # Terraform destroy sb_receiver only after this app's update, and on one moving to
    # migrations = "job" the apps administrator too: keep them.
    azurerm_postgresql_flexible_server_active_directory_administrator.apps,
    azurerm_managed_redis_access_policy_assignment.apps,
    azurerm_redis_cache_access_policy_assignment.apps,
    azurerm_private_endpoint.servicebus,
    azurerm_private_dns_zone_virtual_network_link.servicebus,
    # MASTERLY_MIGRATIONS = job: the migrate job's execution has started before a revision
    # does (migrate.tf).
    azapi_resource_action.migrate_start,
    # With egress_firewall, the first pull and the first outbound call take the firewall's
    # route, not Azure's default path (network.tf). Without egress_firewall the association has
    # no instance, so nothing changes.
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    time_sleep.environment_move["api"],
  ]
}

# --- ca-serve (internal ingress, never public; ADR 0120 §6) --------------------------
#
# The serving role, as its own identity (id-<prefix>-serve, identity.tf) and with mode = "production"
# only, once a serve image is known (serve_image, or the release's images.serve). With migrations =
# "job" on the starter server it reads the primary as masterly_serve and writes its own audit and DBU
# rows as masterly_serve_audit (migrate.tf, migrate_serve_roles), each through its own DSN secret;
# on "entra" it signs the audit pool in as id-<prefix>-serve-audit, attached beside its own
# identity. It carries no Redis, queue, export, signing-key or ACS settings yet (MAS-5678).
# ca-edge's serve routes (edge.tf) and ca-frontend's browse and export calls (local.frontend_env
# below) go to it only once its gate is recorded (local.serve_gate_recorded); until then nothing
# routes to it.

module "serve" {
  source = "./modules/aca-container-app"
  count  = local.serve_app ? 1 : 0

  name                = "ca-serve"
  resource_group_name = azurerm_resource_group.aca.name
  environment_id      = local.api_environment_id
  image               = local.serve_image

  acr_login_server = local.registry_server
  # Its own identity first, so it stays the one ca-serve pulls as; the audit identity, on "entra"
  # with its roles, only signs the audit pool in (MASTERLY_SERVE_AUDIT_CLIENT_ID).
  user_assigned_identity_ids = concat([module.serve_identity[0].id], module.serve_audit_identity[*].id)

  registry_username             = local.registry_username
  registry_password_secret_name = local.registry_password_secret_name
  registry_identity_id          = local.registry_identity_id

  # ca-api's arrangement without its public opt-out: ca-serve is reached from the entry environment
  # only (ADR 0120 §6), so api_ingress_external never reaches it and there is no allowlist. In ca-api's
  # environment it is internal; in the app environment external means the VNet only, as for ca-api.
  ingress_external    = local.api_in_app_environment
  ingress_target_port = 8001

  # Plain HTTP only while ca-serve is unreachable from outside its environment, for ca-api's reason
  # (module "api" above): allowInsecure is one app-wide flag, the in-environment hop is encrypted by
  # the environment (mutual_tls_enabled), and callers in another environment call https://.
  ingress_allow_insecure = !local.api_in_app_environment

  min_replicas = local.api_min_replicas
  max_replicas = var.api_max_replicas

  # The size every app not listed in app_resources gets.
  cpu    = 0.5
  memory = "1Gi"

  env             = local.serve_env
  secrets         = {}
  secret_refs     = local.serve_vault_secret_refs
  env_secret_refs = local.serve_env_secret_refs

  # ca-api's paths and tolerances until serving-api publishes its own (MAS-3191).
  liveness_probe_path  = "/healthz"
  readiness_probe_path = "/readyz"

  readiness_probe_initial_delay           = 5
  readiness_probe_interval_seconds        = 10
  readiness_probe_timeout                 = 8
  readiness_probe_failure_count_threshold = 48
  readiness_probe_success_count_threshold = 1

  liveness_probe_initial_delay           = 5
  liveness_probe_interval_seconds        = 20
  liveness_probe_timeout                 = 10
  liveness_probe_failure_count_threshold = 24

  tags = local.tags

  depends_on = [
    # With registry_private_endpoint, the first image pull already takes the private path.
    azurerm_private_endpoint.registry,
    azurerm_private_dns_zone_virtual_network_link.registry,
    # With egress_firewall, the first pull takes the firewall's route (network.tf).
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    # Its pull: AcrPull in an identity mode, or in the token mode its read of registry-password
    # through the vault's private path.
    azurerm_role_assignment.acr_pull_serve,
    azurerm_private_endpoint.key_vault,
    azurerm_private_dns_zone_virtual_network_link.key_vault,
    azurerm_role_assignment.kv_secrets_user_serve,
    # Its reads of its two DSN secrets, and, with its roles, the migrate job's execution has
    # started (migrate.tf), as for ca-api: the job creates the roles its DSNs name. That holds at
    # install only. Adding a serve image to an install already on "job", with the api image
    # unchanged, updates the job's env in place and starts no execution (migrate_start's
    # replace_triggered_by), so ca-serve's first revision names roles that exist only after the
    # job's next scheduled run (migrate_job_schedule) or CD's run. Nothing routes to ca-serve
    # until its gate is recorded.
    azurerm_role_assignment.kv_secrets_user_serve_database,
    azapi_resource_action.migrate_start,
  ]
}

# --- The frontend (public ingress, optionally IP-restricted) -----------------------

locals {
  # On oidc the frontend is the confidential BFF client (authorization-code + PKCE): it
  # gets the client config here; the client secret travels as a Container App secret
  # (see frontend_secret_names above), never as plain env. A local rather than inline on the
  # module, so a test can read the values the frontend is given.
  frontend_env = merge(
    {
      # By SHORT APP NAME, not by FQDN. ACA resolves `http://<app-name>` for any app in the
      # same environment through the same Envoy proxy the FQDN goes through, and it cannot
      # drift. The FQDN can: Azure reported ca-api's ingress fqdn as the INTERNAL form
      # (`ca-api.internal.<env>`) and later as the EXTERNAL form (`ca-api.<env>`) with no
      # config change on our side — terraform saw it as "changed outside of Terraform".
      # That is not cosmetic. The proxy identifies the target app from the request hostname,
      # so an internal-ingress app addressed by the external-form hostname is not found and
      # the proxy answers 404 "This Container App is stopped or does not exist" — which the
      # frontend's BFF then relayed for every /api/auth/login on the live demo.
      #
      # http, not https, and it stays http now that the environment encrypts peer traffic.
      # The certificate the platform manages is issued for the environment's domain, so
      # https://ca-api would fail hostname verification on the very name chosen because it
      # cannot drift. The scheme here says what the BFF speaks, not what crosses the wire:
      # with mutual_tls_enabled on module.aca_env, Azure encrypts the hop underneath it.
      #
      # With ca-api in the app environment (api_environment = "app") the short name resolves
      # nowhere from the front environment, so the BFF calls https://ca-api.<app default
      # domain>: a name the environment's certificate matches, verified by the BFF's default
      # TLS checks. Built from the environment's default domain, never from module.api's fqdn,
      # for the reason above.
      MASTERLY_API_BASE_URL = local.api_internal_origin
      MASTERLY_REGION       = var.masterly_region
      MASTERLY_IDP_BINDING  = var.identity_binding
    },
    # The frontend refuses to boot on a production build with the dev binding unless this is
    # set — a deliberate guard, and it took the demo's login down: every server-side route
    # threw "Refusing to run: MASTERLY_IDP_BINDING=dev on a production build", so /api/config
    # and /api/auth/login 500'd with empty bodies while the login PAGE still served.
    #
    # Derived rather than a second variable, because the explicit opt-in already exists one
    # level up: identity_binding=dev is a deliberate choice AND is unrepresentable without an
    # ingress_allowed_cidrs that is neither empty nor open to every address (see
    # variables-core.tf). A separate flag would add no safety
    # this module does not already enforce, and its absence is a silent outage.
    var.identity_binding == "dev" ? { MASTERLY_ALLOW_DEV_BINDING = "true" } : {},
    # The same value the api and the workers get, for the catalog's Consume card (empty unless set).
    local.public_api_url_env,
    # The Front Door origin lock (MAS-5188): with the profile's id set, ca-frontend refuses every
    # request whose X-Azure-FDID is not exactly it, the probes' /api/healthz and /api/readyz
    # excepted. Written only when the input is set, so an install that is not behind a Front
    # Door plans exactly as before.
    var.front_door_id != null ? { MASTERLY_FRONT_DOOR_ID = lower(var.front_door_id) } : {},
    # The workload token ca-api's gate admits (builtin-auth.tf): its audience, and the identity
    # the frontend requests it as. Empty unless ca-api's gate is on.
    local.workload_token_env,
    # Browse and export go to ca-serve, everything else to ca-api (ADR 0120 §2), once ca-serve's
    # gate is recorded (identity.tf). The BFF reads this as ca-serve's origin, and with it unset
    # sends everything to ca-api (masterly-application-frontend MAS-3196), so an install whose gate
    # is not recorded keeps exactly the env it had. The host is the one ca-edge's serve cluster
    # uses, built from the short name or the app environment's default domain (environment.tf),
    # never from module.serve's fqdn, for the reason above. So nothing here makes ca-frontend's
    # revision wait for ca-serve: module "frontend"'s depends_on does.
    local.serve_gate_recorded ? { MASTERLY_SERVE_BASE_URL = local.serve_internal_origin } : {},
    # The audience of the workload token the BFF presents to ca-serve (builtin-auth.tf): the one
    # ca-serve verifies. Empty unless ca-api's gate is on and ca-serve's gate is recorded.
    local.frontend_serve_token_env,
    var.identity_binding == "oidc" ? merge(
      {
        MASTERLY_OIDC_CLIENT_ID    = var.oidc_client_id
        MASTERLY_OIDC_AUTHORITY    = local.oidc_authority
        MASTERLY_OIDC_REDIRECT_URI = local.oidc_redirect_uri
      },
      var.oidc_scopes != null ? { MASTERLY_OIDC_SCOPES = var.oidc_scopes } : {},
    ) : {},
  )
}

module "frontend" {
  source = "./modules/aca-container-app"

  name                = "ca-frontend"
  resource_group_name = azurerm_resource_group.aca.name
  environment_id      = local.frontend_environment_id
  image               = local.frontend_image

  acr_login_server           = local.registry_server
  user_assigned_identity_ids = [module.frontend_identity.id]

  registry_username             = local.registry_username
  registry_password_secret_name = local.registry_password_secret_name
  registry_identity_id          = local.registry_identity_id

  ingress_external    = var.frontend_ingress_external
  ingress_target_port = 3000

  min_replicas = local.frontend_min_replicas
  max_replicas = var.frontend_max_replicas

  cpu    = local.app_resources.frontend.cpu
  memory = local.app_resources.frontend.memory

  ingress_allowed_ip_security_restrictions = [
    for index, cidr in var.ingress_allowed_cidrs : {
      name             = "allow-${index}"
      ip_address_range = cidr
      action           = "Allow"
    }
  ]

  # app_settings (app-settings.tf) last, beside the module's own names, which it may not repeat.
  env = merge(local.frontend_env, local.app_settings_env.frontend)

  secrets         = local.frontend_value_secrets
  secret_refs     = merge(local.frontend_vault_secret_refs, { for name, id in local.app_settings_secret_refs.frontend : name => { kv_secret_id = id, identity_id = module.frontend_identity.id } })
  env_secret_refs = merge(local.frontend_env_secret_refs, local.app_settings_env_secret_refs.frontend)

  liveness_probe_path  = "/api/healthz"
  readiness_probe_path = "/api/readyz"

  # Wide on purpose. /api/readyz resolves the runtime config and then calls the api's /readyz,
  # which makes it the only check that sees either fault this frontend has actually shipped:
  # a container that boots and then throws on every server-side route (the dev-binding opt-in),
  # and one addressing an api that answers 404 (the drifting FQDN). Liveness sees neither —
  # /api/healthz returns 200 from a frontend in both states, which is why both ran for hours.
  #
  # But a gate is only safe while it outlasts a cold backend. On api_min_replicas = 0 (the
  # demo) a probe can be waiting on ACA to activate an api replica, and the provider's defaults
  # for a DECLARED probe (1s timeout, 3 failures) are far tighter than the documented readiness
  # defaults that apply when none is declared (5s timeout, 48 failures) — tight enough to call a
  # healthy revision broken and never activate it. So these five values are not tuning; without
  # them, adding the probe would be a regression.
  #
  # Budget: 5 + 48 x 10 = 485s of CONTINUOUS failure before the replica is pulled and restarted.
  # Sized for the case that actually has to work — a customer's FIRST apply, where the frontend
  # starts while the api is still pulling a multi-hundred-MB image onto a cold node. A brand-new
  # install serving a bare 503 at frontend_url is precisely the outcome this release exists to
  # prevent, so the budget is deliberately past any plausible first pull.
  #
  # The interval is what a healthy cold wake pays, not the threshold: the frontend cannot take
  # traffic until a probe lands AFTER the api answers, so a wide interval quantises every wake.
  # 10s halves that against 20s while the higher threshold still doubles the budget — the two
  # knobs trade independently, so there is no reason to be coarse. One success takes traffic.
  #
  # Detection speed costs nothing here: revision_mode is Single, and ACA shifts traffic only
  # once readiness succeeds, so a broken revision never serves regardless of the threshold. The
  # threshold governs only when ACA restarts the replica.
  readiness_probe_initial_delay           = 5
  readiness_probe_interval_seconds        = 10
  readiness_probe_timeout                 = 8
  readiness_probe_failure_count_threshold = 48
  readiness_probe_success_count_threshold = 1

  tags = local.tags

  # The grants must land before the first pull. Nothing else orders them: the app depends on
  # the identity, not on the role assignments on it, so on a first apply terraform is free to
  # create the revision while AcrPull is still in flight — and a revision that cannot pull
  # fails to provision. With the vault on, the same is true of the secret reads — one grant per
  # frontend secret, and naming the resource waits for every instance: the registry password is
  # itself a vault reference, so an unresolvable secret is an unpullable image.
  depends_on = [
    azurerm_role_assignment.acr_pull_frontend,
    azurerm_role_assignment.kv_secrets_user_frontend,
    # app_settings' Key Vault references resolve as this app's identity: its grants first.
    azurerm_role_assignment.app_settings_secret_reader,
    azurerm_private_endpoint.registry,
    azurerm_private_dns_zone_virtual_network_link.registry,
    # With egress_firewall, the first pull takes the firewall's route, as on the api.
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    # With ca-serve's gate recorded, the BFF is given ca-serve's origin (MASTERLY_SERVE_BASE_URL in
    # local.frontend_env). That origin is built from the short name or the environment's default
    # domain, never from module.serve's outputs, so the env alone does not order the two: in an
    # apply that creates ca-serve and records its gate at once, terraform would be free to roll
    # this revision while ca-serve does not exist yet. Named here, ca-serve's create or update
    # finishes first. With no serve image the module has no instance, so nothing changes.
    module.serve,
    time_sleep.environment_move["frontend"],
  ]
}
