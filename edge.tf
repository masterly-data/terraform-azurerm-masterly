# The opt-in machine entry point, ca-edge (ADR 0120 §2): an Envoy proxy the module configures,
# published on the frontend's CIDR allowlist, or on its own with edge_ingress_allowed_cidrs, that
# forwards /v1 and /mcp to ca-api and answers every other path itself. Within /v1 it routes the ca-serve reads (edge-serve-routes.json)
# on their own routes, to ca-serve once its gate is recorded, to ca-api before. It has no database, vault, queue or cache access
# and makes no authorization decision: the caller's credential reaches ca-api, and ca-api
# checks it. With edge.jwt_authn unset (the default) the edge does no authentication of its own.
# With it set, the edge validates the bearer token on every forwarded route (ADR 0117, ADR 0120
# §2) before ca-api sees the request: signed by the install's Entra tenant, whose keys it fetches
# itself, issued by that one tenant and for one of the configured audiences. It limits the rate
# of requests per bearer token and per client address, counted on each replica.
#
# With edge.front_door_only set, it first refuses (403) every request whose X-Azure-FDID is not
# exactly front_door_id, so only that Azure Front Door profile reaches it (MAS-6315).
#
# With edge.workload_token unset (the default) the caller's Authorization header reaches ca-api
# unchanged. With it set (and jwt_authn), a validated request reaches ca-api with two credentials
# (layered authentication, ADR 0120 §2): the caller's Authorization value, scheme included, moved
# to X-Masterly-Credential, and Authorization carrying ca-edge's own workload-identity token
# (id-<prefix>-edge) for ca-api's built-in authentication. The caller's DPoP proof is forwarded
# as it came, and a request that already carries X-Masterly-Credential is refused with 400.
#
# Declared as its own azurerm_container_app rather than through modules/aca-container-app,
# because that module ignores image drift (CD owns the api and frontend images) and nothing
# rolls the edge's image but this configuration: a new digest here must reach the app.

variable "edge" {
  type = object({
    image                       = optional(string)
    max_request_body_bytes      = optional(number, 10485760)
    rate_limit_per_token        = optional(number, 600)
    rate_limit_per_client       = optional(number, 1800)
    rate_limit_interval_seconds = optional(number, 60)
    jwt_authn = optional(object({
      audiences = optional(list(string))
    }))
    workload_token  = optional(bool, false)
    front_door_only = optional(bool, false)
  })
  default     = null
  description = "Run ca-edge for SDK and MCP clients: 429 with Retry-After over rate_limit_per_token (600) or rate_limit_per_client (1800) per rate_limit_interval_seconds (60) per replica, so limits multiply by 1 to 3 running replicas. It is the machine entry point, off by default: an Envoy proxy for the Python SDK and MCP clients, published on the frontend's CIDR allowlist (ingress_allowed_cidrs), or on edge_ingress_allowed_cidrs instead when that is set (the list it uses may be neither empty nor open to every address: 0.0.0.0/0, or ranges that together cover the whole IPv4 space), that forwards /v1 and /mcp to ca-api and answers every other path with 404. Unset, the install plans exactly as before this input existed. With jwt_authn unset (the default) it does no authentication: it forwards the caller's Authorization header to ca-api unchanged, and ca-api checks it. With jwt_authn set it also validates that token itself first (below). It removes the identity headers ca-api could otherwise be handed (x-jwt-payload and X-MS-CLIENT-PRINCIPAL*) and holds streamed responses open. It runs as its own identity, id-<prefix>-edge, with no role but its image pull, and that only when its image is on the install's registry: AcrPull in the identity modes (with registry_identity_id set it pulls as that identity instead, and its own holds no role), and in the token mode Key Vault Secrets User on the registry-password secret alone, with enable_key_vault. image: the Envoy image, pinned by digest (registry/repository[:tag]@sha256:<64 hex>); null uses the upstream envoyproxy/envoy image the module pins, as Masterly republishes it unchanged at the same digest: release/edge on the registry the apps pull from (registry_location, Masterly's registry by default), or docker.io/envoyproxy/envoy when the apps have no registry block. Set it to run another copy. max_request_body_bytes: a request whose Content-Length is larger is answered 413 at the edge (default 10485760, 10 MiB; from 1024 to 1073741824). A body sent without a Content-Length streams through. rate_limit_per_token: the requests one bearer token (the Authorization header's value) may send to /v1 and /mcp per interval (default 600; from 1 to 1000000). A request without an Authorization header is held only to the per-client limit. rate_limit_per_client: the requests one client address may send per interval, whatever tokens it uses, so rotating tokens does not get round the per-token limit (default 1800; from 1 to 1000000). The client address is the caller's address as the Container Apps ingress reports it, or, with front_door_only, as Front Door reports it. rate_limit_interval_seconds: the interval both limits count over, in whole seconds (default 60; from 1 to 3600). A request over either limit is answered 429 with a Retry-After header of the interval in seconds. The limits are counted on each replica, with no shared state, and separately for /v1 (the ca-serve read routes under it counted with it, as they are /v1 requests) and for /mcp: with ca-edge at 1 to 3 replicas, the effective limit is the configured limit times the running replicas. jwt_authn: null (the default) leaves the edge without authentication of its own. Set it to { audiences = [...] } (or {} with trusted_issuer set) and ca-edge validates the bearer token in the Authorization header on /v1 (the ca-serve routes included) and /mcp before forwarding: signed by a key at oidc_jwks_uri, which ca-edge fetches itself from login.microsoftonline.com on 443 (through egress_firewall when that is set), unexpired, issued by oidc_allowed_issuers and carrying one of audiences in its aud claim. A request with no token, or a token that fails any of those checks, is refused by the edge and never reaches ca-api: 403 for a valid token whose aud is not in audiences, 401 for anything else; a valid token reaches ca-api, unchanged in Authorization or, with workload_token, in X-Masterly-Credential (below), and ca-api still checks it. It trusts exactly one issuer, the install's Entra tenant: with jwt_authn set, the plan is refused unless oidc_allowed_issuers is the single entry https://login.microsoftonline.com/<tenant GUID>/v2.0 and oidc_jwks_uri is https://login.microsoftonline.com/<that tenant>/discovery/v2.0/keys, as oidc_tenant_id sets them both. audiences: the aud values a token may carry, the API's and the MCP server's application (client) IDs, as Entra v2.0 access tokens carry the API's client ID GUID in aud and never its application ID URI (api://...); for the API that is oidc_audience, by default oidc_client_id. At least one, none empty. With trusted_issuer set, leave audiences out: ca-edge then accepts exactly the two audiences ca-api trusts your tenant's tokens for, oidc_audience and trusted_issuer.mcp.audience, and a list given as well must name those two (in any order and case) or the plan is refused. Without trusted_issuer, audiences is required. Changing jwt_authn rolls a new ca-edge revision. workload_token: false (the default) forwards the caller's Authorization header to ca-api unchanged. Set it to true when ca-api's built-in authentication is on (builtin_auth_api = true), which admits only ca-frontend's and ca-edge's workload-identity tokens: on /v1 (the ca-serve routes included) and /mcp, after jwt_authn has validated the caller, ca-edge moves the caller's Authorization value, scheme included, to X-Masterly-Credential and sends its own token in Authorization, requested from the app's managed identity endpoint as id-<prefix>-edge for builtin_auth.client_id and cached until 5 minutes before it expires. The caller's DPoP header is forwarded unchanged. A request that already carries X-Masterly-Credential is refused with 400, and one for which ca-edge can fetch no token and holds none that has not expired is answered 503 and never reaches ca-api. Paths the edge answers itself (413, 404) never fetch or carry the token. The plan is refused with workload_token set unless builtin_auth is set with builtin_auth_api = true and jwt_authn is set; with builtin_auth_api = true and workload_token false, a check warns that every SDK, REST and MCP call through ca-edge gets 401. Turn it on in the same apply as builtin_auth_api (docs/identity.md), and only with an api release that reads the caller's credential from X-Masterly-Credential: an api release that still reads it from Authorization refuses every call through ca-edge. With it set, ca-edge starts Envoy through /bin/sh, which reads the endpoint's address from the app's environment, so a mirrored edge.image must keep the upstream image's /bin/sh and sed. Changing workload_token rolls a new ca-edge revision. front_door_only: false (the default) leaves ca-edge reachable by anyone on its allowlist, as before this input existed. Set it to true when every SDK, REST and MCP request reaches ca-edge through your Azure Front Door profile, and ca-edge refuses with 403, before any rate limit, token check or route, every request whose X-Azure-FDID is not exactly front_door_id, the id Front Door stamps on every request it relays and overwrites whatever a client sent. Front Door's addresses are shared by every profile in Azure, so an allowlist of them alone admits anyone's profile pointed at your origin. It needs front_door_id set; the plan is refused otherwise. ca-edge's health probes are TCP, so nothing on it is exempt. It is separate from front_door_id, which locks ca-frontend alone, because an install may put the frontend behind Front Door and let machine clients reach ca-edge directly (edge_ingress_allowed_cidrs). With it set, the per-client rate limit counts each client's own address, the one Front Door appends to X-Forwarded-For, rather than Front Door's: the lock is what makes that entry trustworthy. Changing front_door_only rolls a new ca-edge revision. docs/networking.md has the network requirements."

  # A conditional, not `||`: before Terraform 1.12 both sides of `||` are evaluated, and the
  # right side reads attributes of a null object when the input is unset (as builtin_auth).
  validation {
    condition = var.edge == null ? true : (
      var.edge.image == null ? true : can(regex("^(?:[^\\s/@]*[.:][^\\s/@]*|localhost)(?:/[^\\s/:@]+)+(?::\\w[\\w.-]{0,127})?@sha256:[0-9a-f]{64}$", var.edge.image))
    )
    error_message = "edge.image must be a full image reference pinned by digest, registry/repository[:tag]@sha256:<64 lowercase hex>, for example docker.io/envoyproxy/envoy:v1.40.2@sha256:<digest>. A tag alone can be moved to different content after review; the digest cannot."
  }

  validation {
    condition = var.edge == null ? true : (
      floor(var.edge.max_request_body_bytes) == var.edge.max_request_body_bytes &&
      var.edge.max_request_body_bytes >= 1024 &&
      var.edge.max_request_body_bytes <= 1073741824
    )
    error_message = "edge.max_request_body_bytes must be a whole number of bytes from 1024 to 1073741824 (1 GiB)."
  }

  validation {
    condition = var.edge == null ? true : (
      floor(var.edge.rate_limit_per_token) == var.edge.rate_limit_per_token &&
      var.edge.rate_limit_per_token >= 1 &&
      var.edge.rate_limit_per_token <= 1000000
    )
    error_message = "edge.rate_limit_per_token must be a whole number of requests from 1 to 1000000."
  }

  validation {
    condition = var.edge == null ? true : (
      floor(var.edge.rate_limit_per_client) == var.edge.rate_limit_per_client &&
      var.edge.rate_limit_per_client >= 1 &&
      var.edge.rate_limit_per_client <= 1000000
    )
    error_message = "edge.rate_limit_per_client must be a whole number of requests from 1 to 1000000."
  }

  validation {
    condition = var.edge == null ? true : (
      floor(var.edge.rate_limit_interval_seconds) == var.edge.rate_limit_interval_seconds &&
      var.edge.rate_limit_interval_seconds >= 1 &&
      var.edge.rate_limit_interval_seconds <= 3600
    )
    error_message = "edge.rate_limit_interval_seconds must be a whole number of seconds from 1 to 3600 (one hour)."
  }

  # An empty list would accept a token for any audience the tenant issues, Microsoft Graph's
  # included; an empty entry names no application. Left out, the audiences come from
  # trusted_issuer (the next validation).
  validation {
    condition = var.edge == null ? true : (
      var.edge.jwt_authn == null ? true : (
        var.edge.jwt_authn.audiences == null ? true : (
          length(var.edge.jwt_authn.audiences) > 0 &&
          alltrue([for a in var.edge.jwt_authn.audiences : try(trimspace(a), "") != ""])
        )
      )
    )
    error_message = "edge.jwt_authn.audiences must list at least one audience, and none may be empty: the API's and the MCP server's application (client) IDs, the aud values a token must carry to pass the edge."
  }

  # Only trusted_issuer can stand in for the list: it names the audiences ca-api trusts.
  validation {
    condition = var.edge == null ? true : (
      var.edge.jwt_authn == null ? true : (var.edge.jwt_authn.audiences != null || var.trusted_issuer != null)
    )
    error_message = "edge.jwt_authn needs its audiences: list them in edge.jwt_authn.audiences (the API's and the MCP server's application (client) IDs), or set trusted_issuer, which supplies them."
  }
}

