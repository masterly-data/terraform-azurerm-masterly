# Releasing the module

How a version of `masterly-data/masterly/azurerm` is released, what stands between a commit and
the public registry, and the repository settings that make the workflow the only path. The
step-by-step for the release commit itself is "Cutting a release" in the
[README](../README.md#cutting-a-release); this page covers the tag.

## Why the tag is the step that matters

The Terraform Registry publishes a version of this module from its own webhook the moment a `v*`
tag appears on this repository. Nothing in GitHub Actions takes part in that, and a published
version cannot be withdrawn, only superseded by the next one. Any check that runs because a tag
was pushed therefore runs too late to refuse it.

So the checks run before the tag exists. The commit being tagged merged to `main` earlier, as
the release-cut commit, and was tested as a release candidate in between; it may be behind
`main`'s head by the time it is tagged. The `cut-release` workflow
([`.github/workflows/cut-release.yml`](../.github/workflows/cut-release.yml)) takes two inputs:
`candidate`, the candidate's name (`vX.Y.Z-rc.N`), and `ring_record`, the candidate's latest
signed ring record as a compact JWS (an optional `summary` goes in the tag message). It has no
version or commit input: the version and the commit to tag are the record's `version` and
`module_commit`, read only once the record verifies. It creates the tag only when all of these
hold:

| Check | Where |
|---|---|
| The candidate name is `vX.Y.Z-rc.N`, matched before it is used | `scripts/release_gate.py` |
| The record is a compact JWS (three dot-separated base64url parts, decoded strictly), and its header is a JSON object with alg exactly `ES256`, typ exactly `masterly-ring-record+jwt`, a `ring-signing-*` kid present in the pinned keyset, and no `crit`. A `jwk`, `jku`, `x5c`, `x5u` or `x5t` in the header is never read | `scripts/release_gate.py`, main's copy, the header check of masterly-framework's ring-record.md |
| The ES256 signature verifies with the public key the kid names in `main`'s `release/ring-keys.json`, before anything in the payload is read | `scripts/release_gate.py`, through `openssl dgst -sha256 -verify` |
| The payload meets ring-record.md's schema (each required field, its type and pattern; unknown members are ignored) and its within-record rules: a non-empty history whose rings strictly increase, whose `at` never goes back, and whose last ring is `ring`. No `exp`, `nbf` or `iat` time check applies | `scripts/release_gate.py` |
| The record's ring is `stable` (ADR 0107 §5 tags only at Stable) and it is not withdrawn; the candidate's X.Y.Z is the record's `version` | `scripts/release_gate.py` |
| The record's commit is a commit on `main`, checked before it is handed to anything else | the `verify` job, `git merge-base --is-ancestor` |
| The tag does not exist yet, or already exists at exactly this commit; a tag at any other commit is refused, naming both commits. The commit an annotated tag points at is read from its peeled `^{}` line of `git ls-remote --tags origin 'v*'` | `scripts/release_gate.py` |
| The commit's `MANIFEST.json` has an entry for the version whose `images.api` and `images.frontend` are under `masterly.azurecr.io/release/` and whose `digests.api` and `digests.frontend` are each `sha256:` plus 64 lowercase hex and equal the record's `api_digest` and `frontend_digest` | `scripts/release_gate.py`, main's copy, reading the commit's file as data |
| The most recent `ci` run from the commit's push to `main` concluded success, which covers every job in `ci.yml` | `scripts/release_gate.py` |
| The commit's `MANIFEST.json`, `CHANGELOG.md` and README publish exactly this version | `scripts/check_release_manifest.py --tag`, `scripts/release_notes.py`, run against the commit's own tree |
| Every other version the commit's `MANIFEST.json` lists already has its tag, so the file at the new tag names only published versions | `scripts/check_release_manifest.py --tag --published-tags` |
| Every default image of the stable and previous channels of the commit's `MANIFEST.json` resolves in `masterly.azurecr.io` at the digest it records (or by tag, for an entry with no digests) | `scripts/check_release_images.py`, main's copy, in the `images` job with the `production` Environment's pull-only token |
| The stable entry's `edge_image`, when it names `masterly.azurecr.io/release/edge`, carries a keyless cosign signature and CycloneDX SBOM attestation at the identity customers verify it with: `masterly-application-backend`'s `.github/workflows/release.yml` at the tag of the entry's `images.api`, from GitHub's OIDC issuer. Upstream's Docker Hub reference, or no `edge_image`, names nothing Masterly signed and passes | `scripts/check_edge_signature.py`, main's copy, in the `images` job, with cosign pinned by sha256 and the same token |

`python3 scripts/release_gate.py --selftest` shows the gate refusing each of those faults: a
canary, beta or withdrawn record; a record signed by another key, edited after signing, with alg
`none` or `HS256`, typ `JWT` or none, an unknown or licence kid, `crit`, or an attacker's key in a
header `jwk`; a record that breaks the schema; an empty or unreadable record; a candidate that is
malformed or for another version; and digests that differ from the commit's manifest entry. Each
run signs its records with a throwaway P-256 key it makes with openssl and passes that key's JWKS
through `--ring-keys`, an argument for the selftest only; one scenario runs against the committed
keyset and is refused as an unknown kid. No key is committed. And
`python3 scripts/check_release_images.py --selftest` shows the image check refusing a missing
image, a moved tag and a missing or refused credential against a fake registry.
`python3 scripts/check_edge_signature.py --selftest` shows the edge signature check refusing a
signature at another identity, a missing attestation and a missing credential against a stand-in
cosign. CI runs all three on every pull request.

## Who dispatches it, and what it announces

At Stable, `promote.yml` in `masterly-data/masterly-release-tests` dispatches `cut-release` from
`main` with the candidate's name and its latest signed ring record (ADR 0107 §5); promote.yml
passes the latest record, so a withdrawal recorded after Stable is what the gate sees. The
owner's approval is the `production` Environment, on `promote.yml` and on this workflow's `images`
and `tag` jobs alike (ADR 0107 §6). A maintainer can still run it by hand with the same inputs,
and the same checks gate it: without a Stable record signed by a pinned key, nothing is tagged.

### The pinned ring keyset

[`release/ring-keys.json`](../release/ring-keys.json) is the release's only trust anchor: a JWKS
of EC P-256 public keys, keyed by kid. The gate reads `main`'s copy, which is
`scripts/release_gate.py`'s default; it is never a dispatch input, and a key carried in the token
is never used. Adding a ring key, or rotating one, takes a reviewed pull request to that file on
`main`: the owner exports the public key of `ring-signing-v1` (or its successor) from the signing
Key Vault as a JWK with `kty` `EC`, `crv` `P-256`, `x`, `y` and its `kid`, and nothing else
secret. A keyset that holds a non-EC key, a private part (`d`) or a kid twice is refused whole.
With no ring key pinned the keyset is `{"keys": []}` and every record is refused as an unknown
kid: no tag can be cut. Retiring a key is removing it in the same way; a record signed by a
removed key is then refused.

`ring-signing-v1` was pinned on 2026-12-18 (MAS-6676), for 0.28.0, the first release cut here. Its
public JWK came from license-issuer's published key set
(`https://eu.cp.masterlydata.com/v1/.well-known/license-keys.json`, which `promote.yml` already
verifies every Stable record against), not from the vault, and before the pull request
`scripts/release_gate.py --record-only` verified v0.28.0-rc.14's signed Stable record with it. A
rotation can take its key the same way: the key set is public, and the record proves the match.

Once the tag is at the commit, the `tag` job sends a `repository_dispatch` to
`masterly-data/masterly-release-tests`:

- `event_type`: `release-published`
- `client_payload.version`: the version, `X.Y.Z` (no leading `v`)
- `client_payload.tag`: the tag, `vX.Y.Z`
- `client_payload.commit`: the full 40-character SHA the tag points at

Nothing else is in the payload. It is sent only after a step that reads the tag back with
`git ls-remote` finds it at exactly that commit, and never when an earlier step or job failed. The
token that sends it is a second token of the release App, minted in the `tag` job with
`owner: masterly-data`, `repositories: masterly-release-tests` and `permission-contents: write`,
which is what `repository_dispatch` needs and nothing more. The `tag` job checks out nothing, so no
code from the release commit, or from anywhere else, runs while either token is in scope.

**A re-run at the same commit is safe.** If a run creates the tag and then fails (the dispatch
token cannot be minted, or the dispatch call fails), dispatch `cut-release` again with the same
candidate and record. The gate finds the tag already at the record's commit and passes, reporting it; the
`tag` job then mints no tag token, makes no tag or ref write, and goes on to confirm the tag and
send `release-published`. Every other check still runs again. A tag at another commit is still
refused, so a re-run cannot move or recreate a published tag.

Re-running the failed run itself works too, whether all jobs or only the failed ones. "Re-run
failed jobs" does not run `verify` again and replays its outputs from the earlier attempt, which
may still say the tag is absent. So the `tag` job does not rely on them: before it writes
anything, it reads where the tag is now, skips the write when the tag is at the commit, and
refuses when it is at another. Until 2026-11-20 it relied on `verify`'s output, and re-running
only the failed `tag` job after 0.25.0's tag was created failed with `Reference already exists`.
That run wrote nothing.

## At Stable: the evidence

The tag stays on the tested candidate, unchanged. The evidence that a version passed its rings
exists only after the tag, so it reaches readers afterwards, and no workflow writes to `main` to
deliver it. Once the version is Stable:

1. Open a pull request to `main` with the producer's `customer-summary/X.Y.Z.json`
   ([contract](customer-summary.md)). Do not edit the file by hand.
2. In the same pull request run `python3 scripts/release_evidence.py --write X.Y.Z`. It checks the
   summary against the contract, refuses on any failure, and writes the evidence block between
   `customer-evidence` markers at the end of the version's `## [X.Y.Z]` section of `CHANGELOG.md`.
   It does not touch the tag's copy of the changelog.
3. `release-metadata` runs `python3 scripts/release_evidence.py --check` on the pull request: it
   fails when a block differs from what its summary generates, when a summary has no block, and
   when a block has no summary.
4. Merge. The `release-evidence` workflow runs on the push to `main` that changes
   `customer-summary/**` (or by hand with a `version` input). For each changed summary it runs
   `python3 scripts/release_evidence.py --post-tag X.Y.Z`, which refuses a missing, failing or
   mismatched summary and a version with no tag, and gives the tag's changelog section followed
   by the block; then it runs `gh release edit` on that Release. It pushes nothing and holds only
   `contents: write` on `GITHUB_TOKEN`. The tag build's `release` job composes the same body
   with `--compose --optional` from main's summary, so re-running the tag build keeps the block.
   A re-run uses the workflow and scripts as they are at the tag: for a tag cut before the
   composer existed it drops the block, and if the block's rendering has changed on `main` since,
   it renders the older one. In either case re-dispatch `release-evidence` with the version to put
   main's rendering back.

## Live checks before the next tag

Every check above, except the `images` job's read of the registry, runs without Azure.
`terraform test` uses mock providers, so nothing that only Azure can answer has been tested when
CI is green: whether Azure accepts a resource, what a plan does to an install that already exists,
whether a role is enough. The rule for those is to plan, and where needed apply, a live install against the release candidate before it is tagged.

Some changes merge with a specific live check still owed. Each one is listed here until it has
been done, and the version that carries the change is not tagged while any is open. When a check
passes, delete its entry in the commit that records the result; when it fails, the change is
fixed or reverted on `main` first, and the candidate is cut again. Nothing in the workflow above
reads this list, so whoever runs `cut-release` reads it first.

**Released with checks open: 0.24.0 (owner decision, 2026-11-10).** The owner chose to release
0.24.0 with every entry below still open and to track them after the tag, rather than hold the
release: customers were installing images under a scan exception until a new version was
published. The decision and the tracking are on MAS-4312. This is a recorded exception for that
version, not a change to the rule: the next version is not tagged while an entry is open unless
the owner records the same kind of decision for it.

**Released with checks open: 0.28.0 (owner decision, 2026-12-18).** The owner chose to release
0.28.0 with every entry below still open, the two it is the first release to carry among them
(`ca-workers` on its own identity with `migrations = "start"` on `database_auth = "entra"`, MAS-4510,
and the recovery window's `ca-api` revision, MAS-5233), and to track them after the tag rather than
hold the release: 0.28.0 never reached customers, so the Registry has stood at 0.27.0 since
2026-12-02, and the test install runs `"job"` on `"entra"`, the shape that cannot show MAS-4510.
Like 0.24.0's, this is a recorded exception for that version, not a change to the rule.

### Open

**The `ca-workers` sizing and scaling inputs** (MAS-1296; in 0.18.0 in the
[changelog](../CHANGELOG.md)). On a live install with `enable_service_bus` and `enable_workers`
on, planned and applied from the candidate:

1. **An existing install updates in place.** Its plan updates `ca-workers` in place (the scale
   rule, the grace period) and adds the queue role assignment, and shows no grace-period diff on
   `ca-api` or `ca-frontend`, which keep Azure's default. No app's CPU, memory or replica bounds
   change unless the install set the new inputs.
2. **Data Owner at queue scope is enough.** A queue backlog scales `ca-workers` above
   `workers_min_replicas` and back down once the queue drains, with the role granted on the jobs
   queue only. If the scaler cannot read the message count at that scope, the fallback is the
   namespace, and docs/scaling.md, the changelog and the comment on the role assignment in
   `workers.tf` change with it.
3. **The scaler reaches a private Premium namespace.** The same, on a Premium namespace with
   public network access disabled, which is the production shape. This is the largest open risk:
   if the scaler cannot reach the namespace from the Container Apps environment, the rule fails
   on exactly the installs that need it, and that needs a decision before release.
4. **Role propagation on a first apply.** On an install where the role assignment is new, the
   scaler starts working once the assignment has propagated, without a second apply. Note how
   long that took.

Progress, 2026-10-22, on Masterly's reference install (`enable_service_bus` and
`enable_workers` on, standard namespace; applied on 0.19.0): item 1 in part — `ca-workers`
updated in place and the queue role assignment was added; item 2 in part — Azure accepted
`Azure Service Bus Data Owner` assigned at the jobs queue's scope (it needed the install's
role-assignment allow-list extended first). Not yet observed: the scaler scaling on a backlog,
items 3 and 4.

