# The release manifest

[`MANIFEST.json`](../MANIFEST.json) is this module's machine-readable statement of what each
published version *is*: the module version, and the `api` and `frontend` container images that
version was released against. It exists so that fact is written down once and read everywhere,
rather than retyped into a README, a docs page and a pinned install and left to drift apart.

This document is the contract. It is written for the programs that parse the manifest — the
public documentation build, an install's own version-checking tooling, anything that wants to
answer "which images go with module `X.Y.Z`?" without asking a human. If you are cutting a
release rather than consuming one, see "Cutting a release" in the [README](../README.md).

The module version is the primary key. It is the one customer-facing version (ADR 0062): the git
tag, the Terraform Registry version and the version a customer pins are the same number, and the
image tags are what that number resolves to.


## Where to get it

The manifest lives at the repository root and is published with every tag.

| You want | Read |
|---|---|
| The current release | `https://raw.githubusercontent.com/masterly-data/terraform-azurerm-masterly/main/MANIFEST.json` |
| One specific release | `https://raw.githubusercontent.com/masterly-data/terraform-azurerm-masterly/vX.Y.Z/MANIFEST.json` |
| A local checkout | `MANIFEST.json` at the root of the module |

Prefer the tag URL when you are asking about a particular version, and `main` when you are asking
what the newest version is. Both are plain static files over HTTPS: no credential, no API token,
no rate-limited API call. The file is small enough to fetch on every build; cache it on ETag if
you fetch it often.

