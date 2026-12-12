"""Decide whether a release candidate may be tagged: the check the cut-release workflow runs
BEFORE the tag exists.

A tag on this repository is the release. The Terraform Registry publishes a version from its own
webhook the moment the tag appears, and a published version cannot be withdrawn, only superseded.
Every check that runs on the tag build therefore runs too late to refuse anything: it can turn red,
but the version is already public. The only place a gate can say no is before the tag is created,
so `.github/workflows/cut-release.yml` runs this script first and creates the tag only when it
passes (MAS-274).

What may be tagged comes from one place: the candidate's signed ring record (ADR 0107 §5;
masterly-framework docs/architecture/ring-record.md). masterly-release-tests's promote.yml
dispatches cut-release with the candidate's name (vX.Y.Z-rc.N) and its latest ring record, a
compact JWS. The version and the commit to tag are read from the record once its signature
verifies; neither is typed in. The record is trusted only when it verifies, offline, against a
public key pinned in this repository: `release/ring-keys.json`, a JWKS of EC P-256 keys keyed by
kid, which changes only through a reviewed pull request to main. No dispatch input and no key
carried in the token can choose the key.

It refuses, with a message that names the fault, when:

  * the candidate name is not vX.Y.Z-rc.N;
  * the record is empty, unreadable, or not a compact JWS (three dot-separated base64url parts);
  * the record's header is not a JSON object whose alg is exactly ES256, whose typ is exactly
    masterly-ring-record+jwt, whose kid names a ring-signing key in the pinned keyset, and which
    carries no crit. A key, key URL or certificate in the header (jwk, jku, x5c, x5u, x5t) is
    never read: the key comes from the pinned keyset by kid alone, and the algorithm is fixed here;
  * the ES256 signature does not verify with that key. Nothing in the payload is read before it
    does;
  * the payload breaks ring-record.md's schema (each required field, its type and its pattern;
    unknown members are ignored), or its within-record rules: a non-empty history whose rings
    strictly increase, whose `at` never goes back, and whose last ring is `ring`. No exp, nbf or
    iat time check applies: a record does not expire;
  * the record's ring is not `stable` (ADR 0107 §5 tags only at Stable), or it is withdrawn;
  * the candidate's X.Y.Z is not the record's version;
  * the tag v<version> already exists at another commit than the record's module_commit — a
    published version cannot be replaced or moved, so the answer is the next version. The commit
    a tag points at is the peeled one (`^{}`) for an annotated tag, so a tag object's own SHA is
    never mistaken for the commit;
  * the module_commit's MANIFEST.json has no entry for the version, or the entry does not name its
    `api` and `frontend` images under `masterly.azurecr.io/release/` with a `digests.api` and a
    `digests.frontend` that are each `sha256:` plus 64 lowercase hex, or those digests are not the
    record's api_digest and frontend_digest — the tag publishes exactly the builds that were
    promoted, never image tags alone, which can be moved;
  * the commit has no `ci` workflow run from a push to `main` — it never reached `main`, so no
    check has passed on it where it will be released from;
  * that run, the most recent for the commit, has not finished, or finished with anything other
    than success. The run's conclusion covers every job in `ci.yml` at once: `validate` (the check
    the `main` branch ruleset requires), shellcheck, the diagnostic bundle and the release
    metadata — so there is no second list of job names here to fall out of step with the
    workflow.

A tag that already exists at exactly the record's commit is not refused: it is what a run that
created the tag and then failed later leaves behind, so dispatching the same candidate and record
again finishes that release (the workflow skips the tag write and goes on) instead of failing on
it.

What it does not check, because the workflow checks it with the tools built for it: that the
commit is on `main` (`git merge-base --is-ancestor`), and that the manifest, the changelog and the
README at that commit publish this version (`scripts/check_release_manifest.py --tag` and
`scripts/release_notes.py`, run against the commit's own tree). The manifest entry is checked
here, by `main`'s copy of this script reading the commit's file as data, so the rule binds every
commit dispatched, including one cut before the rule existed. Nor does it hold any earlier record,
so it applies no rule between two records: promote.yml passes the latest one.

Inputs are files rather than API calls, so the decision can be tested without a network:

  --candidate    the candidate's name, vX.Y.Z-rc.N;
  --ring-record  a file holding the candidate's ring record, the compact JWS;
  --ring-keys    the JWKS the record must verify against. It defaults to `release/ring-keys.json`
                 beside this script, and the workflow never passes it, so a release reads main's
                 pinned file. The selftest passes a throwaway key's JWKS;
  --runs         the JSON the Actions API returns for
                 `GET /repos/{owner}/{repo}/actions/workflows/ci.yml/runs?head_sha=...&event=push`
                 (the object with `workflow_runs`, or a bare list of runs);
  --tags         the repository's tags as `git ls-remote --tags origin 'v*'` prints them, peeled
                 lines included: `<sha>TAB refs/tags/<name>`, and `<sha>TAB refs/tags/<name>^{}`
                 for the commit an annotated tag points at. Any other line is refused;
  --manifest     the release commit's MANIFEST.json (`git show <commit>:MANIFEST.json`).

On success the tag name is printed on stdout and nothing else, so a workflow can capture it; the
reasoning goes to stderr. `--existing-out FILE` receives `true` when the tag already exists at the
commit and `false` when it is still to be created; nothing is written to it when the gate refuses.

`--record-only` checks the candidate and the record alone, which is how the workflow learns the
commit it must fetch the CI runs and the manifest for. On success it prints the tag, and
`--record-out FILE` receives `commit=<sha>` and `version=<X.Y.Z>`, each already matched against
its pattern. The full run then verifies the same record again.

Run:
    python3 scripts/release_gate.py --candidate v0.16.0-rc.2 --ring-record record.jws \
        --runs runs.json --tags tag-refs.txt --manifest MANIFEST.json --existing-out existing.txt
    python3 scripts/release_gate.py --record-only --candidate v0.16.0-rc.2 \
        --ring-record record.jws --record-out record.txt
    python3 scripts/release_gate.py --selftest       # it still refuses what it should

Standard library only — release metadata should not depend on anything resolving — with one
exception: the ES256 signature is verified by the `openssl` binary (`openssl dgst -sha256
-verify`), run as an argument list, never through a shell. The standard library has no
elliptic-curve verify, and a Python package would be the first dependency this repository ships,
one that would have to resolve and stay hash-locked; the runner, like macOS, already has openssl
(or LibreSSL), and `tests/preflight_ring_test.sh` relies on it the same way. A missing openssl is
a refusal, never a skipped check.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

# Every pattern below is used with fullmatch and spells its digits [0-9]: `$` also matches before
# a trailing newline, and `\d` also matches digits outside ASCII.
CANDIDATE_RE = re.compile(
    r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)-rc\.(0|[1-9][0-9]*)"
)
RECORD_VERSION_RE = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
COMMIT_RE = re.compile(r"[0-9a-f]{40}")
CI_WORKFLOW_PATH = ".github/workflows/ci.yml"
RELEASE_BRANCH = "main"
# One line of `git ls-remote --tags`: the object a tag ref names, and `^{}` on the line that gives
# the commit an annotated tag peels to.
TAG_REF_RE = re.compile(r"^(?P<sha>[0-9a-f]{40})\trefs/tags/(?P<name>[^\s^]+)(?P<peeled>\^\{\})?$")
# Where every release image is published, and the shape of a recorded digest (the same rule as
# scripts/check_release_manifest.py's DIGEST_RE; release metadata scripts do not import each other).
RELEASE_IMAGE_PREFIX = "masterly.azurecr.io/release/"
IMAGE_TAG_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$")
DIGEST_RE = re.compile(r"sha256:[0-9a-f]{64}")
RELEASE_ROLES = ("api", "frontend")

# The ring record (masterly-framework docs/architecture/ring-record.md).
PINNED_RING_KEYS = Path(__file__).resolve().parents[1] / "release" / "ring-keys.json"
RING_RECORD_TYP = "masterly-ring-record+jwt"
RING_KID_PREFIX = "ring-signing-"
RINGS = ("canary", "beta", "stable")
RECORD_FIELDS = (
    "module_commit", "version", "api_digest", "frontend_digest", "ring", "withdrawn",
    "sequence", "iat", "history",
)
HISTORY_AT_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
MAX_SAFE_INTEGER = 2**53 - 1
MAX_RECORD_CHARS = 65536
B64URL_RE = re.compile(r"[A-Za-z0-9_-]+")
# A kid is shown in a message only when it has this shape, so a token cannot write into the log.
SHOWN_KID_RE = re.compile(r"[A-Za-z0-9._-]{1,64}")
# The DER SubjectPublicKeyInfo header of every P-256 public key; the point 04||x||y follows it.
P256_SPKI_PREFIX = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d03010703420004")


class GateRefused(Exception):
    """A reason not to create the tag, phrased for whoever has to fix it."""


# ---------------------------------------------------------------------------
# The candidate and its ring record
# ---------------------------------------------------------------------------


def check_candidate(candidate: str) -> str:
    """The candidate's X.Y.Z, from a name that must be exactly vX.Y.Z-rc.N."""
    match = CANDIDATE_RE.fullmatch(candidate)
    if not match:
        raise GateRefused(
            "the candidate is not a candidate name. Give vX.Y.Z-rc.N, as promote.yml names it "
            "(for example v0.16.0-rc.2); the tag created is vX.Y.Z, from the ring record."
        )
    return ".".join(match.groups()[:3])