Afterwards, replace the "Not yet proven on a live install" paragraph in docs/scaling.md's
"How `ca-workers` scales" and the matching sentence in the changelog entry with what the run
showed.

**Built-in authentication (`builtin_auth`)** (in 0.19.0 in the [changelog](../CHANGELOG.md)).
Planned read-only against a live install that had configured built-in auth by hand on both apps:
both `authConfigs/current` resources imported with one `for_each` import block, no resource was
destroyed, and the hand-added `microsoft-provider-authentication-secret` on each app was replaced
by the module-managed secret of the same name. Not yet applied. Applied from the candidate:

1. **Azure accepts the configuration.** Both `azapi_resource.builtin_auth` instances apply at
   `2025-01-01`, and a second plan shows no change to either.
2. **The gate behaves as documented.** `ca-frontend` redirects an anonymous browser to Entra
   sign-in and serves a signed-in user; `ca-api` answers `401` with no token and with a token
   that is not an Entra token, and admits a client-credentials token from a service principal in
   `api_allowed_applications`.
3. **The frontend still reaches the api.** Signed in, the GUI's calls through the BFF succeed
   with the api gated, which is the in-environment path docs/identity.md says the gate does not see.
4. **The replaced secret works.** Sign-in completes after the apply, with the secret supplied as
   `builtin_auth_client_secret`.

