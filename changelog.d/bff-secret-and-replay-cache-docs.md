### Documentation

- The BFF shared secret's documentation now covers its default use, not only break-glass, and
  its long form moves from the README to docs/identity.md ("The BFF shared secret"); the README
  keeps a short section, under the same heading, with the rotation command and a link. The
  sign-in page's public reads (the Organization the install is bound to, and the sign-in logo of
  that Organization or of the one a person has chosen) are limited per client, and the `api`
  takes the client's address from the BFF's statement, which this secret vouches for. The
  sign-in page makes those reads whether or not break-glass is armed, so the secret belongs on
  every install. The sign-in reads arrive with `api` image `v0.139.0` and `frontend` image
  `v0.152.0`. During a rotation, while the two apps hold different values, every browser behind
  a frontend replica shares one window again, so on a busy sign-in page the reads can be refused
  and the page shows without the Organization's logo. Nothing about how the module sets the
  secret changes.
- The descriptions of `api_max_replicas`, `enable_redis` and `enable_bff_dpop_key`, and
  docs/identity.md, no longer name Azure Managed Redis as the only home of the `api`'s DPoP replay
  cache. With `enable_redis` the cache is held in the install's Redis on either `redis_offering`,
  so every `api` replica sees the same proofs, and `api_max_replicas > 1` with
  `redis_offering = "cache"` is as safe as with `"managed"`. No validation changes; a test now
  checks that the apps carry the Redis session registry setting on `"cache"` as well.
- docs/identity.md names each worker pool (`worker_pools`) among the apps that receive the
  workload-token trust: a pool's env is `ca-api`'s, trust included. It also counts the pools
  among the apps that roll a new revision when `builtin_auth_api` is turned on or off.
