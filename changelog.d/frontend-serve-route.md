### Added

- ca-frontend sends browse and export to `ca-serve` once the serve gate is recorded, the same gate
  ca-edge's serve routes switch on (ADR 0120 §2, ADR 0124 D7). Its BFF then gets
  `MASTERLY_SERVE_BASE_URL`: `http://ca-serve` by default, or
  `https://ca-serve.<app environment domain>` with `api_environment = "app"`. This is the host the
  edge's `ca-serve` cluster uses, built from the short name or the environment's default domain and
  never from `ca-serve`'s fqdn.
  With `builtin_auth_api` on, the BFF also gets `MASTERLY_SERVE_AUDIENCE`. That is
  `builtin_auth.client_id`, the audience `ca-serve` verifies as `MASTERLY_WORKLOAD_API_AUDIENCE`.
  `MASTERLY_API_BASE_URL` and `MASTERLY_API_AUDIENCE` do not change. `RUNTIME_ENV.json` lists the
  two new names for `ca-frontend`.
  `ca-frontend`'s revision is now created or updated after `ca-serve`'s create or update has
  finished, so an apply that creates `ca-serve` and records its gate at once does not give the BFF
  an origin that does not exist yet. If `ca-serve`'s change fails, that apply leaves `ca-frontend`
  as it was. `ca-edge`'s revision is not ordered after `ca-serve`: in such an apply its serve
  routes can fail until `ca-serve` answers (see docs/networking.md, "The ca-serve routes").
- Migration: none for most installs. If the gate is not recorded (demo, no serve image, or a serve
  image without its gate), ca-frontend's env is exactly what the previous version set, and the BFF
  keeps sending everything to `ca-api`. No release in MANIFEST.json records the gate yet. On an
  install that records it, the next apply rolls a new `ca-frontend` revision as well as the new
  `ca-edge` revision. To roll back, pin the previous module version and apply. With an explicit
  `serve_image`, you can instead unset `serve_gate_passed` beside it.
