### Security

- **Breaking for an install whose allowlist admits every address.** The guards that require
  `ingress_allowed_cidrs` (`identity_binding = "dev"`, `builtin_auth_recovery_until` on a public
  `ca-frontend`, and `edge` unless `edge_ingress_allowed_cidrs` is set) and the one on
  `edge_ingress_allowed_cidrs` refused an empty list, which Azure reads as unrestricted, but
  accepted any list with an entry in it. They now also refuse a list that admits every IPv4
  address: `0.0.0.0/0`, or ranges that together cover the whole address space, such as
  `0.0.0.0/1` with `128.0.0.0/1`. A duplicate entry, or a range inside another, counts once, so a
  broad list that leaves any address out is still accepted. The guard on a published api
  (`api_ingress_external` without `edge`) states the same rule, though such an api is already
  refused without `edge`.
  Migration: an install whose lists name real networks plans no change. A plan that the new rule
  refuses names the input; replace the covering entries with the networks that need to reach the
  apps, or move off what requires the allowlist: `identity_binding = "oidc"` for the dev sign-in,
  private ingress (`frontend_ingress_external = false` or `aca_internal_load_balancer = true`) for
  the recovery window, or an `edge_ingress_allowed_cidrs` of the SDK and MCP clients' networks for
  `ca-edge`.
- **Breaking for an allowlist with an IPv6 entry.** `ingress_allowed_cidrs` now takes IPv4
  addresses and CIDRs only, as `edge_ingress_allowed_cidrs` already did, and
  `edge_ingress_allowed_cidrs` no longer lets a bare IPv6 address through. The provider passes
  an IPv6 address or range to Azure, `::/0` included, and the check above counts IPv4 entries
  only, so an IPv6 entry could not be weighed. A bare IPv4 address is still one host.
  Migration: an install whose lists hold IPv4 entries only plans no change. Remove any IPv6
  entry from either list.

### Documentation

- The `edge` description, the README's table of what the module creates and docs/networking.md
  ("The edge proxy") now say that ca-edge is published on `edge_ingress_allowed_cidrs` instead
  of the frontend's `ingress_allowed_cidrs` when that input is set, as
  `edge_ingress_allowed_cidrs` already documented, and that the list it uses may be neither empty
  nor open to every address, as the guards above refuse both.
