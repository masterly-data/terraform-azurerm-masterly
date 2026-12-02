output "version" {
  value       = local.version
  description = "The manifest release the channel resolved to, as a bare semver. Null when the channel has no release (\"previous\" with no older release free of a known_issue)."
}

output "images" {
  value = {
    api      = local.api_image
    frontend = local.frontend_image
    serve    = local.serve_image
  }
  description = "The api, frontend and serve image references: an image set explicitly as given, otherwise <registry>/release/<role>@<digest> for the channel's release, or <registry>/release/<role>:<tag> when that release records no digest. serve is optional: null unless serve_image is set or the release names images.serve, in which case it is <registry>/release/serve@<digest> with no tag fallback. A null serve never refuses the plan; only api and frontend do."

  precondition {
    condition     = local.api_image != null && local.frontend_image != null
    error_message = "release_channel = \"${var.channel}\" resolves to no release in this module version's MANIFEST.json, so api_image and frontend_image have no default. Set release_channel = \"stable\", or set api_image and frontend_image."
  }
}

output "serve_gate_passed" {
  value       = local.serve_gate_passed
  description = "True when the channel's release names images.serve and records serve_gate_passed = true, the release's record that its serve image passed its gate (ADR 0124 D7), and serve_image is not set. Null otherwise: a release with no serve image or no recorded gate, and any explicit serve_image, which the release's gate does not cover."
}
