### Added

- With `builtin_auth_api = true`, `builtin_auth_recovery_until` now tells `ca-api` the recovery
  window's expiry: `ca-api`'s environment carries `MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL`, the input
  verbatim, while `MASTERLY_L1_TOKEN_REQUIRED` is on and the window is open (ADR 0117, amended
  2026-11-02, item 5; ADR 0119). **This needs ca-api v0.146.0 or later (MAS-5664).** From that
  release, until that time, the application serves a verified session's request that carries no
  workload token instead of refusing it, so the break-glass and BFF sessions work during an Entra
  outage. An older api image does not read the variable and still refuses those requests while
  the window is open; module 0.28.0's default api image is `v0.144.0`, so upgrade `ca-api` before
  you need the fallback. It is not set without `builtin_auth_api`, nor at the first plan after
  the time; `ca-workers` and the worker pools never carry it. Opening, extending and closing the
  window each start a new `ca-api` revision, so opening it now rolls `ca-api` during the outage:
  that revision must start with managed-identity tokens (its Key Vault references, and its image
  pull and database sign-in where those use one), and until it is ready the previous revision
  keeps serving without the variable. That it starts has not yet been confirmed on a live
  install; the check is open in docs/releasing.md, "Live checks before the next tag", and
  docs/identity.md's "Recovery fallback" says what to check after the apply. RUNTIME_ENV.json
  lists the name under `ca-api`, and, because its generator reads the `.tf` text and not the
  filter, under `ca-workers` and `ca-workers-${each.key}` too (docs/runtime-env.md).

### Documentation

- The `builtin_auth_recovery_until` description, the header of builtin-auth.tf, and docs/identity.md
  (the api's gate and the recovery fallback) say that `ca-api` is told the window's expiry only
  while `MASTERLY_L1_TOKEN_REQUIRED` is on and the window is open, and never `ca-workers`, and
  that the application acts on it only from ca-api v0.146.0 or later.