def b64url_decode(value: str) -> bytes | None:
    """Strict base64url without padding: the alphabet only, a possible length, canonical bits."""
    if not B64URL_RE.fullmatch(value) or len(value) % 4 == 1:
        return None
    data = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    # Re-encoding must give the same text back, so unused trailing bits are refused too.
    if base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii") != value:
        return None
    return data


def _object_pairs(pairs: list[tuple[str, object]]) -> dict:
    seen: dict = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError("a member appears twice")
        seen[key] = value
    return seen


def _reject_constant(name: str) -> object:
    raise ValueError(f"{name} is not JSON")


def _json_object(data: bytes) -> dict | None:
    """The bytes as a JSON object, or None. A duplicated member or NaN is not accepted."""
    try:
        value = json.loads(
            data.decode("utf-8"),
            object_pairs_hook=_object_pairs,
            parse_constant=_reject_constant,
        )
    except (UnicodeDecodeError, ValueError, RecursionError):
        return None
    return value if isinstance(value, dict) else None


def _shown_kid(kid: object) -> str:
    return repr(kid) if isinstance(kid, str) and SHOWN_KID_RE.fullmatch(kid) else "(not shown)"


def load_ring_keys(path: Path) -> dict[str, tuple[bytes, bytes]]:
    """kid -> the P-256 point (x, y), from a JWKS that holds EC P-256 public keys only."""
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as error:
        raise GateRefused(
            f"the ring keyset {path} cannot be read ({error}), so no record can be verified."
        ) from None
    keyset = _json_object(text.encode("utf-8"))
    keys = keyset.get("keys") if keyset is not None else None
    if not isinstance(keys, list):
        raise GateRefused(
            f"the ring keyset {path} is not a JWKS (a JSON object with a 'keys' list), so no "
            f"record can be verified."
        )
    points: dict[str, tuple[bytes, bytes]] = {}
    for index, key in enumerate(keys):
        where = f"key {index} in the ring keyset {path}"
        if not isinstance(key, dict) or key.get("kty") != "EC" or key.get("crv") != "P-256":
            raise GateRefused(f"{where} is not an EC P-256 key; the keyset holds those only.")
        if "d" in key:
            raise GateRefused(f"{where} carries a private part ('d'); it holds public keys only.")
        kid = key.get("kid")
        if not isinstance(kid, str) or not kid:
            raise GateRefused(f"{where} has no kid, so no record could name it.")
        if kid in points:
            raise GateRefused(f"{where} repeats the kid {_shown_kid(kid)}; each kid names one key.")
        x = b64url_decode(key["x"]) if isinstance(key.get("x"), str) else None
        y = b64url_decode(key["y"]) if isinstance(key.get("y"), str) else None
        if x is None or y is None or len(x) != 32 or len(y) != 32:
            raise GateRefused(f"{where} does not hold a P-256 point (x and y, 32 bytes each).")
        points[kid] = (x, y)
    return points


def _der_integer(value: bytes) -> bytes:
    value = value.lstrip(b"\x00") or b"\x00"
    if value[0] & 0x80:
        value = b"\x00" + value
    return b"\x02" + bytes([len(value)]) + value


def es256_verifies(point: tuple[bytes, bytes], signing_input: bytes, signature: bytes) -> bool:
    """openssl's verdict on an ES256 signature (raw r||s) over the signing input.

    The public key is the fixed P-256 SubjectPublicKeyInfo header and 04||x||y, as PEM; the
    signature goes to openssl as a DER ECDSA-Sig-Value. The signing input goes in on stdin, and
    openssl is an argument list, never a shell command.
    """
    body = _der_integer(signature[:32]) + _der_integer(signature[32:])
    der_signature = b"\x30" + bytes([len(body)]) + body
    spki = base64.b64encode(P256_SPKI_PREFIX + point[0] + point[1]).decode("ascii")
    pem = (
        "-----BEGIN PUBLIC KEY-----\n"
        + "\n".join(spki[i:i + 64] for i in range(0, len(spki), 64))
        + "\n-----END PUBLIC KEY-----\n"
    )
    with tempfile.TemporaryDirectory() as tmp:
        key_file = Path(tmp) / "ring-key.pem"
        signature_file = Path(tmp) / "ring-record.sig"
        key_file.write_text(pem, encoding="ascii")
        signature_file.write_bytes(der_signature)
        try:
            result = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", str(key_file),
                 "-signature", str(signature_file)],
                input=signing_input,
                capture_output=True,
                check=False,
                timeout=60,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            raise GateRefused(
                f"openssl could not be run ({error}), so the ring record's signature cannot be "
                f"verified. Refusing rather than assuming it verifies."
            ) from None
    return result.returncode == 0 and b"Verified OK" in result.stdout


def _is_int(value: object, low: int, high: int) -> bool:
    # bool is an int to Python, and is not one to the schema.
    return type(value) is int and low <= value <= high


