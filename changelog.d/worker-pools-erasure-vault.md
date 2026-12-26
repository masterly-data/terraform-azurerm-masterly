### Added

- **The worker pools' grants on the erasure vault (ADR 0120's erasure amendment).** With
  `worker_pools`, the core pool's identity, `id-<prefix>-workers-core`, holds `Masterly signing keys`
  on the erasure vault (create, read and sign keys; get and set secrets), and the integration pool's,
  `id-<prefix>-workers-integration`, holds `Masterly erasure secret reader` there
  (`secrets/getSecret/action` alone: the suppression key and the mark), so it cannot sign, create a
  key or write a secret on it. Neither grant has a condition, as the vault holds no `install-*`
  names, and no other pool grant changes: the core pool's signing keys role on the main vault stays
  until an application release reads the erasure vault. No new input, role or output. Migration:
  none; an install with `worker_pools = {}` (the default) plans no change from this entry, and one
  with both pools plans two added role assignments on the erasure vault. The pools stay off by
  default and are not for use on a live install yet (docs/scaling.md, "Worker pools").