Progress, 2026-10-22, on Masterly's reference install (applied on 0.19.0, run 39765411174):
item 1 in part — both configurations imported and applied, and a refreshing plan afterwards
proposed no change to either; item 2 in part — `ca-frontend` redirects a browser to Entra
sign-in, and `ca-api` answers `401` with no token and with a non-Entra token. Still open: a
service principal's client-credentials token admitted on `ca-api` (item 2), and a signed-in
session through the BFF (items 3 and 4).

The next candidate gates `ca-frontend` only (in 0.20.0 in the
[changelog](../CHANGELOG.md)). That withdraws the `ca-api` half of items 1 and 2, including the
open client-credentials check on `ca-api`: do not run it. Items 5 and 6 replace it. On the same
install, planned and applied from that candidate:

5. **The upgrade removes the api's gate and nothing else.** With the import block narrowed to
   `"frontend"` (or deleted), a refreshing plan from 0.19.1 shows exactly one change: destroy
   `azapi_resource.builtin_auth["api"]`. It shows no change to `builtin_auth["frontend"]`,
   `ca-api` or `ca-frontend`. After the apply, `ca-api` has no built-in auth configured (its
   **Authentication** page in the portal is empty), and a second plan shows no change. On an
   install with `api_ingress_external = true`, both plans also show the warning from
   `check.builtin_auth_does_not_gate_the_published_api`; it is expected, and it is not a change.
