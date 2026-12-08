"""The release manifest is the one place a module version and its image pair are written down.

Five stale-version cards landed in a single week (MAS-199, MAS-222..225), every one of them the
same defect: a version that exists in one place got retyped in another, and the copy went stale
because nothing connected the two. MAS-227 diagnosed it; this is the first half of the fix —
`MANIFEST.json` states, per published module version, the `api` and `frontend` images that
version was released against, and `CHANGELOG.md` states what changed. ADR 0062 (amended
2026-09-09) settled that the MODULE version is the one customer-facing version, so the manifest
is keyed by it.

A manifest nobody is forced to update is a documented good intention, so this script is the
forcing function, and CI runs it three times over:

  * on every pull request and push to main — the manifest, the changelog and the README must
    agree with each other, so the release commit that bumps them is validated BEFORE it merges,
    the newest release must bump the module at least as far as it bumps either image (ADR 0062,
    amended 2026-10-05), and no script the module ships may hand-type a module version in its
    header (MAS-479);
  * on a tag push (`--tag vX.Y.Z`) — the tag must be the manifest's `latest` and must have a
    changelog entry, so a tag cut without them turns the release build red immediately;
  * before either, as `--selftest` — synthetic trees prove the check still rejects a missing,
    malformed or mis-tagged release, so a detector that has quietly stopped detecting fails
    loudly instead of passing this repo for the wrong reason.

The release-cut commit merges to `main` BEFORE its tag exists, and the tag is a later, separate
step (ADR 0106: the merged commit is a release candidate, tested before it is published). So the
pull-request and push checks never ask whether a version's tag, or its images' tags, have been
published: an entry nobody has tagged yet is exactly what a release-cut pull request carries.
Only `--tag` ties the manifest to a tag. With `--published-tags`, which `cut-release` passes
before it creates a tag, it also refuses a tag whose commit lists another version that has no
tag yet, so the file at every tag still lists only published versions.

A release entry may carry `digests`, the `api` and `frontend` image digests of the release
candidate. Offline, which is all CI ever is here, the check proves their shape: both images
present, each a `sha256:` digest, none for an image the entry does not name, and no digest given
for two images. Whether a digest is what its image tag's build actually resolves to is a registry
question, and this script makes no network call. `--observed-digests FILE` answers it from a file
of digests someone read from the registry, and refuses any disagreement naming both digests.
CI does not run that mode; whoever cuts the release runs it, with the digests they observed.

A release entry records `api_claims_version`: the licence claims version its `api` image verifies
(ADR 0013, amended 2026-10-06), which the module reads at plan time to refuse a licence whose
signed floor that image would refuse at startup. Entries cut before the field existed omit it and
read as 0, the version every `api` image released before it verifies. Once one release carries it,
every newer release must, so a release cut without it fails here; and it never decreases as the
`api` image moves forward, because a build never forgets a claims version an older build knew.

The manifest's `image_floors` states, per app, the oldest image an install can run and the image
tags that have no published image (MAS-1793). The README's prose about them is rendered from it
like the release table, and no release may name an image below its app's floor or a tag listed
as having no image: a release recorded against either contradicts the floor. The exception is a
release older than the newest whose entry records a `known_issue`: it was cut against an image
that later proved never to have been published, and says so. The newest release has no exception.

Every image a release names lives under `release/<image>`, for example
`masterly.azurecr.io/release/api:<tag>`: the repository the release images are published to, and
the one the module's own default image references name. An image under any other repository,
such as the `masterly.azurecr.io/api:<tag>` path images were pushed to before, is refused. There
are two exceptions, both for the api and frontend images only, never a per-role one. The first is
the release whose image names a tag `image_floors` lists as unpublished: that image was never
pushed anywhere, so no `release/` copy of it can exist, and its entry is left as it was cut. The
second is a release older than the newest whose entry records a `known_issue` and whose api or
frontend image is the image's own repository at the registry root (`<registry>/api:<tag>`): its
build was pushed only there, unsigned, and never copied under `release/`, and the entry says so.
No other repository (`candidate/api`, `mirror/api`) and never the newest release.

A release entry may record `edge_image`, the module's default ca-edge image for that release: one
full reference, `registry/repository:tag@sha256:<64 lowercase hex>`, outside `images` and
`digests` because it is upstream's Envoy image and not published under `release/`. A tag with no
digest, or any other shape, is refused. With `--tag`, the newest release's `edge_image`, when it
records one, must equal `edge_default_image` in the tree's `edge.tf`; an `edge.tf` whose default
cannot be read is refused rather than passed. And when `edge.tf` pins Masterly's copy under
`release/edge`, the newest release must record it: `edge_image` is what cut-release's registry
check (check_release_images.py) reads, so a tag that leaves it out would pin an image nobody
checked exists. Only on a tag: between releases `edge.tf` may move on.

A release entry may record `serve_gate_passed`, which says the release's serve image passed its
gate (ADR 0124 D7: the authorization-equivalence and /v1 compatibility tests). Only the JSON literal
`true` is accepted, and only on an entry that names `images.serve`; `false`, a string such as
`"true"`, a number such as `1`, or a gate on an entry with no serve image is refused. A release
whose serve image has not passed leaves the key out.

The shape the manifest guarantees to whoever parses it — field by field, and what may change
without warning — is `docs/release-manifest.md`. That document and this script move together.

It parses both sides. It transcribes nothing: every version and image string it compares is read
out of `MANIFEST.json` or out of the file being checked. A checker carrying its own copy of the
value would be the very defect it exists to catch.

Run:
    python3 scripts/check_release_manifest.py            # check (what CI runs)
    python3 scripts/check_release_manifest.py --write    # regenerate README.md from the manifest
    python3 scripts/check_release_manifest.py --tag vX.Y.Z
    python3 scripts/check_release_manifest.py --tag vX.Y.Z --published-tags tags.txt
    python3 scripts/check_release_manifest.py --observed-digests observed.json
    python3 scripts/check_release_manifest.py --selftest  # the check still rejects bad releases

`observed.json` maps each image reference of the newest release to the digest the registry
resolves it to, for example `{"<registry>/release/api:<tag>": "sha256:<64 hex>", ...}` with one
key per image the entry names. `az acr repository show --name <registry> --image
release/api:<tag> --query digest -o tsv` or `docker buildx imagetools inspect
<registry>/release/api:<tag>` reads one.

Paths are overridable through the environment (`RELEASE_MANIFEST_PATH`, `RELEASE_CHANGELOG_PATH`,
`RELEASE_README_PATH`), which is how the check is exercised against a mutated copy of the tree
before it is trusted in CI.
"""

from __future__ import annotations

import argparse
import copy
import difflib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

MANIFEST_PATH = Path(os.environ.get("RELEASE_MANIFEST_PATH", REPO_ROOT / "MANIFEST.json"))
CHANGELOG_PATH = Path(os.environ.get("RELEASE_CHANGELOG_PATH", REPO_ROOT / "CHANGELOG.md"))
README_PATH = Path(os.environ.get("RELEASE_README_PATH", REPO_ROOT / "README.md"))
# Where a change's changelog fragment lives until the release-preparation commit folds it.
CHANGELOG_DIR = Path(os.environ.get("RELEASE_CHANGELOG_DIR", REPO_ROOT / "changelog.d"))
FRAGMENT_PLACEHOLDERS = {"README.md", ".gitkeep"}
# The tree whose shipped scripts are scanned for a hand-typed version (see check_script_banners).
MODULE_ROOT = Path(os.environ.get("RELEASE_MODULE_ROOT", REPO_ROOT))

# The schema version this script — and docs/release-manifest.md, the contract other repos read
# the manifest against — knows how to speak. Bumping the manifest without bumping both is how a
# consumer starts parsing a shape nobody promised it, so the check refuses the mismatch.
SCHEMA_VERSION = 1

SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
TAG_RE = re.compile(r"^v(\d+\.\d+\.\d+)$")
IMAGE_RE = re.compile(r"^(?P<registry>[^/\s]+)/(?P<repo>[^:\s]+):(?P<tag>[^\s\"]+)$")
DIGEST_RE = re.compile(r"^sha256:[0-9a-f]{64}$")

# A release entry's `edge_image`: the module's default ca-edge image, a third-party image that is
# not published under release/, so it is recorded whole and pinned by digest. The shape is edge.tf's
# edge.image validation with the tag made mandatory: the tag says which version a reader is looking
# at, the digest is what cannot be moved after review. ASCII, as Terraform's RE2 reads \w and \s.
EDGE_IMAGE_FORM = "registry/repository:tag@sha256:<64 lowercase hex>"
_EDGE_IMAGE_NAME = r"(?:[^\s/@]*[.:][^\s/@]*|localhost)(?:/[^\s/:@]+)+:\w[\w.-]{0,127}"
EDGE_IMAGE_RE = re.compile(rf"^{_EDGE_IMAGE_NAME}@sha256:[0-9a-f]{{64}}$", re.ASCII)
EDGE_IMAGE_TAG_ONLY_RE = re.compile(rf"^{_EDGE_IMAGE_NAME}$", re.ASCII)
# edge.tf's pinned default, the value the newest release's `edge_image` is compared with on a tag.
EDGE_DEFAULT_IMAGE_RE = re.compile(r'^\s*edge_default_image\s*=\s*"([^"]*)"\s*$', re.MULTILINE)

# The README lines that restate a manifest fact. Each keeps everything up to the opening quote —
# the HCL blocks in the README are aligned, and a rewrite must not disturb that.
# Either form is recognised so a README written with a range is rewritten, not missed; the
# README is always rendered with the exact version (pin_guidance says why).
VERSION_PIN_RE = re.compile(r'^(?P<head>\s*version\s*=\s*)"(?:~>\s*\d+\.\d+|\d+\.\d+\.\d+)"\s*$')
IMAGE_PIN_RE = re.compile(r'^(?P<head>\s*(?P<name>api_image|frontend_image)\s*=\s*)"[^"]*"\s*$')

BEGIN_MARKER = "<!-- release-manifest:begin -->"
END_MARKER = "<!-- release-manifest:end -->"

# The README's pin guidance names real constraints, so it is generated too: typed by hand, the
# example versions in it would be right until the next minor and wrong after it.
PINS_BEGIN_MARKER = "<!-- release-manifest:pins:begin -->"
PINS_END_MARKER = "<!-- release-manifest:pins:end -->"

# Each image's floor, and the image tags with no published image, are the manifest's
# `image_floors`; the README's prose about them is generated so it cannot drift from it (MAS-1793).
FLOORS_BEGIN_MARKER = "<!-- release-manifest:floors:begin -->"
FLOORS_END_MARKER = "<!-- release-manifest:floors:end -->"

# Which manifest image a README `<name>_image` line takes its value from.
IMAGE_INPUTS = {"api_image": "api", "frontend_image": "frontend"}

# The closed set of image keys a release entry's `images` may carry. api and frontend are required;
# the per-role images are optional, and an entry naming any of them records `digests`, because a
# per-role image is pinned by digest and never by a movable tag alone.
PER_ROLE_IMAGES = ("migrate", "worker_core", "worker_integration", "serve")
IMAGE_ROLES = (*IMAGE_INPUTS.values(), *PER_ROLE_IMAGES)

# The path every release image is published under: `<registry>/release/<image>:<tag>`.
RELEASE_PATH = "release"


class CheckFailed(Exception):
    """A problem worth failing the build over, phrased for whoever has to fix it."""


