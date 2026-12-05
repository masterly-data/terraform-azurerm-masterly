### Changed

- **`ca-edge` pulls its Envoy image from the install's registry, not Docker Hub (ADR 0067).**
  Masterly republishes upstream's `envoyproxy/envoy` unchanged, at upstream's digest, as
  `release/edge` beside `release/api` and `release/frontend`. With `edge` set and `edge.image`
  unset, `ca-edge` now runs `<registry>/release/edge` at the pinned tag and digest from the
  registry the other apps pull from (`masterly.azurecr.io`, or `registry_location`), with the
  same credential: AcrPull for its own identity (granted with `acr_id`), `registry_identity_id`,
  or the registry token. An install behind an egress firewall no longer needs Docker Hub, and
  `ca-edge` no longer depends on Docker Hub's anonymous pull limits. `outbound_allowlist` lists
  Docker Hub only when the apps have no registry block, which still pulls
  `docker.io/envoyproxy/envoy` at the same tag and digest, or when `edge.image` names Docker Hub.
  `edge.image` keeps working as before. See docs/networking.md, "Where the edge's image comes
  from".
- **In the token mode, `ca-edge` carries the registry token's password.** It is the app secret
  `registry-password`, read only by its registry block: no env var or volume names it, and the
  Envoy configuration holds no secret. With `enable_key_vault` it is a Key Vault reference, and
  `id-<prefix>-edge` gets Key Vault Secrets User on that one secret
  (`kv_secrets_user_edge`), never on the vault. The plan no longer refuses an `edge.image` on a
  registry the install pulls from with a token.

  **Upgrading.** With `edge` set and `edge.image` unset, applying this version rolls a new
  `ca-edge` revision: the image reference changes, the image content does not. Before you
  apply:

  - with `registry_location` naming your own registry, mirror `release/edge` at the digest
    `MANIFEST.json` records as this release's `edge_image`, as you mirror `release/api` and
    `release/frontend`, or set `edge.image` to keep the current image;
  - with Masterly's registry in an identity mode and no `acr_id`, grant AcrPull to
    `edge_identity_principal_id`, as for the other apps' identities.