6. **The frontend still reaches the api.** Items 3 and 4, on the candidate: a signed-in session
   through the BFF succeeds with the api ungated, and the frontend's gate still redirects an
   anonymous browser to Entra sign-in.

**`ca-workers` on its own identity with the vault** (in 0.24.0 in the
[changelog](../CHANGELOG.md)). On a live install with the vault and `ca-workers` on, on
`migrations = "start"` with `database_auth = "password"`, and separately on BYO-DB, planned and
applied from the candidate:

1. **The plan moves only `ca-workers`.** It creates `id-<prefix>-workers` and its grants, updates
   `ca-workers` in place, and removes the apps identity's Service Bus Data Receiver and jobs-queue
   Data Owner. It replaces no app, shows no identity or env change on `ca-api`, and shows
   `ca-workers`' new identity in plain text rather than as a sensitive value.
2. **The old grants go after `ca-workers`' update.** Before the tag, confirm from the apply log
   that `module.masterly.module.workers[0].azurerm_container_app.this` reached "Modifications
   complete" before `module.masterly.azurerm_role_assignment.sb_receiver[0]` and
   `module.masterly.azurerm_role_assignment.sb_scaler[0]` started "Destroying". docs/data-plane.md and the changelog rely on
   the released module's `ca-workers` `depends_on` edges on those two grants (`workers.tf:189-190`),
   which Terraform records in state; this is the check that it destroys them only after updating
   their recorded dependent.
