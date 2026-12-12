"""Refuse a release whose default edge image is not signed by the release that the module pairs
it with: the check the cut-release workflow runs, with cosign and a pull-only credential, before
it creates the tag.

The module's default ca-edge image is Masterly's unchanged copy of upstream's Envoy,
`<registry>/release/edge:<envoy tag>@<digest>` (edge.tf), recorded as the stable entry's
`edge_image` in MANIFEST.json. Masterly does not build it: the api image's release workflow imports
it, signs its digest with keyless cosign, and attaches a CycloneDX SBOM attestation. The public
docs tell customers to verify it with the api image's identity at the api release tag of the
tested combination, so a release is only correct if that api release signed that digest. Two ways
it can fail, neither of which `check_release_images.py` sees, because it asks only whether the
digest resolves:

  * the module pairs an api release cut before that workflow signed release/edge;
  * an Envoy upgrade moves edge.tf and the manifest to a new digest, while the paired api release
    was cut against the old one and signed only that.

So, for the stable entry (`latest`):

  * the api tag is the tag of `images.api`, and must be `vX.Y.Z`;
  * the identity is `https://github.com/masterly-data/masterly-application-backend/.github/
    workflows/release.yml@refs/tags/<api tag>`, and the issuer GitHub's OIDC issuer: the same
    strings the public verify page gives customers;
  * `cosign verify` and `cosign verify-attestation --type cyclonedx` must both pass against
    `<registry>/release/edge@<digest>`.

An entry with no `edge_image`, or one recording the upstream Docker Hub reference, was cut before
the copy existed: nothing Masterly signed is named, so there is nothing to verify, and this says
so. The release manifest check (`check_release_manifest.py --tag`, run by cut-release's `verify`
job) refuses such an entry once edge.tf pins release/edge.
An `edge_image` under `/release/edge` on any other host is refused.

The credential is the one `check_release_images.py` reads, `RELEASE_ACR_TOKEN_NAME` and
`RELEASE_ACR_TOKEN_PASSWORD`, from the environment only. It reaches cosign through a Docker
credential helper this script writes to a temporary directory: the helper's code and the
`config.json` naming it hold no secret, and the helper answers with the password from its own
environment, for the named registry only. So the password is never on a command line and never in
a file. When either variable is unset the check fails naming it: it is never skipped. The token's
scope map must let it pull `release/edge`, which also lets cosign read the signature and
attestation attached to the digest as referrers in that repository.

A cosign failure is reported by what cosign says: no signature or attestation at the identity
(the api release did not sign this digest), a refused credential (the token or its scope map), or
anything else (the network, the trust root or the registry), which proves neither.

The selftest replaces cosign with a stand-in that records its arguments and asks the credential
helper for the registry's credential as cosign does, so the commands, the identity, the helper and
the refusals are what it runs.

Run:
    export RELEASE_ACR_TOKEN_NAME=pull-ci-cut-release
    read -rs RELEASE_ACR_TOKEN_PASSWORD && export RELEASE_ACR_TOKEN_PASSWORD
    python3 scripts/check_edge_signature.py --manifest MANIFEST.json      # needs cosign 3.x
    python3 scripts/check_edge_signature.py --selftest                   # it still refuses

Standard library only.
"""

from __future__ import annotations

import argparse
import io
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import TextIO

DEFAULT_REGISTRY = "masterly.azurecr.io"
NAME_ENV = "RELEASE_ACR_TOKEN_NAME"
PASSWORD_ENV = "RELEASE_ACR_TOKEN_PASSWORD"
# The identity customers pin for release/api and release/edge. The public verify page
# (masterly-web, verify-images) prints the same string; change neither without the other, and
# never without the announcement that page commits to.
IDENTITY_PREFIX = (
    "https://github.com/masterly-data/masterly-application-backend/.github/workflows/release.yml"
    "@refs/tags/"
)
ISSUER = "https://token.actions.githubusercontent.com"
HELPER = "masterly-release-env"
SCOPE_MAP = "pull-product-images"
API_TAG_RE = re.compile(r":(v\d+\.\d+\.\d+)$")
UPSTREAM_RE = re.compile(r"^(?:docker\.io|index\.docker\.io|registry-1\.docker\.io)/envoyproxy/envoy[:@]")
# Generous enough to fetch the trust root and the bundle; a hung call must not hold the release.
TIMEOUT_SECONDS = 300

