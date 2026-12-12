### Documentation

- The BFF shared secret's documentation (README, "The BFF shared secret", and the comment on
  `random_password.bff_shared_secret`) now covers its default use, not only break-glass. The
  sign-in page's public reads (the Organization the install is bound to, and the sign-in logo of
  that Organization or of the one a person has chosen) are limited per client, and the `api`
  takes the client's address from the BFF's statement, which this secret vouches for. The
  sign-in page makes those reads whether or not break-glass is armed, so the secret belongs on
  every install. The sign-in reads arrive with `api` image `v0.139.0` and
  `frontend` image `v0.152.0`. Nothing about how the module sets the secret changes.
- The descriptions of `api_max_replicas`, `enable_redis` and `enable_bff_dpop_key`, and
  docs/identity.md, no longer name Azure Managed Redis as the only home of the `api`'s DPoP replay
  cache. With `enable_redis` the cache is held in the install's Redis on either `redis_offering`,
  so every `api` replica sees the same proofs, and `api_max_replicas > 1` with
  `redis_offering = "cache"` is as safe as with `"managed"`. No validation changes.
- The `edge` description and the README's table of what the module creates now say that ca-edge
  is published on `edge_ingress_allowed_cidrs` instead of the frontend's `ingress_allowed_cidrs`
  when that input is set, as `edge_ingress_allowed_cidrs` already documented, and that the list
  it uses may be neither empty nor open to every address (`0.0.0.0/0`, or ranges that together
  cover the whole IPv4 space), as the allowlist guards refuse both.
- docs/identity.md names each worker pool (`worker_pools`) among the apps that receive the
  workload-token trust: a pool's env is `ca-api`'s, trust included.