3. **The new revision starts.** It resolves its Key Vault references as `id-<prefix>-workers` and
   reads `database-url`. Note how long role propagation took, and whether the revision needed a
   restart: docs/data-plane.md's upgrade note says the module adds no wait.
4. **The pipeline keeps running.** A job queued before the apply and one queued after it both run
   as the new identity, and on the Service Bus binding the scaler still reads the queue. Email
   and Redis work as the new identity.
5. **The shapes that do not move plan no change from this.** The same candidate against an install
   on `"start"` with `database_auth = "entra"` showed no identity, grant or env change in 0.24.0.
   That shape moves in a later release; the next list covers it.

**`ca-workers` on its own identity with `migrations = "start"` on `database_auth = "entra"`**
(MAS-4510; in 0.28.0 in the [changelog](../CHANGELOG.md)). Before the release
that carries it ships, on a live install on that shape with `ca-workers` on:

1. **The floor names the right backend release.** The backend release that folded
   `changelog.d/api-workers-role.md` (ca-api grants the workers role on every Environment's
   database) is v0.147.0, or `api_image_workers_role_floor` (identity.tf) is corrected to it, and
   the channel's api image in `MANIFEST.json` is that release or later. With an older channel
   image the plan refuses every install on this shape that leaves `api_image` unset.