def semver(version: str) -> tuple[int, int, int]:
    match = SEMVER_RE.match(version)
    if not match:
        raise CheckFailed(f"{version!r} is not an X.Y.Z version")
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def load_manifest() -> dict:
    """`MANIFEST.json`, checked for the shape every consumer of it is entitled to assume."""
    try:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise CheckFailed(
            f"{MANIFEST_PATH} is missing. Every published module version needs an entry there; "
            f"see 'Cutting a release' in the README."
        ) from None
    except json.JSONDecodeError as exc:
        raise CheckFailed(f"{MANIFEST_PATH} is not valid JSON: {exc}") from None

    for key in ("schema_version", "module", "latest", "releases"):
        if key not in manifest:
            raise CheckFailed(f"{MANIFEST_PATH} has no {key!r} key")

    if manifest["schema_version"] != SCHEMA_VERSION:
        raise CheckFailed(
            f"{MANIFEST_PATH}: 'schema_version' is {manifest['schema_version']!r}, but this "
            f"repo speaks version {SCHEMA_VERSION}. The manifest is a published contract "
            f"(docs/release-manifest.md) that masterly-web and an install's own tooling parse — "
            f"a shape change ships with this script and that document, or consumers are reading "
            f"a shape nobody promised them."
        )
    if not isinstance(manifest["module"], str) or not manifest["module"]:
        raise CheckFailed(f"{MANIFEST_PATH}: 'module' must be the registry source string")

    releases = manifest["releases"]
    if not isinstance(releases, dict) or not releases:
        raise CheckFailed(f"{MANIFEST_PATH}: 'releases' must be a non-empty object keyed by version")

    for version, entry in releases.items():
        where = f"{MANIFEST_PATH}: release {version}"
        semver(version)
        if not isinstance(entry, dict):
            raise CheckFailed(f"{where} is not an object")
        date = entry.get("date")
        if not isinstance(date, str) or not DATE_RE.match(date):
            raise CheckFailed(f"{where} has no YYYY-MM-DD 'date'")
        images = entry.get("images")
        if not isinstance(images, dict):
            raise CheckFailed(f"{where} has no 'images' object")
        for name in images:
            if name not in IMAGE_ROLES:
                raise CheckFailed(
                    f"{where}: 'images' names {name!r}, which is not an image role. The allowed "
                    f"set is {', '.join(IMAGE_ROLES)}; any other key is a misspelt or invented "
                    f"role that code iterating 'images' could later pull."
                )
        for name in IMAGE_ROLES:
            if name not in images and name not in IMAGE_INPUTS.values():
                continue
            value = images.get(name)
            if not isinstance(value, str):
                raise CheckFailed(f"{where} names no {name!r} image")
            if "@sha256:" in value:
                raise CheckFailed(
                    f"{where}: the {name!r} image is {value!r}, which has a digest inside it. "
                    f"The digest belongs in 'digests.{name}', and the image value is "
                    f"<registry>/{RELEASE_PATH}/{name}:<tag>."
                )
            parsed = IMAGE_RE.match(value)
            if not parsed:
                raise CheckFailed(f"{where}: {value!r} is not registry/repository:tag")
            if parsed.group("repo").rsplit("/", 1)[-1] != name:
                raise CheckFailed(
                    f"{where}: the {name!r} image is {value!r}, whose repository is not {name!r}. "
                    f"A pair swapped in the manifest is worse than no manifest."
                )
        named_per_role = [name for name in PER_ROLE_IMAGES if name in images]
        if named_per_role and "digests" not in entry:
            raise CheckFailed(
                f"{where} names the {' and '.join(repr(n) for n in named_per_role)} "
                f"{'images' if len(named_per_role) > 1 else 'image'} but records no 'digests'. A per-role image is a tag alone otherwise, and a tag can "
                f"be moved to another build; record 'digests.<role>' for every image, copied from "
                f"the backend release record."
            )
        if "digests" in entry:
            check_digest_shape(where, images, entry["digests"])
        if "api_claims_version" in entry:
            value = entry["api_claims_version"]
            if isinstance(value, bool) or not isinstance(value, int) or value < 0:
                raise CheckFailed(
                    f"{where}: 'api_claims_version' is {value!r}, which is not a non-negative "
                    f"integer. It is the licence claims version the release's api image verifies: "
                    f"CLAIMS_VERSION in that image's licence verify half, or 0 for a build that "
                    f"predates it."
                )
        if "known_issue" in entry:
            value = entry["known_issue"]
            if not isinstance(value, str) or not value.strip():
                raise CheckFailed(
                    f"{where}: 'known_issue' is {value!r}, which is not a non-empty string. It "
                    f"says, in plain text for people, what is wrong with the release and which "
                    f"release to move to."
                )
        if "edge_image" in entry:
            check_edge_image_shape(where, entry["edge_image"])
        if "serve_gate_passed" in entry:
            # `is True`, not `== True`: 1 == True in Python, and "true" is a string. The key is a
            # trust switch, so only the JSON literal true is accepted.
            value = entry["serve_gate_passed"]
            if value is not True:
                raise CheckFailed(
                    f"{where}: 'serve_gate_passed' is {value!r}, which is not true. It is "
                    f"recorded only once the release's serve image has passed its gate (ADR 0124 "
                    f"D7), as the JSON literal true; a release whose serve image has not passed "
                    f"leaves the key out."
                )
            if "serve" not in images:
                raise CheckFailed(
                    f"{where}: 'serve_gate_passed' is true, but the release names no 'serve' "
                    f"image. The gate is recorded for the release's own images.serve, so a "
                    f"release without one has nothing that could have passed it."
                )

    latest = manifest["latest"]
    if latest not in releases:
        raise CheckFailed(f"{MANIFEST_PATH}: 'latest' is {latest!r}, which has no release entry")
    newest = max(releases, key=semver)
    if latest != newest:
        raise CheckFailed(
            f"{MANIFEST_PATH}: 'latest' is {latest!r} but {newest!r} is the highest version "
            f"present. Bumping one without the other is how the copy goes stale."
        )
    return manifest


def check_edge_image_shape(where: str, value) -> None:
    """A release's `edge_image` is one full image reference, tagged and pinned by digest.

    It is not an `images` role: the Envoy image is upstream's, not published under release/, so
    the release/<role> path rule and `digests` do not describe it. What consumers are told to pull
    must still be a reference nobody can move after review, and so a tag alone is refused.
    """
    if not isinstance(value, str):
        raise CheckFailed(
            f"{where}: 'edge_image' is {value!r}, which is not a string. It is the module's "
            f"default ca-edge image for the release, written {EDGE_IMAGE_FORM}."
        )
    # fullmatch, not match: `$` alone also matches before a trailing newline, and RE2's does not.
    if EDGE_IMAGE_TAG_ONLY_RE.fullmatch(value):
        raise CheckFailed(
            f"{where}: 'edge_image' is {value!r}, which names a tag but no digest. A tag can be "
            f"moved to different content after review; record the @sha256 digest too, as "
            f"{EDGE_IMAGE_FORM}, the way edge.tf pins edge_default_image."
        )
    if not EDGE_IMAGE_RE.fullmatch(value):
        raise CheckFailed(
            f"{where}: 'edge_image' is {value!r}, which is not a full image reference of the "
            f"form {EDGE_IMAGE_FORM}: a registry, a repository, a tag and a sha256 digest of 64 "
            f"lowercase hex characters, the way edge.tf pins edge_default_image."
        )


def check_digest_shape(where: str, images: dict, digests: object) -> None:
    """A release entry's optional `digests`: one sha256 digest per image the entry names.

    `digests` records the release candidate (ADR 0106): the exact `api` and `frontend` builds the
    release-cut commit was tested with. It is optional, because releases cut before it existed
    have none and inventing one now would be a retyped value. When present it is complete, since a
    candidate with one image pinned by digest and the other by tag alone is not one combination.
    """
    if not isinstance(digests, dict):
        raise CheckFailed(
            f"{where}: 'digests' must be an object naming each image's digest, like 'images'"
        )
    for name in digests:
        if name not in images:
            raise CheckFailed(
                f"{where}: 'digests' names {name!r}, an image the entry's 'images' does not name. "
                f"A digest is the build of one of the entry's own images, never an extra one."
            )
    for name in images:
        if name not in digests:
            raise CheckFailed(
                f"{where}: 'digests' has no {name!r} digest. A candidate is the module commit "
                f"and every image it names, so the digests are recorded for all of them or none."
            )
    for name, value in digests.items():
        if not isinstance(value, str) or not DIGEST_RE.match(value):
            raise CheckFailed(
                f"{where}: the {name!r} digest is {value!r}, which is not 'sha256:' followed by "
                f"64 lowercase hex characters, the form a registry reports a digest in."
            )
    repeated = sorted(n for n in digests if list(digests.values()).count(digests[n]) > 1)
    if repeated:
        raise CheckFailed(
            f"{where}: the {' and '.join(repr(n) for n in repeated)} images have the same digest, "
            f"{digests[repeated[0]]}. Two different images cannot be one build; one of them was "
            f"copied into the wrong key."
        )


