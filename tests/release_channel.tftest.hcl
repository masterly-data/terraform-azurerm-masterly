# The release channel's choice of the default images, against a synthetic release manifest — no
# provider, no cloud access.
#
# The runs in registry.tftest.hcl prove the root module resolves "stable" and "previous" against its
# real MANIFEST.json, and that only the digest differs between them. These prove what the shipped
# manifest never reaches: a release that records no digests, so its reference is pinned by the tag
# of the image it names; a channel that resolves to no release, which refuses the plan unless both
# images are set explicitly; and the ordering of versions as semver, not as text.

variables {
  registry = "registry.example.invalid"

  # 1.1.0 is the newest release and records no digests. Its only older release carries a
  # known_issue, so "previous" has no release here.
  manifest = {
    schema_version = 1
    latest         = "1.1.0"
    releases = {
      "1.0.0" = {
        images      = { api = "registry.example.invalid/api:v1.0.0", frontend = "registry.example.invalid/frontend:v2.0.0" }
        digests     = { api = "sha256:1111111111111111111111111111111111111111111111111111111111111111", frontend = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
        known_issue = "A synthetic fault, so that \"previous\" skips this release."
      }
      "1.1.0" = {
        images = { api = "registry.example.invalid/api:v1.1.0", frontend = "registry.example.invalid/frontend:v2.1.0" }
      }
    }
  }

  # A manifest whose `latest`, "0.10.0", sorts BEFORE both older releases as text ("0.10.0" <
  # "0.9.0" < "0.9.1"): ordered as text, nothing would be older than latest and "previous" would
  # resolve to nothing. Ordered as versions, 0.9.1 is the newest older release, and its
  # known_issue makes 0.9.0 the answer.
  ordered_manifest = {
    schema_version = 1
    latest         = "0.10.0"
    releases = {
      "0.9.0" = {
        images  = { api = "registry.example.invalid/api:v0.9.0", frontend = "registry.example.invalid/frontend:v0.9.0" }
        digests = { api = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", frontend = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" }
      }
      "0.9.1" = {
        images      = { api = "registry.example.invalid/api:v0.9.1", frontend = "registry.example.invalid/frontend:v0.9.1" }
        digests     = { api = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc", frontend = "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd" }
        known_issue = "A synthetic fault, so that \"previous\" skips this release."
      }
      "0.10.0" = {
        images  = { api = "registry.example.invalid/api:v0.10.0", frontend = "registry.example.invalid/frontend:v0.10.0" }
        digests = { api = "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", frontend = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff" }
      }
    }
  }

  # 2.0.0 names a serve image and records its digest; 1.9.0, older and free of a known_issue, names
  # none but carries a stray digests.serve, which alone resolves nothing.
  serve_manifest = {
    schema_version = 1
    latest         = "2.0.0"
    releases = {
      "1.9.0" = {
        images  = { api = "registry.example.invalid/api:v1.9.0", frontend = "registry.example.invalid/frontend:v1.9.0" }
        digests = { api = "sha256:3333333333333333333333333333333333333333333333333333333333333333", frontend = "sha256:4444444444444444444444444444444444444444444444444444444444444444", serve = "sha256:5555555555555555555555555555555555555555555555555555555555555555" }
      }
      "2.0.0" = {
        images  = { api = "registry.example.invalid/api:v2.0.0", frontend = "registry.example.invalid/frontend:v2.0.0", serve = "registry.example.invalid/release/serve:v2.0.0" }
        digests = { api = "sha256:6666666666666666666666666666666666666666666666666666666666666666", frontend = "sha256:7777777777777777777777777777777777777777777777777777777777777777", serve = "sha256:8888888888888888888888888888888888888888888888888888888888888888" }
      }
    }
  }

  # serve_manifest with serve_gate_passed = true on both releases: 2.0.0 names images.serve, so its
  # gate counts; 1.9.0 names no serve image, so its gate covers nothing.
  gated_serve_manifest = {
    schema_version = 1
    latest         = "2.0.0"
    releases = {
      "1.9.0" = {
        images            = { api = "registry.example.invalid/api:v1.9.0", frontend = "registry.example.invalid/frontend:v1.9.0" }
        digests           = { api = "sha256:3333333333333333333333333333333333333333333333333333333333333333", frontend = "sha256:4444444444444444444444444444444444444444444444444444444444444444", serve = "sha256:5555555555555555555555555555555555555555555555555555555555555555" }
        serve_gate_passed = true
      }
      "2.0.0" = {
        images            = { api = "registry.example.invalid/api:v2.0.0", frontend = "registry.example.invalid/frontend:v2.0.0", serve = "registry.example.invalid/release/serve:v2.0.0" }
        digests           = { api = "sha256:6666666666666666666666666666666666666666666666666666666666666666", frontend = "sha256:7777777777777777777777777777777777777777777777777777777777777777", serve = "sha256:8888888888888888888888888888888888888888888888888888888888888888" }
        serve_gate_passed = true
      }
    }
  }
}

# A release that names no serve image resolves none, and api and frontend resolve as before. The
# plan is not refused for it.
run "a_release_without_serve_resolves_a_null_serve_image" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    channel = "stable"
  }

  assert {
    condition = (
      output.images.serve == null &&
      output.images.api == "registry.example.invalid/release/api:v1.1.0" &&
      output.images.frontend == "registry.example.invalid/release/frontend:v2.1.0"
    )
    error_message = "A release that names no images.serve must resolve a null serve image and leave api and frontend as they were."
  }
}

# A stray digests.serve without images.serve resolves nothing.
run "a_stray_serve_digest_without_images_serve_resolves_nothing" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest = var.serve_manifest
    channel  = "previous"
  }

  assert {
    condition = (
      output.version == "1.9.0" &&
      output.images.serve == null &&
      output.images.api == "registry.example.invalid/release/api@sha256:3333333333333333333333333333333333333333333333333333333333333333"
    )
    error_message = "A digests.serve with no images.serve must not resolve a serve image."
  }
}