2. **The plan moves only `ca-workers`' identity and role.** It creates `id-<prefix>-workers`, its
   grants and `workers-database-url`, updates `ca-api` in place with `MASTERLY_API_WORKERS_ROLE`
   and `MASTERLY_API_WORKERS_ROLE_OBJECT_ID` only, updates `ca-workers` in place (identity, DSN
   references, `AZURE_CLIENT_ID`, `MASTERLY_MIGRATIONS=job`), and removes the grants
   `id-<prefix>-apps` held only for `ca-workers`. The apps' Entra administrator does not change,
   and no administrator names `id-<prefix>-workers`.
3. **`ca-workers` signs in after `ca-api`'s new revision has started.** Note whether a
   `ca-workers` replica restarted before the role existed, and that a job queued before the apply
   and one queued after it both run, in the control plane and in an Environment's database.

**Removing the apps' Postgres Entra administrator** (MAS-4061; in 0.24.0 in the
[changelog](../CHANGELOG.md)). The changelog and "The migrate job" in docs/data-plane.md promised this was
confirmed before 0.24.0 was released; it was never listed here, and it was not done. On a live
install on `database_auth = "entra"` with `migrations = "job"`, upgraded from 0.23.x in the order
that section gives, and separately on one moving from `"start"` straight to `"job"`:

1. **The plan removes only what the changelog names.** The administrator, `sb_receiver` and
   `sb_scaler` are destroyed, and nothing is replaced.
2. **What happens to the `id-<prefix>-apps` role.** Record what Azure does to that database
   role, which still owns the objects, when its administrator is removed.
3. **Both apps keep serving.** `ca-api` and `ca-workers`, signed in as `masterly_api` and
   `masterly_workers`, keep their database access through and after the apply.

When it passes, replace the "has not yet been confirmed" sentences in docs/data-plane.md's "The migrate
job" and in the 0.24.0 changelog entry with what the run showed.

**The recovery window's `ca-api` revision** (MAS-5233; in 0.28.0 in the
[changelog](../CHANGELOG.md)). With `builtin_auth_api`, opening the window now
changes `ca-api`'s environment (`MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL`), so it rolls a new
`ca-api` revision during the outage the fallback is for. Mock providers cannot show whether that
revision starts. On a live install with `builtin_auth_api = true` and an api image at `v0.146.0`
or later, with `builtin_auth_recovery_until` set to a time within 60 minutes, planned and applied
from the candidate:

1. **The plan changes `ca-api`'s environment and the two gates.** It updates `ca-api` in place,
   adding `MASTERLY_BUILTIN_AUTH_RECOVERY_UNTIL`, and turns both gates' `platform.enabled` off.
   It shows no change to `ca-workers`, a worker pool, `ca-frontend`'s environment or `ca-edge`.
2. **The new revision starts with managed-identity tokens.** As `id-<prefix>-apps` it resolves
   its Key Vault secret references, pulls its image where the registry is read with a managed
   identity, and on `database_auth = "entra"` or `redis_auth = "entra"` signs in to PostgreSQL
   or Redis. It becomes ready and takes all traffic, and the previous revision is deactivated.
   Note how long that took out of the window's 60 minutes.
3. **The application admits the recovery session.** With the window open, a break-glass sign-in
   and a signed-in session's call through the BFF succeed on the new revision. Note what the
   previous revision answered them with while the new one was starting.
4. **Closing rolls it back.** The first plan and apply after the time removes the variable,
   starts another `ca-api` revision that becomes ready, and turns both gates back on.

This run is made with Entra working, so it does not show what an Entra outage does to the
managed-identity tokens the revision starts with. Record that separately if it can be observed,
and say which of the two the run showed.