def check_record_schema(record: dict) -> None:
    """ring-record.md's payload schema and its within-record rules. Unknown members are ignored."""
    missing = [field for field in RECORD_FIELDS if field not in record]
    if missing:
        raise GateRefused(
            "the ring record breaks ring-record.md's schema: it is missing the required "
            "field(s) " + ", ".join(missing) + "."
        )

    def fault(what: str) -> GateRefused:
        return GateRefused(f"the ring record breaks ring-record.md's schema: {what}.")

    if not (isinstance(record["module_commit"], str)
            and COMMIT_RE.fullmatch(record["module_commit"])):
        raise fault("module_commit is not 40 lowercase hex characters")
    if not (isinstance(record["version"], str)
            and RECORD_VERSION_RE.fullmatch(record["version"])):
        raise fault(
            "version is not MAJOR.MINOR.PATCH (no leading 'v', no pre-release label, no build "
            "metadata)"
        )
    for role in RELEASE_ROLES:
        digest = record[f"{role}_digest"]
        if not (isinstance(digest, str) and DIGEST_RE.fullmatch(digest)):
            raise fault(f"{role}_digest is not 'sha256:' followed by 64 lowercase hex")
    if record["ring"] not in RINGS:
        raise fault("ring is not canary, beta or stable")
    if type(record["withdrawn"]) is not bool:
        raise fault("withdrawn is not a boolean")
    if not _is_int(record["sequence"], 1, MAX_SAFE_INTEGER):
        raise fault("sequence is not an integer from 1 to 2^53-1")
    if not _is_int(record["iat"], 1, MAX_SAFE_INTEGER):
        raise fault("iat is not a positive integer")
    history = record["history"]
    if not isinstance(history, list) or not history:
        raise fault("history is not a non-empty list")
    for entry in history:
        if not (
            isinstance(entry, dict)
            and entry.get("ring") in RINGS
            and isinstance(entry.get("at"), str)
            and HISTORY_AT_RE.fullmatch(entry["at"])
            and isinstance(entry.get("run"), str)
            and entry["run"]
        ):
            raise fault(
                "a history entry is not an object with a ring (canary, beta or stable), an at "
                "(YYYY-MM-DDTHH:MM:SSZ) and a non-empty run"
            )
    if history[-1]["ring"] != record["ring"]:
        raise fault("the last history ring is not ring")
    ranks = [RINGS.index(entry["ring"]) for entry in history]
    if any(later <= earlier for earlier, later in zip(ranks, ranks[1:])):
        raise fault("the history rings do not strictly increase")
    times = [entry["at"] for entry in history]
    if any(later < earlier for earlier, later in zip(times, times[1:])):
        raise fault("the history at goes back in time")


def verify_ring_record(token: str, ring_keys: dict[str, tuple[bytes, bytes]]) -> dict:
    """The record's payload, once the header check passes and the signature verifies.

    The header check is ring-record.md's, in its order. Of the header, only alg, typ, crit and kid
    are read; the payload is decoded only after the signature verifies. No message quotes the
    token, except a kid of a plain shape.
    """
    token = token.strip()
    if not token:
        raise GateRefused(
            "the ring record is empty. Refusing rather than assuming the candidate reached "
            "Stable: promote.yml passes the candidate's latest signed record."
        )
    if len(token) > MAX_RECORD_CHARS:
        raise GateRefused(f"the ring record is longer than {MAX_RECORD_CHARS} characters.")
    parts = token.split(".")
    if len(parts) != 3:
        raise GateRefused(
            f"the ring record is not a compact JWS: it has {len(parts)} dot-separated part(s), "
            f"not three (header.payload.signature)."
        )
    header_part, payload_part, signature_part = parts

    header_bytes = b64url_decode(header_part)
    if header_bytes is None:
        raise GateRefused("the ring record's header is not base64url.")
    header = _json_object(header_bytes)
    if header is None:
        raise GateRefused(
            "the ring record's header is not a JSON object (with no member twice)."
        )
    if header.get("alg") != "ES256":
        raise GateRefused(
            "the ring record's alg is not exactly ES256. The algorithm is fixed here and never "
            "taken from the token, so 'none', an HMAC algorithm or any other is refused."
        )
    if header.get("typ") != RING_RECORD_TYP:
        raise GateRefused(
            f"the ring record's typ is not exactly {RING_RECORD_TYP}, so the token is not a ring "
            f"record (a licence or any other JWT is refused)."
        )
    if "crit" in header:
        raise GateRefused(
            "the ring record's header carries crit; ring-record.md defines no critical "
            "extension, so one is refused rather than ignored."
        )
    kid = header.get("kid")
    if not isinstance(kid, str) or not kid:
        raise GateRefused("the ring record's header has no kid, so no pinned key is named.")
    if not kid.startswith(RING_KID_PREFIX):
        raise GateRefused(
            f"the ring record's kid {_shown_kid(kid)} is not a {RING_KID_PREFIX}* key. Only the "
            f"ring-signing key signs ring records; a licence key (license-signing-*) never does."
        )
    point = ring_keys.get(kid)
    if point is None:
        held = f"it holds {len(ring_keys)} key(s)" if ring_keys else "it holds no keys"
        raise GateRefused(
            f"no key with kid {_shown_kid(kid)} in the pinned ring keyset ({held}). Adding or "
            f"rotating a ring key takes a reviewed pull request to release/ring-keys.json on main."
        )

    signature = b64url_decode(signature_part)
    if signature is None:
        raise GateRefused("the ring record's signature is not base64url.")
    if len(signature) != 64:
        raise GateRefused(
            f"the ring record's signature is {len(signature)} bytes, not the 64 of ES256's r||s."
        )
    signing_input = f"{header_part}.{payload_part}".encode("ascii")
    if not es256_verifies(point, signing_input, signature):
        raise GateRefused(
            f"the ring record's signature does not verify with the pinned key {_shown_kid(kid)}: "
            f"it was signed with another key, or altered after it was signed."
        )

    payload_bytes = b64url_decode(payload_part)
    if payload_bytes is None:
        raise GateRefused("the ring record's payload is not base64url.")
    record = _json_object(payload_bytes)
    if record is None:
        raise GateRefused(
            "the ring record's payload is not a JSON object (with no member twice)."
        )
    check_record_schema(record)
    return record


def check_promotion(record: dict, candidate: str, candidate_version: str) -> None:
    """Only a Stable, non-withdrawn record for the candidate's own version is tagged."""
    ring = record["ring"]
    if ring != "stable":
        raise GateRefused(
            f"the ring record's ring is {ring!r}, not 'stable'. Only a build promoted to Stable "
            f"is tagged (ADR 0107 §5); a {ring} build has not finished its rings."
        )
    if record["withdrawn"]:
        raise GateRefused(
            "the ring record is withdrawn: Masterly pulled this build, so it is never tagged. "
            "Promote a new candidate instead."
        )
    if record["version"] != candidate_version:
        raise GateRefused(
            f"the candidate {candidate} names {candidate_version}, but the ring record's version "
            f"is {record['version']}. The tag is created for the record's version only, so a "
            f"candidate and a record for different versions are refused."
        )


def check_record(candidate: str, token: str, ring_keys: dict) -> tuple[str, str, dict]:
    """(version, module_commit, record) from a candidate and its verified Stable record."""
    candidate_version = check_candidate(candidate)
    record = verify_ring_record(token, ring_keys)
    check_promotion(record, candidate, candidate_version)
    return record["version"], record["module_commit"], record


# ---------------------------------------------------------------------------
# The tag, the manifest entry and CI on the record's commit
# ---------------------------------------------------------------------------


def parse_tag_refs(text: str) -> dict[str, str]:
    """Each tag's commit, from `git ls-remote --tags` output with its peeled lines.

    An annotated tag is listed twice: once naming the tag object, once (`^{}`) naming the commit
    it points at, and that second line is the one that counts. A lightweight tag is listed once,
    naming its commit. A line in any other form is refused rather than skipped, so a listing in
    the wrong format cannot read as "no tag exists".
    """
    named: dict[str, str] = {}
    peeled: dict[str, str] = {}
    for line in text.splitlines():
        if not line.strip():
            continue
        match = TAG_REF_RE.fullmatch(line.strip())
        if not match:
            raise GateRefused(
                f"{line.strip()!r} is not a line of `git ls-remote --tags` output "
                f"('<40-hex sha>\\trefs/tags/<name>', optionally ending '^{{}}'). Refusing rather "
                f"than reading the tag listing wrongly."
            )
        target = peeled if match.group("peeled") else named
        target[match.group("name")] = match.group("sha")
    return {**named, **peeled}