variable "edge_ingress_allowed_cidrs" {
  type        = list(string)
  default     = null
  description = <<-EOT
    CIDRs allowed to reach ca-edge, when they differ from the frontend's. Null (the default) uses
    ingress_allowed_cidrs, as before this input existed. Set it when the frontend and the edge are
    reached from different places: for example ca-frontend behind Azure Front Door, with
    ingress_allowed_cidrs holding Front Door's addresses, while SDK and MCP clients reach ca-edge
    directly from your own networks. Routing the edge through such a proxy instead makes its
    per-client rate limit count the proxy's addresses, unless the proxy is Front Door and
    edge.front_door_only is set. An empty list is refused for the same
    reason as an empty ingress_allowed_cidrs: it means unrestricted in Azure. So is a list that
    admits every address: 0.0.0.0/0, or ranges that together cover the whole IPv4 space. Each
    entry must be an IPv4 address (one host) or CIDR; IPv6 entries are refused.
  EOT

  validation {
    # The same test as ingress_allowed_cidrs'. A bare address is read as its /32, so a bare IPv6
    # address, which no IPv4 mask fits, is refused with the IPv6 ranges.
    condition     = var.edge_ingress_allowed_cidrs == null ? true : alltrue([for c in var.edge_ingress_allowed_cidrs : can(cidrnetmask(strcontains(c, "/") ? c : "${c}/32"))])
    error_message = "Every edge_ingress_allowed_cidrs entry must be an IPv4 address or CIDR, such as 203.0.113.7/32. IPv6 entries are not accepted."
  }
}

locals {
  # Who may reach ca-edge: its own list when set, the frontend's otherwise (edge_ingress_allowed_cidrs).
  edge_allowed_cidrs = var.edge_ingress_allowed_cidrs == null ? var.ingress_allowed_cidrs : var.edge_ingress_allowed_cidrs
}