When it passes, replace the "has not yet been confirmed on a live install" sentence in
docs/identity.md's "Recovery fallback", and the matching sentence in the changelog entry, with
what the run showed.

## What makes the workflow the only path

On its own, the workflow is the documented path, not an enforced one: without further settings,
GitHub accepts a `v*` tag pushed from anyone's checkout, and that tag publishes. Three repository
settings close that (steps 1-3), step 4 lets `promote.yml` drive the workflow at Stable, and
step 5 pins the key a Stable record must be signed with.
They are applied by a maintainer, because a workflow cannot grant itself the right to be the only
thing that tags.

**Status: applied 2026-11-05** (MAS-4139; the workflow itself is MAS-274). The GitHub App
`masterly-module-release` (app ID 5629013) and the ruleset `release-tags` (id 26623122) are in
place, and the App is the ruleset's only bypass actor. A `v*` tag can now be created, moved or
deleted only by that App, through `cut-release`. GitHub refuses a hand-pushed one. The
Environment the release values live in moves from `release` to `production` (step 2); **owed by
the owner**: configure `production` as step 2 says, move the four values into it, and then delete
the `release` Environment. Until `production` holds them, the `images` job fails for want of the
registry token and nothing is tagged.

### 1. A release identity — a GitHub App

A tag ruleset needs a bypass actor that is this workflow and nobody's laptop. The workflow's own
`GITHUB_TOKEN` cannot be that actor: GitHub refuses the built-in GitHub Actions app as a bypass
actor on an organization's repository. A dedicated GitHub App can be, and a tag it creates also
starts `ci.yml`'s tag build, which publishes the GitHub Release page.

- Created under the organization, installable on that account only.
- Webhook inactive; no events subscribed.
- Repository permissions: **Contents: read and write**. Nothing else is added. Metadata: read is
  GitHub's mandatory default for every App, not an added permission.
- Installed on this repository, and for the Stable path also on `masterly-release-tests` (step 4,
  still owed). The workflow scopes each token it mints to one of them: the tag token to this
  repository, the dispatch token to `masterly-release-tests`.

### 2. The `production` Environment

The workflow's `images` and `tag` jobs run in the Environment named `production` (ADR 0107 §6).
It is the only place `RELEASE_APP_PRIVATE_KEY`, `RELEASE_APP_CLIENT_ID`, `RELEASE_ACR_TOKEN_NAME`
and `RELEASE_ACR_TOKEN_PASSWORD` live: never a repository or organization secret or variable, and
no other Environment. Configure it with:

- **Deployment branches and tags:** selected branches, `main` only — so a workflow edited on
  another branch cannot reach the App's key or the registry token. Set this before either secret.
- **Required reviewer:** the owner. GitHub asks for approval on each job that uses the
  Environment, so a release waits for two approvals, one before the registry read and one before
  the tag is created. That approval is the owner's GA decision for the candidate.
- **Environment secret** `RELEASE_APP_PRIVATE_KEY`: the App's private key.
- **Environment variable** `RELEASE_APP_CLIENT_ID`: the App's client ID.
- Optionally, **Environment variable** `RELEASE_DISPATCH_APP_CLIENT_ID` and **Environment secret**
  `RELEASE_DISPATCH_APP_PRIVATE_KEY`: another App's, used only for the `release-published`
  dispatch, when `masterly-module-release` is not installed on `masterly-release-tests`. Unset,
  the release App sends it.
- **Environment variable** `RELEASE_ACR_TOKEN_NAME` and **Environment secret**
  `RELEASE_ACR_TOKEN_PASSWORD`: the repository-scoped ACR token `pull-ci-cut-release` on the
  `pull-product-images` scope map, and its password. That scope map pulls the `release/` product
  repositories only, `release/edge` among them, which the edge signature check needs: cosign reads
  the signature and attestation attached to the digest there. The token cannot push, delete, or read `license-issuer`,
  `telemetry-receiver` or `web-chat`. Never a repository or organization secret. Until both are
  set the `images` job fails, naming the one missing, and no tag is created. The job's first step
  also refuses a run dispatched from any ref other than `main`, before anything reads the token.