def check_tag(tag: str, commit: str, tag_commits: dict[str, str]) -> bool:
    """True when the tag already exists at this commit; refused when it exists anywhere else."""
    at = tag_commits.get(tag)
    if at is None:
        return False
    if at != commit:
        raise GateRefused(
            f"{tag} already exists at {at}, not at {commit}. A version the registry has published "
            f"cannot be replaced or moved, only superseded: release the change as the next "
            f"version instead."
        )
    return True


def check_release_entry(version: str, manifest: object, record: dict | None = None) -> dict:
    """The version's MANIFEST.json entry names release images, each pinned by its digest, and
    those digests are the ones the ring record promoted."""
    releases = manifest.get("releases") if isinstance(manifest, dict) else None
    if not isinstance(releases, dict):
        raise GateRefused(
            "the release commit's MANIFEST.json has no 'releases' object, so nothing says which "
            "images this version is released against."
        )
    entry = releases.get(version)
    if not isinstance(entry, dict):
        raise GateRefused(
            f"the release commit's MANIFEST.json has no entry for {version}. The release-cut "
            f"commit adds it; name the commit that carries it."
        )
    faults: list[str] = []
    images = entry.get("images")
    images = images if isinstance(images, dict) else {}
    digests = entry.get("digests")
    if not isinstance(digests, dict):
        faults.append(
            "it records no digests, so the version would be published naming its images by "
            "tag alone, which can be moved, and nothing ties it to the builds the ring record "
            "promoted: add digests.api and digests.frontend"
        )
        digests = None
    for role in RELEASE_ROLES:
        image = images.get(role)
        prefix = f"{RELEASE_IMAGE_PREFIX}{role}:"
        if not (
            isinstance(image, str)
            and image.startswith(prefix)
            and IMAGE_TAG_RE.fullmatch(image[len(prefix):])
        ):
            faults.append(
                f"images.{role} is {image!r}, not an image under {RELEASE_IMAGE_PREFIX} "
                f"({prefix}<tag>)"
            )
        if digests is not None:
            digest = digests.get(role)
            if not (isinstance(digest, str) and DIGEST_RE.fullmatch(digest)):
                faults.append(
                    f"digests.{role} is {digest!r}, not 'sha256:' followed by 64 lowercase hex"
                )
            elif record is not None and digest != record[f"{role}_digest"]:
                faults.append(
                    f"digests.{role} is {digest!r}, but the ring record's {role}_digest is "
                    f"{record[f'{role}_digest']!r}: the record promoted another {role} build "
                    f"than the one this version names"
                )
    if faults:
        raise GateRefused(
            f"the release commit's MANIFEST.json entry for {version} cannot be released: "
            + "; ".join(faults)
            + "."
        )
    return entry


def _is_ci_workflow(run: dict) -> bool:
    # The API reports the workflow file as `path`, sometimes suffixed with `@<ref>`.
    path = str(run.get("path", ""))
    return path == CI_WORKFLOW_PATH or path.startswith(CI_WORKFLOW_PATH + "@")


def check_ci(commit: str, payload: object) -> dict:
    """The newest `ci` run from a push of this exact commit to main, which must have succeeded."""
    if isinstance(payload, dict):
        runs = payload.get("workflow_runs")
    else:
        runs = payload
    if not isinstance(runs, list):
        raise GateRefused(
            "the workflow-runs response has no 'workflow_runs' list, so nothing can be said about "
            "CI on this commit. Refusing rather than assuming it passed."
        )

    candidates = [
        run
        for run in runs
        if isinstance(run, dict)
        and run.get("head_sha") == commit
        and run.get("event") == "push"
        and run.get("head_branch") == RELEASE_BRANCH
        and _is_ci_workflow(run)
    ]
    if not candidates:
        raise GateRefused(
            f"no '{CI_WORKFLOW_PATH}' run from a push to {RELEASE_BRANCH} exists for {commit}. "
            f"A release commit reaches {RELEASE_BRANCH} through a merged pull request, and that "
            f"push is what runs the checks it is released on. Merge it first, or name the commit "
            f"{RELEASE_BRANCH} actually has."
        )

    # Newest first: the run created last, and within it the attempt made last. A re-run of a
    # failed run is a new attempt of the same run, and it is the attempt that counts.
    newest = max(
        candidates,
        key=lambda run: (str(run.get("created_at", "")), int(run.get("run_attempt") or 0)),
    )
    where = newest.get("html_url") or f"run {newest.get('id', '?')}"
    status = newest.get("status")
    conclusion = newest.get("conclusion")
    if status != "completed":
        raise GateRefused(
            f"CI on {commit} has not finished (status {status!r}): {where}. Dispatch the release "
            f"again once it has passed."
        )
    if conclusion != "success":
        raise GateRefused(
            f"CI on {commit} concluded {conclusion!r}, not 'success': {where}. Only a commit every "
            f"check passed on is released."
        )
    return newest


def decide(
    candidate: str,
    token: str,
    ring_keys: dict,
    runs_payload: object,
    tag_refs: str,
    manifest: object,
) -> tuple[str, str, dict, bool]:
    version, commit, record = check_record(candidate, token, ring_keys)
    tag = "v" + version
    existing = check_tag(tag, commit, parse_tag_refs(tag_refs))
    check_release_entry(version, manifest, record)
    run = check_ci(commit, runs_payload)
    return tag, commit, run, existing


# ---------------------------------------------------------------------------
# The selftest: watching the gate refuse
# ---------------------------------------------------------------------------
#
# A gate nobody has watched refuse anything is a hypothesis, and this one guards the only step in
# this repository that cannot be undone. `--selftest` runs THIS script as a subprocess — the real
# entry point and the real exit code, which is what the workflow depends on — against synthetic
# records, run, tag and manifest files, and asserts both halves: a sound release passes, prints
# only its tag and reports whether that tag already exists, and each way a release can be wrong is
# refused with the message that names that fault, so a scenario failing for an unrelated reason
# does not read as proof.
#
# Each run generates throwaway P-256 keys with openssl, signs its records with them, and passes
# their JWKS through --ring-keys. No key is committed; the one scenario that omits --ring-keys
# proves the committed keyset refuses a validly signed record.
#
SHA = "0123456789abcdef0123456789abcdef01234567"
OTHER_SHA = "fedcba9876543210fedcba9876543210fedcba98"
# The SHAs of annotated tag objects, which are never commits.
TAG_OBJECT = "1111111111111111111111111111111111111111"
OTHER_TAG_OBJECT = "2222222222222222222222222222222222222222"
OLD_COMMIT = "3333333333333333333333333333333333333333"
CANDIDATE = "v0.16.0-rc.2"
RING_KID = "ring-signing-v1"
LICENCE_KID = "license-signing-v1"
UNPINNED_KID = "ring-signing-selftest-unpinned"
HEADER = {"alg": "ES256", "typ": RING_RECORD_TYP, "kid": RING_KID}


def _tag_refs(*tags: tuple[str, str, str | None]) -> str:
    """`git ls-remote --tags` output for (name, object, peeled commit or None if lightweight)."""
    lines = []
    for name, sha, peeled in tags:
        lines.append(f"{sha}\trefs/tags/{name}")
        if peeled is not None:
            lines.append(f"{peeled}\trefs/tags/{name}^{{}}")
    return "\n".join(lines) + "\n"