def check_observed_digests(manifest: dict, observed_path: Path) -> None:
    """The newest release's digests are what its image tags resolved to, as someone observed.

    The comparison needs a registry read, which this script never makes. The caller makes it
    and passes the result as a file, so the check itself stays offline and testable. Every image
    the newest release names must have an observation, and each must equal the recorded digest.
    """
    version = manifest["latest"]
    entry = manifest["releases"][version]
    where = f"{MANIFEST_PATH.name}: release {version}"
    if "digests" not in entry:
        raise CheckFailed(
            f"{where} records no 'digests', so there is nothing to compare {observed_path} with. "
            f"Add the candidate's digests to the entry first."
        )
    try:
        observed = json.loads(observed_path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise CheckFailed(f"{observed_path} is missing") from None
    except json.JSONDecodeError as exc:
        raise CheckFailed(f"{observed_path} is not valid JSON: {exc}") from None
    if not isinstance(observed, dict):
        raise CheckFailed(
            f"{observed_path} must be an object mapping each image reference to its digest"
        )

    for name, recorded in entry["digests"].items():
        image = entry["images"][name]
        seen = observed.get(image)
        if seen is None:
            raise CheckFailed(
                f"{observed_path} has no digest for {image}, the {name!r} image of {version}. "
                f"Observe every image the release names; an unobserved one is unverified."
            )
        if not isinstance(seen, str) or not DIGEST_RE.match(seen):
            raise CheckFailed(
                f"{observed_path}: the digest observed for {image} is {seen!r}, which is not "
                f"'sha256:' followed by 64 lowercase hex characters."
            )
        if seen != recorded:
            raise CheckFailed(
                f"{where}: the {name!r} digest disagrees with its tag's build. "
                f"{MANIFEST_PATH.name} records {recorded}, but {image} resolves to {seen} "
                f"(observed in {observed_path}). The release would ship a different build from "
                f"the one recorded as its candidate: record the digest that was tested, or "
                f"name the tag that build carries."
            )


# How far a version moved, as a rank: a release that moves nothing ranks 0, a patch 1, a minor 2,
# a major 3. The module's rank must be at least the larger of its images' ranks.
BUMP_NAMES = {0: "no change", 1: "patch", 2: "minor", 3: "major"}


def bump(before: tuple[int, int, int], after: tuple[int, int, int]) -> int:
    """The rank of the most significant component that differs between two versions."""
    for rank, (old, new) in zip((3, 2, 1), zip(before, after)):
        if old != new:
            return rank
    return 0


def image_version(where: str, image: str) -> tuple[int, int, int]:
    """The `vX.Y.Z` (or `X.Y.Z`) tag of a `registry/repository:tag` image, as a version."""
    tag = IMAGE_RE.match(image).group("tag")  # load_manifest has already proved the shape
    match = SEMVER_RE.match(tag.removeprefix("v"))
    if not match:
        raise CheckFailed(
            f"{where}: the image {image!r} has the tag {tag!r}, which is not a vX.Y.Z version. "
            f"The size of a module release is checked against the size of its image bumps, so "
            f"the newest release and the one before it have to name versioned image tags."
        )
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def check_bump(manifest: dict) -> None:
    """The newest release bumps the module at least as far as it bumps either image.

    ADR 0062, amended 2026-10-05: a module release bumps at least as far as the larger of the
    api and frontend image bumps between its manifest entry and the previous version's. So a
    module patch moves its images by patches at most, and a customer who takes module patches
    only (`~> X.Y.0`) never receives an image minor through one. The comparison is between
    `latest` and the release just below it; released entries are never rewritten, so the
    newest pair is the one a release commit can still change (a `known_issue` may be added to an
    older entry, and nothing else).
    """
    releases = manifest["releases"]
    if len(releases) < 2:
        return
    ordered = sorted(releases, key=semver)
    previous, newest = ordered[-2], ordered[-1]
    module_rank = bump(semver(previous), semver(newest))

    image_bumps = []
    for name in IMAGE_INPUTS.values():
        before = image_version(f"{MANIFEST_PATH.name}: release {previous}",
                               releases[previous]["images"][name])
        after = image_version(f"{MANIFEST_PATH.name}: release {newest}",
                              releases[newest]["images"][name])
        image_bumps.append((bump(before, after), name, before, after))

    image_rank, name, before, after = max(image_bumps, key=lambda item: item[0])
    if module_rank >= image_rank:
        return
    described = "; ".join(
        f"{n} {'.'.join(map(str, b))} -> {'.'.join(map(str, a))}: {BUMP_NAMES[r]}"
        for r, n, b, a in image_bumps
    )
    raise CheckFailed(
        f"{MANIFEST_PATH.name}: module {previous} -> {newest} is a {BUMP_NAMES[module_rank]} "
        f"bump, but the {name} image moves by a {BUMP_NAMES[image_rank]} "
        f"({'.'.join(map(str, before))} -> {'.'.join(map(str, after))}). A module release bumps "
        f"at least as far as the larger of its image bumps ({described}), so a customer pinned "
        f"to module patches never receives an image {BUMP_NAMES[image_rank]} through one. "
        f"Release this as a {BUMP_NAMES[image_rank]} of the module, or name image versions that "
        f"move no further than a {BUMP_NAMES[module_rank]}."
    )


def check_claims_versions(manifest: dict) -> None:
    """Every release from the first that records `api_claims_version` records it, and it never
    falls as the api image moves forward.

    The module refuses at plan a licence whose signed claims floor is above the pinned api image's
    claims version (ADR 0013, amended 2026-10-06, point 5), and that comparison reads this field.
    A release cut without it would read as 0 and refuse every licence with a floor, so a release
    newer than one that records it must record it too. A release cut before the field existed
    reads as 0, which is what every api image released before it verifies.
    """
    releases = manifest["releases"]
    ordered = sorted(releases, key=semver)
    carrying = [version for version in ordered if "api_claims_version" in releases[version]]
    if not carrying:
        raise CheckFailed(
            f"{MANIFEST_PATH.name}: no release records 'api_claims_version'. The newest release "
            f"must: it is what the module compares a licence's claims floor with at plan time."
        )
    for version in ordered[ordered.index(carrying[0]):]:
        if "api_claims_version" not in releases[version]:
            raise CheckFailed(
                f"{MANIFEST_PATH.name}: release {version} records no 'api_claims_version', but "
                f"release {carrying[0]} before it does, so every release from it on must. Record "
                f"the licence claims version the release's api image "
                f"({releases[version]['images']['api']}) verifies: CLAIMS_VERSION in that "
                f"image's licence verify half at its tag, or 0 for a build that predates it."
            )

    # Ordered by the api image's own version, not the module's: the claims version belongs to the
    # build. Two releases on one api tag record one build, so they must agree too.
    by_image = []
    for version in ordered:
        tag = IMAGE_RE.match(releases[version]["images"]["api"]).group("tag")
        match = SEMVER_RE.match(tag.removeprefix("v"))
        if match:
            image = tuple(int(part) for part in match.groups())
            by_image.append((image, releases[version].get("api_claims_version", 0), version))
    by_image.sort(key=lambda item: item[0])
    for (image_a, claims_a, version_a), (image_b, claims_b, version_b) in zip(
        by_image, by_image[1:]
    ):
        if claims_b < claims_a or (image_a == image_b and claims_a != claims_b):
            raise CheckFailed(
                f"{MANIFEST_PATH.name}: release {version_b} records api_claims_version "
                f"{claims_b} for api {'.'.join(map(str, image_b))}, but release {version_a} "
                f"records {claims_a} for api {'.'.join(map(str, image_a))}. A build never "
                f"forgets a claims version an older build verified, and one build has one "
                f"claims version, so one of the two is wrong."
            )


def check_image_floors(manifest: dict) -> None:
    """`image_floors` is well formed, and no release names an image below its floor or a tag that
    has no published image.

    A floor is the oldest image of one app an install can run: an older build misbehaves in a way
    no plan can see. `unpublished` lists tags at or above the floor that have no image in the
    registry, so a pin naming one fails at pull. Both are stated once, in the manifest, and the
    README's prose about them is rendered from it (MAS-1793). A release recorded as tested against
    an image below its app's floor, or against a tag with no image, contradicts the floor, so one
    of the two is wrong and the check refuses both. The one exception: a release older than the
    newest may name a tag with no image when its entry records a `known_issue`, because such a
    release was cut against an image that later proved never to have been published. The newest
    release may not, with or without one.
    """
    where = f"{MANIFEST_PATH.name}: 'image_floors'"
    floors = manifest.get("image_floors")
    if not isinstance(floors, dict) or not floors:
        raise CheckFailed(
            f"{where} is missing or empty. It states the oldest image of each app an install can "
            f"run, and the image tags that have no published image. The README's floor prose is "
            f"rendered from it, so it is the one place those facts are written down."
        )
    parsed: dict[str, tuple[tuple[int, int, int], list[str]]] = {}
    for name, floor in floors.items():
        here = f"{where}[{name!r}]"
        if not isinstance(floor, dict):
            raise CheckFailed(f"{here} is not an object")
        minimum = floor.get("minimum")
        if not isinstance(minimum, str) or not TAG_RE.match(minimum):
            raise CheckFailed(f"{here} has no 'minimum' image tag of the form vX.Y.Z")
        below = floor.get("below_minimum")
        if not isinstance(below, str) or not below.strip():
            raise CheckFailed(
                f"{here} has no 'below_minimum': what an image older than {minimum} does wrong. "
                f"It is the reason the floor exists, and the README states it."
            )
        unpublished = floor.get("unpublished", [])
        if not isinstance(unpublished, list) or not all(
            isinstance(tag, str) and TAG_RE.match(tag) for tag in unpublished
        ):
            raise CheckFailed(f"{here}: 'unpublished' must be a list of vX.Y.Z image tags")
        if len(set(unpublished)) != len(unpublished):
            raise CheckFailed(f"{here}: 'unpublished' lists a tag more than once")
        parsed[name] = (semver(minimum.removeprefix("v")), unpublished)

    for version in sorted(manifest["releases"], key=semver):
        images = manifest["releases"][version]["images"]
        for name, (minimum, unpublished) in parsed.items():
            image = images.get(name)
            if not isinstance(image, str):
                continue
            here = f"{MANIFEST_PATH.name}: release {version} names {image}"
            tag = IMAGE_RE.match(image).group("tag")  # load_manifest has already proved the shape
            if tag in unpublished:
                entry = manifest["releases"][version]
                if version == manifest["latest"]:
                    raise CheckFailed(
                        f"{here}, but 'image_floors' lists {name} {tag} as having no published "
                        f"image. The newest release is what an install is told to pin, and a "
                        f"release cannot have been tested against an image nobody can pull, so "
                        f"one of the two is wrong (a 'known_issue' does not excuse the newest)."
                    )
                if "known_issue" not in entry:
                    raise CheckFailed(
                        f"{here}, but 'image_floors' lists {name} {tag} as having no published "
                        f"image. An older release may name such a tag only when its entry "
                        f"records a 'known_issue' saying so; add one, or fix the floor, as "
                        f"one of the two is wrong."
                    )
            match = SEMVER_RE.match(tag.removeprefix("v"))
            if not match:
                raise CheckFailed(
                    f"{here}, whose tag is not a vX.Y.Z version, so it cannot be compared with "
                    f"the {name} floor {floors[name]['minimum']} in 'image_floors'."
                )
            if tuple(int(part) for part in match.groups()) < minimum:
                raise CheckFailed(
                    f"{here}, which is below the {name} floor {floors[name]['minimum']} in "
                    f"'image_floors'. {_article(name).capitalize()} {name} image older than "
                    f"the floor {floors[name]['below_minimum']}, so a release recorded against one "
                    f"contradicts the floor, and one of the two is wrong."
                )


def check_release_paths(manifest: dict) -> None:
    """Every image a release names is a `release/<image>` reference.

    The release images are published under `<registry>/release/<image>`, and that is the path the
    module's default image references name, so a release entry naming any other repository points
    an install that copies its pair at a path the release was never published to. There are two
    exceptions, for the api and frontend images only; a per-role image is checked in every entry.

    - A release that names a tag `image_floors` lists as unpublished: that image was never pushed
      under any path, so no `release/` copy of it can exist and its entry stays as it was cut.
      `check_image_floors` has already confined such a release to an older one with a
      `known_issue`.
    - A release older than the newest whose entry records a `known_issue` may name its api or
      frontend image at the registry root, as `<registry>/<image>:<tag>`: its build was pushed
      only there, unsigned, and the entry warns of it. The repository must be exactly `<image>`,
      so `candidate/api` or `mirror/api` is still refused, and the newest release, the one the
      stable channel resolves, never has the exception.
    """
    floors = manifest["image_floors"]
    for version in sorted(manifest["releases"], key=semver):
        entry = manifest["releases"][version]
        images = entry["images"]
        at_root_allowed = version != manifest["latest"] and "known_issue" in entry
        never_published = [
            name for name, image in images.items()
            if isinstance(image, str) and IMAGE_RE.match(image)
            and IMAGE_RE.match(image).group("tag") in floors.get(name, {}).get("unpublished", [])
        ]
        for name, image in images.items():
            if never_published and name not in PER_ROLE_IMAGES:
                continue
            parsed = IMAGE_RE.match(image) if isinstance(image, str) else None
            expected = f"{RELEASE_PATH}/{name}"
            if parsed and parsed.group("repo") == expected:
                continue
            if (at_root_allowed and name not in PER_ROLE_IMAGES
                    and parsed and parsed.group("repo") == name):
                continue
            raise CheckFailed(
                f"{MANIFEST_PATH.name}: release {version} names {image!r} as its {name!r} image, "
                f"which is not a {RELEASE_PATH}/<image> reference: its repository should be "
                f"{expected!r}, as in <registry>/{expected}:<tag>. Release images are published "
                f"under {RELEASE_PATH}/, and the module's default image references name that "
                f"path, so an entry naming another one tells an install to pull from a path the "
                f"release was not published to."
            )


def check_changelog(manifest: dict) -> None:
    """Every released version in the manifest has a changelog section, dated the same day."""
    try:
        changelog = CHANGELOG_PATH.read_text(encoding="utf-8")
    except FileNotFoundError:
        raise CheckFailed(f"{CHANGELOG_PATH} is missing") from None

    lines = changelog.split("\n")
    unreleased = [
        index for index, line in enumerate(lines)
        if re.match(r"^##\s*\[?Unreleased\]?", line, re.IGNORECASE)
    ]
    if not unreleased:
        raise CheckFailed(
            f"{CHANGELOG_PATH} has no 'Unreleased' section. The heading stays, empty, so the "
            f"fold (scripts/fold_changelog.py) has a place to put a release below."
        )
    body: list[str] = []
    for line in lines[unreleased[0] + 1:]:
        if re.match(r"^## ", line) or re.match(r"^\[[^\]]+\]:\s", line):
            break
        body.append(line)
    if any(line.strip() for line in body):
        raise CheckFailed(
            f"{CHANGELOG_PATH.name} has an entry under 'Unreleased'. A change adds a fragment, "
            f"changelog.d/<short-name>.md, and the release-preparation commit folds the "
            f"fragments into the version's section (scripts/fold_changelog.py). Move the entry "
            f"into a fragment: two changes that both edit this section conflict."
        )

    dated = {
        match.group("version"): match.group("date")
        for match in re.finditer(
            r"^##\s*\[?(?P<version>\d+\.\d+\.\d+)\]?\s*-\s*(?P<date>\d{4}-\d{2}-\d{2})\s*$",
            changelog,
            re.MULTILINE,
        )
    }
    for version, entry in manifest["releases"].items():
        if version not in dated:
            raise CheckFailed(
                f"{CHANGELOG_PATH} has no '## [{version}] - {entry['date']}' section, but "
                f"{MANIFEST_PATH.name} publishes {version}. A release ships both or neither."
            )
        if dated[version] != entry["date"]:
            raise CheckFailed(
                f"{version} is dated {dated[version]} in {CHANGELOG_PATH.name} and "
                f"{entry['date']} in {MANIFEST_PATH.name}."
            )


def release_table(manifest: dict) -> list[str]:
    """The README's tested-combination table, rendered from the manifest — newest release first."""
    lines = [
        "| Module version | `api_image` | `frontend_image` | Released |",
        "|---|---|---|---|",
    ]
    for version in sorted(manifest["releases"], key=semver, reverse=True):
        entry = manifest["releases"][version]
        images = entry["images"]
        lines.append(
            f"| `{version}` | `{images['api']}` | `{images['frontend']}` | {entry['date']} |"
        )
    return lines


def pin_guidance(manifest: dict) -> list[str]:
    """The README's paragraph on choosing a `version` constraint, for the manifest's `latest`."""
    latest = manifest["latest"]
    major, minor, _ = semver(latest)
    line = f"{major}.{minor}"
    lines = [
        f'Pin the exact version, as the examples on this page do (`version = "{latest}"`).',
        "Terraform does not lock module versions: `.terraform.lock.hcl` records providers only, so",
        "with a range every fresh `terraform init` (a new laptop, a CI runner, a clean clone) takes",
        "the newest release the range admits. With an exact version your configuration is the",
        "record of what the install runs, and an upgrade is a reviewed one-line change.",
        f'If you do want a range, `version = "~> {line}.0"` takes patches of {line} only: releases',
        "that add no capability, no new input or required setting and no database migration.",
        f'`version = "~> {line}"` also takes every later {major}.x minor.',
    ]
    if major == 0:
        lines.append("Before 1.0.0 a minor may carry a breaking change, listed under its own heading")
        lines.append("in the changelog, so read it before you take one.")
    lines.append("[Versioning](#versioning) says what each kind of release promises.")
    return lines


def _article(word: str) -> str:
    return "an" if word[:1].lower() in "aeiou" else "a"


def floor_prose(manifest: dict) -> list[str]:
    """The README's statement of each image's floor, and of the tags with no published image."""
    floors = manifest["image_floors"]
    # The two apps the README pins first, in that order, then any other the manifest names.
    names = [name for name in IMAGE_INPUTS.values() if name in floors]
    names += sorted(name for name in floors if name not in names)
    lines = [
        "Each app has a floor: the oldest image an install can run. Below it the image misbehaves",
        "in a way no plan can see, so never pin an image older than its floor, whichever release",
        "you start from. The floors, and the image tags that have no published image, are the",
        "manifest's `image_floors`:",
        "",
    ]
    for name in names:
        floor = floors[name]
        lines.append(
            f"- {_article(name).capitalize()} `{name}` image older than `{floor['minimum']}` "
            f"{floor['below_minimum']}."
        )
        unpublished = sorted(floor.get("unpublished", []), key=lambda tag: semver(tag[1:]))
        if unpublished:
            tags = ", ".join(f"`{tag}`" for tag in unpublished)
            one = len(unpublished) == 1
            lines.append(
                f"- The `{name}` {'tag' if one else 'tags'} {tags} {'has' if one else 'have'} "
                f"no published image."
            )
    return lines


def _replace_region(body: str, begin: str, end: str, content: list[str], what: str) -> str:
    """`body` with the one region between `begin` and `end` replaced by `content`."""
    before, marker, rest = body.partition(begin)
    inner, end_marker, after = rest.partition(end)
    if not marker or not end_marker:
        raise CheckFailed(f"{README_PATH} has no {begin} … {end} region for the generated {what}.")
    if begin in after or end in inner:
        raise CheckFailed(f"{README_PATH} has more than one generated {what} region.")
    text = "\n".join(content)
    return f"{before}{begin}\n{text}\n{end}{after}"


def render_readme(manifest: dict, readme: str) -> str:
    """`readme` with every fact the manifest owns replaced by the manifest's value."""
    latest = manifest["releases"][manifest["latest"]]
    constraint = manifest["latest"]

    rendered: list[str] = []
    seen = {"version": 0, "api_image": 0, "frontend_image": 0}
    for line in readme.split("\n"):
        pin = VERSION_PIN_RE.match(line)
        if pin:
            seen["version"] += 1
            rendered.append(f'{pin.group("head")}"{constraint}"')
            continue
        image = IMAGE_PIN_RE.match(line)
        if image:
            name = image.group("name")
            seen[name] += 1
            rendered.append(f'{image.group("head")}"{latest["images"][IMAGE_INPUTS[name]]}"')
            continue
        rendered.append(line)

    for name, count in seen.items():
        if count == 0:
            raise CheckFailed(
                f"{README_PATH} no longer has a `{name} = \"…\"` line for this check to keep in "
                f"step with {MANIFEST_PATH.name}. Either the README changed shape or the pin is "
                f"gone; this check cannot tell which, so it refuses rather than passing quietly."
            )

    body = "\n".join(rendered)
    body = _replace_region(
        body, BEGIN_MARKER, END_MARKER, release_table(manifest), "release table"
    )
    body = _replace_region(
        body, PINS_BEGIN_MARKER, PINS_END_MARKER, pin_guidance(manifest), "pin guidance"
    )
    return _replace_region(
        body, FLOORS_BEGIN_MARKER, FLOORS_END_MARKER, floor_prose(manifest), "image floors"
    )


def check_readme(manifest: dict, write: bool) -> None:
    try:
        readme = README_PATH.read_text(encoding="utf-8")
    except FileNotFoundError:
        raise CheckFailed(f"{README_PATH} is missing") from None

    rendered = render_readme(manifest, readme)
    if rendered == readme:
        return
    if write:
        README_PATH.write_text(rendered, encoding="utf-8")
        print(f"release-manifest — rewrote {README_PATH.name} from {MANIFEST_PATH.name}.")
        return
    diff = "\n".join(
        difflib.unified_diff(
            readme.split("\n"),
            rendered.split("\n"),
            fromfile=f"{README_PATH.name} (committed)",
            tofile=f"{README_PATH.name} (from {MANIFEST_PATH.name})",
            lineterm="",
        )
    )
    raise CheckFailed(
        f"{README_PATH.name} restates versions {MANIFEST_PATH.name} does not agree with. The "
        f"manifest is the source — edit it, then run "
        f"`python3 scripts/check_release_manifest.py --write`:\n{diff}"
    )


# A shipped script may not announce which module version it is. `scripts/preflight.sh` carried
# `(module v0.7.0)` in its header for eight releases (MAS-479) — correct the day it was typed,
# wrong at the next tag, and read by a customer at the moment they are checking whether they hold
# the right artifact for their install. The file is copied unchanged into every release, so its
# version is not a fact it can state about itself: it is the version of the tree it was read from.
#
# Only the HEADER is scanned — the run of comment lines at the top of the file, which is the part
# a reader takes as a claim about the artifact in their hands. Deeper in a file a version can
# legitimately appear as history ("unchanged since …") or as an example of derived output, and
# `scripts/diagnostic-bundle.sh` does exactly that where it explains how it asks the tree for its
# own version. A rule that forbade both would be answered with an exception list, and an
# exception list is how a gate stops being one.
BANNER_VERSION_PATTERNS = (
    # "module v0.7.0", "module version 0.7.0", "the module, 0.7.0"
    re.compile(r"(?i)\bmodule\b[^\n]{0,24}?(?<![\w.])v?\d+\.\d+\.\d+(?![\w.])"),
    # a bare release-tag or image-tag form: "v0.7.0"
    re.compile(r"(?<![\w.-])v\d+\.\d+\.\d+(?![\w.])"),
)

# Everything under these is either not shipped or not ours to read.
SKIP_DIRS = {".git", ".github", ".terraform"}


def script_banner(text: str) -> list[tuple[int, str]]:
    """The header of a shell script: its leading run of comment and blank lines, numbered."""
    banner: list[tuple[int, str]] = []
    for lineno, line in enumerate(text.split("\n"), start=1):
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            break
        banner.append((lineno, line))
    return banner


def check_script_banners() -> None:
    """No script the module ships states a module version in its header."""
    for path in sorted(MODULE_ROOT.rglob("*.sh")):
        if SKIP_DIRS.intersection(path.relative_to(MODULE_ROOT).parts):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        for lineno, line in script_banner(text):
            if any(pattern.search(line) for pattern in BANNER_VERSION_PATTERNS):
                raise CheckFailed(
                    f"{path.relative_to(MODULE_ROOT)}:{lineno} states a module version in its "
                    f"header:\n"
                    f"    {line.strip()}\n"
                    f"A script ships inside the module, so the release it belongs to is the "
                    f"release the reader obtained the tree from — not something the file can "
                    f"state about itself. Typed by hand it is right for one tag and wrong after "
                    f"the next: this header carried a version eight releases stale before anyone "
                    f"noticed (MAS-479). Delete the claim, or derive it at run time from the tree "
                    f"the way scripts/diagnostic-bundle.sh does for the bundle's manifest."
                )


def check_tag(manifest: dict, tag: str) -> None:
    """The tag being built is the version the manifest and changelog just published."""
    match = TAG_RE.match(tag)
    if not match:
        raise CheckFailed(f"{tag!r} is not a vX.Y.Z release tag")
    version = match.group(1)
    if version != manifest["latest"]:
        raise CheckFailed(
            f"tag {tag} was pushed, but {MANIFEST_PATH.name} publishes {manifest['latest']} as its "
            f"newest release. A tag ships its manifest entry and its changelog entry, in the "
            f"commit it tags — not in a follow-up. Add the {version} entry to "
            f"{MANIFEST_PATH.name} and {CHANGELOG_PATH.name}, re-tag, and push again."
        )
    check_no_fragments(tag)


def leftover_fragments() -> list[str]:
    """Names of the files in changelog.d/ that are fragments (not the README or .gitkeep)."""
    if not CHANGELOG_DIR.is_dir():
        return []
    return sorted(
        path.name for path in CHANGELOG_DIR.iterdir()
        if path.name not in FRAGMENT_PLACEHOLDERS
    )


def check_no_fragments(tag: str) -> None:
    """A tagged tree has folded its changelog fragments: none may be left in changelog.d/."""
    leftover = leftover_fragments()
    if leftover:
        names = ", ".join(f"{CHANGELOG_DIR.name}/{name}" for name in leftover)
        raise CheckFailed(
            f"tag {tag} was pushed on a tree that still has changelog fragments: {names}. A "
            f"fragment not folded into {CHANGELOG_PATH.name} is a change the version ships and "
            f"its notes do not list. Run scripts/fold_changelog.py in the release-preparation "
            f"commit, which deletes the fragments, and tag that commit."
        )


def read_edge_default_image() -> str:
    """edge.tf's `edge_default_image`, the ca-edge image the tagged tree pins by default."""
    path = MODULE_ROOT / "edge.tf"
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise CheckFailed(
            f"{path} cannot be read ({exc.__class__.__name__}), so the release's 'edge_image' "
            f"cannot be compared with edge_default_image. A recorded edge image is refused "
            f"rather than passed unchecked."
        ) from None
    found = EDGE_DEFAULT_IMAGE_RE.findall(text)
    if len(found) != 1:
        raise CheckFailed(
            f"{path} has {'no' if not found else len(found)} edge_default_image = \"...\" "
            f"line{'s' if len(found) > 1 else ''}, so the release's 'edge_image' cannot be "
            f"compared with it. A recorded edge image is refused rather than passed unchecked."
        )
    return found[0]


def check_edge_image(manifest: dict) -> None:
    """On a tag, the newest release's `edge_image`, when it records one, is edge.tf's default.

    Only on a tag: between releases edge.tf may move to a newer Envoy while the newest entry is
    still a cut release, and that is not a fault. The tagged commit is where the two must agree.
    """
    entry = manifest["releases"][manifest["latest"]]
    if "edge_image" not in entry:
        # Optional while the default is upstream's image. Once edge.tf pins Masterly's copy under
        # release/edge, the entry is what check_release_images.py reads to prove the copy exists,
        # so leaving it out would let a tag pin an image no check has seen.
        if (MODULE_ROOT / "edge.tf").exists():
            default = read_edge_default_image()
            if "/release/edge:" in default:
                raise CheckFailed(
                    f"{MANIFEST_PATH.name}: release {manifest['latest']} records no edge_image, "
                    f"but edge.tf's edge_default_image is {default}, Masterly's copy under "
                    f"release/edge. Record it as the release's edge_image in the release-"
                    f"preparation commit, so cut-release checks that it exists in the registry."
                )
        return
    recorded = entry["edge_image"]
    default = read_edge_default_image()
    if recorded != default:
        raise CheckFailed(
            f"{MANIFEST_PATH.name}: release {manifest['latest']} records edge_image {recorded}, "
            f"but edge.tf's edge_default_image is {default}. The manifest pairs the edge with "
            f"the api and frontend it ships with; copy the value from edge.tf in the release-"
            f"preparation commit, or move edge.tf back to the recorded image."
        )


def check_published_tags(manifest: dict, tag: str, tags_path: Path) -> None:
    """Every other version in the manifest being tagged is already published.

    The release-cut commit merges before its tag, so `main` can carry entries nobody has tagged.
    The file at a tag must still list only published versions, plus the one that tag publishes
    (docs/release-manifest.md, "Compatibility"). So before a tag is created, every other entry in
    the commit's manifest must already have its own tag: a version that will not be released has
    its entry removed before another is tagged. `tags_path` lists the repository's tags, one per
    line, as `git ls-remote --tags --refs` prints them once stripped.
    """
    try:
        existing = {
            line.strip() for line in tags_path.read_text(encoding="utf-8").splitlines()
            if line.strip()
        }
    except FileNotFoundError:
        raise CheckFailed(f"{tags_path} is missing") from None
    being_tagged = TAG_RE.match(tag).group(1)  # check_tag has already proved the form
    untagged = sorted(
        (version for version in manifest["releases"]
         if version != being_tagged and f"v{version}" not in existing),
        key=semver,
    )
    if untagged:
        one = len(untagged) == 1
        raise CheckFailed(
            f"{MANIFEST_PATH.name} at this commit lists {', '.join(untagged)}, which "
            f"{'has' if one else 'have'} no tag. Tagging {tag} here would publish a manifest "
            f"naming a version the registry does not serve. Tag "
            f"{'that version' if one else 'those versions'} first, or remove the entry and its "
            f"changelog section if it will not be released."
        )


# ---------------------------------------------------------------------------
# The selftest: watching the detector fail
# ---------------------------------------------------------------------------
#
# A checker nobody has watched reject something is a hypothesis, not a gate — and "a rule with
# nothing enforcing it" is this repo family's characteristic defect, the very one the manifest
# exists to close. So the check is itself checked: `--selftest` stages synthetic module trees in
# a temporary directory, runs THIS script against each as a subprocess (the real entry point,
# the real exit code — the thing CI depends on), and asserts both halves of the claim:
#
#   * a well-formed release passes, so a checker that rejected everything would not sneak through;
#   * each way a release can be wrong is rejected, AND rejected with the message that names that
#     particular fault, so a scenario failing for an unrelated reason does not read as proof.
#
# The fixtures are synthetic on purpose. They share no value with this repo's own MANIFEST.json:
# a selftest carrying a copy of the real version would be the transcription defect again, one
# layer up. Every expected string below is derived from the fixture it is asserted against.

FIXTURE_MANIFEST: dict = {
    "schema_version": SCHEMA_VERSION,
    "module": "example-org/example/azurerm",
    "latest": "2.1.0",
    "image_floors": {
        "api": {
            "minimum": "v1.0.0",
            "below_minimum": "does something a fixture api should not",
            "unpublished": ["v1.0.2"],
        },
        "frontend": {
            "minimum": "v1.0.0",
            "below_minimum": "does something a fixture frontend should not",
        },
    },
    "releases": {
        "2.0.0": {
            "date": "2026-01-05",
            "images": {
                "api": "registry.example.invalid/release/api:v1.0.0",
                "frontend": "registry.example.invalid/release/frontend:v1.0.0",
            },
        },
        "2.1.0": {
            "date": "2026-02-06",
            "images": {
                "api": "registry.example.invalid/release/api:v1.1.0",
                "frontend": "registry.example.invalid/release/frontend:v1.1.0",
            },
            "api_claims_version": 1,
        },
    },
}

FIXTURE_CHANGELOG = """# Changelog (fixture)

## [Unreleased]

## [2.1.0] - 2026-02-06

### Added

- a fixture entry.

## [2.0.0] - 2026-01-05

### Added

- a fixture entry.
"""

# Deliberately stale pins: rendering the skeleton from the fixture manifest is what produces the
# canonical README, which proves the renderer is what the "passes" case is measured against.
FIXTURE_README_SKELETON = """# Fixture module

```hcl
module "example" {
  source              = "example-org/example/azurerm"
  version             = "~> 0.0"
  api_image           = "stale.example.invalid/api:v0.0.0"
  frontend_image      = "stale.example.invalid/frontend:v0.0.0"
}
```

<!-- release-manifest:pins:begin -->
Stale pin guidance.
<!-- release-manifest:pins:end -->

<!-- release-manifest:begin -->
<!-- release-manifest:end -->

<!-- release-manifest:floors:begin -->
Stale floor prose.
<!-- release-manifest:floors:end -->

Trailing prose.
"""


# Fixture scripts for the header rule. The version they carry is the fixture manifest's, so a
# reader can see that the rule is about WHERE a version is written and not about which one it is.
FIXTURE_SCRIPT_WITH_VERSION_BANNER = """#!/usr/bin/env bash
# Fixture preflight for an example install (module v{version}).
#
# Usage: ./scripts/fixture.sh

set -euo pipefail
echo fixture
"""

FIXTURE_SCRIPT_CLEAN_BANNER = """#!/usr/bin/env bash
# Fixture preflight for an example install.
#
# Usage: ./scripts/fixture.sh

set -euo pipefail
echo fixture
"""

FIXTURE_SCRIPT_VERSION_BELOW_BANNER = """#!/usr/bin/env bash
# Fixture preflight for an example install.
#
# Usage: ./scripts/fixture.sh

set -euo pipefail
# The tree answers for itself, below the header, the way diagnostic-bundle.sh does:
#   describe --tags --always --dirty gives v{version} on a tag.
echo fixture
"""


def _stage(root: Path, manifest, changelog, readme, scripts=None, observed=None,
           tags=None, tags_file=None, fragments=None) -> dict:
    """Write one synthetic module tree and return the environment that points the script at it.

    `observed` is written to `observed.json` beside the tree, for `--observed-digests`. `tags`
    makes the tree a git repository carrying exactly those tags, so a scenario can show what the
    check does when a version's tag does not exist yet. `fragments` maps file names to bodies
    written into the tree's `changelog.d/`.
    """
    manifest_path = root / "MANIFEST.json"
    changelog_path = root / "CHANGELOG.md"
    readme_path = root / "README.md"
    if manifest is not None:
        manifest_path.write_text(
            manifest if isinstance(manifest, str) else json.dumps(manifest, indent=2),
            encoding="utf-8",
        )
    if changelog is not None:
        changelog_path.write_text(changelog, encoding="utf-8")
    if readme is not None:
        readme_path.write_text(readme, encoding="utf-8")
    for name, body in (scripts or {}).items():
        script_path = root / name
        script_path.parent.mkdir(parents=True, exist_ok=True)
        script_path.write_text(body, encoding="utf-8")
    if observed is not None:
        (root / "observed.json").write_text(
            observed if isinstance(observed, str) else json.dumps(observed, indent=2),
            encoding="utf-8",
        )
    if tags_file is not None:
        (root / "tags.txt").write_text(tags_file, encoding="utf-8")
    if tags is not None:
        git = ["git", "-C", str(root), "-c", "user.name=fixture", "-c",
               "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
               "-c", "tag.gpgsign=false"]
        for command in (["init", "-q"], ["add", "-A"], ["commit", "-q", "-m", "fixture"],
                        *(["tag", tag] for tag in tags)):
            subprocess.run([*git, *command], check=True, capture_output=True)
    env = dict(os.environ)
    env.pop("RELEASE_TAG", None)
    # The banner scan walks the staged tree, never this repo: a scenario must be able to fail for
    # its own reason, and a scenario that passes must not be passing on this repo's real scripts.
    env["RELEASE_MODULE_ROOT"] = str(root)
    env["RELEASE_MANIFEST_PATH"] = str(manifest_path)
    env["RELEASE_CHANGELOG_PATH"] = str(changelog_path)
    env["RELEASE_README_PATH"] = str(readme_path)
    # Always the staged directory, so a scenario never reads this repo's own fragments.
    fragments_dir = root / "changelog.d"
    fragments_dir.mkdir(exist_ok=True)
    for name, body in (fragments or {}).items():
        (fragments_dir / name).write_text(body, encoding="utf-8")
    env["RELEASE_CHANGELOG_DIR"] = str(fragments_dir)
    return env


def _mutated(**changes):
    """A deep copy of the fixture manifest with `changes` applied to the top level."""
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    manifest.update(changes)
    return manifest


def _without_release_key(version: str, key: str):
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    del manifest["releases"][version][key]
    return manifest


def _with_image(version: str, name: str, value: str):
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    manifest["releases"][version]["images"][name] = value
    return manifest


def _swapped_images(version: str):
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    images = manifest["releases"][version]["images"]
    images["api"], images["frontend"] = images["frontend"], images["api"]
    return manifest


def _release_tree(newest: str, api: str, frontend: str) -> tuple[dict, str, str]:
    """A consistent fixture tree whose newest release is `newest`, on the given image tags.

    The release below it is the fixture's oldest, so every bump scenario is measured from the
    same base, and the changelog and README are derived for `newest` — a scenario that passes
    or fails does so on the bump alone.
    """
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    base = min(manifest["releases"], key=semver)
    manifest["releases"] = {
        base: manifest["releases"][base],
        newest: {
            "date": "2026-02-06",
            "images": {
                "api": f"registry.example.invalid/release/api:{api}",
                "frontend": f"registry.example.invalid/release/frontend:{frontend}",
            },
            # 0, as the base release reads: a bump scenario may keep the base's api tag, and one
            # build has one claims version.
            "api_claims_version": 0,
        },
    }
    manifest["latest"] = newest
    changelog = (
        f"# Changelog (fixture)\n\n## [Unreleased]\n\n## [{newest}] - 2026-02-06\n\n"
        f"- a fixture entry.\n\n## [{base}] - "
        f"{manifest['releases'][base]['date']}\n\n- a fixture entry.\n"
    )
    return manifest, changelog, render_readme(manifest, FIXTURE_README_SKELETON)


# Digests for the fixture's images. Synthetic, like every fixture value here: each is the hex of one
# repeated character, so no digest of a real build is transcribed into this file.
FIXTURE_DIGESTS = {"api": "sha256:" + "a" * 64, "frontend": "sha256:" + "b" * 64}
OTHER_DIGEST = "sha256:" + "c" * 64


def _with_floor(name: str, **changes):
    """The fixture manifest with `changes` applied to one image's floor; None deletes a key."""
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    floor = manifest["image_floors"][name]
    for key, value in changes.items():
        if value is None:
            floor.pop(key, None)
        else:
            floor[key] = value
    return manifest


def _floor_scenarios(canonical_readme: str) -> list[tuple]:
    """Each image's floor and its unpublished tags (MAS-1793): stated once, in the manifest."""
    log = FIXTURE_CHANGELOG
    ok = canonical_readme
    api_floor = FIXTURE_MANIFEST["image_floors"]["api"]
    unpublished = api_floor["unpublished"][0]
    newest = FIXTURE_MANIFEST["latest"]
    # A tag below the fixture's api floor, and a release older than the fixture's oldest that
    # names it. Its frontend is the oldest release's, so the api floor is all that is wrong.
    below = "v0.9.0"
    if not semver(below[1:]) < semver(api_floor["minimum"][1:]):
        raise ValueError(f"fixture: {below} is not below the api floor {api_floor['minimum']}")
    oldest = min(FIXTURE_MANIFEST["releases"], key=semver)
    under_floor = copy.deepcopy(FIXTURE_MANIFEST)
    under_floor["releases"]["1.9.0"] = {
        "date": FIXTURE_MANIFEST["releases"][oldest]["date"],
        "images": {
            **FIXTURE_MANIFEST["releases"][oldest]["images"],
            "api": f"registry.example.invalid/release/api:{below}",
        },
    }
    if not semver("1.9.0") < semver(oldest):
        raise ValueError(f"fixture: 1.9.0 is not older than the oldest release {oldest}")

    def older_on_unpublished(**entry_changes) -> dict:
        """The oldest release re-recorded against the unpublished tag, with `entry_changes`."""
        manifest = copy.deepcopy(FIXTURE_MANIFEST)
        released = manifest["releases"][oldest]
        released["images"]["api"] = f"registry.example.invalid/release/api:{unpublished}"
        released.update(entry_changes)
        return manifest

    with_issue = older_on_unpublished(known_issue="its api image was never published")
    newest_with_issue = _with_image(
        newest, "api", f"registry.example.invalid/release/api:{unpublished}"
    )
    newest_with_issue["releases"][newest]["known_issue"] = "its api image was never published"
    return [
        (
            "an older release names an unpublished tag and records a known issue",
            with_issue, log, render_readme(with_issue, FIXTURE_README_SKELETON), [], 0,
            FIXTURE_MANIFEST["module"],
        ),
        (
            "an older release names an unpublished tag without recording a known issue",
            older_on_unpublished(), log,
            render_readme(older_on_unpublished(), FIXTURE_README_SKELETON), [], 1,
            "records a 'known_issue'",
        ),
        (
            "the newest release names an unpublished tag even with a known issue",
            newest_with_issue, log, render_readme(newest_with_issue, FIXTURE_README_SKELETON),
            [], 1, "does not excuse the newest",
        ),
        (
            "a known issue that is empty is refused",
            older_on_unpublished(known_issue=" "), log, ok, [], 1,
            "'known_issue' is ' '",
        ),
        (
            "a known issue that is not a string is refused",
            older_on_unpublished(known_issue=3), log, ok, [], 1, "'known_issue' is 3",
        ),
        (
            "the manifest states no image floors",
            {k: v for k, v in FIXTURE_MANIFEST.items() if k != "image_floors"}, log, ok, [], 1,
            "'image_floors' is missing or empty",
        ),
        (
            "an image floor has no minimum tag",
            _with_floor("api", minimum="1.0.0"), log, ok, [], 1, "has no 'minimum' image tag",
        ),
        (
            "an image floor does not say why it exists",
            _with_floor("api", below_minimum=None), log, ok, [], 1, "has no 'below_minimum'",
        ),
        (
            "an unpublished tag is not a vX.Y.Z tag",
            _with_floor("api", unpublished=["latest"]), log, ok, [], 1,
            "must be a list of vX.Y.Z image tags",
        ),
        (
            "a release names an image below its floor",
            under_floor, log, ok, [], 1, f"below the api floor {api_floor['minimum']}",
        ),
        (
            "a release names a tag that has no published image",
            _with_image(newest, "api", f"registry.example.invalid/release/api:{unpublished}"), log, ok,
            [], 1, "as having no published image",
        ),
        (
            "the README's floor prose disagrees with the manifest",
            FIXTURE_MANIFEST, log, ok.replace(f"`{api_floor['minimum']}`", f"`{below}`"), [], 1,
            "restates versions",
        ),
        (
            "the README still states a floor the manifest has moved",
            _with_floor("api", minimum=below), log, ok, [], 1, "restates versions",
        ),
        (
            "the README lost the generated image floors",
            FIXTURE_MANIFEST, log, ok.replace(FLOORS_BEGIN_MARKER, ""), [], 1,
            "region for the generated image floors",
        ),
    ]


# The registry and path the release images were pushed to before `release/` existed. It is a host,
# not a release value, so naming it here transcribes nothing from this repo's manifest: it is the
# exact shape of reference the release-path rule exists to refuse.
LEGACY_REGISTRY = "masterly.azurecr.io"


def _release_path_scenarios() -> list[tuple]:
    """Every release image is a `release/<image>` reference, bar the two api/frontend exceptions."""
    log = FIXTURE_CHANGELOG
    newest = FIXTURE_MANIFEST["latest"]
    oldest = min(FIXTURE_MANIFEST["releases"], key=semver)
    images = FIXTURE_MANIFEST["releases"][newest]["images"]
    api_tag = IMAGE_RE.match(images["api"]).group("tag")
    frontend_tag = IMAGE_RE.match(images["frontend"]).group("tag")
    oldest_images = FIXTURE_MANIFEST["releases"][oldest]["images"]
    oldest_api_tag = IMAGE_RE.match(oldest_images["api"]).group("tag")
    oldest_frontend_tag = IMAGE_RE.match(oldest_images["frontend"]).group("tag")
    unpublished = FIXTURE_MANIFEST["image_floors"]["api"]["unpublished"][0]
    legacy_api = f"{LEGACY_REGISTRY}/api:{api_tag}"

    def rendered(manifest: dict) -> tuple[dict, str, str]:
        # The README is rendered from the scenario's own manifest, so a scenario fails on the
        # path alone and never on a README that restates another pair.
        return manifest, log, render_readme(manifest, FIXTURE_README_SKELETON)

    def older(**images_changes) -> dict:
        manifest = copy.deepcopy(FIXTURE_MANIFEST)
        manifest["releases"][oldest]["images"].update(images_changes)
        return manifest

    # Both of its images keep the legacy path: the exemption covers the release, not one image.
    never_published = older(
        api=f"{LEGACY_REGISTRY}/api:{unpublished}",
        frontend=f"{LEGACY_REGISTRY}/frontend:{oldest_frontend_tag}",
    )
    never_published["releases"][oldest]["known_issue"] = "its api image was never published"
    # The exemption covers api and frontend only: a per-role image in the same entry is still checked.
    never_published_per_role = copy.deepcopy(never_published)
    never_published_per_role["releases"][oldest]["images"]["worker_core"] = (
        f"{LEGACY_REGISTRY}/worker_core:{oldest_api_tag}"
    )
    never_published_per_role["releases"][oldest]["digests"] = {
        "api": "sha256:" + "1" * 64,
        "frontend": "sha256:" + "2" * 64,
        "worker_core": "sha256:" + "3" * 64,
    }
    # An older release whose builds were pushed only to the registry root, unsigned, and says so.
    root_api = f"{LEGACY_REGISTRY}/api:{oldest_api_tag}"
    root_frontend = f"{LEGACY_REGISTRY}/frontend:{oldest_frontend_tag}"
    root_issue = "its images are only at the registry root and unsigned; move to a newer release"
    at_root_no_issue = older(api=root_api, frontend=root_frontend)
    at_root = copy.deepcopy(at_root_no_issue)
    at_root["releases"][oldest]["known_issue"] = root_issue
    # The newest release never has the exception, known_issue or not.
    newest_at_root = _with_image(newest, "api", legacy_api)
    newest_at_root["releases"][newest]["known_issue"] = root_issue
    # The exception is the image's own repository at the root, not any repository outside release/.
    at_root_candidate = copy.deepcopy(at_root)
    at_root_candidate["releases"][oldest]["images"]["api"] = (
        f"{LEGACY_REGISTRY}/candidate/api:{oldest_api_tag}"
    )
    # Nor does it cover a per-role image: that is release/<role> only, in every entry.
    at_root_per_role = copy.deepcopy(at_root)
    at_root_per_role["releases"][oldest]["images"]["worker_core"] = (
        f"{LEGACY_REGISTRY}/worker_core:{oldest_api_tag}"
    )
    at_root_per_role["releases"][oldest]["digests"] = {
        "api": "sha256:" + "1" * 64,
        "frontend": "sha256:" + "2" * 64,
        "worker_core": "sha256:" + "3" * 64,
    }
    cases = [
        (
            "the newest release naming a root-path api image is refused even with a known_issue",
            newest_at_root, 1,
            f"names {legacy_api!r} as its 'api' image, which is not a release/<image> reference",
        ),
        (
            "an older release naming root-path api and frontend images without a known_issue "
            "is refused",
            at_root_no_issue, 1, "its repository should be 'release/api'",
        ),
        (
            "an older release naming a root-path frontend image without a known_issue is refused",
            older(frontend=root_frontend), 1, "its repository should be 'release/frontend'",
        ),
        (
            "an older release with a known_issue naming candidate/api is refused",
            at_root_candidate, 1, "its repository should be 'release/api'",
        ),
        (
            "an older release with a known_issue naming a per-role image at the root is refused",
            at_root_per_role, 1, "its repository should be 'release/worker_core'",
        ),
        (
            "an older release with a known_issue may name its api and frontend images at the root",
            at_root, 0, FIXTURE_MANIFEST["module"],
        ),
        (
            "a never-published release still has its per-role images path-checked",
            never_published_per_role, 1, "its repository should be 'release/worker_core'",
        ),
        (
            f"the newest api image on the legacy path ({legacy_api}) is refused",
            _with_image(newest, "api", legacy_api), 1,
            f"names {legacy_api!r} as its 'api' image, which is not a release/<image> reference",
        ),
        (
            "the newest frontend image outside release/ is refused",
            _with_image(newest, "frontend", f"registry.example.invalid/frontend:{frontend_tag}"),
            1, "its repository should be 'release/frontend'",
        ),
        (
            "an image under release/ but nested deeper is refused",
            _with_image(
                newest, "api", f"registry.example.invalid/release/mirror/api:{api_tag}"
            ),
            1, "its repository should be 'release/api'",
        ),
        (
            "an older release on the legacy path is refused",
            older(api=f"{LEGACY_REGISTRY}/api:{oldest_api_tag}"), 1,
            f"release {oldest} names",
        ),
        (
            "an older release naming a never-published tag may stay on the legacy path",
            never_published, 0, FIXTURE_MANIFEST["module"],
        ),
    ]
    scenarios = []
    for name, manifest, expected_exit, fragment in cases:
        manifest, changelog, readme = rendered(manifest)
        scenarios.append((name, manifest, changelog, readme, [], expected_exit, fragment))
    return scenarios


def _with_digests(digests):
    """The fixture manifest with `digests` on its newest release."""
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    manifest["releases"][manifest["latest"]]["digests"] = digests
    return manifest


def _with_extra_image(manifest: dict, name: str, image: str) -> dict:
    """`manifest` with one more named image on its newest release, as compatibility allows."""
    manifest = copy.deepcopy(manifest)
    manifest["releases"][manifest["latest"]]["images"][name] = image
    return manifest


def _observed(manifest: dict, digests: dict) -> dict:
    """An observed-digests file for the newest release's images: image reference -> digest."""
    images = manifest["releases"][manifest["latest"]]["images"]
    return {images[name]: digest for name, digest in digests.items()}


def _digest_scenarios() -> list[tuple]:
    """The optional `digests` key, and the explicit check against digests a caller observed."""
    newest = FIXTURE_MANIFEST["latest"]
    older = min(FIXTURE_MANIFEST["releases"], key=semver)
    images = FIXTURE_MANIFEST["releases"][newest]["images"]
    good = _with_digests(dict(FIXTURE_DIGESTS))
    observe = ["--observed-digests", "{root}/observed.json"]
    log = FIXTURE_CHANGELOG
    ok = render_readme(FIXTURE_MANIFEST, FIXTURE_README_SKELETON)
    return [
        # Merge-then-tag: the release-cut commit is on main before its tag exists, so the PR-time
        # check must pass a tree whose newest version has no tag, and the tag build still ties
        # the two together.
        (
            "a release-cut entry whose tag does not exist yet passes the pull-request check",
            good, log, ok, [], 0, newest, {"tags": [f"v{older}"]},
        ),
        (
            "a tag whose other versions are all tagged passes the published-tags check",
            good, log, ok,
            ["--tag", f"v{newest}", "--published-tags", "{root}/tags.txt"], 0, newest,
            {"tags_file": f"v{older}\n"},
        ),
        (
            "a tag whose commit lists another untagged version is refused",
            good, log, ok,
            ["--tag", f"v{newest}", "--published-tags", "{root}/tags.txt"], 1,
            f"lists {older}, which has no tag",
            {"tags_file": "v0.0.1\n"},
        ),
        (
            "--published-tags without --tag is refused",
            good, log, ok, ["--published-tags", "{root}/tags.txt"], 1, "needs --tag",
            {"tags_file": f"v{older}\n"},
        ),
        ("a release entry with digests passes", good, log, ok, [], 0, newest),
        (
            "digests that agree with what the tags resolve to pass the observed check",
            good, log, ok, observe, 0, newest,
            {"observed": _observed(good, FIXTURE_DIGESTS)},
        ),
        (
            "a digest that disagrees with its tag's build is refused, naming both",
            good, log, ok, observe, 1,
            f"records {FIXTURE_DIGESTS['api']}, but {images['api']} resolves to {OTHER_DIGEST}",
            {"observed": _observed(good, {**FIXTURE_DIGESTS, "api": OTHER_DIGEST})},
        ),
        (
            "an image the observation does not cover is refused",
            good, log, ok, observe, 1, f"has no digest for {images['frontend']}",
            {"observed": _observed(good, {"api": FIXTURE_DIGESTS["api"]})},
        ),
        (
            "an observed value that is not a digest is refused",
            good, log, ok, observe, 1, "digest observed for",
            {"observed": _observed(good, {**FIXTURE_DIGESTS, "frontend": "v1.1.0"})},
        ),
        (
            "an observed-digests file that is not JSON is refused",
            good, log, ok, observe, 1, "not valid JSON", {"observed": "{"},
        ),
        (
            "an observation for a release that records no digests is refused",
            FIXTURE_MANIFEST, log, ok, observe, 1, "records no 'digests'",
            {"observed": _observed(good, FIXTURE_DIGESTS)},
        ),
        (
            "digests that are not an object are refused",
            _with_digests(FIXTURE_DIGESTS["api"]), log, ok, [], 1, "'digests' must be an object",
        ),
        (
            "digests missing the frontend image are refused",
            _with_digests({"api": FIXTURE_DIGESTS["api"]}), log, ok, [], 1,
            "has no 'frontend' digest",
        ),
        (
            "an entry naming a third image needs a digest for it too",
            _with_extra_image(
                good, "worker_core", "registry.example.invalid/release/worker_core:v1.1.0"
            ),
            log, ok, [], 1, "has no 'worker_core' digest",
        ),
        (
            "a digest that is not sha256 hex is refused",
            _with_digests({**FIXTURE_DIGESTS, "api": "sha256:ABC"}), log, ok, [], 1,
            "is not 'sha256:' followed by",
        ),
        (
            "a digest for an image the entry does not name is refused",
            _with_digests({**FIXTURE_DIGESTS, "worker": OTHER_DIGEST}), log, ok, [], 1,
            "an image the entry's 'images' does not name",
        ),
        (
            "one digest given for both images is refused",
            _with_digests({"api": OTHER_DIGEST, "frontend": OTHER_DIGEST}), log, ok, [], 1,
            "have the same digest",
        ),
    ]


def _role_scenarios() -> list[tuple]:
    """The closed image role set: api and frontend, plus the optional per-role images."""
    newest = FIXTURE_MANIFEST["latest"]
    registry = "registry.example.invalid"
    log = FIXTURE_CHANGELOG
    ok = render_readme(FIXTURE_MANIFEST, FIXTURE_README_SKELETON)
    role_digests = {
        "migrate": "sha256:" + "d" * 64,
        "worker_core": "sha256:" + "e" * 64,
        "worker_integration": "sha256:" + "f" * 64,
        "serve": "sha256:" + "8" * 64,
    }

    def with_roles(images: dict, digests: dict | None) -> dict:
        manifest = copy.deepcopy(FIXTURE_MANIFEST)
        entry = manifest["releases"][newest]
        entry["images"].update(images)
        if digests is not None:
            entry["digests"] = digests
        return manifest

    def tagged(*roles: str) -> dict:
        return {role: f"{registry}/{RELEASE_PATH}/{role}:v1.1.0" for role in roles}

    all_digests = {**FIXTURE_DIGESTS, **role_digests}
    worker_core_digests = {**FIXTURE_DIGESTS, "worker_core": role_digests["worker_core"]}
    serve_digests = {**FIXTURE_DIGESTS, "serve": role_digests["serve"]}
    return [
        (
            "an entry naming all six roles with a distinct digest each passes",
            with_roles(tagged(*PER_ROLE_IMAGES), all_digests), log, ok, [], 0, newest,
        ),
        (
            "an entry naming an image key outside the role set is refused, naming the set",
            with_roles(tagged("worker"), {**FIXTURE_DIGESTS, "worker": OTHER_DIGEST}),
            log, ok, [], 1, f"The allowed set is {', '.join(IMAGE_ROLES)}",
        ),
        *[
            (
                f"a tag-only {role} image with no digests is refused",
                with_roles(tagged(role), None), log, ok, [], 1, "image but records no 'digests'",
            )
            for role in PER_ROLE_IMAGES
        ],
        (
            "a per-role image under the build repository is refused",
            with_roles(
                {"worker_core": f"{registry}/worker_core:v1.1.0"}, worker_core_digests
            ),
            log, ok, [], 1, "its repository should be 'release/worker_core'",
        ),
        (
            "a per-role image under candidate/ is refused",
            with_roles(
                {"worker_core": f"{registry}/candidate/worker_core:v1.1.0"}, worker_core_digests
            ),
            log, ok, [], 1, "its repository should be 'release/worker_core'",
        ),
        (
            "a per-role image with the digest inside its value is refused, pointing to digests",
            with_roles(
                {
                    "worker_core": f"{registry}/{RELEASE_PATH}/worker_core"
                    f"@{role_digests['worker_core']}"
                },
                worker_core_digests,
            ),
            log, ok, [], 1, "The digest belongs in 'digests.worker_core'",
        ),
        (
            "a per-role image with a tag and a digest inside its value is refused",
            with_roles(
                {
                    "worker_core": f"{registry}/{RELEASE_PATH}/worker_core:v1.1.0"
                    f"@{role_digests['worker_core']}"
                },
                worker_core_digests,
            ),
            log, ok, [], 1, "The digest belongs in 'digests.worker_core'",
        ),
        (
            "a per-role digest equal to another image's digest is refused",
            with_roles(
                tagged("worker_core"), {**FIXTURE_DIGESTS, "worker_core": FIXTURE_DIGESTS["api"]}
            ),
            log, ok, [], 1, "the 'api' and 'worker_core' images have the same digest",
        ),
        (
            "a per-role image whose repository is another role is refused",
            with_roles(
                {"worker_core": f"{registry}/{RELEASE_PATH}/migrate:v1.1.0"}, worker_core_digests
            ),
            log, ok, [], 1, "whose repository is not 'worker_core'",
        ),
        (
            "a serve image named by tag with its digests.serve passes",
            with_roles(tagged("serve"), serve_digests), log, ok, [], 0, newest,
        ),
        (
            "a serve image with digests but no digests.serve is refused",
            with_roles(tagged("serve"), dict(FIXTURE_DIGESTS)), log, ok, [], 1,
            "has no 'serve' digest",
        ),
        (
            "a serve image under the build repository is refused",
            with_roles({"serve": f"{registry}/serve:v1.1.0"}, serve_digests),
            log, ok, [], 1, "its repository should be 'release/serve'",
        ),
        (
            "a serve image under candidate/ is refused",
            with_roles({"serve": f"{registry}/candidate/serve:v1.1.0"}, serve_digests),
            log, ok, [], 1, "its repository should be 'release/serve'",
        ),
        (
            "a serve image with the digest inside its value is refused, pointing to digests",
            with_roles(
                {"serve": f"{registry}/{RELEASE_PATH}/serve@{role_digests['serve']}"},
                serve_digests,
            ),
            log, ok, [], 1, "The digest belongs in 'digests.serve'",
        ),
        (
            "a serve image with a tag and a digest inside its value is refused",
            with_roles(
                {"serve": f"{registry}/{RELEASE_PATH}/serve:v1.1.0@{role_digests['serve']}"},
                serve_digests,
            ),
            log, ok, [], 1, "The digest belongs in 'digests.serve'",
        ),
        (
            "a digests.serve equal to another image's digest is refused",
            with_roles(tagged("serve"), {**FIXTURE_DIGESTS, "serve": FIXTURE_DIGESTS["api"]}),
            log, ok, [], 1, "the 'api' and 'serve' images have the same digest",
        ),
    ]


def _with_serve_gate(value, serve: bool = True, version: str | None = None) -> dict:
    """The fixture manifest with `serve_gate_passed` on one release (the newest, unless named),
    and, with `serve`, that release's images.serve and digests.serve."""
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    entry = manifest["releases"][version or manifest["latest"]]
    if serve:
        entry["images"]["serve"] = f"registry.example.invalid/{RELEASE_PATH}/serve:v1.1.0"
        entry["digests"] = {**FIXTURE_DIGESTS, "serve": "sha256:" + "8" * 64}
    entry["serve_gate_passed"] = value
    return manifest


def _serve_gate_scenarios() -> list[tuple]:
    """A release's optional `serve_gate_passed`: the literal true, on an entry naming images.serve."""
    newest = FIXTURE_MANIFEST["latest"]
    older = min(FIXTURE_MANIFEST["releases"], key=semver)
    log = FIXTURE_CHANGELOG
    ok = render_readme(FIXTURE_MANIFEST, FIXTURE_README_SKELETON)
    not_true = f"release {newest}: 'serve_gate_passed' is"
    return [
        (
            "a serve_gate_passed of true on a release naming images.serve passes",
            _with_serve_gate(True), log, ok, [], 0, newest,
        ),
        (
            "a serve_gate_passed of false is refused, naming the key and the release",
            _with_serve_gate(False), log, ok, [], 1, f"{not_true} False, which is not true",
        ),
        (
            'a serve_gate_passed of the string "true" is refused, naming the key and the release',
            _with_serve_gate("true"), log, ok, [], 1, f"{not_true} 'true', which is not true",
        ),
        (
            "a serve_gate_passed of the number 1 is refused, naming the key and the release",
            _with_serve_gate(1), log, ok, [], 1, f"{not_true} 1, which is not true",
        ),
        (
            "a serve_gate_passed of true on a release naming no serve image is refused",
            _with_serve_gate(True, serve=False), log, ok, [], 1,
            f"release {newest}: 'serve_gate_passed' is true, but the release names no 'serve' "
            f"image",
        ),
        (
            "a serve_gate_passed of true on an older release naming no serve image names it",
            _with_serve_gate(True, serve=False, version=older), log, ok, [], 1,
            f"release {older}: 'serve_gate_passed' is true, but the release names no 'serve' "
            f"image",
        ),
    ]


def _edge_tf(image: str) -> str:
    """A fixture edge.tf pinning `image` as its default, laid out the way the real one aligns it."""
    return (
        "locals {\n"
        f'  edge_default_image = "{image}"\n'
        "  edge_image         = local.edge_default_image\n"
        "}\n"
    )


def _with_edge_image(value, version: str | None = None) -> dict:
    """The fixture manifest with `edge_image` on one release (the newest, unless named)."""
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    manifest["releases"][version or manifest["latest"]]["edge_image"] = value
    return manifest


def _edge_image_scenarios() -> list[tuple]:
    """A release's optional `edge_image`: its shape always, and edge.tf's default on a tag."""
    newest = FIXTURE_MANIFEST["latest"]
    older = min(FIXTURE_MANIFEST["releases"], key=semver)
    log = FIXTURE_CHANGELOG
    ok = render_readme(FIXTURE_MANIFEST, FIXTURE_README_SKELETON)
    name = "registry.example.invalid/mirror/envoy:v9.9.9"
    edge = f"{name}@sha256:" + "9" * 64
    other = f"{name}@sha256:" + "8" * 64
    copy_ref = "registry.example.invalid/release/edge:v9.9.9@sha256:" + "7" * 64
    tag = ["--tag", f"v{newest}"]
    form = f"not a full image reference of the form {EDGE_IMAGE_FORM}"
    return [
        # No edge.tf is staged: on a pull request the recorded value is checked for shape only.
        ("a release recording a well-formed edge_image passes", _with_edge_image(edge), log, ok,
         [], 0, newest),
        (
            "a recorded edge_image equal to edge.tf's default passes on its own tag",
            _with_edge_image(edge), log, ok, tag, 0, newest,
            {"scripts": {"edge.tf": _edge_tf(edge)}},
        ),
        (
            "an edge_image naming a tag with no digest is refused, naming the missing digest",
            _with_edge_image(name), log, ok, [], 1, "names a tag but no digest",
        ),
        (
            "an edge_image with a digest and no tag is refused, naming the form",
            _with_edge_image("registry.example.invalid/mirror/envoy@sha256:" + "9" * 64),
            log, ok, [], 1, form,
        ),
        (
            "an edge_image with an uppercase digest is refused, naming the form",
            _with_edge_image(f"{name}@sha256:" + "A" * 64), log, ok, [], 1, form,
        ),
        (
            "an edge_image with a short digest is refused, naming the form",
            _with_edge_image(f"{name}@sha256:" + "9" * 63), log, ok, [], 1, form,
        ),
        (
            "an edge_image with no registry is refused, naming the form",
            _with_edge_image("envoy:v9.9.9@sha256:" + "9" * 64), log, ok, [], 1, form,
        ),
        (
            "an edge_image with a trailing newline is refused, naming the form",
            _with_edge_image(f"{edge}\n"), log, ok, [], 1, form,
        ),
        (
            "an edge_image that is not a string is refused, naming the form",
            _with_edge_image(42), log, ok, [], 1, f"is not a string. It is the module's default "
            f"ca-edge image for the release, written {EDGE_IMAGE_FORM}",
        ),
        (
            "an older release's malformed edge_image is refused too",
            _with_edge_image(name, older), log, ok, [], 1,
            f"release {older}: 'edge_image' is {name!r}, which names a tag but no digest",
        ),
        (
            "a recorded edge_image other than edge.tf's default is refused on a tag, naming both",
            _with_edge_image(edge), log, ok, tag, 1,
            f"records edge_image {edge}, but edge.tf's edge_default_image is {other}",
            {"scripts": {"edge.tf": _edge_tf(other)}},
        ),
        (
            "a recorded edge_image is refused on a tag when edge.tf is missing",
            _with_edge_image(edge), log, ok, tag, 1, "edge.tf cannot be read",
        ),
        (
            "a recorded edge_image is refused on a tag when edge.tf has no edge_default_image",
            _with_edge_image(edge), log, ok, tag, 1, "edge.tf has no edge_default_image",
            {"scripts": {"edge.tf": "locals {}\n"}},
        ),
        (
            "a recorded edge_image is refused on a tag when edge.tf has two edge_default_images",
            _with_edge_image(edge), log, ok, tag, 1, "edge.tf has 2 edge_default_image",
            {"scripts": {"edge.tf": _edge_tf(edge) + _edge_tf(other)}},
        ),
        (
            "a release recording no edge_image is not compared with edge.tf on a tag",
            FIXTURE_MANIFEST, log, ok, tag, 0, newest,
            {"scripts": {"edge.tf": _edge_tf(other)}},
        ),
        (
            "a release recording no edge_image is refused on a tag when edge.tf pins release/edge",
            FIXTURE_MANIFEST, log, ok, tag, 1,
            f"records no edge_image, but edge.tf's edge_default_image is {copy_ref}",
            {"scripts": {"edge.tf": _edge_tf(copy_ref)}},
        ),
        (
            "a recorded edge_image equal to edge.tf's release/edge default passes on its own tag",
            _with_edge_image(copy_ref), log, ok, tag, 0, newest,
            {"scripts": {"edge.tf": _edge_tf(copy_ref)}},
        ),
        # edge_image never loosens the image rules: the edge is not an `images` or `digests` key.
        (
            "an 'edge' key in images is refused by the closed role set",
            _with_image(newest, "edge", "registry.example.invalid/release/edge:v1.1.0"),
            log, ok, [], 1, "'images' names 'edge', which is not an image role",
        ),
        (
            "an 'edge' key in digests is refused",
            _with_digests({**FIXTURE_DIGESTS, "edge": "sha256:" + "9" * 64}), log, ok, [], 1,
            "an image the entry's 'images' does not name",
        ),
    ]


def _with_claims_versions(versions: dict) -> dict:
    """The fixture manifest with `api_claims_version` set per release; None removes it."""
    manifest = copy.deepcopy(FIXTURE_MANIFEST)
    for version, value in versions.items():
        if value is None:
            manifest["releases"][version].pop("api_claims_version", None)
        else:
            manifest["releases"][version]["api_claims_version"] = value
    return manifest


def _with_release(manifest: dict, version: str, api: str, claims_version) -> dict:
    """`manifest` with one more release on top, on the given api tag, with or without the field."""
    manifest = copy.deepcopy(manifest)
    newest = manifest["releases"][manifest["latest"]]
    entry = {"date": newest["date"], "images": dict(newest["images"])}
    entry["images"]["api"] = f"registry.example.invalid/release/api:{api}"
    if claims_version is not None:
        entry["api_claims_version"] = claims_version
    manifest["releases"][version] = entry
    manifest["latest"] = version
    return manifest


def _claims_version_scenarios() -> list[tuple]:
    """`api_claims_version`: what the module compares a licence's claims floor with (MAS-1756)."""
    older = min(FIXTURE_MANIFEST["releases"], key=semver)
    newest = FIXTURE_MANIFEST["latest"]
    log = FIXTURE_CHANGELOG
    ok = render_readme(FIXTURE_MANIFEST, FIXTURE_README_SKELETON)

    def tree(manifest: dict) -> tuple[dict, str, str]:
        # A scenario that adds a release needs a changelog and README for it, or it would fail
        # on those instead of on the claims version.
        added = manifest["latest"]
        if added == newest:
            return manifest, log, ok
        changelog = log.replace(
            "## [Unreleased]\n",
            f"## [Unreleased]\n\n## [{added}] - {manifest['releases'][added]['date']}\n\n"
            f"- a fixture entry.\n",
        )
        return manifest, changelog, render_readme(manifest, FIXTURE_README_SKELETON)

    cases = [
        (
            "a release cut before the field existed may omit it, and reads as 0",
            _with_claims_versions({older: None, newest: 1}), 0, "agree with it",
        ),
        (
            "every release recording it passes",
            _with_claims_versions({older: 0, newest: 1}), 0, "agree with it",
        ),
        (
            "a release newer than one that records it, cut without it, is refused",
            _with_release(FIXTURE_MANIFEST, "2.2.0", "v1.2.0", None), 1,
            "release 2.2.0 records no 'api_claims_version'",
        ),
        (
            "a manifest in which no release records it is refused",
            _with_claims_versions({older: None, newest: None}), 1,
            "no release records 'api_claims_version'",
        ),
        (
            "a value that is not a non-negative integer is refused",
            _with_claims_versions({newest: -1}), 1, "not a non-negative integer",
        ),
        (
            "a boolean is not a claims version",
            _with_claims_versions({newest: True}), 1, "not a non-negative integer",
        ),
        (
            "a claims version that falls as the api image moves forward is refused",
            _with_claims_versions({older: 2, newest: 1}), 1, "never forgets",
        ),
        (
            "two releases on one api tag that disagree on its claims version are refused",
            _with_release(FIXTURE_MANIFEST, "2.1.1", "v1.1.0", 2), 1, "one build has one",
        ),
    ]
    scenarios = []
    for name, manifest, expected_exit, fragment in cases:
        manifest, changelog, readme = tree(manifest)
        scenarios.append((name, manifest, changelog, readme, [], expected_exit, fragment))
    return scenarios


def _bump_scenarios() -> list[tuple]:
    """The module bump rule (ADR 0062, amended 2026-10-05), from the fixture's 2.0.0 on v1.0.0."""
    cases = [
        # (name, newest module, api tag, frontend tag, exit, fragment)
        (
            "a module patch whose images move by patches passes",
            "2.0.1", "v1.0.3", "v1.0.1", 0, "agree with it",
        ),
        (
            "a module patch whose images do not move passes",
            "2.0.1", "v1.0.0", "v1.0.0", 0, "agree with it",
        ),
        (
            "a module minor whose image moves by a minor passes",
            "2.1.0", "v1.1.0", "v1.0.4", 0, "agree with it",
        ),
        (
            "a module major whose images move by a minor passes",
            "3.0.0", "v1.2.0", "v1.1.0", 0, "agree with it",
        ),
        (
            "a module patch whose api image moves by a minor is refused",
            "2.0.1", "v1.1.0", "v1.0.1", 1,
            "module 2.0.0 -> 2.0.1 is a patch bump, but the api image moves by a minor "
            "(1.0.0 -> 1.1.0)",
        ),
        (
            "a module patch whose frontend image moves by a minor is refused",
            "2.0.1", "v1.0.1", "v1.1.0", 1,
            "module 2.0.0 -> 2.0.1 is a patch bump, but the frontend image moves by a minor "
            "(1.0.0 -> 1.1.0)",
        ),
        (
            "a module minor whose image moves by a major is refused",
            "2.1.0", "v2.0.0", "v1.1.0", 1,
            "module 2.0.0 -> 2.1.0 is a minor bump, but the api image moves by a major",
        ),
        (
            "an image tag that is not a version cannot be measured and is refused",
            "2.0.1", "latest", "v1.0.0", 1, "is not a vX.Y.Z version",
        ),
    ]
    scenarios = []
    for name, newest, api, frontend, expected_exit, fragment in cases:
        manifest, changelog, readme = _release_tree(newest, api, frontend)
        scenarios.append((name, manifest, changelog, readme, [], expected_exit, fragment))
    return scenarios


def _selftest_scenarios(canonical_readme: str) -> list[tuple]:
    """(name, manifest, changelog, readme, args, expected_exit, expected_message_fragment)."""
    newest = FIXTURE_MANIFEST["latest"]
    older = min(FIXTURE_MANIFEST["releases"], key=semver)
    newest_entry = FIXTURE_MANIFEST["releases"][newest]
    base = FIXTURE_MANIFEST
    log = FIXTURE_CHANGELOG
    ok = canonical_readme

    return [
        # The two that must PASS. Without them, a checker that rejected everything would look
        # like a perfect gate.
        ("a well-formed release passes", base, log, ok, [], 0, base["module"]),
        (
            "a well-formed release passes on its own tag",
            base, log, ok, ["--tag", f"v{newest}"], 0, newest,
        ),
        # Changelog fragments: a change adds one; only the release-preparation commit folds them.
        (
            "fragments in changelog.d/ with an empty Unreleased pass on a pull request",
            base, log, ok, [], 0, base["module"],
            {"fragments": {"MAS-1.md": "### Added\n\n- A change.\n", "README.md": "How.\n"}},
        ),
        (
            "an entry written under Unreleased is refused",
            base, log.replace("## [Unreleased]\n", "## [Unreleased]\n\n### Added\n\n- A change.\n", 1),
            ok, [], 1, "changelog.d/",
        ),
        (
            "a tag on a tree with an unfolded fragment is refused",
            base, log, ok, ["--tag", f"v{newest}"], 1, "changelog.d/MAS-1.md",
            {"fragments": {"MAS-1.md": "### Added\n\n- A change.\n"}},
        ),
        (
            "a tag names every leftover fragment",
            base, log, ok, ["--tag", f"v{newest}"], 1, "changelog.d/MAS-2.md",
            {"fragments": {"MAS-1.md": "### Added\n\n- A.\n", "MAS-2.md": "### Fixed\n\n- B.\n"}},
        ),
        (
            "a tag passes when only the changelog.d placeholders remain",
            base, log, ok, ["--tag", f"v{newest}"], 0, newest,
            {"fragments": {"README.md": "How.\n", ".gitkeep": ""}},
        ),
        # Criterion: the manifest is MISSING.
        ("the manifest is missing", None, log, ok, [], 1, "is missing"),
        (
            "the manifest is missing on a tag build",
            None, log, ok, ["--tag", f"v{newest}"], 1, "is missing",
        ),
        # Criterion: the manifest is MALFORMED.
        (
            "the manifest is not valid JSON",
            '{"schema_version": 1,', log, ok, [], 1, "not valid JSON",
        ),
        ("the manifest is a JSON array", "[]", log, ok, [], 1, "has no"),
        (
            "the manifest has no 'latest'",
            {k: v for k, v in base.items() if k != "latest"}, log, ok, [], 1, "no 'latest' key",
        ),
        ("the manifest has no releases", _mutated(releases={}), log, ok, [], 1, "non-empty object"),
        (
            "a release entry names no images",
            _without_release_key(newest, "images"), log, ok, [], 1, "no 'images' object",
        ),
        (
            "a release entry has no date",
            _without_release_key(newest, "date"), log, ok, [], 1, "no YYYY-MM-DD",
        ),
        (
            "an image is not registry/repository:tag",
            _with_image(newest, "api", "just-a-name"), log, ok, [], 1, "registry/repository:tag",
        ),
        (
            "the api and frontend images are swapped",
            _swapped_images(newest), log, ok, [], 1, "worse than no manifest",
        ),
        (
            "'latest' is not the highest version present",
            _mutated(latest=older), log, ok, [], 1, "highest version",
        ),
        (
            "'latest' names a release that does not exist",
            _mutated(latest="9.9.9"), log, ok, [], 1, "no release entry",
        ),
        (
            "the schema version is one this script does not speak",
            _mutated(schema_version=SCHEMA_VERSION + 1), log, ok, [], 1, "speaks version",
        ),
        # Criterion: the TAG disagrees with the manifest.
        (
            "the tag is a version the manifest does not publish",
            base, log, ok, ["--tag", "v9.9.9"], 1, f"publishes {newest}",
        ),
        (
            "the tag is behind the manifest",
            base, log, ok, ["--tag", f"v{older}"], 1, f"publishes {newest}",
        ),
        (
            "the tag is not a vX.Y.Z release tag",
            base, log, ok, ["--tag", f"release-{newest}"], 1, "not a vX.Y.Z release tag",
        ),
        # The changelog half of "a release ships both or neither".
        (
            "the changelog has no entry for the released version",
            base, log.replace(f"## [{newest}] - {newest_entry['date']}", "## [old] - not-a-date"),
            ok, [], 1, f"## [{newest}]",
        ),
        (
            "the changelog dates the release differently",
            base,
            log.replace(
                f"## [{newest}] - {newest_entry['date']}", f"## [{newest}] - 1999-12-31"
            ),
            ok, [], 1, "is dated",
        ),
        (
            "the changelog has nowhere to write the next change",
            base, log.replace("## [Unreleased]", ""), ok, [], 1, "no 'Unreleased' section",
        ),
        ("the changelog is missing", base, None, ok, [], 1, "is missing"),
        # The README half.
        (
            "the README restates an image the manifest does not agree with",
            base, log,
            ok.replace(newest_entry["images"]["api"], "drifted.example.invalid/api:v0.0.0"),
            [], 1, "restates versions",
        ),
        (
            "the README no longer carries a pin to keep in step",
            base, log,
            "\n".join(line for line in ok.split("\n") if "api_image" not in line),
            [], 1, "no longer has",
        ),
        (
            "the README lost the generated release table",
            base, log, ok.replace(BEGIN_MARKER, ""), [], 1, "region for the generated release",
        ),
        (
            "the README lost the generated pin guidance",
            base, log, ok.replace(PINS_END_MARKER, ""), [], 1, "generated pin guidance",
        ),
        (
            "the README's pin guidance was edited by hand",
            base, log, ok.replace("patches of", "patches and minors of"), [], 1,
            "restates versions",
        ),
        # The module bump rule: a module release bumps at least as far as its images.
        *_bump_scenarios(),
        # The release candidate's digests (ADR 0106), and the release cut that merges untagged.
        *_digest_scenarios(),
        *_role_scenarios(),
        # A release's serve_gate_passed: the literal true, on an entry that names images.serve.
        *_serve_gate_scenarios(),
        # The module's default ca-edge image, recorded beside the images and never among them.
        *_edge_image_scenarios(),
        # The api image's licence claims version, which the module reads at plan time.
        *_claims_version_scenarios(),
        # Each image's floor and the tags with no published image, and the README prose of them.
        *_floor_scenarios(canonical_readme),
        # Every release image is a release/<image> reference.
        *_release_path_scenarios(),
        # The header rule (MAS-479). The third case is the one that keeps the rule from being
        # answered with an exception list: a version BELOW the header is not the defect.
        (
            "a shipped script states a module version in its header",
            base, log, ok, [], 1, "states a module version in its header",
            {"scripts": {
                "scripts/fixture.sh": FIXTURE_SCRIPT_WITH_VERSION_BANNER.format(version=newest),
            }},
        ),
        (
            "a shipped script whose header claims no version passes",
            base, log, ok, [], 0, base["module"],
            {"scripts": {"scripts/fixture.sh": FIXTURE_SCRIPT_CLEAN_BANNER}},
        ),
        (
            "a version below the header, where a script derives or illustrates one, passes",
            base, log, ok, [], 0, base["module"],
            {"scripts": {
                "scripts/fixture.sh": FIXTURE_SCRIPT_VERSION_BELOW_BANNER.format(version=newest),
            }},
        ),
    ]


def selftest() -> int:
    """Run every scenario and report which of them the checker actually caught."""
    scenarios = _selftest_scenarios(render_readme(FIXTURE_MANIFEST, FIXTURE_README_SKELETON))
    failures: list[str] = []

    with tempfile.TemporaryDirectory() as tmp:
        for index, scenario in enumerate(scenarios):
            name, manifest, changelog, readme, args, expected_exit, fragment, *rest = scenario
            options = rest[0] if rest else {}
            root = Path(tmp) / f"case-{index:02d}"
            root.mkdir()
            env = _stage(root, manifest, changelog, readme, **options)
            args = [arg.replace("{root}", str(root)) for arg in args]
            result = subprocess.run(
                [sys.executable, str(Path(__file__).resolve()), *args],
                env=env,
                capture_output=True,
                text=True,
            )
            output = result.stdout + result.stderr
            verdict = "ok"
            if result.returncode != expected_exit:
                verdict = (
                    f"expected exit {expected_exit}, got {result.returncode}. Output:\n{output}"
                )
            elif fragment not in output:
                # Right verdict, wrong reason — which would make this scenario prove nothing.
                verdict = f"exited {result.returncode} but never mentioned {fragment!r}:\n{output}"
            if verdict != "ok":
                failures.append(f"{name}: {verdict}")
            print(f"  {'PASS' if verdict == 'ok' else 'FAIL'}  {name}")

        # The fold is the other half of the fragment rule, and CI runs this selftest.
        fold = subprocess.run(
            [sys.executable, str(Path(__file__).resolve().parent / "fold_changelog.py"),
             "--selftest"],
            capture_output=True,
            text=True,
        )
        scenarios.append(("the changelog fold's own selftest passes",))
        print(f"  {'PASS' if fold.returncode == 0 else 'FAIL'}  the changelog fold's own selftest")
        if fold.returncode != 0:
            failures.append(
                f"the changelog fold's own selftest: exit {fold.returncode}:\n"
                f"{fold.stdout}{fold.stderr}"
            )

    total = len(scenarios)
    if failures:
        print(
            f"\nrelease-manifest selftest — {len(failures)} of {total} scenarios did not "
            f"behave as required:",
            file=sys.stderr,
        )
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        return 1
    print(
        f"\nrelease-manifest selftest — {total} scenarios: a well-formed release passes, and "
        f"every way a release can be missing, malformed, mis-tagged, bumped less than its "
        f"images, recorded with digests its tags' builds disagree with or without the api "
        f"image's claims version, against an image below its floor or outside release/, with "
        f"an edge image not pinned by digest or not edge.tf's default on its tag — or "
        f"a shipped "
        f"script's header can hand-type a module version — is rejected by name."
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument(
        "--write",
        action="store_true",
        help="rewrite README.md from the manifest instead of failing on the difference",
    )
    parser.add_argument(
        "--tag",
        default=os.environ.get("RELEASE_TAG", ""),
        help="the vX.Y.Z tag being built; also assert it is the manifest's newest release",
    )
    parser.add_argument(
        "--published-tags",
        type=Path,
        help="with --tag: a file of the repository's tags, one per line; refuse when any other "
        "version in the manifest has no tag yet",
    )
    parser.add_argument(
        "--observed-digests",
        type=Path,
        help="a JSON file mapping each image reference of the newest release to the digest the "
        "registry resolves it to; refuse any that disagrees with the entry's 'digests'",
    )
    parser.add_argument(
        "--selftest",
        action="store_true",
        help="run this check against synthetic trees and assert it still rejects the bad ones",
    )
    args = parser.parse_args()

    if args.selftest:
        return selftest()

    try:
        manifest = load_manifest()
        check_bump(manifest)
        check_claims_versions(manifest)
        check_image_floors(manifest)
        check_release_paths(manifest)
        check_changelog(manifest)
        check_readme(manifest, args.write)
        check_script_banners()
        if args.tag:
            check_tag(manifest, args.tag)
            check_edge_image(manifest)
        if args.published_tags:
            if not args.tag:
                raise CheckFailed("--published-tags needs --tag: it checks what a tag publishes")
            check_published_tags(manifest, args.tag, args.published_tags)
        if args.observed_digests:
            check_observed_digests(manifest, args.observed_digests)
    except CheckFailed as exc:
        for line in str(exc).split("\n"):
            print(f"release-manifest — {line}", file=sys.stderr)
        return 1

    latest = manifest["releases"][manifest["latest"]]
    print(
        f"release-manifest — {manifest['module']} {manifest['latest']} "
        f"({latest['images']['api']}, {latest['images']['frontend']}) is stated once, in "
        f"{MANIFEST_PATH.name}, and {CHANGELOG_PATH.name} and {README_PATH.name} agree with it."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