`RELEASE_APP_CLIENT_ID` is set, so the workflow creates the tag as the App. Every check above still
runs first. If the variable is ever unset, the workflow falls back to its `GITHUB_TOKEN`, warns
that it did, and starts the tag build explicitly; the `release-tags` ruleset now refuses that
tag, so the fallback no longer publishes anything.

### 3. The tag ruleset

A repository ruleset on tags, with the App as its only bypass. `<APP_ID>` is the App's numeric
ID (not its client ID); for `masterly-module-release` it is 5629013:

```json
{
  "name": "release-tags",
  "target": "tag",
  "enforcement": "active",
  "conditions": { "ref_name": { "include": ["refs/tags/v*"], "exclude": [] } },
  "rules": [
    { "type": "creation" },
    { "type": "update" },
    { "type": "deletion" }
  ],
  "bypass_actors": [
    { "actor_id": <APP_ID>, "actor_type": "Integration", "bypass_mode": "always" }
  ]
}
```

```bash
gh api -X POST repos/masterly-data/terraform-azurerm-masterly/rulesets --input release-tags.json
```

`creation` is what refuses a hand-pushed release tag. `update` and `deletion` stop a published tag
being moved to another commit or removed, which would leave the registry's version and the
repository's tag describing different code. Apply it after step 2: from then on the
`GITHUB_TOKEN` path is refused by GitHub, which is intended.

### 4. The grants for the Stable path

**Status: owed by the owner** after the change that added the dispatch merges (split from
MAS-5007). Until both are in place, `promote.yml` cannot start `cut-release`, and a run started by
hand creates the tag and then fails at the dispatch token; dispatching it again once the grants
exist finishes it (above, "A re-run at the same commit is safe").

1. **The dispatch to `masterly-release-tests`.** Install `masterly-module-release` on
   `masterly-release-tests` too, keeping its one permission, Contents: read and write. Or create
   another App with that permission, install it on `masterly-release-tests` only, and set its
   client ID and key as `RELEASE_DISPATCH_APP_CLIENT_ID` and `RELEASE_DISPATCH_APP_PRIVATE_KEY` on
   the `production` Environment.
2. **`promote.yml` starting `cut-release`.** Install the App that `masterly-release-tests`'s
   `promote.yml` dispatches with on this repository with **Actions: read and write**, which is
   what `workflow_dispatch` needs. That App needs no Contents write here: the tag is still created
   only by `masterly-module-release`, the `release-tags` ruleset's only bypass.

The `release-tags` ruleset, the `production` Environment's protection rules and the first two
steps above do not change. `promote.yml` dispatches `cut-release` with `candidate` and
`ring_record` (MAS-5021); a dispatch that still sends `version` and `commit` is refused by GitHub
as unexpected inputs.

### 5. The ring key

**Status: owed by the owner.** Pin `ring-signing-v1`'s public JWK in `release/ring-keys.json`
through a reviewed pull request ("The pinned ring keyset", above). Until then every ring record is
refused as an unknown kid, so no tag can be cut, by `promote.yml` or by hand.

## Verifying

```bash
gh api repos/masterly-data/terraform-azurerm-masterly/rulesets \
  --jq '.[] | select(.target == "tag") | {name, enforcement}'
gh api repos/masterly-data/terraform-azurerm-masterly/environments/production \
  --jq '{name, rules: [.protection_rules[].type], branches: .deployment_branch_policy}'
jq '[.keys[] | {kid, kty, crv}]' release/ring-keys.json
```

The `production` Environment shows a `required_reviewers` and a `branch_policy` rule, and the
keyset lists the `ring-signing-*` kid the signing Key Vault holds.

The first release cut through the workflow is the end-to-end proof: confirm the version appears on
the registry and that its GitHub Release page is published.