# A release that names images.serve with digests.serve resolves release/serve@<digest>, never a tag.
run "a_release_naming_serve_resolves_it_by_digest" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest = var.serve_manifest
    channel  = "stable"
  }

  assert {
    condition = (
      output.images.serve == "registry.example.invalid/release/serve@sha256:8888888888888888888888888888888888888888888888888888888888888888" &&
      output.images.api == "registry.example.invalid/release/api@sha256:6666666666666666666666666666666666666666666666666666666666666666" &&
      output.images.frontend == "registry.example.invalid/release/frontend@sha256:7777777777777777777777777777777777777777777777777777777777777777"
    )
    error_message = "A release naming images.serve must resolve <registry>/release/serve@<digests.serve>, with api and frontend unchanged."
  }
}

# serve_image is used as given, over the release's own.
run "an_explicit_serve_image_is_used_as_given" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest    = var.serve_manifest
    channel     = "stable"
    serve_image = "registry.example.invalid/serve:v9.9.9"
  }

  assert {
    condition = (
      output.images.serve == "registry.example.invalid/serve:v9.9.9" &&
      output.images.api == "registry.example.invalid/release/api@sha256:6666666666666666666666666666666666666666666666666666666666666666"
    )
    error_message = "serve_image must be used as given."
  }
}

# A release that records no digests is pinned by the tag of the image it names, still under
# release/<role> on the selected registry.
run "a_release_without_digests_is_pinned_by_its_tag" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    channel = "stable"
  }

  assert {
    condition = (
      output.version == "1.1.0" &&
      output.images.api == "registry.example.invalid/release/api:v1.1.0" &&
      output.images.frontend == "registry.example.invalid/release/frontend:v2.1.0"
    )
    error_message = "A release with no digests must resolve to <registry>/release/<role>:<tag>, with the tag of the image the release names."
  }
}

# "previous" with no older release free of a known_issue resolves to nothing, and the plan is
# refused because the apps would have no image.
run "a_channel_with_no_release_and_no_explicit_images_is_refused" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    channel = "previous"
  }

  expect_failures = [output.images]
}

