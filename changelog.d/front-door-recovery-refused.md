### Added

- A plan-time warning, `edge_shares_a_front_door_allowlist_unchecked`, when `front_door_id` is set
  and `ca-edge` is published on `ingress_allowed_cidrs` (no `edge_ingress_allowed_cidrs`) without
  `edge.front_door_only`: Front Door's addresses are shared by every profile in Azure, so any
  profile can then relay to `/v1` and `/mcp`.

### Changed

- `builtin_auth_recovery_until` is refused with `front_door_id` set. Every request then reaches
  `ca-frontend` through a public Front Door profile, so neither its addresses in
  `ingress_allowed_cidrs` nor private ingress behind it restricts who reaches the application's
  sign-in while the gate is off. An install without `front_door_id` is unchanged. Upgrade note: an
  install behind Front Door that needs the window must first take `ca-frontend` off Front Door
  (set `ingress_allowed_cidrs` to the networks that need it, unset `front_door_id`, apply), as
  `docs/identity.md`, "Recovery fallback", describes.