A version is published when its tag exists, not when its entry reaches `main`. A release is cut
in a commit that merges to `main` first; that commit is a release candidate, tested before it is
tagged, and the tag that publishes it is a later, separate step. So for a while `main`'s
`latest`, and possibly other recent entries, can name a version the registry does not serve yet.
A tag URL never does: the file at `vX.Y.Z` is the one that was published. If you need the newest
*published* version, take the highest key of `releases` on `main` whose `vX.Y.Z` tag exists
(`git ls-remote --tags` on this repository, or the registry's version list).

A Stable version's redacted test-evidence summary lives beside the manifest, under
`customer-summary/`; its contract is [customer-summary.md](customer-summary.md).

The manifest names no commit. It cannot: a release's entry is written in the commit that is then
tagged, so it would have to contain its own hash. The tag is the commit pointer — `git rev-parse
"vX.Y.Z^{commit}"` resolves it locally, and the GitHub ref API resolves it remotely.


## The shape

```json
{
  "schema_version": 1,
  "module": "masterly-data/masterly/azurerm",
  "latest": "1.2.3",
  "image_floors": {
    "api": {
      "minimum": "vA.B.C",
      "below_minimum": "what an api image older than vA.B.C does wrong",
      "unpublished": ["vA.B.D"]
    },
    "frontend": {
      "minimum": "vD.E.F",
      "below_minimum": "what a frontend image older than vD.E.F does wrong"
    }
  },
  "releases": {
    "1.2.3": {
      "date": "2026-01-31",
      "images": {
        "api": "masterly.azurecr.io/release/api:vA.B.C",
        "frontend": "masterly.azurecr.io/release/frontend:vD.E.F"
      },
      "digests": {
        "api": "sha256:<64 hex characters>",
        "frontend": "sha256:<64 hex characters>"
      },
      "api_claims_version": 1
    }
  }
}
```

The values above are illustrative. Read the real ones from the file; a version transcribed into
your own source is the defect this manifest exists to kill.

| Field | Type | Required | Meaning |
|---|---|---|---|
| `schema_version` | integer | yes | The version of *this shape*. `1` today. See "Compatibility". |
| `module` | string | yes | The Terraform Registry source, `namespace/name/provider`. |
| `latest` | string | yes | The newest module version. Always a key of `releases`, and always the highest of them by semver. On `main` it may be a release cut but not tagged yet; see "Where to get it". |
| `releases` | object | yes | Releases, keyed by module version. Never empty. A key is published once its `vX.Y.Z` tag exists; on `main`, the newest keys may be cut but not tagged yet. |
| `releases["X.Y.Z"]` | object | yes | One release. The key is a bare semver — `1.2.3`, **not** `v1.2.3`. |
| `releases["X.Y.Z"].date` | string | yes | The release date, `YYYY-MM-DD`: the day the release was cut. The tag follows the merged release commit, so it may be dated later. |
| `releases["X.Y.Z"].images` | object | yes | The images the release was tested against: `api` and `frontend`, and optionally the per-role images. No other key is accepted by the release check. |
| `releases["X.Y.Z"].images.api` | string | yes | `registry/repository:tag`, with the repository `release/api`: `masterly.azurecr.io/release/api:vX.Y.Z`. Two exceptions: an entry naming a tag `image_floors` lists as `unpublished`, and an older entry with a `known_issue` naming `api` at the registry root (`masterly.azurecr.io/api:vX.Y.Z`). See "The image path". |
| `releases["X.Y.Z"].images.frontend` | string | yes | Same form, with the repository `release/frontend`, and the same two exceptions (`masterly.azurecr.io/frontend:vX.Y.Z` at the root). |
| `releases["X.Y.Z"].images.migrate` | string | no | Same form, with the repository `release/migrate`. An entry naming it records `digests`. See "The per-role images". |
| `releases["X.Y.Z"].images.worker_core` | string | no | Same form, with the repository `release/worker_core`. An entry naming it records `digests`. |
| `releases["X.Y.Z"].images.worker_integration` | string | no | Same form, with the repository `release/worker_integration`. An entry naming it records `digests`. |
| `releases["X.Y.Z"].images.serve` | string | no | Same form, with the repository `release/serve`. An entry naming it records `digests.serve`. The module resolves it to `release/serve@<digest>`. See "The per-role images". |
| `releases["X.Y.Z"].digests` | object | no | The image digests of the release candidate. Absent from releases cut before the field existed. See "The digests". |
| `releases["X.Y.Z"].digests.api` | string | with `digests` | `sha256:` and 64 lowercase hex characters: the `api` build the release candidate was tested with. |
| `releases["X.Y.Z"].digests.frontend` | string | with `digests` | Same form, for the `frontend` image. |
| `releases["X.Y.Z"].digests.<role>` | string | with the per-role image | Same form, for `migrate`, `worker_core`, `worker_integration` or `serve`, copied from the backend release record. |
| `releases["X.Y.Z"].api_claims_version` | integer | see "The api claims version" | The licence claims version the release's `api` image verifies, `0` or more. May be absent from releases cut before the field existed; read an absent value as `0`. |
| `releases["X.Y.Z"].known_issue` | string | no | Present when the release was later found faulty, as plain text for people: what is wrong and which release to move to. Do not parse it. See "The known issue". |
| `releases["X.Y.Z"].edge_image` | string | no | The module's default `ca-edge` (Envoy) image for the release, as one full reference pinned by digest: `registry/repository:tag@sha256:<64 lowercase hex>`, for example `masterly.azurecr.io/release/edge:vA.B.C@sha256:<64 hex characters>`. Releases cut before Masterly republished the image record the upstream `docker.io/envoyproxy/envoy` reference instead. Not a key of `images` or `digests`. Absent from releases cut before the field existed, and optional after it. See "The edge image". |
| `releases["X.Y.Z"].serve_gate_passed` | boolean | no | `true` when the release's `images.serve` passed its gate (ADR 0124 D7: the authorization-equivalence and `/v1` compatibility tests). Only ever `true`, and only on an entry that names `images.serve`; a release whose serve image has not passed leaves it out. Read an absent value as "not recorded". See "The serve gate". |
| `image_floors` | object | no | The oldest image of each app an install can run, and the image tags with no published image, keyed by image name (`api`, `frontend`). Added within `schema_version` 1; absent from the file at tags cut before it existed. See "The image floors". |
| `image_floors.<image>.minimum` | string | with the image | The floor: the oldest image tag, `vX.Y.Z`, an install can run for that app. |
| `image_floors.<image>.below_minimum` | string | with the image | What an image older than `minimum` does wrong, as plain text completing "an image older than the floor …". For people; do not parse it. |
| `image_floors.<image>.unpublished` | array of strings | no | Image tags, `vX.Y.Z`, that have no published image in the registry. An absent list means none. |
| `$comment` | string | no | A note to human readers. **Ignore it.** It carries no data and may change or vanish at any time. |

One rule holds between releases as well as within one: the newest release bumps the module at
least as far as the larger of its `api` and `frontend` image bumps since the release before it.
A module patch therefore moves its images by patches at most. Image tags are `vX.Y.Z` for that
comparison to be made.

Every one of these is enforced on each pull request and on each tag build by
[`scripts/check_release_manifest.py`](../scripts/check_release_manifest.py), so a release that
violates the table above does not reach you quietly. That checker is itself checked:
`--selftest` stages deliberately broken manifests and asserts each is still rejected.


## What the image pair means, and what it does not

`images` names what Masterly's own reference install had applied when that module version was
tagged — the combination the release was exercised against. It is the right answer to "what
should I pin for a fresh install of module `X.Y.Z`?".

It is **not** a claim about what any given install is running now. The module seeds a newly
created Container App with these tags and then ignores image drift, so an install's running tags
move on from the manifest's pair as its own delivery pipeline rolls forward. A consumer comparing
a live install's tags against the manifest is measuring drift, which may be entirely expected;
it is not measuring a fault.


## The image path

A release names its images under the `release/` path of its registry, bar the older entries listed
below, as `<registry>/release/<image>:<tag>`: `masterly.azurecr.io/release/api:vX.Y.Z` and
`masterly.azurecr.io/release/frontend:vX.Y.Z`, and likewise `release/migrate`,
`release/worker_core`, `release/worker_integration` and `release/serve` for a per-role image. That is also the
repository the module's own default image references pull, so the pair an entry names and the pair
an install that sets no `api_image` or `frontend_image` pulls are the same repositories. A mirror
holds the images under the same `release/<image>` repositories; only the registry host differs.

The release check refuses an entry that names an image under any other repository, with two
exceptions. Both cover `api` and `frontend` only, never a per-role image:

- **A never-published tag.** An entry whose image names a tag `image_floors` lists as
  `unpublished`: that image was never pushed under any path, so no `release/` copy of it can
  exist, and the entry keeps the references it was cut with. Today that is `0.17.0`, which also
  records a `known_issue`.
- **An older entry at the registry root, with a `known_issue`.** An entry other than `latest`
  that records a `known_issue` may name its `api` or `frontend` image at the registry's root, as
  `<registry>/api:<tag>` or `<registry>/frontend:<tag>`, because that is the only place its build
  was pushed. The repository must be exactly the image's name: `candidate/api` or any other
  repository is still refused, and `latest` never has this exception. Today that is `0.15.0` and
  `0.16.0`.

Where each entry's images are:

- **`0.22.0` and later** were published under `release/` by the release itself (MAS-4213,
  2026-11-06).
- **`0.18.0` to `0.21.0`** were published under `release/` by the MAS-4658 backfill.
- **`0.17.0`**'s `api` image was never published; its entry names the root path it was cut with
  and records a `known_issue`.
- **`0.15.0` and `0.16.0`** exist only at the registry's root, as
  `masterly.azurecr.io/api:<tag>` and `masterly.azurecr.io/frontend:<tag>`. Those builds are
  **unsigned** and were never copied under `release/`, so each entry names the root path and
  records a `known_issue` saying to move to `0.18.0` or later.

Until 2026-10-31 the entries named each image at the registry's root, as
`masterly.azurecr.io/<image>:<tag>`. On that day the entries on `main`, bar `0.17.0`, moved to
the `release/` path with their tags and `digests` unchanged. `0.15.0` and `0.16.0` have since
moved back to the root, because their builds were never published under `release/`. The file at
a tag cut before the move still names the path that was current when that
tag was cut. See "Compatibility".

## The per-role images

Beside `api` and `frontend`, an entry may name four per-role images the backend release
publishes: `migrate`, `worker_core`, `worker_integration` and `serve`. The role set is closed. `api`
and `frontend` are required, the four per-role images are optional, and the release check refuses any
other key in `images`, naming the allowed set, so a misspelt or invented role cannot slip in.

A per-role image takes the same form as the others, `images.<role> =
<registry>/release/<role>:<tag>`, for example `masterly.azurecr.io/release/worker_core:vX.Y.Z`,
and its build is recorded in `digests.<role>`. An entry that names any per-role image records
`digests`, and so records one for every image it names: a per-role image recorded by tag alone is a
movable reference. Its digest does not go inside the image value; a value carrying `@sha256:` is
refused. A per-role image under the build repository (`<registry>/worker_core:<tag>`) or under
`candidate/` is refused as well, because only the `release/` path holds signed, attested images.

`serve` is the first per-role image the module itself resolves to run: the `release-channel` module
reads `images.serve` and `digests.serve` and resolves `<registry>/release/serve@<digest>`, with no tag
fallback because a per-role image always has a digest. A release that names no `serve` resolves
none, and that never refuses a plan. The registry check (`check_release_images.py`) verifies
`release/serve` for a channel's release only when that release names `images.serve`.

Both the tag and the digest are copied from the backend release record, never retyped. The check
is offline, so it proves their shape and that no two images share a digest, not that the tag
resolves to that digest.

## The digests

`digests` was added within `schema_version` 1, as the compatibility rules below allow: a new key
inside a release entry. A consumer that ignores keys it does not recognise needs no change.

A release candidate is a commit of this module together with the exact builds of every
image it names (`api` and `frontend`, and any per-role image) it was tested with. A tag can be moved to another build and a digest cannot, so `digests`
is how an entry says which builds those were. The image values stay `registry/repository:tag`:
the tag is still what an install pins, and the digest is the build that tag was recorded against.

When an entry has `digests`, it has one for every image it names, and no other. Older releases
have none, and no `digests` will be added to them after the fact.

What the release check proves about digests on every pull request is their shape: one present for
every image the entry names, each a `sha256:` digest, and not the same digest for two images. It makes no network call, so it
cannot see what a tag resolves to in the registry. That comparison is a separate, explicit step:
whoever cuts the release reads each image's digest from the registry and passes them with
`--observed-digests`, and the check refuses any digest that disagrees with what its tag
resolves to, naming both: a tag that names another build is not the build that was tested.

`cut-release` refuses a tag until every default image of the stable and previous channels
resolves in `masterly.azurecr.io`. Its `images` job runs `scripts/check_release_images.py` on the
release commit's manifest, read as data: for each channel's release it checks
`release/<role>@<digest>` where the entry records `digests`, and that the tag its `images` value
names resolves to that digest; where the entry records none, `release/<role>:<tag>`. A reference
that does not resolve, or a tag at a digest the entry does not record, fails the job by name. It
reads the registry with the ACR token `pull-ci-cut-release` on the `pull-product-images` scope
map, pull-only on `release/api` and `release/frontend` (it reads no per-role image except `serve`, and
`serve` only when a channel's release names it; the scope map must list `release/serve` before such
a release is cut, because the check asks for that scope only then), held by the `production` Environment: the
variable `RELEASE_ACR_TOKEN_NAME` and the secret `RELEASE_ACR_TOKEN_PASSWORD`. With either unset
the job fails, naming it. The same check by hand, with the token's password read without echo:

```bash
export RELEASE_ACR_TOKEN_NAME=pull-ci-cut-release
read -rs RELEASE_ACR_TOKEN_PASSWORD && export RELEASE_ACR_TOKEN_PASSWORD
python3 scripts/check_release_images.py --manifest MANIFEST.json
```

If you are verifying an install yourself, compare the digest your registry reports for each
pinned tag with `digests`.

## The api claims version

`api_claims_version` was added within `schema_version` 1, as the compatibility rules below allow:
a new key inside a release entry.

A licence states, in its signed header, the lowest licence claims version an install may verify
it with — its claims floor. Each `api` build verifies one claims version, and refuses at startup a
licence whose floor is above it. `api_claims_version` records that number for the release's `api`
image, so the question "can this image run on this licence?" can be answered without the image.
The module answers it at `terraform plan`: when a licence's floor is above the claims version
recorded for the pinned `api_image`, the plan fails and names the `api` release to move to. It
reads the manifest that ships inside the module, so the answer needs no network call.

A release cut before the field existed has no value, and an absent value reads as `0`: every
`api` image released before the field existed verifies claims version 0. From the first release
that records it, every newer release records it too, and the value never decreases as the `api`
image moves forward — a build never forgets a claims version an older build verified. The release
check enforces both.

## The image floors

`image_floors` was added within `schema_version` 1, as the compatibility rules below allow: a new
top-level key. A consumer that ignores keys it does not recognise needs no change.

A floor is a fact about an app's images, not about one module release: an image older than it
misbehaves in a way no `terraform plan` can see, whichever module version names it. So it is
stated once, at the top level, rather than in every release entry. `below_minimum` says what goes
wrong below it. `unpublished` names tags that exist in the application's history but have no
image in the registry, so a pin naming one fails when the image is pulled.

Use it to refuse, before an apply, an `api_image` or `frontend_image` older than its app's
`minimum` or named in its `unpublished` list. Compare tags by semver, as below, never as text. An
app with no entry has no stated floor; do not read that as permission to pin any image.

The release check holds every release entry to the floors: no release names an image below its
app's `minimum`, and the newest release names no tag in `unpublished`, because a release recorded
as tested against either would contradict the floor. A floor therefore never rises above an image
a recorded release names. An older release may name an `unpublished` tag, but only when its entry
records a `known_issue`: it was cut against an image that turned out never to have been published.
The README's statement of the floors is generated from this key.

## The known issue

`known_issue` was added within `schema_version` 1, as the compatibility rules below allow: a new
key inside a release entry. A consumer that ignores keys it does not recognise needs no change.

An entry carries it when its release was later found faulty, for example when an image it names
turned out never to have been published. It is plain text for people, saying what is wrong and
which release to move to; do not parse it. Do not pin the image pair of an entry that has one
without reading it. It is the one field that may be added to an entry after that release is
published, on `main` only: the file at the release's own tag does not carry it.

## The edge image

`edge_image` was added within `schema_version` 1, as the compatibility rules below allow: a new
key inside a release entry. A consumer that ignores keys it does not recognise needs no change.

It pairs the release's edge with its `api` and `frontend`. When an entry carries it, a consumer
may assume:

- it is the `ca-edge` image the module pins by default at that release, `edge_default_image` in
  `edge.tf`; the release check refuses a tag whose newest entry records any other value, and,
  once `edge.tf` pins Masterly's copy under `release/edge`, a tag whose newest entry records none,
  because the entry is what the registry check before the tag reads to prove the copy exists;
- an install that sets `edge.image` runs that image instead: the field is the module's default,
  not what a given install pulls;
- it is upstream's Envoy image, not a Masterly build: Masterly republishes it unchanged, at
  upstream's digest, as `release/edge` on `masterly.azurecr.io`, so the digest also identifies
  the image on Docker Hub. Releases cut before that record the Docker Hub reference itself.
  The image path rule ("The image path") does not apply to it, because it is not a key of
  `images`;
- an install whose apps pull from a registry runs it from that registry's `release/edge`, at the
  recorded tag and digest; one with no registry block pulls the same tag and digest from
  `docker.io/envoyproxy/envoy`;
- it is one full reference, `registry/repository:tag@sha256:<64 lowercase hex>`, the tag for
  people and the digest for pulling. The release check refuses a tag with no digest, a digest with
  no tag, and a digest that is short or not lowercase hex.

An absent value means only that the release did not record one; it says nothing about the edge.
Entries cut before the field existed are not back-filled.

## The serve gate

`serve_gate_passed` was added within `schema_version` 1, as the compatibility rules below allow: a
new key inside a release entry. A consumer that ignores keys it does not recognise needs no change.

It records that the release's serve image passed its gate (ADR 0124 D7): the
authorization-equivalence and `/v1` compatibility tests that must pass before any route goes to
it. When an entry carries it, a consumer may assume:

- it is the JSON literal `true`; the release check refuses `false`, a string such as `"true"` and a
  number such as `1`. A release whose serve image has not passed leaves the key out;
- the entry names `images.serve`, the image the gate was recorded for; the release check refuses
  the key on an entry with no serve image;
- it covers that image only. The module reads it only for a channel's release whose
  `images.serve` it resolves; an install that sets `serve_image` records its own gate with the
  `serve_gate_passed` input instead, and the release's key never applies to it.

An absent value means the release did not record the gate. Entries cut before the field existed
are not back-filled.

## Compatibility

**Stable while `schema_version` is `1`.** Every field in the table above keeps its name, its type
and its meaning. `latest` stays a key of `releases` and stays the highest version present.
`releases` stays an object keyed by bare semver. Image values stay parseable as
`registry/repository:tag`, and the repository of each is `release/<image>` (`release/api`,
`release/frontend`, and `release/<role>` for a per-role image), bar two exceptions for `api` and
`frontend`, described in "The image path": an entry naming a never-published tag, and an older
entry with a `known_issue` naming the image at the registry root (`<registry>/api:<tag>`,
`<registry>/frontend:<tag>`).

**One value change, 2026-10-31.** The image values of the entries on `main`, bar `0.17.0`, moved
from `masterly.azurecr.io/<image>:<tag>` to `masterly.azurecr.io/release/<image>:<tag>`, with the
same tags and the same `digests`. `0.15.0` and `0.16.0` have since moved back to the root path,
with a `known_issue`, because their builds were never published under `release/`; see "The image
path". No field was renamed, removed or retyped, and no field changed meaning: `images` still
names the builds the release was tested against. A consumer that reads the reference from the
file needs no change. A consumer that builds a reference from a tag, or
that matches or mirrors images by repository path, now uses `release/api` and `release/frontend`.

**One deliberate change of meaning, 2026-10-06 (ADR 0106).** Releases are now cut in a commit
that merges to `main` before the version is tagged, so the meanings of `latest`, `releases` and
`date` broadened once, within `schema_version` 1. On `main`, `latest` (and any entry whose tag
does not exist yet) may name a release that is cut but not yet tagged, and `date` is the day the
release was cut. The file read at any `vX.Y.Z` tag keeps its old meaning exactly: every version
in it is published, and `latest` is the newest published version as of that tag; the release
workflow refuses to create a tag whose commit lists any other version that has no tag yet. No
field was renamed, removed or retyped. This is a one-time change; any further change of meaning comes with
a `schema_version` bump.

**May appear without a `schema_version` bump — parse permissively:**

- new entries in `releases` (that is the point of the file);
- new top-level keys;
- new keys inside a release entry;
- new named images alongside `api` and `frontend`, if the module ever ships another app.

**The per-role images, added within `schema_version` 1.** An entry may name `migrate`,
`worker_core`, `worker_integration` and `serve` beside `api` and `frontend`, each as
`registry/release/<role>:<tag>` with its `digests.<role>`. This is an addition within
`schema_version` 1, the "new named images" case above: no existing field is renamed or retyped,
and an entry that names only `api` and `frontend` stays valid. See "The per-role images".

**The edge image, added within `schema_version` 1.** A release entry may carry `edge_image`, the
module's default `ca-edge` image as a full digest-pinned reference. This is the "new keys inside a
release entry" case above, not a new named image: it is outside `images` and `digests`, no
existing field is renamed or retyped, `schema_version` stays `1`, and an entry without it stays
valid. See "The edge image".

**The serve gate, added within `schema_version` 1.** A release entry may carry
`"serve_gate_passed": true`, the record that its `images.serve` passed its gate. This is the "new
keys inside a release entry" case above, not a new named image: it is outside `images` and
`digests`, no existing field is renamed or retyped, `schema_version` stays `1`, and an entry
without it stays valid. See "The serve gate".

Ignore keys you do not recognise. Do not fail on them, and do not assume `images` has exactly two
members. The producer is stricter than the consumer: the release check accepts only the six roles
named in "The per-role images" in `images`, and refuses an `edge` key there.

**Will not happen without a `schema_version` bump:** renaming, removing or retyping any field in
the table; `releases` becoming an array; version keys growing a `v` prefix; `date` changing
format.

So the one compatibility check a consumer owes itself is:

```python
if manifest["schema_version"] != 1:
    raise SystemExit("MANIFEST.json speaks schema %s; this tool understands 1"
                     % manifest["schema_version"])
```

Refuse loudly rather than guessing. A consumer that silently tolerates an unknown schema is how a
stale value survives a shape change.

**`releases` is not complete history.** The manifest was introduced part-way through this
module's life, and versions tagged before it exist with no entry. Treat a lookup miss as "not
recorded", not as "no such version" — and never as a reason to fall back to a hard-coded pair.


## Consuming it

Read the current version and its images:

```bash
curl -fsSL https://raw.githubusercontent.com/masterly-data/terraform-azurerm-masterly/main/MANIFEST.json \
  | jq -r '.releases[.latest] as $r | "\(.latest)\t\($r.images.api)\t\($r.images.frontend)"'
```

Ask what a version you already pin was released against:

```python
import json
import urllib.request

RAW = "https://raw.githubusercontent.com/masterly-data/terraform-azurerm-masterly/main/MANIFEST.json"


def images_for(version: str) -> dict[str, str] | None:
    """The image pair module `version` was released against, or None if it predates the manifest."""
    with urllib.request.urlopen(RAW, timeout=10) as response:
        manifest = json.load(response)
    if manifest["schema_version"] != 1:
        raise RuntimeError(f"unsupported manifest schema {manifest['schema_version']}")
    release = manifest["releases"].get(version.removeprefix("v"))
    return release["images"] if release else None
```

Note the `removeprefix("v")`: tags carry the `v`, manifest keys do not.

If you list or order releases, sort by semver rather than by string — `0.9.0` and `0.10.0`
compare the wrong way as text:

```python
def semver(version: str) -> tuple[int, int, int]:
    major, minor, patch = version.split(".")
    return int(major), int(minor), int(patch)


ordered = sorted(manifest["releases"], key=semver, reverse=True)  # ordered[0] == manifest["latest"]
```

You never need that to find the newest release: `latest` is guaranteed to be it, and the release
check fails the build if the two ever disagree. Sort only when you want the whole list in order,
or the release before the current one.