# v0.14.0 lightweight, v0.15.0 annotated at OTHER_SHA.
_OLD_TAGS = (("v0.14.0", OLD_COMMIT, None), ("v0.15.0", OTHER_TAG_OBJECT, OTHER_SHA))
TAGS = _tag_refs(*_OLD_TAGS)


def _entry(**overrides) -> dict:
    entry = {
        "date": "2026-09-23",
        "images": {
            "api": f"{RELEASE_IMAGE_PREFIX}api:v0.140.0",
            "frontend": f"{RELEASE_IMAGE_PREFIX}frontend:v0.150.0",
        },
        "digests": {"api": "sha256:" + "a" * 64, "frontend": "sha256:" + "b" * 64},
    }
    for key, value in overrides.items():
        if value is None:
            entry.pop(key, None)
        else:
            entry[key] = value
    return entry


def _manifest(entry: dict | None = None, version: str = "0.16.0") -> str:
    releases = {"0.15.0": _entry()}
    if entry is not None:
        releases[version] = entry
    return json.dumps({"schema_version": 1, "latest": version, "releases": releases})


MANIFEST = _manifest(_entry())


def _run(**overrides) -> dict:
    run = {
        "id": 1,
        "path": CI_WORKFLOW_PATH,
        "head_sha": SHA,
        "head_branch": RELEASE_BRANCH,
        "event": "push",
        "status": "completed",
        "conclusion": "success",
        "created_at": "2026-09-23T10:00:00Z",
        "run_attempt": 1,
        "html_url": "https://example.invalid/runs/1",
    }
    run.update(overrides)
    return run


def _payload(*runs: dict) -> str:
    return json.dumps({"total_count": len(runs), "workflow_runs": list(runs)})


def _history(*rings: str) -> list[dict]:
    return [
        {"ring": ring, "at": f"2026-11-{10 + i:02d}T10:00:00Z",
         "run": f"https://example.invalid/runs/{20 + i}"}
        for i, ring in enumerate(rings)
    ]


def _record(**overrides) -> dict:
    """A sound Stable record for 0.16.0 at SHA, with the manifest entry's digests."""
    record = {
        "module_commit": SHA,
        "version": "0.16.0",
        "api_digest": _entry()["digests"]["api"],
        "frontend_digest": _entry()["digests"]["frontend"],
        "ring": "stable",
        "withdrawn": False,
        "sequence": 3,
        "iat": 1795000000,
        "history": _history("canary", "beta", "stable"),
    }
    for key, value in overrides.items():
        if value is None:
            record.pop(key, None)
        else:
            record[key] = value
    return record


def _b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _b64u_json(value: object) -> str:
    return _b64u(json.dumps(value).encode("utf-8"))


def _openssl(*args: str, data: bytes | None = None) -> bytes:
    return subprocess.run(
        ["openssl", *args], input=data, capture_output=True, check=True, timeout=60
    ).stdout


def _der_signature_to_raw(der: bytes) -> bytes:
    """A DER ECDSA-Sig-Value (P-256, so every length fits one byte) as the JWS's raw r||s."""
    if der[0] != 0x30 or der[2] != 0x02:
        raise RuntimeError("openssl wrote a signature that is not a DER ECDSA-Sig-Value")
    r_len = der[3]
    r = der[4:4 + r_len]
    s_at = 4 + r_len
    if der[s_at] != 0x02:
        raise RuntimeError("openssl wrote a signature that is not a DER ECDSA-Sig-Value")
    s = der[s_at + 2:s_at + 2 + der[s_at + 1]]
    return r.lstrip(b"\x00").rjust(32, b"\x00") + s.lstrip(b"\x00").rjust(32, b"\x00")


class _Signer:
    """Throwaway P-256 keys for one selftest run: `ring`, `other` (an attacker's) and `licence`."""

    def __init__(self, tmp: Path) -> None:
        self.keys: dict[str, Path] = {}
        for name in ("ring", "other", "licence"):
            path = tmp / f"{name}.key"
            _openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(path))
            self.keys[name] = path

    def jwk(self, name: str, kid: str) -> dict:
        der = _openssl("ec", "-in", str(self.keys[name]), "-pubout", "-outform", "DER")
        if len(der) != len(P256_SPKI_PREFIX) + 64 or not der.startswith(P256_SPKI_PREFIX):
            raise RuntimeError("openssl wrote a public key that is not a P-256 SPKI")
        point = der[len(P256_SPKI_PREFIX):]
        return {"kty": "EC", "crv": "P-256", "kid": kid, "use": "sig", "alg": "ES256",
                "x": _b64u(point[:32]), "y": _b64u(point[32:])}

    def sign(self, name: str, header_part: str, payload_part: str) -> str:
        """header.payload.signature, the segments taken as given and signed with key `name`."""
        signing_input = f"{header_part}.{payload_part}".encode("ascii")
        der = _openssl("dgst", "-sha256", "-sign", str(self.keys[name]), data=signing_input)
        return f"{header_part}.{payload_part}.{_b64u(_der_signature_to_raw(der))}"

    def token(self, payload: object = None, header: dict | None = None, key: str = "ring") -> str:
        return self.sign(key, _b64u_json(HEADER if header is None else header),
                         _b64u_json(_record() if payload is None else payload))


def _scenario(name: str, exit_code: int, present: str, absent: str | None = None,
              **settings) -> dict:
    """A scenario: the defaults are a sound full run of CANDIDATE with a sound record."""
    scenario = {
        "name": name, "exit": exit_code, "present": present, "absent": absent,
        "mode": "full", "candidate": CANDIDATE, "record": None, "keys": "test",
        "runs": _payload(_run()), "tags": TAGS, "manifest": MANIFEST, "existing": "false",
        "record_out": None,
    }
    scenario.update(settings)
    return scenario