# The same channel plans when both images are set explicitly: they are used as given, and the
# version reports that the channel resolved to no release.
run "a_channel_with_no_release_uses_the_explicit_images" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    channel        = "previous"
    api_image      = "registry.example.invalid/api:v9.9.9"
    frontend_image = "registry.example.invalid/frontend:v9.9.9"
  }

  assert {
    condition = (
      output.version == null &&
      output.images.api == "registry.example.invalid/api:v9.9.9" &&
      output.images.frontend == "registry.example.invalid/frontend:v9.9.9"
    )
    error_message = "With both images set explicitly, a channel that resolves to no release must plan with those images and report no version."
  }
}

# "previous" is the newest release older than `latest` with no known_issue, ordered by semver:
# both older releases sort after "0.10.0" as text (and would make "previous" resolve to nothing),
# 0.9.1 is skipped for its known_issue, and 0.9.0 is the answer.
run "previous_skips_a_known_issue_and_orders_versions_as_semver" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest = var.ordered_manifest
    channel  = "previous"
  }

  assert {
    condition = (
      output.version == "0.9.0" &&
      output.images.api == "registry.example.invalid/release/api@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" &&
      output.images.frontend == "registry.example.invalid/release/frontend@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    )
    error_message = "\"previous\" must skip a release with a known_issue and order versions as semver, not as text."
  }
}

# The module stands on its own: it refuses a channel it does not know, as the root module does.
run "an_unknown_channel_is_refused" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    channel = "canary"
  }

  expect_failures = [var.channel]
}

# A release naming images.serve and recording serve_gate_passed = true resolves the gate as true.
run "a_release_recording_the_serve_gate_resolves_it_true" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest = var.gated_serve_manifest
    channel  = "stable"
  }

  assert {
    condition = (
      output.serve_gate_passed == true &&
      output.images.serve == "registry.example.invalid/release/serve@sha256:8888888888888888888888888888888888888888888888888888888888888888"
    )
    error_message = "A release naming images.serve with serve_gate_passed = true must resolve serve_gate_passed to true, for its own serve image."
  }
}

# A release naming images.serve without the key records no gate: null, never false or true.
run "a_release_without_the_serve_gate_resolves_it_null" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest = var.serve_manifest
    channel  = "stable"
  }

  assert {
    condition     = output.serve_gate_passed == null && output.images.serve != null
    error_message = "A release that does not record serve_gate_passed must resolve it to null."
  }
}

# The release's gate covers the release's own images.serve only: an explicit serve_image never
# inherits it.
run "an_explicit_serve_image_does_not_inherit_the_release_gate" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest    = var.gated_serve_manifest
    channel     = "stable"
    serve_image = "registry.example.invalid/serve:v9.9.9"
  }

  assert {
    condition     = output.serve_gate_passed == null && output.images.serve == "registry.example.invalid/serve:v9.9.9"
    error_message = "With serve_image set, the release's serve_gate_passed must not apply: serve_gate_passed must be null."
  }
}

# A gate on a release that names no images.serve covers nothing.
run "a_serve_gate_on_a_release_without_serve_resolves_null" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest = var.gated_serve_manifest
    channel  = "previous"
  }

  assert {
    condition     = output.version == "1.9.0" && output.serve_gate_passed == null && output.images.serve == null
    error_message = "serve_gate_passed on a release that names no images.serve must resolve to null."
  }
}

# Only the literal true counts: a string "true" records no gate.
run "a_string_serve_gate_resolves_null" {
  command = plan

  module {
    source = "./modules/release-channel"
  }

  variables {
    manifest = {
      schema_version = 1
      latest         = "2.0.0"
      releases = {
        "2.0.0" = {
          images            = { api = "registry.example.invalid/api:v2.0.0", frontend = "registry.example.invalid/frontend:v2.0.0", serve = "registry.example.invalid/release/serve:v2.0.0" }
          digests           = { api = "sha256:6666666666666666666666666666666666666666666666666666666666666666", frontend = "sha256:7777777777777777777777777777777777777777777777777777777777777777", serve = "sha256:8888888888888888888888888888888888888888888888888888888888888888" }
          serve_gate_passed = "true"
        }
      }
    }
    channel = "stable"
  }

  assert {
    condition     = output.serve_gate_passed == null
    error_message = "A serve_gate_passed that is the string \"true\" must not count as the gate: serve_gate_passed must be null."
  }
}