# The helper cosign runs (through the Docker credential-helper protocol) to read the registry
# credential. It holds no secret: it answers from its environment, for one registry only.
HELPER_SOURCE = '''import json, os, sys
action = sys.argv[1] if len(sys.argv) > 1 else ""
if action != "get":
    sys.exit(0 if action in ("store", "erase") else 1)
server = sys.stdin.read().strip()
host = server.split("://", 1)[-1].split("/", 1)[0]
if host != os.environ["MASTERLY_EDGE_REGISTRY"]:
    print("credentials not found in native keychain")
    sys.exit(1)
json.dump({"ServerURL": server, "Username": os.environ["RELEASE_ACR_TOKEN_NAME"],
           "Secret": os.environ["RELEASE_ACR_TOKEN_PASSWORD"]}, sys.stdout)
'''


class Refused(Exception):
    pass


def target(manifest: dict, registry: str) -> tuple[str, str, str] | None:
    """(stable version, api tag, edge reference by digest) to verify, or None when the stable
    entry names no Masterly copy of the edge image."""
    latest = manifest.get("latest")
    entry = (manifest.get("releases") or {}).get(latest) if isinstance(latest, str) else None
    if not isinstance(entry, dict):
        raise Refused(f"the manifest's latest, {latest!r}, is not one of its releases.")
    edge = entry.get("edge_image")
    if edge is None or (isinstance(edge, str) and UPSTREAM_RE.match(edge)):
        return None
    match = re.fullmatch(
        re.escape(registry) + r"/release/edge:([A-Za-z0-9_][A-Za-z0-9_.-]{0,127})@(sha256:[0-9a-f]{64})",
        edge if isinstance(edge, str) else "",
    )
    if not match:
        raise Refused(
            f"release {latest}'s edge_image is {edge!r}: neither upstream's Docker Hub reference nor "
            f"{registry}/release/edge:<tag>@sha256:<64 hex>."
        )
    api = (entry.get("images") or {}).get("api")
    api_tag = API_TAG_RE.search(api) if isinstance(api, str) else None
    if not api_tag:
        raise Refused(
            f"release {latest}'s api image is {api!r}, with no vX.Y.Z tag: the edge signature's "
            f"identity is the api release's tag, so there is nothing to verify it against."
        )
    return latest, api_tag.group(1), f"{registry}/release/edge@{match.group(2)}"


UNSIGNED_RE = re.compile(r"no matching (?:signatures|attestations)|no signatures found|none of the expected identities", re.I)
DENIED_RE = re.compile(r"UNAUTHORIZED|DENIED|\b40[13]\b|authentication required", re.I)


def diagnose(what: str, ref: str, identity: str, api_tag: str, stderr: str) -> str:
    """What a cosign failure means, read from its output: unsigned, refused, or unknown."""
    if UNSIGNED_RE.search(stderr):
        return (f"the {what} of {ref} is not at {identity}: the api release {api_tag} did not sign "
                f"this edge digest. Pair the release with an api release whose release workflow "
                f"imported it, or move the edge pin back.")
    if DENIED_RE.search(stderr):
        return (f"the registry refused the credential while cosign read the {what} of {ref}. Check "
                f"the token and that its {SCOPE_MAP} scope map lets it pull release/edge; this says "
                f"nothing about whether the digest is signed.")
    return (f"cosign could not verify the {what} of {ref} at {identity}, for a reason that shows "
            f"neither a signature nor its absence (the network, the Sigstore trust root or the "
            f"registry). Re-run, and read cosign's output.")


def _tail(text: str, secret: str) -> str:
    lines = [line for line in text.replace(secret, "***").splitlines() if line.strip()][-6:]
    return " | ".join(lines) or "no output"