def _selftest_scenarios(signer: _Signer) -> list[dict]:
    """Every scenario. `record` defaults to a sound Stable record signed with the ring key;
    `keys` is 'test' (the throwaway JWKS), None (the committed keyset) or a JWKS's text."""
    tok = signer.token
    images = _entry()["images"]
    digests = _entry()["digests"]
    canary = _record(ring="canary", history=_history("canary"))
    beta = _record(ring="beta", history=_history("canary", "beta"))
    header_part = _b64u_json(HEADER)
    sound_payload_part = _b64u_json(_record())
    good = tok()
    # A beta record's signature under a Stable payload: edited after signing.
    beta_header, _, beta_signature = tok(beta).split(".")
    edited = f"{beta_header}.{sound_payload_part}.{beta_signature}"
    # HS256, keyed with the ring key's public JWK: the classic algorithm confusion.
    hs256_header = _b64u_json({**HEADER, "alg": "HS256"})
    hs256 = f"{hs256_header}.{sound_payload_part}." + _b64u(hmac.new(
        json.dumps(signer.jwk("ring", RING_KID)).encode("utf-8"),
        f"{hs256_header}.{sound_payload_part}".encode("ascii"), hashlib.sha256).digest())
    S = _scenario
    return [
        # The green path, and the shapes of input it accepts.
        S("a Stable record for a green commit on main passes and prints only its tag",
          0, "v0.16.0", "refused", record=good),
        S("--record-only passes, prints only the tag and gives the record's commit and version",
          0, "v0.16.0", "refused", mode="record-only", record=good,
          record_out=f"commit={SHA}\nversion=0.16.0\n"),
        S("unknown payload and header members are ignored", 0, "v0.16.0", "refused",
          record=tok({**_record(), "build": {"pipeline": "x"}, "note": "y"},
                     {**HEADER, "x-masterly-note": "z"})),
        S("a record with a trailing newline passes", 0, "v0.16.0", None, record=good + "\n"),
        S("a bare list of runs is accepted", 0, "v0.16.0", None, runs=json.dumps([_run()])),
        S("the path may carry an @ref suffix", 0, "v0.16.0", None,
          runs=_payload(_run(path=CI_WORKFLOW_PATH + "@refs/heads/main"))),
        # Rings: only Stable, never withdrawn.
        S("a canary record is refused, naming the ring", 1,
          "ring is 'canary', not 'stable'", record=tok(canary)),
        S("a beta record is refused, naming the ring", 1,
          "ring is 'beta', not 'stable'", record=tok(beta)),
        S("a beta record is refused by --record-only too", 1, "ring is 'beta', not 'stable'",
          mode="record-only", record=tok(beta)),
        S("a withdrawn Stable record is refused, naming the withdrawal", 1,
          "the ring record is withdrawn", record=tok(_record(withdrawn=True))),
        # A forged or altered record.
        S("a record signed with another key is refused", 1, "signature does not verify",
          record=tok(key="other")),
        S("a payload edited after signing is refused", 1, "signature does not verify",
          record=edited),
        S("alg none is refused", 1, "alg is not exactly ES256",
          record=f"{_b64u_json({**HEADER, 'alg': 'none'})}.{sound_payload_part}."),
        S("alg HS256 keyed with the public key is refused", 1, "alg is not exactly ES256",
          record=hs256),
        S("typ JWT is refused", 1, "typ is not exactly masterly-ring-record+jwt",
          record=tok(header={**HEADER, "typ": "JWT"})),
        S("a missing typ is refused", 1, "typ is not exactly masterly-ring-record+jwt",
          record=tok(header={"alg": "ES256", "kid": RING_KID})),
        S("an unknown kid is refused", 1, "no key with kid 'ring-signing-v9'",
          record=tok(header={**HEADER, "kid": "ring-signing-v9"})),
        S("the licence kid is refused, even when its key is in the keyset", 1,
          "kid 'license-signing-v1' is not a ring-signing-* key",
          record=tok(header={**HEADER, "kid": LICENCE_KID}, key="licence")),
        S("a missing kid is refused", 1, "has no kid",
          record=tok(header={"alg": "ES256", "typ": RING_RECORD_TYP})),
        S("crit present is refused", 1, "carries crit",
          record=tok(header={**HEADER, "crit": ["exp"]})),
        S("a header jwk with the attacker's key is never used", 1, "signature does not verify",
          record=tok(header={**HEADER, "jwk": signer.jwk("other", RING_KID)}, key="other")),
        S("a header member twice is refused", 1, "header is not a JSON object",
          record=signer.sign("ring", _b64u(
              b'{"alg":"none","alg":"ES256","typ":"' + RING_RECORD_TYP.encode()
              + b'","kid":"' + RING_KID.encode() + b'"}'), sound_payload_part)),
        # Fail-closed: the committed keyset holds no ring key.
        # The kid is one no reviewed keyset will hold, so this still proves the committed file
        # refuses once ring-signing-v1 is pinned; today the file holds no key at all.
        S("the committed keyset refuses a validly signed Stable record as an unknown kid", 1,
          f"no key with kid '{UNPINNED_KID}' in the pinned ring keyset",
          record=tok(header={**HEADER, "kid": UNPINNED_KID}), keys=None),
        S("a keyset holding a non-EC key is refused", 1, "is not an EC P-256 key",
          record=good, keys=json.dumps({"keys": [{"kty": "oct", "kid": RING_KID, "k": "AA"}]})),
        S("a keyset holding a private key is refused", 1, "carries a private part",
          record=good,
          keys=json.dumps({"keys": [{**signer.jwk("ring", RING_KID), "d": "AA"}]})),
        # A missing or unreadable record.
        S("an empty record is refused", 1, "the ring record is empty", record=""),
        S("a token of two parts is refused", 1, "not a compact JWS: it has 2",
          record=good.rsplit(".", 1)[0]),
        S("a token of four parts is refused", 1, "not a compact JWS: it has 4",
          record=good + ".x"),
        S("a header that is not base64url is refused", 1, "header is not base64url",
          record="e30=." + sound_payload_part + ".AAAA"),
        S("a header that is not JSON is refused", 1, "header is not a JSON object",
          record=_b64u(b"not json") + "." + sound_payload_part + ".AAAA"),
        S("a payload that is not base64url is refused", 1, "payload is not base64url",
          record=signer.sign("ring", header_part, "not*base64")),
        S("a payload that is not JSON is refused", 1, "payload is not a JSON object",
          record=signer.sign("ring", header_part, _b64u(b"not json"))),
        S("a signature that is not 64 bytes is refused", 1, "signature is 3 bytes",
          record=f"{header_part}.{sound_payload_part}.AAAA"),
        # The record's schema and its within-record rules.
        S("a missing required field is refused", 1, "missing the required field(s) api_digest",
          record=tok(_record(api_digest=None))),
        S("a short module_commit is refused", 1, "module_commit is not 40 lowercase hex",
          record=tok(_record(module_commit=SHA[:7]))),
        S("a branch name as module_commit is refused", 1, "module_commit is not 40 lowercase hex",
          record=tok(_record(module_commit="main"))),
        S("an uppercase module_commit is refused", 1, "module_commit is not 40 lowercase hex",
          record=tok(_record(module_commit=SHA.upper()))),
        S("a partial version is refused", 1, "version is not MAJOR.MINOR.PATCH",
          record=tok(_record(version="0.16"))),
        S("Unreleased is refused", 1, "version is not MAJOR.MINOR.PATCH",
          record=tok(_record(version="Unreleased"))),
        S("a version with a leading 'v' is refused", 1, "version is not MAJOR.MINOR.PATCH",
          record=tok(_record(version="v0.16.0"))),
        S("a version with a pre-release label is refused", 1, "version is not MAJOR.MINOR.PATCH",
          record=tok(_record(version="0.16.0-rc.2"))),
        S("a version with +sha is refused", 1, "version is not MAJOR.MINOR.PATCH",
          record=tok(_record(version="0.16.0+0123456"))),
        S("a malformed digest is refused", 1, "frontend_digest is not 'sha256:'",
          record=tok(_record(frontend_digest="sha256:" + "B" * 64))),
        S("a withdrawn that is not a boolean is refused", 1, "withdrawn is not a boolean",
          record=tok(_record(withdrawn="false"))),
        S("a boolean sequence is refused", 1, "sequence is not an integer",
          record=tok(_record(sequence=True))),
        S("an empty history is refused", 1, "history is not a non-empty list",
          record=tok(_record(history=[]))),
        S("history rings that do not strictly increase are refused", 1,
          "history rings do not strictly increase",
          record=tok(_record(history=_history("canary", "stable", "stable")))),
        S("a last history ring that is not ring is refused", 1,
          "the last history ring is not ring",
          record=tok(_record(history=_history("canary", "beta")))),
        S("a history at that goes back in time is refused", 1, "goes back in time",
          record=tok(_record(history=list(reversed(_history("stable", "beta", "canary")))))),
        # The candidate.
        S("a candidate for another version is refused", 1,
          "the candidate v0.17.0-rc.1 names 0.17.0, but the ring record's version is 0.16.0",
          candidate="v0.17.0-rc.1"),
        S("a candidate without its leading 'v' is refused", 1, "not a candidate name",
          candidate="0.16.0-rc.2"),
        S("a bare version as the candidate is refused", 1, "not a candidate name",
          candidate="v0.16.0"),
        S("a candidate with shell in it is refused", 1, "not a candidate name",
          candidate="v0.16.0-rc.2;id"),
        S("a candidate with a trailing newline is refused", 1, "not a candidate name",
          candidate="v0.16.0-rc.2\n"),
        # The tag: new, already at this commit (a re-run), or at another commit (refused).
        S("a tag at another commit is refused, naming both commits", 1,
          f"v0.15.0 already exists at {OTHER_SHA}, not at {SHA}", candidate="v0.15.0-rc.1",
          record=tok(_record(version="0.15.0")), manifest=_manifest(_entry())),
        S("a lightweight tag at another commit is refused", 1,
          f"v0.14.0 already exists at {OLD_COMMIT}, not at {SHA}", candidate="v0.14.0-rc.1",
          record=tok(_record(version="0.14.0")), manifest=_manifest(_entry(), "0.14.0")),
        S("an annotated tag at this commit passes and reports it already exists", 0, "v0.16.0",
          "refused", tags=_tag_refs(*_OLD_TAGS, ("v0.16.0", TAG_OBJECT, SHA)), existing="true"),
        S("a lightweight tag at this commit passes and reports it already exists", 0, "v0.16.0",
          "refused", tags=_tag_refs(*_OLD_TAGS, ("v0.16.0", SHA, None)), existing="true"),
        S("a tag whose tag object, not its commit, is the SHA is refused", 1,
          f"v0.16.0 already exists at {OTHER_SHA}, not at {SHA}",
          tags=_tag_refs(*_OLD_TAGS, ("v0.16.0", SHA, OTHER_SHA))),
        S("a tag listing of bare names is refused", 1,
          "is not a line of `git ls-remote --tags` output", tags="v0.14.0\nv0.15.0\n"),
        S("an existing tag at this commit is still refused when CI did not pass", 1,
          "concluded 'failure'", runs=_payload(_run(conclusion="failure")),
          tags=_tag_refs(*_OLD_TAGS, ("v0.16.0", TAG_OBJECT, SHA))),
        # The version's manifest entry: release images, each pinned by the record's digest.
        S("record digests that differ from the manifest entry's are refused, naming the role",
          1, "digests.api is 'sha256:" + "a" * 64 + "', but the ring record's api_digest is",
          record=tok(_record(api_digest="sha256:" + "c" * 64))),
        S("a frontend digest that differs is refused, naming the role", 1,
          "but the ring record's frontend_digest is",
          record=tok(_record(frontend_digest="sha256:" + "c" * 64))),
        S("an entry with no digests is refused", 1, "it records no digests",
          manifest=_manifest(_entry(digests=None))),
        S("a version with no manifest entry is refused", 1, "has no entry for 0.16.0",
          manifest=_manifest(None)),
        S("a manifest with no releases is refused", 1, "has no 'releases' object",
          manifest=json.dumps({"schema_version": 1})),
        S("an entry missing the frontend digest is refused", 1, "digests.frontend is None",
          manifest=_manifest(_entry(digests={"api": digests["api"]}))),
        S("an uppercase digest is refused", 1, "digests.api is 'sha256:" + "A" * 64,
          manifest=_manifest(_entry(digests={**digests, "api": "sha256:" + "A" * 64}))),
        S("a digest with no sha256: prefix is refused", 1, "digests.frontend is '" + "b" * 64,
          manifest=_manifest(_entry(digests={**digests, "frontend": "b" * 64}))),
        S("an api image at the registry root, outside release/, is refused", 1,
          "images.api is 'masterly.azurecr.io/api:v0.140.0', not an image under",
          manifest=_manifest(_entry(images={**images,
                                            "api": "masterly.azurecr.io/api:v0.140.0"}))),
        S("a frontend image in another registry is refused", 1,
          "images.frontend is 'example.invalid/release/frontend:v0.150.0'",
          manifest=_manifest(_entry(
              images={**images, "frontend": "example.invalid/release/frontend:v0.150.0"}))),
        S("an image nested deeper under release/ is refused", 1,
          "images.api is 'masterly.azurecr.io/release/mirror/api:v0.140.0'",
          manifest=_manifest(_entry(
              images={**images, "api": "masterly.azurecr.io/release/mirror/api:v0.140.0"}))),
        S("an image under another role's repository is refused", 1,
          "images.frontend is 'masterly.azurecr.io/release/api:v0.140.0'",
          manifest=_manifest(_entry(images={**images, "frontend": images["api"]}))),
        S("an entry with no images is refused", 1, "images.api is None",
          manifest=_manifest(_entry(images=None))),
        S("a manifest that is not JSON is refused", 1, "MANIFEST.json is not JSON",
          manifest="not json"),
        # CI on the record's commit.
        S("no runs at all is refused", 1, "no '.github", runs=_payload()),
        S("a run of another commit is refused", 1, "no '.github",
          runs=_payload(_run(head_sha=OTHER_SHA))),
        S("a pull-request run is refused", 1, "no '.github",
          runs=_payload(_run(event="pull_request"))),
        S("a run on another branch is refused", 1, "no '.github",
          runs=_payload(_run(head_branch="feature"))),
        S("a run of another workflow is refused", 1, "no '.github",
          runs=_payload(_run(path=".github/workflows/public-docs-module-pin.yml"))),
        S("a run still in progress is refused", 1, "has not finished",
          runs=_payload(_run(status="in_progress", conclusion=None))),
        S("a failed run is refused", 1, "concluded 'failure'",
          runs=_payload(_run(conclusion="failure"))),
        S("a cancelled run is refused", 1, "concluded 'cancelled'",
          runs=_payload(_run(conclusion="cancelled"))),
        S("an older green run does not outvote a newer red one", 1, "concluded 'failure'",
          runs=_payload(_run(id=1, created_at="2026-09-23T10:00:00Z"),
                        _run(id=2, created_at="2026-09-23T11:00:00Z", conclusion="failure"))),
        S("a successful re-run attempt counts over the failed first attempt", 0, "v0.16.0",
          runs=_payload(_run(id=1, run_attempt=1, conclusion="failure"),
                        _run(id=1, run_attempt=2, conclusion="success"))),
        S("a response with no run list is refused", 1, "no 'workflow_runs' list",
          runs=json.dumps({"message": "x"})),
        S("an unreadable response is refused", 1, "not JSON", runs="not json"),
    ]


