### Documentation

- docs/identity.md has one numbered checklist for the sign-in app registration in Microsoft
  Entra ID ("The Entra registration checklist"), linked from the README and
  `examples/production`: both Web redirect URIs, ID tokens, the optional ID-token claims
  `auth_time` and `email` with the Microsoft Graph `email` permission,
  `requestedAccessTokenVersion = 2`, the first Owner's Email attribute matching
  `initial_owner_email`, and, recommended, assignment required on the enterprise application.
  Each item names what an install shows when it is missing.
- docs/networking.md lists Masterly's control-plane hosts per `masterly_region`, for a firewall
  built before the install exists, and has a worked hub-and-spoke example: linking the front
  environment's private DNS zone to the hub VNet, the routes, and a point-to-site VPN client's
  DNS server and suffix.
- New docs/operations.md: how long a first production apply takes, what makes it wait until it
  times out, and how to recover a resource left in Azure but not in state (import it, or delete
  it and apply again); and when a changed secret, such as a renewed licence, reaches the running
  apps, with the `az containerapp revision restart` loop that makes it land at once.
- Corrected: the 0.24.0 notes, docs/identity.md, the README and `examples/production` said no
  published api release reads the caller's credential from `X-Masterly-Credential`, which
  `edge.workload_token` needs. api `v0.138.0` reads it (MAS-4376), but refuses to start with
  `builtin_auth_api` on until `v0.141.0`, which accepts the empty recovery client id the module
  sets (MAS-5562). So `edge.workload_token` with `builtin_auth_api` needs api `v0.141.0` or
  later; module 0.27.0 is the first module release whose default api image qualifies, and 0.25.0
  and 0.26.0's default, `v0.138.0`, does not start with `builtin_auth_api` on. Nothing in the
  module changes.
