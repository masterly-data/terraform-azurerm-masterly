### Security

- With `builtin_auth` set, `ca-frontend`'s sign-in gate always serves its liveness path,
  `/api/healthz`, without sign-in, exactly that path and no other. An Application Gateway health
  probe on `/api/healthz`, as docs/networking.md "Behind an Application Gateway" sets it up, now
  gets `200` instead of a redirect or `401`, so the gateway no longer marks the backend unhealthy
  and serves `502`. `/api/healthz` comes first in `globalValidation.excludedPaths`, followed by
  `frontend_excluded_paths`, without duplicates. `/api/readyz` and every other path stay gated
  unless listed. The `ca-api` and `ca-edge` gates do not change, and there is no input to turn the
  exemption off.
- Migration: no customer step is needed. On an install with `builtin_auth`, the first plan after
  the upgrade shows an in-place update of `ca-frontend`'s auth configuration
  (`azapi_resource.builtin_auth["frontend"]`, `authConfigs/current`) that adds `/api/healthz` to
  `excludedPaths`; nothing is replaced. `/api/healthz` is then reachable by anyone
  `ingress_allowed_cidrs` admits. To roll back, pin the previous module version and apply.