def run(manifest_path: str, registry: str, cosign: str, environ: dict, out: TextIO,
        timeout: float = TIMEOUT_SECONDS) -> int:
    def say(line: str) -> None:
        print(line, file=out, flush=True)

    password = environ.get(PASSWORD_ENV, "")
    try:
        try:
            manifest = json.loads(Path(manifest_path).read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            raise Refused(f"cannot read the manifest {manifest_path}: {error}") from None
        if not isinstance(manifest, dict):
            raise Refused(f"{manifest_path} is not a JSON object.")
        found = target(manifest, registry)
        if found is None:
            say(f"Release {manifest.get('latest')} names no {registry}/release/edge image (no "
                f"edge_image, or upstream's Docker Hub reference): nothing Masterly signed to verify.")
            return 0
        version, api_tag, ref = found
        identity = IDENTITY_PREFIX + api_tag
        say(f"The default edge image of release {version}, against its api release {api_tag}:")
        say(f"  image     {ref}")
        say(f"  identity  {identity}")
        say(f"  issuer    {ISSUER}")

        missing = [
            what for what, value in (
                (f"the `production` Environment variable {NAME_ENV}", environ.get(NAME_ENV, "")),
                (f"the `production` Environment secret {PASSWORD_ENV}", password),
            ) if not value
        ]
        if missing:
            raise Refused(
                f"{' and '.join(missing)} {'is' if len(missing) == 1 else 'are'} not set, so the "
                f"signature cannot be read. The check is never skipped: no tag is created until it "
                f"passes."
            )

        failures = []
        with tempfile.TemporaryDirectory() as tmp:
            bin_dir = Path(tmp) / "bin"
            bin_dir.mkdir()
            helper = bin_dir / f"docker-credential-{HELPER}"
            helper.write_text(f"#!{sys.executable}\n{HELPER_SOURCE}", encoding="utf-8")
            helper.chmod(0o700)
            (Path(tmp) / "config.json").write_text(
                json.dumps({"credHelpers": {registry: HELPER}}), encoding="utf-8")
            env = dict(environ)
            env["DOCKER_CONFIG"] = tmp
            env["PATH"] = f"{bin_dir}{os.pathsep}{environ.get('PATH', '')}"
            env["MASTERLY_EDGE_REGISTRY"] = registry
            flags = ["--certificate-identity", identity, "--certificate-oidc-issuer", ISSUER]
            for what, argv in (
                ("signature", [cosign, "verify", *flags, ref]),
                ("CycloneDX SBOM attestation", [cosign, "verify-attestation", "--type", "cyclonedx",
                                                *flags, ref]),
            ):
                try:
                    done = subprocess.run(argv, env=env, capture_output=True, text=True,
                                          timeout=timeout, check=False)
                except FileNotFoundError:
                    raise Refused(f"cosign is not installed at {cosign!r}.") from None
                except subprocess.TimeoutExpired:
                    failures.append(f"cosign took over {timeout:g}s to verify the {what} of {ref}; this proves "
                                    f"neither a signature nor its absence. Re-run.")
                    continue
                if done.returncode == 0:
                    say(f"  verified  the {what}")
                else:
                    failures.append(
                        diagnose(what, ref, identity, api_tag, done.stderr)
                        + f" (cosign exit {done.returncode}: {_tail(done.stderr, password)})"
                    )
    except Refused as reason:
        say(f"::error::{reason}")
        return 1

    for failure in failures:
        say(f"::error::{failure}")
    if failures:
        return 1
    say(f"The api release {api_tag} signed and attested the edge image release {version} pins.")
    return 0


# ---------------------------------------------------------------------------
# The selftest: watching the check refuse, against a stand-in cosign
# ---------------------------------------------------------------------------
#
# The stand-in records each call and, as cosign does, asks the credential helper on PATH (through
# DOCKER_CONFIG's credHelpers) for the registry's credential, and for another host's, which the
# helper must refuse. It finds a signature only at the identity of the api tag in STANDIN_SIGNED_BY,
# as a registry holding one release's signature would, and STANDIN_FAIL makes one subcommand fail
# as cosign does (`<subcommand>:unsigned`, `:denied` or `:network`) or hang (`:hang`). The expected
# calls are written out as literal strings, not built from this file's constants, so a change to
# the identity, the issuer or the attestation type customers rely on fails here. Each scenario
# asserts the exit code, a message that names the fault, the calls made, and that the password is
# printed nowhere and passed in no argument.
#
REG = DEFAULT_REGISTRY
NAME = "pull-ci-cut-release"
PASSWORD = "selftest-password-never-printed"
DIGEST = "sha256:" + "8" * 64
EDGE = f"{REG}/release/edge:v1.40.2@{DIGEST}"
EDGE_REF = f"{REG}/release/edge@{DIGEST}"

STANDIN = '''import json, os, subprocess, sys
log = os.environ["STANDIN_LOG"]
def ask(server, registry):
    # The helper cosign's keychain would run for `registry`, asked about `server`.
    config = json.load(open(os.path.join(os.environ["DOCKER_CONFIG"], "config.json")))
    helper = config.get("credHelpers", {}).get(registry)
    if not helper:
        return None
    done = subprocess.run(["docker-credential-" + helper, "get"], input=server,
                          capture_output=True, text=True)
    return json.loads(done.stdout) if done.returncode == 0 else None
creds = ask(os.environ["MASTERLY_EDGE_REGISTRY"], os.environ["MASTERLY_EDGE_REGISTRY"])
other = ask("https://evil.example/v2/", os.environ["MASTERLY_EDGE_REGISTRY"])
with open(log, "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "creds": creds, "other": other}) + "\\n")
if creds is None:
    print("UNAUTHORIZED: authentication required", file=sys.stderr)
    sys.exit(1)
identity = sys.argv[sys.argv.index("--certificate-identity") + 1]
signer = "https://github.com/masterly-data/masterly-application-backend/.github/workflows/release.yml@refs/tags/"
if identity != signer + os.environ.get("STANDIN_SIGNED_BY", "v0.144.0"):
    print("Error: no matching signatures: none of the expected identities matched", file=sys.stderr)
    sys.exit(10)
mode = dict(item.split(":") for item in os.environ.get("STANDIN_FAIL", "").split(",") if item).get(sys.argv[1])
if mode == "unsigned":
    print("Error: no matching attestations: none of the expected identities matched", file=sys.stderr)
    sys.exit(10)
if mode == "denied":
    print("Error: GET https://masterly.azurecr.io/v2/release/edge/referrers/x: DENIED: requested access to the resource is denied", file=sys.stderr)
    sys.exit(1)
if mode == "network":
    print("Error: getting trusted root: dial tcp: lookup tuf-repo-cdn.sigstore.dev: no such host", file=sys.stderr)
    sys.exit(1)
if mode == "hang":
    import time
    time.sleep(30)
'''


def _manifest(edge: object = EDGE, api: object = f"{REG}/release/api:v0.144.0") -> dict:
    entry: dict = {"date": "2026-12-08", "images": {"api": api, "frontend": f"{REG}/release/frontend:v0.150.0"}}
    if edge is not None:
        entry["edge_image"] = edge
    return {"schema_version": 1, "latest": "0.28.0", "releases": {"0.28.0": entry}}


def _selftest_scenarios() -> list[tuple]:
    creds = {NAME_ENV: NAME, PASSWORD_ENV: PASSWORD}
    # Literal on purpose: the strings customers pin, not this file's constants.
    flags = ["--certificate-identity",
             "https://github.com/masterly-data/masterly-application-backend/.github/workflows/release.yml@refs/tags/v0.144.0",
             "--certificate-oidc-issuer", "https://token.actions.githubusercontent.com"]
    ref = "masterly.azurecr.io/release/edge@" + DIGEST
    verify = [["verify", *flags, ref]]
    both = verify + [["verify-attestation", "--type", "cyclonedx", *flags, ref]]
    # (name, manifest, env, expected exit, calls expected, must print)
    return [
        ("signed and attested at the paired api tag passes", _manifest(), creds, 0, both,
         ["verified  the signature", "verified  the CycloneDX SBOM attestation", flags[1]]),
        ("an edge digest signed only by another api release is refused", _manifest(),
         {**creds, "STANDIN_SIGNED_BY": "v0.143.0"}, 1, both,
         ["the signature of " + ref, "the api release v0.144.0 did not sign this edge digest"]),
        ("a missing SBOM attestation is refused", _manifest(),
         {**creds, "STANDIN_FAIL": "verify-attestation:unsigned"}, 1, both,
         ["the CycloneDX SBOM attestation of " + ref, "did not sign this edge digest"]),
        ("a refused credential is refused as one, not as unsigned", _manifest(),
         {**creds, "STANDIN_FAIL": "verify:denied"}, 1, both,
         ["the registry refused the credential", "pull-product-images"]),
        ("a network failure is refused as proving nothing", _manifest(),
         {**creds, "STANDIN_FAIL": "verify:network"}, 1, both,
         ["shows neither a signature nor its absence"]),
        ("a hung cosign is refused", _manifest(), {**creds, "STANDIN_FAIL": "verify:hang"}, 1, None,
         ["to verify the signature of " + ref]),
        ("an unset password is refused before cosign runs", _manifest(), {NAME_ENV: NAME}, 1, [],
         [f"secret {PASSWORD_ENV}", "never skipped"]),
        ("an unset token name is refused before cosign runs", _manifest(), {PASSWORD_ENV: PASSWORD}, 1, [],
         [f"variable {NAME_ENV}"]),
        ("an entry with no edge_image has nothing to verify", _manifest(edge=None), creds, 0, [],
         ["nothing Masterly signed to verify"]),
        ("upstream's Docker Hub reference has nothing to verify",
         _manifest(edge=f"docker.io/envoyproxy/envoy:v1.40.2@{DIGEST}"), creds, 0, [],
         ["nothing Masterly signed to verify"]),
        ("release/edge on another host is refused",
         _manifest(edge=f"evil.example/release/edge:v1.40.2@{DIGEST}"), creds, 1, [],
         ["neither upstream's Docker Hub reference nor"]),
        ("a tag-only release/edge is refused", _manifest(edge=f"{REG}/release/edge:v1.40.2"), creds, 1, [],
         ["neither upstream's Docker Hub reference nor"]),
        ("an api image with no vX.Y.Z tag is refused", _manifest(api=f"{REG}/release/api:latest"), creds, 1, [],
         ["no vX.Y.Z tag"]),
        ("a latest that is not one of the releases is refused",
         {**_manifest(), "latest": "9.9.9"}, creds, 1, [], ["is not one of its releases"]),
    ]


def selftest() -> int:
    failures: list[str] = []
    scenarios = _selftest_scenarios()
    with tempfile.TemporaryDirectory() as tmp:
        standin = Path(tmp) / "cosign"
        standin.write_text(f"#!{sys.executable}\n{STANDIN}", encoding="utf-8")
        standin.chmod(0o700)
        manifest_file = Path(tmp) / "MANIFEST.json"
        log = Path(tmp) / "calls.jsonl"
        base = {"PATH": os.environ.get("PATH", "")}
        for name, manifest, env, expected_exit, calls, present in scenarios:
            manifest_file.write_text(json.dumps(manifest), encoding="utf-8")
            log.write_text("", encoding="utf-8")
            out = io.StringIO()
            code = run(str(manifest_file), REG, str(standin),
                       {**base, **env, "STANDIN_LOG": str(log)}, out, timeout=2)
            output = out.getvalue()
            made = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]
            verdict = "ok"
            if code != expected_exit:
                verdict = f"expected exit {expected_exit}, got {code}:\n{output}"
            elif missing := [p for p in present if p not in output]:
                verdict = f"exited {code} but never printed {missing[0]!r}:\n{output}"
            elif calls is not None and [m["argv"] for m in made] != calls:
                verdict = f"ran cosign as {[m['argv'] for m in made]}, wanted {calls}"
            elif any(m["creds"] != {"ServerURL": REG, "Username": NAME, "Secret": PASSWORD} for m in made):
                verdict = f"the credential helper did not give cosign the registry's credential: {made}"
            elif any(m["other"] is not None for m in made):
                verdict = f"the credential helper answered for another host: {made}"
            elif any(PASSWORD in arg for m in made for arg in m["argv"]):
                verdict = "passed the password in a cosign argument"
            elif PASSWORD in output:
                verdict = f"printed the password:\n{output}"
            elif expected_exit == 1 and "::error::" not in output:
                verdict = f"refused without an ::error:: line:\n{output}"
            if verdict != "ok":
                failures.append(f"{name}: {verdict}")
            print(f"  {'PASS' if verdict == 'ok' else 'FAIL'}  {name}")

        # cosign absent: refused, not passed.
        manifest_file.write_text(json.dumps(_manifest()), encoding="utf-8")
        out = io.StringIO()
        code = run(str(manifest_file), REG, str(Path(tmp) / "no-cosign"),
                   {**base, NAME_ENV: NAME, PASSWORD_ENV: PASSWORD}, out)
        ok = code == 1 and "cosign is not installed" in out.getvalue()
        print(f"  {'PASS' if ok else 'FAIL'}  no cosign is refused")
        if not ok:
            failures.append(f"no cosign is refused: exit {code}:\n{out.getvalue()}")

    if failures:
        print(f"\nedge-signature selftest — {len(failures)} scenario(s) did not behave as required:",
              file=sys.stderr)
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        return 1
    print(f"\nedge-signature selftest — {len(scenarios) + 1} scenarios: a signature and attestation "
          f"at the paired api tag pass; a digest another api release signed, a missing attestation, "
          f"a refused credential, a network failure, a hang, an unset credential, a foreign host, a "
          f"tag-only edge, an untagged api, an unknown latest and no cosign are each refused by name.")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--manifest",
                        default=str(Path(__file__).resolve().parent.parent / "MANIFEST.json"),
                        help="the release commit's MANIFEST.json (default: this checkout's)")
    parser.add_argument("--registry", default=DEFAULT_REGISTRY,
                        help=f"the registry host the module defaults to (default {DEFAULT_REGISTRY})")
    parser.add_argument("--cosign", default="cosign", help="the cosign 3.x binary (default: on PATH)")
    parser.add_argument("--selftest", action="store_true",
                        help="run against a stand-in cosign and assert the bad cases are still refused")
    args = parser.parse_args(argv)
    if args.selftest:
        return selftest()
    return run(args.manifest, args.registry, args.cosign, dict(os.environ), sys.stdout)


if __name__ == "__main__":
    sys.exit(main())