def _verdict(scenario: dict, result: subprocess.CompletedProcess, existing: str | None,
             record_out: str | None) -> str:
    output = result.stdout + result.stderr
    expected_exit, present, absent = scenario["exit"], scenario["present"], scenario["absent"]
    if result.returncode != expected_exit:
        return f"expected exit {expected_exit}, got {result.returncode}:\n{output}"
    if present not in output:
        # Right verdict, wrong reason — which would make the scenario prove nothing.
        return f"exited {result.returncode} but never printed {present!r}:\n{output}"
    if absent is not None and absent in output:
        return f"printed {absent!r}, which must not be there:\n{output}"
    if expected_exit == 0 and result.stdout.strip() != present:
        # The workflow captures stdout as the tag name, so nothing else may be on it.
        return f"stdout must be exactly {present!r}, got {result.stdout!r}"
    if expected_exit == 0 and scenario["mode"] == "full" and existing != scenario["existing"]:
        # The workflow skips the tag write on `true`, so the file must say exactly that.
        return f"--existing-out must hold {scenario['existing']!r}, got {existing!r}"
    if expected_exit == 0 and scenario["mode"] == "record-only" \
            and record_out != scenario["record_out"]:
        # The workflow appends this file to $GITHUB_OUTPUT, so it must hold exactly this.
        return f"--record-out must hold {scenario['record_out']!r}, got {record_out!r}"
    if expected_exit != 0 and (existing is not None or record_out is not None):
        return "a refusal must write nothing to --existing-out or --record-out"
    return "ok"