locals {
  edge_enabled = var.edge != null

  # The Envoy image, pinned by digest: upstream's envoyproxy/envoy v1.40.2 (released 2026-10-27),
  # the multi-arch index digest read from Docker Hub on 2026-11-14, as Masterly republishes it
  # unchanged under release/edge on its registry (ADR 0067). The copy is byte for byte upstream's:
  # the same digest, so it can be checked against Docker Hub. Bump tag and digest together, from
  # the registry (docker buildx imagetools inspect docker.io/envoyproxy/envoy:<tag>), keep within
  # Envoy's 12-month support window, and copy the new digest to release/edge before the release
  # that pins it (cut-release refuses a tag whose default edge image does not resolve). A change
  # here, or to edge.image, rolls a new ca-edge revision on the next apply: the image is not in the
  # app's ignore_changes.
  edge_default_image = "masterly.azurecr.io/release/edge:v1.40.2@sha256:8de97e654644827d62afdbf7e1d3dc9fee01a8690d410dd1c63a30dc6b6cecbb"

  # The same tag and digest at their upstream source, Docker Hub: what an install whose apps have no
  # registry block (registry_server "", public images only) pulls, anonymously, as before the copy.
  edge_upstream_image = replace(local.edge_default_image, "masterly.azurecr.io/release/edge:", "docker.io/envoyproxy/envoy:")

  # The default follows the apps' registry, as the api and frontend defaults do (identity.tf): the
  # copy on registry_location (Masterly's registry, or your mirror of release/edge), so ca-edge needs
  # no egress beyond what the other apps already have. With no registry block, Docker Hub.
  edge_install_default_image = local.registry_server == "" ? local.edge_upstream_image : replace(local.edge_default_image, "masterly.azurecr.io/", "${local.registry_server}/")
  edge_image                 = local.edge_enabled ? coalesce(var.edge.image, local.edge_install_default_image) : local.edge_install_default_image

  # Logs in to the install's registry only when the image is there: as its own identity (or the
  # caller's pull identity, registry_identity_id) in the identity modes, and with the registry
  # token in the token mode. Any other registry (Docker Hub with no registry block, or an edge.image
  # elsewhere) is pulled anonymously, with no registry block and no grant.
  edge_image_on_registry = local.edge_enabled && local.registry_server != "" && lower(split("/", local.edge_image)[0]) == lower(local.registry_server)

  # In the token mode ca-edge carries one secret, registry-password, used by its registry block
  # alone: no env var and no volume names it, so Envoy never sees it (the owner's decision,
  # 2026-12-04). With the vault, it is a reference ca-edge's identity resolves (kv_secrets_user_edge).
  edge_registry_token = local.edge_image_on_registry && local.registry_token_mode

  # The port the listener binds and ingress targets. The admin interface is not configured at all,
  # so nothing else listens. Unprivileged (1024 or above): Envoy runs as the image's envoy user,
  # not root, and could not bind a lower port.
  edge_port = 8080

  # ca-edge's replica floor, read by the app and by the availability alerts in diagnostics.tf so
  # the two cannot drift. Fixed, not an input: the edge is the only way in for machine callers.
  edge_min_replicas = 1

  # Requests declaring a body larger than this get 413 at the edge, before ca-api sees them.
  edge_max_request_body_bytes = local.edge_enabled ? var.edge.max_request_body_bytes : 10485760

  # The rate limits on /v1 and /mcp (ADR 0120 §2): requests per interval for one bearer token and
  # for one client address. Each replica counts on its own (local_ratelimit; no Redis and no
  # rate-limit service, ADR 0120 §5), so the effective limit is these times the running replicas.
  edge_rate_limit_per_token        = local.edge_enabled ? var.edge.rate_limit_per_token : 600
  edge_rate_limit_per_client       = local.edge_enabled ? var.edge.rate_limit_per_client : 1800
  edge_rate_limit_interval_seconds = local.edge_enabled ? var.edge.rate_limit_interval_seconds : 60

  # The header that carries the caller's credential, whose value keys the per-token limit. Its value
  # is a bucket key held in Envoy's memory only: never in this configuration, a stat name or a log.
  edge_credential_header = "authorization"

  # How many distinct tokens, and distinct client addresses, one replica keeps a bucket for on each
  # route; past it the least recently seen is dropped. It bounds the memory a caller sending many
  # different tokens can take. A dropped token starts afresh, but the per-client limit still holds.
  edge_rate_limit_max_dynamic_descriptors = 1000

  # Long enough for an MCP or SSE stream between events; a stream with no bytes either way for this
  # long is closed. There is deliberately no total cap on a request (route timeout 0s).
  edge_stream_idle_timeout = "300s"

  # ca-api by its app name over http, as ca-frontend calls it (main.tf, MASTERLY_API_BASE_URL):
  # the environment encrypts the hop with mutual TLS underneath the http:// scheme. Typed rather
  # than read from module.api, so the edge does not depend on ca-api's whole graph; a test pins
  # it to module.api's name. The cluster keeps this name in every placement.
  edge_upstream = "ca-api"

  # Where the cluster connects and the Host it sends. With ca-api in the app environment
  # (api_environment = "app") the app name resolves nowhere from the front environment, so the
  # edge connects to ca-api.<app default domain> on 443 over TLS it verifies (below); by default
  # ca-api on 80, as before.
  edge_upstream_host = local.api_in_app_environment ? local.api_cross_environment_host : local.edge_upstream
  edge_upstream_port = local.api_in_app_environment ? 443 : 80

  # Upstream TLS, only across environments. The chain is checked against the image's system CA
  # bundle (the envoyproxy/envoy image installs ca-certificates there), and the certificate must
  # name the host: Envoy checks no hostname unless a subject alternative name is matched, and SNI
  # alone does not make it. Without this key the cluster has no transport socket, as before.
  edge_upstream_transport_socket = local.api_in_app_environment ? [{
    name = "envoy.transport_sockets.tls"
    typed_config = {
      "@type" = "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext"
      sni     = local.edge_upstream_host
      common_tls_context = {
        validation_context = {
          trusted_ca                    = { filename = "/etc/ssl/certs/ca-certificates.crt" }
          match_typed_subject_alt_names = [{ san_type = "DNS", matcher = { exact = local.edge_upstream_host } }]
        }
      }
    }
  }] : []

  # ca-serve, the second cluster, built the way ca-api's is: it runs in ca-api's environment
  # (main.tf), so it is ca-serve on 80 by default, and ca-serve.<app default domain> on 443 over
  # TLS verified against that host with api_environment = "app". Only read when
  # local.serve_gate_recorded (identity.tf) is true; with it false the edge has no ca-serve cluster.
  edge_serve_upstream      = "ca-serve"
  edge_serve_upstream_host = local.api_in_app_environment ? "ca-serve.${try(module.environments["app"].default_domain, "")}" : local.edge_serve_upstream
  edge_serve_upstream_transport_socket = local.api_in_app_environment ? [{
    name = "envoy.transport_sockets.tls"
    typed_config = {
      "@type" = "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext"
      sni     = local.edge_serve_upstream_host
      common_tls_context = {
        validation_context = {
          trusted_ca                    = { filename = "/etc/ssl/certs/ca-certificates.crt" }
          match_typed_subject_alt_names = [{ san_type = "DNS", matcher = { exact = local.edge_serve_upstream_host } }]
        }
      }
    }
  }] : []

  # The clusters the edge forwards to, in order: ca-api always, then ca-serve once its gate is
  # recorded. One cluster shape serves both (static_resources.clusters, below), so ca-api's is the
  # same whether or not ca-serve's follows it.
  edge_upstreams = concat(
    [{ name = local.edge_upstream, host = local.edge_upstream_host, transport_socket = local.edge_upstream_transport_socket }],
    local.serve_gate_recorded ? [{ name = local.edge_serve_upstream, host = local.edge_serve_upstream_host, transport_socket = local.edge_serve_upstream_transport_socket }] : [],
  )

  # Headers ca-api could be handed as a statement of who the caller is: the decoded token a
  # gateway forwards, and every header App Service built-in authentication sets. Removed from every
  # request before routing, whatever their case. Authorization is not among them, nor is
  # X-Masterly-Credential: the router applies this list after the Lua filter has run, so it would
  # also remove what edge.workload_token's Lua sets. A caller's own X-Masterly-Credential is
  # refused by that Lua instead (edge_workload_token_lua).
  edge_stripped_request_headers = [
    "x-jwt-payload",
    "x-ms-client-principal",
    "x-ms-client-principal-id",
    "x-ms-client-principal-idp",
    "x-ms-client-principal-name",
  ]

  # Token validation at the edge (ADR 0117, ADR 0120 §2), on only with edge.jwt_authn set. A
  # conditional, not `&&`, for the reason the variable's validations give. With trusted_issuer
  # set, the audiences are the ones ca-api trusts the tenant's tokens for (auth.tf), so the two
  # validators cannot disagree: ADR 0117's one list for both. edge.jwt_authn.audiences given as
  # well must name the same set (the precondition on azurerm_container_app.edge). Without
  # trusted_issuer they are edge.jwt_authn.audiences, as before.
  edge_jwt_authn_enabled = local.edge_enabled ? var.edge.jwt_authn != null : false
  edge_jwt_authn_audiences = local.edge_jwt_authn_enabled ? (
    local.trusted_issuer_audiences != null ? local.trusted_issuer_audiences : var.edge.jwt_authn.audiences
  ) : []

  # The one issuer the edge trusts: the install's Entra tenant, read from the same value ca-api
  # trusts (MASTERLY_OIDC_ALLOWED_ISSUERS). The tenant is null unless the whole value is a single
  # https://login.microsoftonline.com/<tenant GUID>/v2.0, and the signing keys must then be that
  # tenant's own; the preconditions on azurerm_container_app.edge refuse anything else. Derived
  # once in auth.tf, where trusted_issuer reads the same two values.
  edge_jwt_authn_tenant            = local.oidc_entra_tenant
  edge_jwt_authn_expected_jwks_uri = local.oidc_entra_expected_jwks_uri

  # One provider, and one requirement naming it that every forwarded route refers to.
  edge_jwt_authn_provider    = "entra"
  edge_jwt_authn_requirement = "entra"

  # The cluster the signing keys are fetched through, and the host it connects to on 443: the
  # host of oidc_jwks_uri, which the preconditions hold to login.microsoftonline.com.
  edge_jwks_cluster = "entra-jwks"
  edge_jwks_host    = try(regex("^https://([^/:?#]+)", local.oidc_jwks_uri)[0], "")

  # The filter, between the rate limiter and the Lua Location rewrite. Only the Authorization
  # header's bearer token is read (no access_token query parameter, Envoy's other default). The
  # token stays on the request (forward): it reaches ca-api as it came or, with
  # edge.workload_token, the Lua filter after this one moves it to X-Masterly-Credential, which it
  # could not do had this filter removed it. The decoded payload is never forwarded
  # as a header (no forward_payload_header); x-jwt-payload stays among the stripped headers. The
  # keys are fetched when the listener starts and refreshed in the background (async_fetch), so
  # no request waits on the fetch. No rule allows a missing or failed token anywhere: a route
  # without the requirement below is not validated, and the routes that answer themselves (413,
  # 404) are the only ones without it.
  edge_jwt_authn_http_filters = local.edge_jwt_authn_enabled ? [{
    name = "envoy.filters.http.jwt_authn"
    typed_config = {
      "@type" = "type.googleapis.com/envoy.extensions.filters.http.jwt_authn.v3.JwtAuthentication"
      providers = {
        (local.edge_jwt_authn_provider) = {
          issuer       = local.oidc_allowed_issuers
          audiences    = local.edge_jwt_authn_audiences
          from_headers = [{ name = local.edge_credential_header, value_prefix = "Bearer " }]
          forward      = true
          remote_jwks = {
            http_uri = {
              uri     = local.oidc_jwks_uri
              cluster = local.edge_jwks_cluster
              timeout = "5s"
            }
            cache_duration = "600s"
            async_fetch    = {}
          }
        }
      }
      requirement_map = {
        (local.edge_jwt_authn_requirement) = { provider_name = local.edge_jwt_authn_provider }
      }
    }
  }] : []

  # The per-route reference to that requirement, keyed by the filter's name so it sits beside the
  # rate limiter's entry rather than replacing it: v1 and the serve routes carry this alone and
  # still take the virtual host's limiter.
  edge_jwt_authn_per_route = local.edge_jwt_authn_enabled ? [{
    "envoy.filters.http.jwt_authn" = {
      "@type"          = "type.googleapis.com/envoy.extensions.filters.http.jwt_authn.v3.PerRouteConfig"
      requirement_name = local.edge_jwt_authn_requirement
    }
  }] : []

  # The keys' host on 443 over TLS the edge verifies, as the cross-environment ca-api cluster
  # does: the image's CA bundle, and a certificate that must name the host.
  edge_jwks_clusters = local.edge_jwt_authn_enabled ? [{
    name              = local.edge_jwks_cluster
    type              = "LOGICAL_DNS"
    connect_timeout   = "5s"
    dns_lookup_family = "V4_ONLY"
    load_assignment = {
      cluster_name = local.edge_jwks_cluster
      endpoints = [{
        lb_endpoints = [{
          endpoint = {
            address = {
              socket_address = { address = local.edge_jwks_host, port_value = 443 }
            }
          }
        }]
      }]
    }
    transport_socket = {
      name = "envoy.transport_sockets.tls"
      typed_config = {
        "@type" = "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext"
        sni     = local.edge_jwks_host
        common_tls_context = {
          validation_context = {
            trusted_ca                    = { filename = "/etc/ssl/certs/ca-certificates.crt" }
            match_typed_subject_alt_names = [{ san_type = "DNS", matcher = { exact = local.edge_jwks_host } }]
          }
        }
      }
    }
  }] : []

  # ca-edge's own workload-identity token in Authorization on the forwarded routes (layered
  # authentication, ADR 0120 §2), on only with edge.workload_token set; the preconditions on
  # azurerm_container_app.edge then require jwt_authn and ca-api's gate with its workload trust.
  # A conditional, not `&&`, for the reason the variable's validations give.
  edge_workload_token_enabled = local.edge_enabled ? var.edge.workload_token : false

  # The token's audience and the identity it is requested as. The audience is the bare
  # builtin_auth.client_id, the one ca-api's gate admits and its L1 trust verifies
  # (MASTERLY_WORKLOAD_API_AUDIENCE, builtin-auth.tf), as ca-frontend requests it. The identity is
  # named because ca-edge can carry a second one, the pull identity (registry_identity_id), and a
  # token request naming none is then ambiguous. try(): with builtin_auth unset a precondition
  # refuses the plan, rather than this failing first.
  edge_workload_token_audience  = local.edge_workload_token_enabled ? try(var.builtin_auth.client_id, "") : ""
  edge_workload_token_client_id = local.edge_workload_token_enabled ? one(module.edge_identity[*].client_id) : ""

  # The Lua filter's route metadata: the audience and identity the token is requested for. Only
  # the forwarded routes carry it (the serve routes, v1, mcp), added by an expanded list as
  # jwt_authn's requirement is, so with the switch off no route has a metadata key it did not
  # have before. A route without it (413, 404) is left alone by the Lua: no token is fetched for
  # it or attached to it.
  edge_workload_token_route_metadata = local.edge_workload_token_enabled ? [{
    filter_metadata = {
      "envoy.filters.http.lua" = {
        audience  = local.edge_workload_token_audience
        client_id = local.edge_workload_token_client_id
      }
    }
  }] : []

  # The managed identity endpoint the token is fetched through. Container Apps gives its address
  # only to the running container (IDENTITY_ENDPOINT, with IDENTITY_HEADER, the secret the
  # endpoint expects back), so the cluster's host and port are placeholders the start-up wrapper
  # (edge_workload_token_wrapper) fills from the environment; the configuration names neither,
  # and the header's value is read by the Lua at request time, never written here. Plain http to
  # the endpoint the platform runs beside the container, as the platform's SDKs call it.
  edge_identity_cluster          = "identity"
  edge_identity_host_placeholder = "__IDENTITY_ENDPOINT_HOST__"
  edge_identity_port_placeholder = "__IDENTITY_ENDPOINT_PORT__"
  edge_identity_clusters = local.edge_workload_token_enabled ? [{
    name              = local.edge_identity_cluster
    type              = "LOGICAL_DNS"
    connect_timeout   = "5s"
    dns_lookup_family = "V4_ONLY"
    load_assignment = {
      cluster_name = local.edge_identity_cluster
      endpoints = [{
        lb_endpoints = [{
          endpoint = {
            address = {
              socket_address = { address = local.edge_identity_host_placeholder, port_value = local.edge_identity_port_placeholder }
            }
          }
        }]
      }]
    }
  }] : []

  # Started by the image's entrypoint (/docker-entrypoint.sh). Started as root with ENVOY_UID not
  # "0" (ca-edge sets no env), the entrypoint ends in `exec su-exec envoy "${@}"` whatever the
  # command is, so this shell, and the Envoy it execs, run as the envoy user, as `envoy` alone
  # does (envoy v1.40.2's distribution/docker/docker-entrypoint.sh; read it again when
  # edge_default_image moves). It takes the endpoint's host and port from IDENTITY_ENDPOINT,
  # refuses to start Envoy when that is unset, not http://<host>:<port>/<path> or carries a query
  # or fragment (no fallback address, and no value the Lua's own reading of the variable would
  # refuse, on every request), puts them in place of the placeholders in the configuration it is
  # given as $1, and replaces itself with Envoy. Only host and port characters reach sed, and the
  # configuration is never parsed by the shell.
  edge_workload_token_wrapper = trimspace(<<-SH
    set -eu
    endpoint="$${IDENTITY_ENDPOINT:-}"
    case "$endpoint" in
      *[?#]*) echo "ca-edge: IDENTITY_ENDPOINT carries a query or fragment, and edge.workload_token adds its own query to the endpoint's path" >&2; exit 1 ;;
      http://*/*) ;;
      *) echo "ca-edge: edge.workload_token needs the app's managed identity endpoint, and IDENTITY_ENDPOINT is unset or not http://<host>:<port>/<path>" >&2; exit 1 ;;
    esac
    authority="$${endpoint#http://}"
    authority="$${authority%%/*}"
    host="$${authority%:*}"
    port="$${authority##*:}"
    case "$host" in
      "" | *[!A-Za-z0-9.-]*) echo "ca-edge: IDENTITY_ENDPOINT's host is not a host name or address" >&2; exit 1 ;;
    esac
    case "$port" in
      "" | *[!0-9]*) echo "ca-edge: IDENTITY_ENDPOINT names no port" >&2; exit 1 ;;
    esac
    config=$(printf '%s' "$1" | sed -e "s/${local.edge_identity_host_placeholder}/$host/" -e "s/\"${local.edge_identity_port_placeholder}\"/$port/")
    exec envoy --config-yaml "$config"
  SH
  )

  # The token swap, on a request to a route carrying the metadata above, after jwt_authn has
  # validated the caller (the filter order below):
  # - a request that already carries x-masterly-credential is refused with 400, before any fetch:
  #   the caller does not choose the credential ca-api reads as its own; one with no Authorization
  #   (which jwt_authn already refuses) is answered 401, and one with more than one Authorization
  #   header (Envoy's Lua joins their values with a comma, which no bearer or DPoP-bound token
  #   holds) is refused with 400, so the credential moved is always the one jwt_authn read;
  # - ca-edge's token for the route's audience is taken from this worker's cache, or fetched
  #   from the managed identity endpoint and cached until 5 minutes before its expires_on (each
  #   worker keeps its own Lua state, so its own cache);
  # - one request at a time fetches, per worker and audience. The fetch yields, so other requests
  #   run on the worker meanwhile, and Envoy's Lua gives them nothing to wait on: the fetching
  #   request marks the cache entry (fetching_until) just before the call and clears its own mark
  #   after it, and a request that finds the mark sends no identity request. It uses the cached
  #   token while that has not expired (a refresh), and is otherwise (a worker's first fetch)
  #   answered 503 with Retry-After: 1. The mark is a time, one second past the call's timeout
  #   in os.time()'s whole seconds, so a fetching request that never comes back to clear it (its
  #   client gone mid-call, or the call raising) holds the worker's fetches up for 6 seconds at
  #   most;
  # - a fetch that fails (the endpoint's variables unset, the call failing, no token in its
  #   answer) falls back to the token the worker still holds while that has not expired, so an
  #   error of the endpoint inside the refresh margin refuses nothing, and the next request
  #   fetches again. The time is read again for it, because the call yielded;
  # - without a token (a failed fetch on a worker that holds none, or only an expired one) the
  #   request is answered 503 with an empty body and never reaches ca-api, so the caller's token
  #   is never sent on in Authorization;
  # - after the fetch, which yields, the request headers are taken again (layered authentication
  #   §3) before the caller's Authorization value, scheme included, is moved to
  #   x-masterly-credential and Authorization set to ca-edge's token.
  # DPoP is not read or touched. Neither token nor IDENTITY_HEADER is logged or written to a header
  # anywhere else. No Lua pattern escapes are used, so the configuration keeps no '%' outside the
  # access log.
  edge_workload_token_lua = <<-LUA
    edge_workload_tokens = edge_workload_tokens or {}

    local function edge_unexpired_workload_token(cached)
      if cached.token ~= nil and os.time() < cached.expires_on then
        return cached.token
      end
      return nil
    end

    local function edge_fetch_workload_token(request_handle, audience, client_id)
      local cached = edge_workload_tokens[audience]
      if cached == nil then
        cached = {}
        edge_workload_tokens[audience] = cached
      end
      local now = os.time()
      if cached.token ~= nil and now < cached.expires_on - 300 then
        return cached.token
      end
      if cached.fetching_until ~= nil and now < cached.fetching_until then
        if cached.token ~= nil and now < cached.expires_on then
          return cached.token
        end
        return false
      end
      local endpoint = os.getenv("IDENTITY_ENDPOINT")
      local identity_header = os.getenv("IDENTITY_HEADER")
      if endpoint == nil or endpoint == "" or identity_header == nil or identity_header == "" then
        return edge_unexpired_workload_token(cached)
      end
      local authority, path = string.match(endpoint, "^http://([^/]+)(/[^?#]*)$")
      if authority == nil then
        return edge_unexpired_workload_token(cached)
      end
      local fetching_until = now + 6
      cached.fetching_until = fetching_until
      local headers, body = request_handle:httpCall("${local.edge_identity_cluster}", {
        [":method"] = "GET",
        [":path"] = path .. "?api-version=2019-08-01&resource=" .. audience .. "&client_id=" .. client_id,
        [":authority"] = authority,
        ["x-identity-header"] = identity_header,
      }, "", 5000)
      if cached.fetching_until == fetching_until then
        cached.fetching_until = nil
      end
      if headers == nil or headers[":status"] ~= "200" or body == nil then
        return edge_unexpired_workload_token(cached)
      end
      local token = string.match(body, '"access_token"[ \t\r\n]*:[ \t\r\n]*"([^"]+)"')
      local expires_on = tonumber(string.match(body, '"expires_on"[ \t\r\n]*:[ \t\r\n]*"?([0-9]+)'))
      if token == nil or expires_on == nil then
        return edge_unexpired_workload_token(cached)
      end
      cached.token = token
      cached.expires_on = expires_on
      return token
    end

    function envoy_on_request(request_handle)
      local metadata = request_handle:metadata()
      local audience = metadata:get("audience")
      local client_id = metadata:get("client_id")
      if audience == nil or client_id == nil then
        return
      end
      if request_handle:headers():get("x-masterly-credential") ~= nil then
        request_handle:respond({ [":status"] = "400" }, "")
        return
      end
      local credential = request_handle:headers():get("authorization")
      if credential == nil then
        request_handle:respond({ [":status"] = "401" }, "")
        return
      end
      if string.find(credential, ",", 1, true) ~= nil then
        request_handle:respond({ [":status"] = "400" }, "")
        return
      end
      local token = edge_fetch_workload_token(request_handle, audience, client_id)
      if token == false then
        request_handle:respond({ [":status"] = "503", ["retry-after"] = "1" }, "")
        return
      end
      if token == nil then
        request_handle:respond({ [":status"] = "503" }, "")
        return
      end
      local headers = request_handle:headers()
      headers:replace("x-masterly-credential", credential)
      headers:replace("authorization", "Bearer " .. token)
    end
  LUA

  # Both functions with the switch on, the Location rewrite alone (as before) with it off.
  edge_lua_source = local.edge_workload_token_enabled ? "${local.edge_workload_token_lua}${local.edge_location_rewrite_lua}" : local.edge_location_rewrite_lua

  # The Front Door lock (MAS-6315), on only with edge.front_door_only set. An RBAC filter, first in
  # the chain, that allows a request only when its X-Azure-FDID is exactly front_door_id: one
  # without the header, with another profile's id, or with the header sent twice (Envoy reads the
  # values joined with a comma, which equals no id) is answered 403 before the rate limiter, the
  # token check, the Lua or any route runs, so it never reaches an upstream. The match ignores
  # case, as a GUID's case carries no meaning. Nothing is exempt: the probes are TCP (below), and
  # ca-edge has no HTTP health route. Off, the configuration has no RBAC filter at all, exactly
  # as before.
  edge_front_door_only = local.edge_enabled ? var.edge.front_door_only : false
  edge_front_door_http_filters = local.edge_front_door_only && var.front_door_id != null ? [{
    name = "envoy.filters.http.rbac"
    typed_config = {
      "@type"     = "type.googleapis.com/envoy.extensions.filters.http.rbac.v3.RBAC"
      stat_prefix = "edge_front_door"
      rules = {
        action = "ALLOW"
        policies = {
          "front-door" = {
            permissions = [{
              header = {
                name         = "x-azure-fdid"
                string_match = { exact = lower(var.front_door_id), ignore_case = true }
              }
            }]
            principals = [{ any = true }]
          }
        }
      }
    }
  }] : []

  # How many X-Forwarded-For hops the connection manager trusts for the client address the
  # per-client limit keys on. One by default: the Container Apps ingress's, so the rightmost entry.
  # Two with the Front Door lock in the chain: Front Door appends the client's socket address and
  # the ingress then appends Front Door's, so the client is the second from the right. That entry
  # is Front Door's own only because the lock has refused every request Front Door did not relay;
  # without it a direct caller could write the entry itself. So it is read from the lock's filter
  # list, not from the input, and the two cannot diverge.
  edge_xff_num_trusted_hops = length(local.edge_front_door_http_filters) > 0 ? 2 : 1

  edge_forwarded_route = {
    cluster              = local.edge_upstream
    host_rewrite_literal = local.edge_upstream_host
    # No total cap: a streamed MCP or SSE response is bounded by the stream idle timeout instead of
    # Envoy's 15 s default for a route.
    timeout = "0s"
    # Two descriptors for local_ratelimit, one per entry: the credential header's value under the
    # key "token", and the client address under "remote_address". A request without the header
    # yields no token descriptor, so only the per-client limit applies to it.
    rate_limits = [
      { actions = [{ request_headers = { header_name = local.edge_credential_header, descriptor_key = "token" } }] },
      { actions = [{ remote_address = {} }] },
    ]
  }

  # Each bucket holds the limit's requests, refilled in full every interval.
  edge_rate_limit_bucket = {
    token = {
      max_tokens      = local.edge_rate_limit_per_token
      tokens_per_fill = local.edge_rate_limit_per_token
      fill_interval   = "${local.edge_rate_limit_interval_seconds}s"
    }
    client = {
      max_tokens      = local.edge_rate_limit_per_client
      tokens_per_fill = local.edge_rate_limit_per_client
      fill_interval   = "${local.edge_rate_limit_interval_seconds}s"
    }
  }

  # local_ratelimit turned on; the filter itself is off (below). Set once on the virtual host, where
  # it is one limiter, with one set of buckets, for every route without its own: v1 and the serve
  # routes, so the serve routes draw on the /v1 budget rather than adding to it. mcp carries its own
  # copy, a limiter of its own, and the 413 and 404 routes carry edge_rate_limit_off, so those
  # answers are never limited. Each descriptor has an empty value: a bucket per distinct token and
  # per distinct client address, made as they are seen. The descriptors match every forwarded
  # request (each has a client address), so the limiter's own bucket is never consumed; it is set
  # to the per-client limit regardless.
  edge_rate_limit_per_route = {
    "envoy.filters.http.local_ratelimit" = {
      "@type"     = "type.googleapis.com/envoy.extensions.filters.http.local_ratelimit.v3.LocalRateLimit"
      stat_prefix = "edge_rate_limit"
      status      = { code = "TooManyRequests" }
      filter_enabled = {
        runtime_key   = "edge_rate_limit_enabled"
        default_value = { numerator = 100, denominator = "HUNDRED" }
      }
      filter_enforced = {
        runtime_key   = "edge_rate_limit_enforced"
        default_value = { numerator = 100, denominator = "HUNDRED" }
      }
      token_bucket                        = local.edge_rate_limit_bucket.client
      always_consume_default_token_bucket = false
      descriptors = [
        { entries = [{ key = "token", value = "" }], token_bucket = local.edge_rate_limit_bucket.token },
        { entries = [{ key = "remote_address", value = "" }], token_bucket = local.edge_rate_limit_bucket.client },
      ]
      max_dynamic_descriptors = local.edge_rate_limit_max_dynamic_descriptors
      # Added to refused (429) responses only: a bucket is full again within one interval.
      response_headers_to_add = [{
        append_action = "OVERWRITE_IF_EXISTS_OR_ADD"
        header        = { key = "retry-after", value = tostring(local.edge_rate_limit_interval_seconds) }
      }]
    }
  }

  # The limiter off, on a route that answers itself: the most specific configuration wins, so these
  # routes do not take the virtual host's. Envoy requires a bucket in any route's configuration; it
  # is never consumed, as the filter is enabled for no request here.
  edge_rate_limit_off = {
    "envoy.filters.http.local_ratelimit" = {
      "@type"     = "type.googleapis.com/envoy.extensions.filters.http.local_ratelimit.v3.LocalRateLimit"
      stat_prefix = "edge_rate_limit"
      filter_enabled = {
        runtime_key   = "edge_rate_limit_off"
        default_value = { numerator = 0, denominator = "HUNDRED" }
      }
      token_bucket = local.edge_rate_limit_bucket.client
    }
  }

  # The ca-serve routes (ADR 0120 §2): the reads ADR 0112 makes replica-eligible, which the backend
  # marks x-masterly-serve and publishes as docs/contract/edge-routes.json. edge-serve-routes.json
  # pins that list at one backend release, and is read here from the module's own files: nothing is
  # fetched at plan. scripts/check_edge_serve_routes.py holds it to reads (GET, HEAD, POST) under
  # /v1/, in a character set that needs no regex escaping. Re-pinning it is an edit to the file.
  edge_serve_routes = jsondecode(file("${path.module}/edge-serve-routes.json")).routes

  # The cluster the serve routes go to, and the Host they send: ca-serve once its gate is recorded
  # (local.serve_gate_recorded, identity.tf: serve_gate_passed beside serve_image, or the release's
  # in MANIFEST.json), ca-api otherwise, exactly as before. Flipping it rolls a new ca-edge revision.
  edge_serve_cluster = local.serve_gate_recorded ? local.edge_serve_upstream : local.edge_upstream
  edge_serve_host    = local.serve_gate_recorded ? local.edge_serve_upstream_host : local.edge_upstream_host

  # One route per entry, matched on the method exactly and on the path: exactly for a literal path
  # (the query string is not part of the match), or by an anchored regex where each {var} matches
  # one segment without a ':', so GET .../{product_id} does not also match .../x:read. A request
  # that matches none of them, another method or another path, falls through to the v1 route, to
  # ca-api as before. Each route is the forwarded route with its cluster and Host set to
  # edge_serve_cluster's, so timeout and rate-limit descriptors are the v1 route's (and, below, its
  # token requirement and workload-token metadata) whichever cluster serves it.
  edge_serve_route_list = [for r in local.edge_serve_routes : {
    name = "serve-${r.method} ${r.path}"
    match = merge(
      { headers = [{ name = ":method", string_match = { exact = r.method } }] },
      concat(
        [for p in [r.path] : { path = p } if !strcontains(p, "{")],
        [for p in [r.path] : { safe_regex = { regex = "^${replace(p, "/\\{[a-z_]+\\}/", "[^/:]+")}$" } } if strcontains(p, "{")],
      )...
    )
    route = merge(local.edge_forwarded_route, { cluster = local.edge_serve_cluster, host_rewrite_literal = local.edge_serve_host })
  }]

  # With edge.jwt_authn set, each forwarded route (the serve routes, v1, mcp) also requires a
  # valid token, and with edge.workload_token set carries the Lua filter's metadata. Added by an
  # expanded list, so unset a route has no typed_per_filter_config or metadata key it did not
  # have before.
  edge_forwarded_route_extras = concat(
    [for c in local.edge_jwt_authn_per_route : { typed_per_filter_config = c }],
    [for m in local.edge_workload_token_route_metadata : { metadata = m }],
  )
  edge_serve_route_list_authn = [for r in local.edge_serve_route_list : merge(
    r,
    local.edge_forwarded_route_extras...
  )]

  # ca-api serves MCP at /mcp/ and answers a bare /mcp with a redirect. The mcp route rewrites
  # exactly /mcp (the path only; the query string is kept) so the client never sees it.
  edge_mcp_bare_path_rewrite = { pattern = { regex = "^/mcp$" }, substitution = "/mcp/" }

  # A redirect from ca-api names the host the edge sends upstream (http://ca-api, or
  # https://ca-api.<app domain>), which a client cannot reach, and so does one from ca-serve once the
  # serve routes go to it (http://ca-serve, or https://ca-serve.<app domain>): each cluster's host is
  # in the origin list, ca-serve's only with its gate recorded. The response filter turns such a
  # Location, scheme and host in any case and with an optional port, into a reference relative
  # to the edge. A result that would start with // or /\ (another host), or a malformed port, has
  # the Location removed rather than sent on with the upstream host. A Location whose host only
  # starts with the upstream host (http://ca-api.evil) is another host and is left as it was, like
  # any other Location. Headers only: no body is read, so nothing is buffered.
  edge_location_rewrite_lua = <<-LUA
    function envoy_on_response(response_handle)
      local headers = response_handle:headers()
      local location = headers:get("location")
      if location == nil then
        return
      end
      local lowered = string.lower(location)
      local rest = nil
      for _, origin in ipairs({ ${join(", ", flatten([for u in local.edge_upstreams : ["\"http://${lower(u.host)}\"", "\"https://${lower(u.host)}\""]]))} }) do
        if string.sub(lowered, 1, #origin) == origin then
          rest = string.sub(location, #origin + 1)
          break
        end
      end
      if rest == nil then
        return
      end
      local had_port = false
      if string.sub(rest, 1, 1) == ":" then
        had_port = true
        local i = 2
        while i <= #rest and string.byte(rest, i) >= 48 and string.byte(rest, i) <= 57 do
          i = i + 1
        end
        rest = string.sub(rest, i)
      end
      local first = string.sub(rest, 1, 1)
      if rest == "" or first == "?" or first == "#" then
        rest = "/" .. rest
      elseif first ~= "/" then
        if had_port then
          headers:remove("location")
        end
        return
      end
      local second = string.byte(rest, 2)
      if second == 47 or second == 92 then
        headers:remove("location")
        return
      end
      headers:replace("location", rest)
    end
  LUA

  # The whole Envoy bootstrap, passed to Envoy in the container's args (below). Nothing in it is
  # secret, and nothing in it may be: it is visible in the plan and on the app's revision.
  edge_envoy_config = {
    static_resources = {
      listeners = [{
        name = "ingress"
        address = {
          socket_address = { address = "0.0.0.0", port_value = local.edge_port }
        }
        filter_chains = [{
          filters = [{
            name = "envoy.filters.network.http_connection_manager"
            typed_config = {
              "@type"             = "type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager"
              stat_prefix         = "edge"
              codec_type          = "AUTO"
              stream_idle_timeout = local.edge_stream_idle_timeout

              # The client address the per-client limit keys on. The Container Apps ingress in
              # front of the edge appends the caller's address to X-Forwarded-For; trusting exactly
              # that one hop makes the rightmost entry the client address. Trusting more would let
              # a caller pick its address by sending its own X-Forwarded-For, and trusting none
              # would give every caller the ingress's address, and one shared bucket. With
              # edge.front_door_only it trusts Front Door's hop too (edge_xff_num_trusted_hops).
              # The header reaches ca-api as it arrived (skip_xff_append), as does the caller's
              # request id.
              use_remote_address           = true
              xff_num_trusted_hops         = local.edge_xff_num_trusted_hops
              skip_xff_append              = true
              preserve_external_request_id = true

              # Route on the normalized path, so /v1/../internal is matched as /internal (and
              # answered 404) rather than forwarded under /v1. An encoded slash or backslash is
              # refused rather than guessed at.
              normalize_path                   = true
              merge_slashes                    = true
              path_with_escaped_slashes_action = "REJECT_REQUEST"

              # x_ms_client_principal would reach an application server that folds underscores
              # into hyphens as the header removed below: drop every header with an underscore.
              common_http_protocol_options = {
                headers_with_underscores_action = "DROP_HEADER"
              }

              # One JSON line per request on stdout, which the environment ships to the workspace.
              # The path without its query string, and no Authorization, cookie or other request
              # header that can carry a credential.
              access_log = [{
                name = "envoy.access_loggers.stdout"
                typed_config = {
                  "@type" = "type.googleapis.com/envoy.extensions.access_loggers.stream.v3.StdoutAccessLog"
                  log_format = {
                    json_format = {
                      start_time            = "%START_TIME%"
                      method                = "%REQ(:METHOD)%"
                      path                  = "%REQ_WITHOUT_QUERY(:PATH)%"
                      protocol              = "%PROTOCOL%"
                      response_code         = "%RESPONSE_CODE%"
                      response_code_details = "%RESPONSE_CODE_DETAILS%"
                      response_flags        = "%RESPONSE_FLAGS%"
                      bytes_received        = "%BYTES_RECEIVED%"
                      bytes_sent            = "%BYTES_SENT%"
                      duration_ms           = "%DURATION%"
                      upstream_host         = "%UPSTREAM_HOST%"
                      request_id            = "%REQ(X-REQUEST-ID)%"
                      user_agent            = "%REQ(USER-AGENT)%"
                    }
                    formatters = [{
                      name = "envoy.formatter.req_without_query"
                      typed_config = {
                        "@type" = "type.googleapis.com/envoy.extensions.formatter.req_without_query.v3.ReqWithoutQuery"
                      }
                    }]
                  }
                }
              }]

              route_config = {
                name                      = "edge"
                request_headers_to_remove = local.edge_stripped_request_headers
                virtual_hosts = [{
                  name    = "edge"
                  domains = ["*"]

                  # Bounds what Envoy holds for a retry; the request body itself streams through.
                  # request_body_buffer_limit replaces per_request_buffer_limit_bytes, deprecated
                  # since Envoy 1.36.
                  request_body_buffer_limit = local.edge_max_request_body_bytes

                  # The rate limiter for every route without its own: v1 and the serve routes,
                  # one limiter and one /v1 budget between them.
                  typed_per_filter_config = local.edge_rate_limit_per_route

                  # First match wins. A declared body over the limit is refused before routing,
                  # without buffering it (no buffer filter). The range's end is exclusive and
                  # is the int64 maximum, quoted so it does not pass through a double on the
                  # way to the proto. A value of 19 digits or more (10^18 and up, including
                  # what does not fit an int64 and so never matches a range) is refused by the
                  # second route. Then the serve routes, then /v1 and /mcp (and paths under
                  # them, not /v1x) go to ca-api, and everything else is answered here.
                  routes = concat(
                    [
                      {
                        name = "request-too-large"
                        match = {
                          prefix = "/"
                          headers = [{
                            name        = "content-length"
                            range_match = { start = local.edge_max_request_body_bytes + 1, end = "9223372036854775807" }
                          }]
                        }
                        direct_response         = { status = 413 }
                        typed_per_filter_config = local.edge_rate_limit_off
                      },
                      {
                        name = "request-too-large-beyond-int64"
                        match = {
                          prefix = "/"
                          headers = [{
                            name         = "content-length"
                            string_match = { safe_regex = { regex = "^[0-9]{19,}$" } }
                          }]
                        }
                        direct_response         = { status = 413 }
                        typed_per_filter_config = local.edge_rate_limit_off
                      },
                    ],
                    local.edge_serve_route_list_authn,
                    [
                      merge(
                        {
                          name  = "v1"
                          match = { path_separated_prefix = "/v1" }
                          route = local.edge_forwarded_route
                        },
                        local.edge_forwarded_route_extras...
                      ),
                      merge(
                        {
                          name                    = "mcp"
                          match                   = { path_separated_prefix = "/mcp" }
                          route                   = merge(local.edge_forwarded_route, { regex_rewrite = local.edge_mcp_bare_path_rewrite })
                          typed_per_filter_config = merge(local.edge_rate_limit_per_route, local.edge_jwt_authn_per_route...)
                        },
                        [for m in local.edge_workload_token_route_metadata : { metadata = m }]...
                      ),
                      {
                        name                    = "not-found"
                        match                   = { prefix = "/" }
                        direct_response         = { status = 404 }
                        typed_per_filter_config = local.edge_rate_limit_off
                      },
                    ],
                  )
                }]
              }

              # With edge.front_door_only set, the Front Door lock before everything, so a request
              # Front Door did not relay is refused before it is counted, checked or routed. Then
              # the rate limiter, off here (Envoy enables it for no request unless told to)
              # and turned on by the virtual host's configuration and mcp's own; with
              # edge.jwt_authn set, the token validation, so a caller is limited before its token
              # is checked; then the Lua filter: the Location rewrite (response headers only, no
              # body) and, with edge.workload_token set, the token swap, which so runs only on a
              # request jwt_authn has passed and after the per-token limit has keyed on the
              # caller's own token; the router last.
              http_filters = concat(
                local.edge_front_door_http_filters,
                [
                  {
                    name = "envoy.filters.http.local_ratelimit"
                    typed_config = {
                      "@type"     = "type.googleapis.com/envoy.extensions.filters.http.local_ratelimit.v3.LocalRateLimit"
                      stat_prefix = "edge_rate_limit"
                    }
                  },
                ],
                local.edge_jwt_authn_http_filters,
                [
                  {
                    name = "envoy.filters.http.lua"
                    typed_config = {
                      "@type"             = "type.googleapis.com/envoy.extensions.filters.http.lua.v3.Lua"
                      default_source_code = { inline_string = local.edge_lua_source }
                    }
                  },
                  {
                    name = "envoy.filters.http.router"
                    typed_config = {
                      "@type" = "type.googleapis.com/envoy.extensions.filters.http.router.v3.Router"
                    }
                  },
                ],
              )
            }
          }]
        }]
      }]

      # One cluster per upstream (edge_upstreams: ca-api, then ca-serve with its gate recorded).
      # merge() with an expanded list: the transport socket is added only across environments,
      # and the default cluster has no transport_socket key at all. With edge.jwt_authn set, the
      # signing keys' cluster follows, and with edge.workload_token set the managed identity
      # endpoint's.
      clusters = concat([for u in local.edge_upstreams : merge(
        {
          name              = u.name
          type              = "LOGICAL_DNS"
          connect_timeout   = "5s"
          dns_lookup_family = "V4_ONLY"
          load_assignment = {
            cluster_name = u.name
            endpoints = [{
              lb_endpoints = [{
                endpoint = {
                  address = {
                    socket_address = { address = u.host, port_value = local.edge_upstream_port }
                  }
                }
              }]
            }]
          }
        },
        [for socket in u.transport_socket : { transport_socket = socket }]...
      )], local.edge_jwks_clusters, local.edge_identity_clusters)
    }
  }
}

module "edge_identity" {
  source = "./modules/user-assigned-identity"
  count  = local.edge_enabled ? 1 : 0

  name                = "id-${var.name_prefix}-edge"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# Pull only, and only on the install's registry: the edge's image on any other registry needs no
# grant. Created only with acr_id; otherwise grant it out of band (edge_identity_principal_id).
# None with registry_identity_id: ca-edge then pulls as that identity, which the caller grants.
resource "azurerm_role_assignment" "acr_pull_edge" {
  count = local.edge_image_on_registry && local.acr_pull_own_identities ? 1 : 0

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = module.edge_identity[0].principal_id
}

resource "azurerm_container_app" "edge" {
  count = local.edge_enabled ? 1 : 0

  name                         = "ca-edge"
  resource_group_name          = azurerm_resource_group.aca.name
  container_app_environment_id = local.edge_environment_id
  revision_mode                = "Single"

  # Its own identity, and the caller's pull identity (registry_identity_id) when it pulls from the
  # install's registry with one.
  identity {
    type         = "UserAssigned"
    identity_ids = local.edge_image_on_registry && local.registry_identity_id != null ? [module.edge_identity[0].id, local.registry_identity_id] : [module.edge_identity[0].id]
  }

  dynamic "registry" {
    for_each = local.edge_image_on_registry ? [1] : []
    content {
      server               = local.registry_server
      identity             = local.edge_registry_token ? null : (local.registry_identity_id != null ? local.registry_identity_id : module.edge_identity[0].id)
      username             = local.edge_registry_token ? local.registry_username : null
      password_secret_name = local.edge_registry_token ? local.registry_password_secret_name : null
    }
  }

  # The registry token's password, in the token mode only, and read by the registry block alone.
  # With the vault, a reference ca-edge's own identity resolves, granted on that one secret
  # (kv_secrets_user_edge); without it, the value, as on the other apps.
  dynamic "secret" {
    for_each = local.edge_registry_token ? [local.registry_password_secret_name] : []
    content {
      name                = secret.value
      identity            = var.enable_key_vault ? module.edge_identity[0].id : null
      key_vault_secret_id = var.enable_key_vault ? azurerm_key_vault_secret.install[secret.value].versionless_id : null
      value               = var.enable_key_vault ? null : local.registry_password
    }
  }

  # Public, HTTPS only (Azure redirects http:// to https://), and only from the allowlist. Empty
  # means UNRESTRICTED in Azure, so the precondition below refuses it.
  ingress {
    external_enabled           = true
    target_port                = local.edge_port
    allow_insecure_connections = false

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }

    dynamic "ip_security_restriction" {
      for_each = local.edge_allowed_cidrs
      content {
        name             = "allow-${ip_security_restriction.key}"
        ip_address_range = ip_security_restriction.value
        action           = "Allow"
      }
    }
  }

  template {
    min_replicas = local.edge_min_replicas
    max_replicas = 3

    container {
      name   = "ca-edge"
      image  = local.edge_image
      cpu    = 0.25
      memory = "0.5Gi"

      # The bootstrap travels in args, which are part of the revision template: a change to the
      # configuration rolls a new revision, as a change of image does. args, not command: a command
      # would replace the image's entrypoint (/docker-entrypoint.sh), which drops from root to the
      # unprivileged envoy user before starting Envoy, and the public proxy would run as root.
      # With edge.workload_token set, the entrypoint starts the wrapper instead, as the envoy user
      # too (its `exec su-exec envoy "${@}"` does not look at the command; see
      # edge_workload_token_wrapper), which fills in the identity endpoint's address and execs
      # Envoy; the configuration is its positional parameter, so the shell never parses it.
      args = local.edge_workload_token_enabled ? ["/bin/sh", "-c", local.edge_workload_token_wrapper, "sh", jsonencode(local.edge_envoy_config)] : ["envoy", "--config-yaml", jsonencode(local.edge_envoy_config)]

      # TCP probes on the listener port, stated rather than left to Azure's defaults so they are
      # tuned and tested. TCP, not HTTP, on purpose: an HTTP probe needs a health route on the
      # public listener or Envoy's admin interface, and either is an unauthenticated surface on
      # the allowlisted ingress. Neither exists, so the route list stays as it is.
      #
      # Liveness restarts a replica whose listener has stopped accepting connections: a probe
      # every 10 s, 3 failures in a row (30 s) before the restart.
      liveness_probe {
        transport               = "TCP"
        port                    = local.edge_port
        interval_seconds        = 10
        failure_count_threshold = 3
      }

      # Readiness keeps a replica out of rotation until the listener is up; a failure never
      # restarts it. The failure budget is generous (10 s apart, 10 failures, about 100 s after a
      # 5 s initial delay) so a slow Envoy start does not leave the app unready.
      readiness_probe {
        transport               = "TCP"
        port                    = local.edge_port
        interval_seconds        = 10
        failure_count_threshold = 10
        initial_delay           = 5
      }
    }
  }

  tags = local.tags

  lifecycle {
    # Only Azure's back-fill of "Consumption" on apps in VNet-integrated environments. The image is
    # NOT ignored: nothing but this configuration moves it.
    ignore_changes = [workload_profile_name]

    # Threat: the published edge serves plain HTTP, so a bearer token crosses the network in
    # clear. The ingress above states it; this holds it there.
    postcondition {
      condition     = !self.ingress[0].external_enabled || !self.ingress[0].allow_insecure_connections
      error_message = "ca-edge is published and must redirect http:// to https://, not serve it: allow_insecure_connections must be false."
    }

    precondition {
      condition     = length(local.edge_allowed_cidrs) > 0 && !local.allowlist_admits_everyone.edge
      error_message = "edge with an empty ingress_allowed_cidrs (or edge_ingress_allowed_cidrs), or one that admits every address (0.0.0.0/0, or ranges that together cover the whole IPv4 space), would publish ca-edge, and /v1 and /mcp behind it, to the whole internet: an empty list means UNRESTRICTED in Azure, not deny-all. List the CIDRs that may reach it (the networks your SDK and MCP clients call from), or leave edge unset."
    }

    # Threat: a widened or mistyped issuer list. The edge trusts one issuer, the install's Entra
    # tenant; a second entry, another identity provider or a multitenant authority would let
    # tokens from outside the install through.
    precondition {
      condition     = !local.edge_jwt_authn_enabled ? true : local.edge_jwt_authn_tenant != null
      error_message = "edge.jwt_authn trusts exactly one issuer, the install's Entra tenant: oidc_allowed_issuers must be the single entry https://login.microsoftonline.com/<tenant GUID>/v2.0, with no comma. Set oidc_tenant_id (which sets it) and leave oidc_allowed_issuers unset, or leave edge.jwt_authn unset."
    }

    # Threat: keys from anywhere but that tenant. A token signed by a key the edge was pointed at
    # would validate, whoever signed it.
    precondition {
      condition     = !local.edge_jwt_authn_enabled ? true : (local.edge_jwt_authn_expected_jwks_uri != null && local.oidc_jwks_uri == local.edge_jwt_authn_expected_jwks_uri)
      error_message = "edge.jwt_authn fetches the signing keys from oidc_jwks_uri, which must be the trusted tenant's own: https://login.microsoftonline.com/<the tenant in oidc_allowed_issuers>/discovery/v2.0/keys. Set oidc_tenant_id (which sets it) and leave oidc_jwks_uri unset, or leave edge.jwt_authn unset."
    }

    # Threat: the edge and ca-api disagreeing on the audiences. With trusted_issuer set the edge
    # takes ca-api's; a different edge.jwt_authn.audiences would be silently ignored, so it is
    # refused rather than read. GUIDs compare without case, as Entra does not care how they are
    # written.
    precondition {
      condition = !local.edge_jwt_authn_enabled ? true : (
        local.trusted_issuer_audiences == null ? true : (
          var.edge.jwt_authn.audiences == null ? true : (
            toset([for a in var.edge.jwt_authn.audiences : lower(a)]) == toset([for a in local.trusted_issuer_audiences : lower(a)])
          )
        )
      )
      error_message = "With trusted_issuer set, ca-edge accepts exactly the audiences ca-api trusts your tenant's tokens for: oidc_audience for the REST API and trusted_issuer.mcp.audience for the MCP server. edge.jwt_authn.audiences names a different set. Leave it out, and the module uses those two, or list exactly those two (in any order and case)."
    }

    # Threat: ca-edge's workload token, a credential to ca-api, attached to a caller nothing has
    # validated. The swap runs only after jwt_authn, so it needs jwt_authn.
    precondition {
      condition     = !local.edge_workload_token_enabled ? true : local.edge_jwt_authn_enabled
      error_message = "edge.workload_token sends ca-edge's own workload-identity token to ca-api, which the edge may attach only to a caller whose token it has validated itself: set edge.jwt_authn as well, or leave edge.workload_token unset."
    }

    # The token is requested for builtin_auth.client_id, the audience only ca-api's gate with its
    # workload trust admits (builtin-auth.tf, local.workload_trust_enabled).
    precondition {
      condition     = !local.edge_workload_token_enabled ? true : local.workload_trust_enabled
      error_message = "edge.workload_token requests ca-edge's token for builtin_auth.client_id, which only ca-api's built-in authentication admits: set builtin_auth and builtin_auth_api = true in the same apply, or leave edge.workload_token unset."
    }

    # Threat: a Front Door lock with no id to lock to, which would leave ca-edge open while the
    # configuration said it was locked.
    precondition {
      condition     = !local.edge_front_door_only ? true : var.front_door_id != null
      error_message = "edge.front_door_only makes ca-edge refuse every request whose X-Azure-FDID is not front_door_id, which is null: set front_door_id to your Front Door profile's id (az afd profile show -g <group> --profile-name <name> --query frontDoorId -o tsv), or leave edge.front_door_only unset."
    }
  }

  depends_on = [
    azurerm_role_assignment.acr_pull_edge,
    # In the token mode with the vault, its read of registry-password through the vault's private
    # path, before the first revision resolves the reference.
    azurerm_role_assignment.kv_secrets_user_edge,
    azurerm_private_endpoint.key_vault,
    azurerm_private_dns_zone_virtual_network_link.key_vault,
    azurerm_private_endpoint.registry,
    azurerm_private_dns_zone_virtual_network_link.registry,
    # With egress_firewall, the first pull takes the firewall's route, as on the api.
    azurerm_subnet_route_table_association.aca,
    azurerm_subnet_route_table_association.environment,
    time_sleep.environment_move["edge"],
  ]
}

output "edge_url" {
  value = !local.edge_enabled ? null : (
    local.edge_custom_domain ? "https://${local.edge_custom_hostname}" : "https://${azurerm_container_app.edge[0].ingress[0].fqdn}"
  )
  description = "ca-edge's base URL, the address for the Python SDK and MCP clients (subject to the ingress IP allowlist): /v1 and /mcp under it reach ca-api. https://<hostname> with edge_custom_domain, the Container Apps FQDN otherwise. Null unless edge is set. On an internal environment (aca_internal_load_balancer) it is reachable from the VNet, not the internet."
}

output "edge_identity_principal_id" {
  value       = one(module.edge_identity[*].principal_id)
  description = "Principal (object) id of ca-edge's own user-assigned identity (id-<prefix>-edge), with edge set; null otherwise. It needs AcrPull only when edge.image is on the install's registry and acr_id and registry_identity_id are left null; grant it there. It holds no other role."
}

# ca-edge on the frontend's Front Door allowlist with no lock of its own: Front Door's addresses
# are shared by every profile in Azure, so any profile can relay to /v1 and /mcp. A warning, not a
# refusal, as a plan that is open this way was valid before the check existed.
check "edge_shares_a_front_door_allowlist_unchecked" {
  assert {
    condition     = !(local.edge_enabled && var.front_door_id != null && var.edge_ingress_allowed_cidrs == null && !local.edge_front_door_only)
    error_message = "front_door_id is set and ca-edge is published on ingress_allowed_cidrs, the frontend's Front Door allowlist, without a Front Door lock of its own: Front Door's addresses are shared by every profile in Azure, so any profile, anyone's, can relay to /v1 and /mcp. Set edge.front_door_only = true if SDK and MCP clients reach ca-edge through your profile, or give ca-edge its own allowlist with edge_ingress_allowed_cidrs if they reach it directly."
  }
}