def selftest() -> int:
    failures: list[str] = []
    with tempfile.TemporaryDirectory() as tmp_name:
        tmp = Path(tmp_name)
        try:
            signer = _Signer(tmp)
            test_keys = json.dumps({"keys": [signer.jwk("ring", RING_KID),
                                             signer.jwk("licence", LICENCE_KID)]})
            scenarios = _selftest_scenarios(signer)
        except (OSError, subprocess.SubprocessError, RuntimeError) as error:
            print(f"release-gate selftest could not make its throwaway keys with openssl: "
                  f"{error}", file=sys.stderr)
            return 1
        files = {name: tmp / name for name in (
            "record.jws", "ring-keys.json", "runs.json", "tag-refs.txt", "MANIFEST.json",
            "existing.txt", "record.txt")}
        for scenario in scenarios:
            files["record.jws"].write_text(scenario["record"] if scenario["record"] is not None
                                           else signer.token(), encoding="utf-8")
            files["runs.json"].write_text(scenario["runs"], encoding="utf-8")
            files["tag-refs.txt"].write_text(scenario["tags"], encoding="utf-8")
            files["MANIFEST.json"].write_text(scenario["manifest"], encoding="utf-8")
            files["existing.txt"].unlink(missing_ok=True)
            files["record.txt"].unlink(missing_ok=True)
            argv = [sys.executable, str(Path(__file__).resolve()),
                    "--candidate", scenario["candidate"],
                    "--ring-record", str(files["record.jws"])]
            if scenario["keys"] is not None:
                files["ring-keys.json"].write_text(
                    test_keys if scenario["keys"] == "test" else scenario["keys"],
                    encoding="utf-8")
                argv += ["--ring-keys", str(files["ring-keys.json"])]
            if scenario["mode"] == "record-only":
                argv += ["--record-only", "--record-out", str(files["record.txt"])]
            else:
                argv += ["--runs", str(files["runs.json"]), "--tags", str(files["tag-refs.txt"]),
                         "--manifest", str(files["MANIFEST.json"]),
                         "--existing-out", str(files["existing.txt"])]
            result = subprocess.run(argv, capture_output=True, text=True, env=dict(os.environ))
            read = {key: files[key].read_text(encoding="utf-8") if files[key].exists() else None
                    for key in ("existing.txt", "record.txt")}
            verdict = _verdict(scenario, result, read["existing.txt"], read["record.txt"])
            if verdict != "ok":
                failures.append(f"{scenario['name']}: {verdict}")
            print(f"  {'PASS' if verdict == 'ok' else 'FAIL'}  {scenario['name']}")

    if failures:
        print(
            f"\nrelease-gate selftest — {len(failures)} of {len(scenarios)} scenarios did not "
            f"behave as required:",
            file=sys.stderr,
        )
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        return 1
    print(
        f"\nrelease-gate selftest — {len(scenarios)} scenarios: a Stable, non-withdrawn ring "
        f"record signed by a pinned key, for a green commit on main, passes and prints only its "
        f"tag, and passes reporting its tag already exists when the tag is at that commit; a "
        f"canary, beta or withdrawn record, a forged, altered, unreadable or malformed record, "
        f"the committed keyset with no ring key, a mismatched or malformed candidate, a tag at "
        f"another commit, a manifest entry without release images pinned by the record's "
        f"digests, and a commit with no finished, successful CI run on main are each refused."
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--candidate", help="the candidate's name, vX.Y.Z-rc.N")
    parser.add_argument("--ring-record", help="file holding the candidate's ring record (JWS)")
    parser.add_argument(
        "--ring-keys",
        default=str(PINNED_RING_KEYS),
        help="the JWKS the record must verify against; for the selftest only — a release always "
        "reads the pinned release/ring-keys.json beside this script",
    )
    parser.add_argument("--runs", help="file holding the Actions API's ci.yml runs for the commit")
    parser.add_argument(
        "--tags",
        help="file holding `git ls-remote --tags origin 'v*'` output, peeled `^{}` lines included",
    )
    parser.add_argument("--manifest", help="file holding the release commit's MANIFEST.json")
    parser.add_argument(
        "--existing-out",
        help="file to receive 'true' if the tag already exists at the commit, else 'false'",
    )
    parser.add_argument(
        "--record-only",
        action="store_true",
        help="check the candidate and the record only, and write commit= and version= to "
        "--record-out",
    )
    parser.add_argument("--record-out", help="with --record-only: file to receive the outputs")
    parser.add_argument(
        "--selftest",
        action="store_true",
        help="run against synthetic inputs and assert the bad cases are still refused",
    )
    args = parser.parse_args()

    if args.selftest:
        return selftest()
    if args.record_only:
        required = ("candidate", "ring_record", "record_out")
    else:
        required = ("candidate", "ring_record", "runs", "tags", "manifest")
    missing = [flag for flag in required if getattr(args, flag) is None]
    if missing:
        parser.error("required: " + ", ".join("--" + flag.replace("_", "-") for flag in missing))

    try:
        try:
            token = Path(args.ring_record).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as error:
            raise GateRefused(
                f"the ring record cannot be read ({error}). Refusing rather than assuming the "
                f"candidate reached Stable."
            ) from None
        ring_keys = load_ring_keys(Path(args.ring_keys))
        if args.record_only:
            version, commit, _ = check_record(args.candidate, token, ring_keys)
            print(
                f"ring record verified: {args.candidate} is Stable and not withdrawn, version "
                f"{version} at {commit}.",
                file=sys.stderr,
            )
            Path(args.record_out).write_text(
                f"commit={commit}\nversion={version}\n", encoding="utf-8"
            )
            print("v" + version)
            return 0
        def read(path: str, what: str) -> str:
            try:
                return Path(path).read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError) as error:
                raise GateRefused(
                    f"{what} cannot be read from {path} ({error}). Refusing rather than assuming."
                ) from None

        try:
            payload = json.loads(read(args.runs, "the ci.yml runs"))
        except json.JSONDecodeError as error:
            raise GateRefused(
                f"{args.runs} is not JSON ({error}), so nothing can be said about CI on this "
                f"commit. Refusing rather than assuming it passed."
            ) from None
        try:
            manifest = json.loads(read(args.manifest, "the release commit's MANIFEST.json"))
        except json.JSONDecodeError as error:
            raise GateRefused(
                f"the release commit's MANIFEST.json is not JSON ({error}), read from "
                f"{args.manifest}."
            ) from None
        tag_refs = read(args.tags, "the tag listing")
        tag, commit, run, existing = decide(
            args.candidate, token, ring_keys, payload, tag_refs, manifest
        )
    except GateRefused as reason:
        print(f"release gate refused: {reason}", file=sys.stderr)
        return 1

    where = run.get("html_url") or "run " + str(run.get("id"))
    if existing:
        state = (
            f"{tag} already exists at {commit}, so it is not created again; the release goes on "
            f"from there"
        )
    else:
        state = f"{tag} does not exist yet and may be created on {commit}"
    print(
        f"release gate passed: {state}. The ring record for {args.candidate} is Stable, not "
        f"withdrawn and signed by a pinned key; CI concluded success on its push to "
        f"{RELEASE_BRANCH} ({where}); and the manifest entry names release images pinned by the "
        f"record's digests.",
        file=sys.stderr,
    )
    if args.existing_out:
        Path(args.existing_out).write_text("true" if existing else "false", encoding="utf-8")
    print(tag)
    return 0


if __name__ == "__main__":
    sys.exit(main())
