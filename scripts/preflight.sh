#!/usr/bin/env bash
# Preflight for a Masterly self-hosted install.
#
# No module version is stated here, on purpose: this script ships inside the module, so the
# release it belongs to is the one you obtained this tree from. The module states its versions
# once, in MANIFEST.json; a number retyped into this header would be right for one tag and
# wrong after the next.
#
# READ-ONLY by default: it inspects a subscription and reports. Pass --register to
# additionally register the resource providers (needs Contributor or Owner at
# SUBSCRIPTION scope).
#
# Every check is initialised to its failure value and only cleared by a command that
# succeeds, so an az error, a denied permission, or an empty result is reported as a
# failure — never as a pass. Checks Azure does not answer from the CLI are printed at
# the end as MANUAL; they are yours to confirm, and they are printed last so they
# cannot scroll away.
#
# The Release ring section (ADR 0107 section 4) runs offline: it verifies the licence's
# release_ring claim and a signed ring record against a keys file, with openssl and jq, and
# refuses a build whose ring is below the licensed ring. It makes no network call. The licence
# is a customer secret: it is read from a file or MASTERLY_LICENSE, never from an argument,
# never printed, and never put on a command line. With --ring-only it is the only section.
#
# Exit 0 only when nothing FAILED. Usage: ./scripts/preflight.sh --help

set -euo pipefail

SELF="${BASH_SOURCE[0]}"
[[ "$SELF" == */* ]] || SELF="./$SELF"
ROOT=$(cd "${SELF%/*}/.." && pwd -P)

SUBSCRIPTION=""
LOCATION=""
MODE="demo"
PRINCIPAL=""
NAME_PREFIX="masterly"
WANT_ACS_EMAIL=false
WANT_BYO_DB=false
DO_REGISTER=false
RING_ONLY=false
LICENSE_FILE=""
RING_RECORD=""
RING_KEYS=""
MODULE_COMMIT=""
OIDC_CLIENT_ID=""
FRONTEND_HOST=""
BUILTIN_AUTH=true
FAILURES=0
WARNINGS=0
MANUAL_NOTES=()
RING_TMP=""

# The ring section keeps its signature material in a private temporary directory.
trap 'if [[ -n "$RING_TMP" ]]; then rm -rf "$RING_TMP"; fi' EXIT

usage() {
  cat <<'EOF'
Usage: preflight.sh --subscription <id> --location <region> [options]
       preflight.sh --ring-only [--license-file <path>] --ring-record <path> --ring-keys <path>

  --subscription <id>     Target subscription for the install (required, except --ring-only)
  --location <region>     Azure region, e.g. swedencentral (required, except --ring-only)
  --mode demo|production  Posture you intend to apply (default: demo)
  --principal <objectId>  Object id of the identity terraform runs as (role check)
  --name-prefix <slug>    The module's name_prefix (default: masterly)
  --byo-db                You will set external_database_url (skips Postgres checks)
  --acs-email             You will set email_acs_enabled = true
  --register              Also register missing resource providers (mutates!)
  --license-file <path>   Your licence, for the release ring check. The MASTERLY_LICENSE
                          environment variable holds it instead; it is never an argument.
  --ring-record <path>    This build's signed ring record (a compact JWS)
  --ring-keys <path>      JWKS file with the ring-signing and license-signing public keys
  --module-commit <sha>   The build's commit (40 lowercase hex). Default: git rev-parse HEAD
                          of the module root, when that is a git checkout
  --ring-only             Run only the Release ring check: no Azure, no az, no network;
                          --subscription and --location are not needed
  --oidc-client-id <id>   The sign-in app registration's application (client) id: check it
                          against the Entra registration checklist (docs/identity.md) by
                          reading it with 'az ad app show'. Read-only; needs Graph read on it
  --frontend-host <host>  The host users sign in on (frontend_custom_domain's hostname, or
                          frontend_url's host once known): also check its redirect URIs
  --no-builtin-auth       The install sets builtin_auth_opt_out: skip the platform gate's
                          redirect URI and ID-token issuance
  --help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subscription) SUBSCRIPTION="${2:-}"; shift 2 ;;
    --location)     LOCATION="${2:-}";     shift 2 ;;
    --mode)         MODE="${2:-}";         shift 2 ;;
    --principal)    PRINCIPAL="${2:-}";    shift 2 ;;
    --name-prefix)  NAME_PREFIX="${2:-}";  shift 2 ;;
    --byo-db)       WANT_BYO_DB=true;      shift ;;
    --acs-email)    WANT_ACS_EMAIL=true;   shift ;;
    --register)     DO_REGISTER=true;      shift ;;
    --license-file) LICENSE_FILE="${2:-}"; shift 2 ;;
    --ring-record)  RING_RECORD="${2:-}";  shift 2 ;;
    --ring-keys)    RING_KEYS="${2:-}";    shift 2 ;;
    --module-commit) MODULE_COMMIT="${2:-}"; shift 2 ;;
    --ring-only)    RING_ONLY=true;        shift ;;
    --oidc-client-id) OIDC_CLIENT_ID="${2:-}"; shift 2 ;;
    --frontend-host)  FRONTEND_HOST="${2:-}";  shift 2 ;;
    --no-builtin-auth) BUILTIN_AUTH=false;     shift ;;
    --help|-h)      usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if ! $RING_ONLY; then
  [[ -n "$SUBSCRIPTION" && -n "$LOCATION" ]] || { usage >&2; exit 2; }
fi
[[ "$MODE" == "demo" || "$MODE" == "production" ]] || {
  echo "--mode must be demo or production" >&2; exit 2
}
[[ -z "$OIDC_CLIENT_ID" || "$OIDC_CLIENT_ID" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] || {
  echo "--oidc-client-id must be an application (client) id, a GUID" >&2; exit 2
}
[[ -z "$FRONTEND_HOST" || "$FRONTEND_HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || {
  echo "--frontend-host must be a bare host name, such as masterly.example.com: no scheme, port or path" >&2; exit 2
}
[[ -z "$MODULE_COMMIT" || "$MODULE_COMMIT" =~ ^[0-9a-f]{40}$ ]] || {
  echo "--module-commit must be 40 lowercase hex characters" >&2; exit 2
}

# The licence: from --license-file, else MASTERLY_LICENSE. It lives in this shell variable
# only. The environment variable is dropped so no child process inherits it.
LICENSE_TOKEN=""
LICENSE_READ_ERR=""
if [[ -n "$LICENSE_FILE" ]]; then
  if [[ -r "$LICENSE_FILE" ]]; then
    LICENSE_TOKEN=$(<"$LICENSE_FILE") || LICENSE_TOKEN=""
  else
    LICENSE_READ_ERR="--license-file $LICENSE_FILE cannot be read"
  fi
elif [[ -n "${MASTERLY_LICENSE:-}" ]]; then
  LICENSE_TOKEN="$MASTERLY_LICENSE"
fi
unset MASTERLY_LICENSE
LICENSE_TOKEN=${LICENSE_TOKEN//[[:space:]]/}

pass()   { printf '  PASS    %s\n' "$*"; }
warn()   { printf '  WARN    %s\n' "$*"; WARNINGS=$((WARNINGS + 1)); }
fail()   { printf '  FAIL    %s\n' "$*"; FAILURES=$((FAILURES + 1)); }
manual() { MANUAL_NOTES+=("$*"); }
head2()  { printf '\n== %s\n' "$*"; }

# --- Release ring. Offline: ES256 verification with openssl and jq (ring-record.md).
#
# A build with no verifiable record counts as Canary, and is permitted when
# rank(ring) >= rank(release_ring), canary=0, beta=1, stable=2. Every failure path below ends
# as Canary or FAIL; none ends as PASS.

# The $names in this jq program are jq variables, not shell ones.
# shellcheck disable=SC2016
RING_SCHEMA_JQ='
def rk: if . == "canary" then 0 elif . == "beta" then 1 elif . == "stable" then 2 else null end;
def hex40: type == "string" and test("^[0-9a-f]{40}$");
def dig: type == "string" and test("^sha256:[0-9a-f]{64}$");
if type != "object" then "the payload is not an object"
elif (.module_commit | hex40 | not) then "module_commit is not 40 lowercase hex"
elif ((.version | type) != "string" or (.version | test("^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$") | not)) then "version is not MAJOR.MINOR.PATCH"
elif (.api_digest | dig | not) then "api_digest is not sha256:<64 hex>"
elif (.frontend_digest | dig | not) then "frontend_digest is not sha256:<64 hex>"
elif ((.ring | type) != "string" or ((.ring | rk) == null)) then "ring is missing or not canary, beta or stable"
elif (.withdrawn | type) != "boolean" then "withdrawn is not a boolean"
elif ((.sequence | type) != "number" or (.sequence | floor) != .sequence or .sequence < 1 or .sequence > 9007199254740991) then "sequence is not an integer from 1 to 2^53-1"
elif ((.iat | type) != "number" or (.iat | floor) != .iat or .iat < 1) then "iat is not a positive integer"
elif ((.history | type) != "array" or (.history | length) < 1) then "history is missing or empty"
elif (.history | any(.[]; (type != "object") or ((.ring | type) != "string") or ((.ring | rk) == null) or ((.at | type) != "string") or ((.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) | not) or ((.run | type) != "string") or ((.run | length) < 1))) then "a history entry breaks the schema"
elif (.history[-1].ring != .ring) then "the last history ring is not ring"
elif ([.history[].ring | rk] | . as $r | any(range(1; length); $r[.] <= $r[. - 1])) then "history rings do not strictly increase"
elif ([.history[].at] | . as $a | any(range(1; length); $a[.] < $a[. - 1])) then "history at goes back in time"
else "ok" end'

# base64url (no padding) to standard base64 on stdout; non-zero for a malformed value.
b64url_std() {
  local s="$1"
  [[ -n "$s" && "$s" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  s=${s//-/+}
  s=${s//_//}
  case $(( ${#s} % 4 )) in
    0) ;;
    2) s="$s==" ;;
    3) s="$s=" ;;
    *) return 1 ;;
  esac
  printf '%s' "$s"
}

b64url_text() { # b64url_text <value> — the decoded bytes
  local std
  std=$(b64url_std "$1") || return 1
  printf '%s' "$std" | openssl base64 -d -A 2>/dev/null
}

b64url_hex() { # b64url_hex <value> — the decoded bytes as lowercase hex
  local std
  std=$(b64url_std "$1") || return 1
  printf '%s' "$std" | openssl base64 -d -A 2>/dev/null | od -An -v -tx1 | tr -d ' \n'
}

hex_bin() { # hex_bin <hex> — the bytes, on stdout
  local esc
  esc=$(printf '%s' "$1" | sed 's/../\\x&/g')
  printf '%b' "$esc"
}

der_int() { # der_int <big-endian hex> — a DER INTEGER, as hex
  local h="$1"
  while [[ ${#h} -gt 2 && "${h:0:2}" == "00" ]]; do h=${h:2}; done
  if (( 0x${h:0:2} >= 128 )); then h="00$h"; fi
  printf '02%02x%s' $(( ${#h} / 2 )) "$h"
}

jfield() { # jfield <json> <key> — the member when it is a string, else empty
  printf '%s' "$1" | jq -r --arg k "$2" \
    'if type == "object" and (.[$k] | type) == "string" then .[$k] else "" end' 2>/dev/null
}

# jws_verify <token> <typ> <kid prefix> <refuse crit: yes|no>
# Succeeds only when the header check passes, the key named by kid is in $RING_KEYS and the
# ES256 signature verifies. Then JWS_PAYLOAD (JSON text) and JWS_KID are set. On failure
# JWS_WHY names the step, never a token's content other than a plain kid. The key comes from
# the keys file by kid alone, never from a jwk, jku or x5c in the token.
jws_verify() {
  local tok="$1" want_typ="$2" kid_prefix="$3" no_crit="$4"
  local dots h rest p s hdr v kid shown line x y xh yh r sg body
  JWS_WHY=""; JWS_PAYLOAD=""; JWS_KID=""

  dots=${tok//[^.]/}
  [[ ${#dots} -eq 2 ]] || { JWS_WHY="not a compact JWS"; return 1; }
  h=${tok%%.*}; rest=${tok#*.}; p=${rest%%.*}; s=${rest#*.}

  hdr=$(b64url_text "$h") || { JWS_WHY="the header is not base64url"; return 1; }
  v=$(printf '%s' "$hdr" | jq -r 'if type == "object" then "ok" else "" end' 2>/dev/null) || v=""
  [[ "$v" == "ok" ]] || { JWS_WHY="the header is not a JSON object"; return 1; }

  v=$(jfield "$hdr" alg) || v=""
  [[ "$v" == "ES256" ]] || { JWS_WHY="alg is not ES256"; return 1; }
  v=$(jfield "$hdr" typ) || v=""
  [[ "$v" == "$want_typ" ]] || { JWS_WHY="typ is not $want_typ"; return 1; }
  kid=$(jfield "$hdr" kid) || kid=""
  [[ "$kid" == "$kid_prefix"* ]] || { JWS_WHY="kid is not a $kid_prefix key"; return 1; }
  if [[ "$no_crit" == "yes" ]]; then
    v=$(printf '%s' "$hdr" | jq -r 'if has("crit") then "yes" else "no" end' 2>/dev/null) || v="yes"
    [[ "$v" == "no" ]] || { JWS_WHY="the header carries crit"; return 1; }
  fi

  line=$(jq -r --arg kid "$kid" '[(.keys // [])[]? | select(type == "object" and .kid == $kid and .kty == "EC" and .crv == "P-256" and (.x | type) == "string" and (.y | type) == "string")] | if length == 1 then "\(.[0].x) \(.[0].y)" else "" end' "$RING_KEYS" 2>/dev/null) || line=""
  if [[ -z "$line" ]]; then
    # This kid is the token's own text and nothing has verified it. It is named only when it
    # is 1 to 64 of A-Z a-z 0-9 . _ - (spelled out, so no locale widens a range), so a forged
    # token cannot write a newline or a control sequence into what the operator reads.
    shown="(not shown)"
    if [[ "$kid" =~ ^[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]{1,64}$ ]]; then shown="$kid"; fi
    JWS_WHY="no key with kid $shown in the keys file"; return 1
  fi
  read -r x y <<<"$line"
  xh=$(b64url_hex "$x") || { JWS_WHY="the key is malformed"; return 1; }
  yh=$(b64url_hex "$y") || { JWS_WHY="the key is malformed"; return 1; }
  [[ ${#xh} -eq 64 && ${#yh} -eq 64 ]] || { JWS_WHY="the key is not a P-256 point"; return 1; }
  {
    printf -- '-----BEGIN PUBLIC KEY-----\n'
    # The fixed SubjectPublicKeyInfo header for P-256, then the uncompressed point 04||x||y.
    hex_bin "3059301306072a8648ce3d020106082a8648ce3d03010703420004$xh$yh" | openssl base64 -A
    printf '\n-----END PUBLIC KEY-----\n'
  } > "$RING_TMP/key.pem"

  sg=$(b64url_hex "$s") || { JWS_WHY="the signature is not base64url"; return 1; }
  [[ ${#sg} -eq 128 ]] || { JWS_WHY="the signature is not 64 bytes"; return 1; }
  r=$(der_int "${sg:0:64}")
  v=$(der_int "${sg:64:64}")
  body="$r$v"
  hex_bin "$(printf '30%02x%s' $(( ${#body} / 2 )) "$body")" > "$RING_TMP/sig.der"

  # The signing input goes in on stdin; it is never an argument.
  if ! printf '%s' "$h.$p" \
       | openssl dgst -sha256 -verify "$RING_TMP/key.pem" -signature "$RING_TMP/sig.der" >/dev/null 2>&1; then
    JWS_WHY="the signature does not verify"; return 1
  fi

  JWS_PAYLOAD=$(b64url_text "$p") || { JWS_WHY="the payload is not base64url"; return 1; }
  v=$(printf '%s' "$JWS_PAYLOAD" | jq -r 'if type == "object" then "ok" else "" end' 2>/dev/null) || v=""
  [[ "$v" == "ok" ]] || { JWS_WHY="the payload is not a JSON object"; return 1; }
  JWS_KID="$kid"
  return 0
}

ring_rank() { # ring_rank <ring> — canary 0, beta 1, stable 2
  case "$1" in
    canary) echo 0 ;;
    beta)   echo 1 ;;
    stable) echo 2 ;;
    *)      echo -1 ;;
  esac
}

# The build's commit: --module-commit, else HEAD of the module root when the module root is
# itself the top of a git checkout (a module under a customer's own repository is not).
resolve_build_commit() {
  BUILD_COMMIT=""
  if [[ -n "$MODULE_COMMIT" ]]; then BUILD_COMMIT="$MODULE_COMMIT"; return 0; fi
  command -v git >/dev/null 2>&1 || return 0
  local top c
  top=$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null) || top=""
  [[ -n "$top" ]] || return 0
  [[ "$(cd "$top" 2>/dev/null && pwd -P)" == "$ROOT" ]] || return 0
  c=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null) || c=""
  if [[ "$c" =~ ^[0-9a-f]{40}$ ]]; then BUILD_COMMIT="$c"; fi
  return 0
}

ring_section() {
  local have_lic=false have_rec=false t missing=""
  if [[ -n "$LICENSE_FILE" || -n "$LICENSE_TOKEN" ]]; then have_lic=true; fi
  if [[ -n "$RING_RECORD" ]]; then have_rec=true; fi

  head2 "Release ring"
  if ! $have_lic && ! $have_rec; then
    warn "release ring: not checked, no licence (--license-file or MASTERLY_LICENSE) and no --ring-record given"
    manual "Confirm this build's release ring against your licence. The licence's release_ring
          claim (stable when it has none) must not rank above the ring of the build you are
          about to apply (canary < beta < stable); a build with no signed ring record counts
          as canary. Give --license-file (or MASTERLY_LICENSE), --ring-record and --ring-keys
          and this script checks it offline."
    return 0
  fi

  for t in openssl jq od sed tr mktemp rm; do
    command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
  done
  if [[ -n "$missing" ]]; then
    fail "release ring: cannot check, missing on PATH:$missing. Install it and re-run; the ring check is never skipped"
    return 0
  fi
  RING_TMP=$(umask 077; mktemp -d) || { RING_TMP=""; fail "release ring: cannot create a temporary directory"; return 0; }

  local latest build_desc
  latest=$(jq -r 'if (.latest | type) == "string" then .latest else "" end' "$ROOT/MANIFEST.json" 2>/dev/null) || latest=""
  resolve_build_commit
  build_desc="build ${latest:-unknown} (commit ${BUILD_COMMIT:-unknown})"

  # The licence.
  local lic_ok=false lic_ring="" lic_kid="" lic_why="" claim
  if $have_lic; then
    if [[ -n "$LICENSE_READ_ERR" ]]; then
      lic_why="$LICENSE_READ_ERR"
    elif [[ -z "$LICENSE_TOKEN" ]]; then
      lic_why="the licence is empty"
    elif [[ -z "$RING_KEYS" || ! -r "$RING_KEYS" ]]; then
      lic_why="no readable --ring-keys file to verify it against"
    elif jws_verify "$LICENSE_TOKEN" "JWT" "license-signing-" no; then
      claim=$(printf '%s' "$JWS_PAYLOAD" | jq -r 'if has("release_ring") then (if (.release_ring | type) == "string" then "v:" + .release_ring else "bad" end) else "absent" end' 2>/dev/null) || claim="bad"
      case "$claim" in
        absent)                    lic_ring="stable"; lic_ok=true ;;
        v:canary|v:beta|v:stable)  lic_ring="${claim#v:}"; lic_ok=true ;;
        *)                         lic_why="release_ring is not exactly canary, beta or stable" ;;
      esac
      lic_kid="$JWS_KID"
    else
      lic_why="$JWS_WHY"
    fi
    if ! $lic_ok; then
      fail "release ring: the licence is unverifiable ($lic_why); it is not read as any ring"
      return 0
    fi
    printf '  licence: release_ring %s (kid %s)\n' "$lic_ring" "$lic_kid"
  fi

  # The record. Until it verifies and binds, the build counts as canary.
  local rec_ok=false rec_why="" rec_ring rec_withdrawn=false rec_commit rec_version rec_val tok schema
  rec_ring="canary"
  if ! $have_rec; then
    rec_why="no --ring-record was given"
  elif [[ ! -r "$RING_RECORD" ]]; then
    rec_why="the --ring-record file cannot be read"
  elif [[ -z "$RING_KEYS" || ! -r "$RING_KEYS" ]]; then
    rec_why="no readable --ring-keys file to verify it against"
  else
    tok=$(<"$RING_RECORD") || tok=""
    tok=${tok//[[:space:]]/}
    if ! jws_verify "$tok" "masterly-ring-record+jwt" "ring-signing-" yes; then
      rec_why="the record is refused: $JWS_WHY"
    else
      schema=$(printf '%s' "$JWS_PAYLOAD" | jq -r "$RING_SCHEMA_JQ" 2>/dev/null) || schema=""
      if [[ "$schema" != "ok" ]]; then
        rec_why="the record is refused, it breaks its schema: ${schema:-unreadable}"
      else
        rec_commit=$(printf '%s' "$JWS_PAYLOAD" | jq -r '.module_commit' 2>/dev/null) || rec_commit=""
        rec_version=$(printf '%s' "$JWS_PAYLOAD" | jq -r '.version' 2>/dev/null) || rec_version=""
        rec_val=$(printf '%s' "$JWS_PAYLOAD" | jq -r '.ring' 2>/dev/null) || rec_val=""
        if [[ "$(printf '%s' "$JWS_PAYLOAD" | jq -r '.withdrawn' 2>/dev/null)" == "true" ]]; then
          rec_withdrawn=true
        fi
        if [[ -z "$BUILD_COMMIT" ]]; then
          rec_why="the build is unbound: it has no commit, so pass --module-commit <40 hex> (this tree is not a git checkout)"
        elif [[ "$rec_commit" != "$BUILD_COMMIT" ]]; then
          rec_why="the record is for commit $rec_commit, not this build"
        elif [[ -z "$latest" ]]; then
          rec_why="MANIFEST.json latest cannot be read, so the record's version cannot be bound"
        elif [[ "$rec_version" != "$latest" ]]; then
          rec_why="the record is for version $rec_version, not MANIFEST.json latest $latest"
        else
          rec_ok=true
          rec_ring="$rec_val"
        fi
      fi
    fi
  fi

  # No licence to compare with: a verified, bound record is a WARN, anything else a FAIL.
  if ! $lic_ok; then
    manual "Confirm this build's release ring against your licence: this check had no licence
          to compare the record with. The licence's release_ring claim (stable when it has none)
          must not rank above the build's ring."
    if $rec_ok; then
      warn "release ring: $build_desc has a verified record at ring $rec_ring, but there is no licence to compare it with"
    else
      fail "release ring: $build_desc counts as canary because $rec_why"
    fi
    return 0
  fi

  local need have
  need=$(ring_rank "$lic_ring")
  have=$(ring_rank "$rec_ring")
  if (( have >= need )); then
    if $rec_ok && $rec_withdrawn; then
      warn "release ring: $build_desc is ring $rec_ring, permitted by the licensed ring $lic_ring, but its record is withdrawn: Masterly has pulled this build, so do not apply it without asking Masterly"
    elif $rec_ok; then
      pass "release ring: $build_desc is ring $rec_ring, permitted by the licensed ring $lic_ring"
    else
      pass "release ring: $build_desc counts as canary because $rec_why; permitted by the licensed ring $lic_ring"
    fi
  elif $rec_ok; then
    fail "release ring: $build_desc is ring $rec_ring, below the licensed ring $lic_ring. Do not apply this build to this install"
  else
    fail "release ring: $build_desc counts as canary because $rec_why; that is below the licensed ring $lic_ring. Do not apply this build to this install"
  fi
  return 0
}

# --- Summary. MANUAL prints last, on purpose. Exits 1 when anything FAILED.

summary() {
  printf '\n========================================\n'
  printf 'Automated checks: %s failed, %s warned.\n' "$FAILURES" "$WARNINGS"
  if [[ ${#MANUAL_NOTES[@]} -gt 0 ]]; then
    printf '\nCONFIRM THESE YOURSELF — this script cannot:\n'
    # Re-indent: the notes are written as indented multi-line strings in the source, so
    # normalise the continuation lines rather than reproducing the source's indentation.
    for note in "${MANUAL_NOTES[@]}"; do
      printf '\n'
      # Prefix continuation lines instead of re-indenting them. The earlier form normalised every
      # line to one column, which put "1." and "2." level with their own sub-lines and flattened
      # the one distinction that matters in the Container Apps note: region-scoped and requestable
      # now, versus environment-scoped and impossible until after apply 1.
      printf '%s\n' "$note" | sed -e '1s/^[[:space:]]*/  * /' -e '2,$s/^/    /'
    done
  fi
  printf '\n'
  if [[ "$FAILURES" -ne 0 ]]; then
    echo "Preflight FAILED. Fix the items above before terraform init."
    exit 1
  fi
  echo "Automated preflight passed. The manual items above are still yours."
  exit 0
}

# --ring-only: nothing from section 0 to section 5 runs, so no az and no network.
if $RING_ONLY; then
  ring_section
  summary
fi

# --- 0. Tooling and access. Hard exit: every later check is meaningless without it.

head2 "Tooling and access"
command -v az >/dev/null 2>&1 || {
  echo "  FAIL    the Azure CLI (az) is not on PATH." >&2; exit 1
}

account_state="UNKNOWN"
account_state=$(az account show --subscription "$SUBSCRIPTION" --query state -o tsv 2>/dev/null) \
  || account_state="UNKNOWN"
if [[ "$account_state" != "Enabled" ]]; then
  echo "  FAIL    cannot read subscription $SUBSCRIPTION (state: $account_state)." >&2
  echo "          Run 'az login' and confirm the subscription id and your tenant." >&2
  exit 1
fi
pass "subscription $SUBSCRIPTION is readable and Enabled"

# --- 1. Resource providers. Derived from the resources this module declares.

head2 "Resource providers"
PROVIDERS=(
  # Checked unconditionally rather than only when you plan to use the bus: the namespace costs
  # nothing while unused, and registering it now means flipping enable_service_bus later never
  # hits a fresh-subscription 409 on a provider nobody thought to register.
  Microsoft.ServiceBus
  Microsoft.Storage             # the Terraform state storage account — needed FIRST
  Microsoft.App                 # ACA environment + ca-api / ca-frontend / ca-workers
  Microsoft.Network             # vnet, subnets, private endpoints, private DNS zones
  Microsoft.ManagedIdentity     # id-<prefix>-apps
  Microsoft.OperationalInsights # the Log Analytics workspace
)
if [[ "$MODE" == "production" ]]; then
  PROVIDERS+=(Microsoft.Insights Microsoft.KeyVault Microsoft.Cache)
fi
$WANT_BYO_DB      || PROVIDERS+=(Microsoft.DBforPostgreSQL)
$WANT_ACS_EMAIL   && PROVIDERS+=(Microsoft.Communication)

for ns in "${PROVIDERS[@]}"; do
  state="ERROR"
  state=$(az provider show --namespace "$ns" --subscription "$SUBSCRIPTION" \
            --query registrationState -o tsv 2>/dev/null) || state="ERROR"
  [[ -n "$state" ]] || state="ERROR"

  if [[ "$state" == "Registered" ]]; then
    pass "$ns"
  elif $DO_REGISTER && [[ "$state" != "ERROR" ]]; then
    printf '  ...     registering %s\n' "$ns"
    if az provider register --namespace "$ns" --subscription "$SUBSCRIPTION" --wait >/dev/null 2>&1; then
      state="ERROR"
      state=$(az provider show --namespace "$ns" --subscription "$SUBSCRIPTION" \
                --query registrationState -o tsv 2>/dev/null) || state="ERROR"
      if [[ "$state" == "Registered" ]]; then
        pass "$ns (registered)"
      else
        fail "$ns is $state after register"
      fi
    else
      fail "$ns — register failed. '*/register/action' is in Contributor and Owner at SUBSCRIPTION scope."
    fi
  else
    fail "$ns is $state — register it before the first apply"
  fi
done
$DO_REGISTER || echo "  (re-run with --register to register the failures above)"

# --- 2. The deploying identity. We report; we never grant.

head2 "Deploying identity"
if [[ -z "$PRINCIPAL" ]]; then
  warn "no --principal given; skipping the role check"
  manual "Confirm the identity running 'terraform apply' holds Contributor AND (User Access
          Administrator, Role Based Access Control Administrator, or Owner) at SUBSCRIPTION
          scope. Contributor alone cannot write role assignments and the apply fails
          mid-run, not at plan. With enable_key_vault (always on in production) it also
          needs Microsoft.Authorization/roleDefinitions/write, to define the apps' role on
          the vault (and with email_acs_enabled one to send email): Owner and User
          Access Administrator carry it, Role Based Access Control Administrator does not."
else
  roles="ERROR"
  UNEXPANDED=false
  # --include-groups expands Entra group membership and needs directory read, which a CI
  # service principal usually lacks. Falling back keeps a missing directory permission from
  # reading as "you have no roles" on the check that matters most — but ONLY if we remember
  # that we fell back. Without the flag below, a fallback that succeeds with an EMPTY list
  # leaves roles="" (not "ERROR"), so both checks below emit FAIL and the script exits 1 —
  # precisely the "you have no roles" misreport the fallback exists to prevent, and the
  # common case for a Contributor grant that arrives through an Entra group.
  roles=$(az role assignment list --assignee "$PRINCIPAL" \
            --scope "/subscriptions/$SUBSCRIPTION" --include-inherited --include-groups \
            --query "[].roleDefinitionName" -o tsv 2>/dev/null) \
    || { UNEXPANDED=true
         roles=$(az role assignment list --assignee "$PRINCIPAL" \
                   --scope "/subscriptions/$SUBSCRIPTION" --include-inherited \
                   --query "[].roleDefinitionName" -o tsv 2>/dev/null); } \
    || roles="ERROR"

  if [[ "$roles" == "ERROR" ]]; then
    fail "could not read role assignments for $PRINCIPAL (you may lack read on Microsoft.Authorization)"
  else
    printf '  roles: %s\n' "$(echo "$roles" | tr '\n' ' ')"
    # A role granted through a group is invisible to the unexpanded query, so an empty result
    # there means "unknown", not "none". Report it as a WARN the operator must resolve rather
    # than a FAIL that stops them.
    if $UNEXPANDED && [[ -z "$roles" ]]; then
      warn "could not expand group membership (no directory read) and the direct query returned
            nothing. That is 'unknown', not 'none' — a Contributor grant arriving through an
            Entra group looks identical. Confirm in the portal: Subscription > Access control
            (IAM) > Check access."
    else
      if echo "$roles" | grep -qxE 'Contributor|Owner'; then
        pass "can create resources"
      else
        fail "no Contributor or Owner at subscription scope"
      fi
      if echo "$roles" | grep -qxE 'Owner|User Access Administrator|Role Based Access Control Administrator'; then
        pass "can create role assignments"
      else
        fail "cannot create role assignments, and the module creates them — grant Role Based Access Control Administrator, User Access Administrator or Owner at subscription scope"
      fi
      # With enable_key_vault the module also DEFINES a role (the apps' read, write and delete
      # on vault secrets), which needs Microsoft.Authorization/roleDefinitions/write. Role Based
      # Access Control Administrator can assign roles but not define them, so it passes the
      # check above and would fail here at apply. This reads role names, so a custom role that
      # does carry the action reads as missing: the message names the action so you can tell.
      # Production forces the vault, so it is a FAIL there; demo may run without one.
      if echo "$roles" | grep -qxE 'Owner|User Access Administrator'; then
        pass "can create role definitions (Microsoft.Authorization/roleDefinitions/write)"
      elif [[ "$MODE" == "production" ]]; then
        fail "cannot create role definitions: production forces enable_key_vault, and the module then defines a role for the apps on the vault, which needs Microsoft.Authorization/roleDefinitions/write. Role Based Access Control Administrator lacks it — grant User Access Administrator or Owner at subscription scope (or confirm a custom role of yours carries the action)"
      else
        warn "no Microsoft.Authorization/roleDefinitions/write seen: fine while enable_key_vault = false and email_acs_enabled = false, but with enable_key_vault = true the module defines a role for the apps on the vault (and with email_acs_enabled = true one to send email), and the apply fails. Role Based Access Control Administrator lacks it — grant User Access Administrator or Owner before turning the vault on"
      fi
    fi
  fi
fi

# --- 3. PostgreSQL. SKU availability is answerable; quota and HA are not.

head2 "PostgreSQL"
if $WANT_BYO_DB; then
  pass "BYO-DB — the module provisions no database, so none of this applies"
else
  skus="ERROR"
  # -o json, not tsv: the SKU names are nested under supportedServerVersions[].supportedSkus[]
  # and tsv flattens scalars only, so a tsv grep can miss a SKU the region really offers.
  skus=$(az postgres flexible-server list-skus --location "$LOCATION" \
           --subscription "$SUBSCRIPTION" -o json 2>/dev/null) || skus="ERROR"
  if [[ "$skus" == "ERROR" ]]; then
    fail "could not list PostgreSQL SKUs in $LOCATION — is Microsoft.DBforPostgreSQL registered?"
  else
    pass "PostgreSQL Flexible Server is offered in $LOCATION (region capability, NOT your subscription's entitlement to provision here)"
    if [[ "$MODE" == "production" ]]; then
      if echo "$skus" | grep -q 'Standard_D2ds_v5'; then
        pass "Standard_D2ds_v5 (GP_Standard_D2ds_v5) is offered here"
      else
        warn "Standard_D2ds_v5 not listed in $LOCATION — pick another GP_*/MO_* SKU"
      fi
    fi
  fi

  # FILE THE TICKET; do not go looking for the number first. Microsoft.Quota — which backs
  # 'az quota' and the portal Quotas blade — does not cover Microsoft.DBforPostgreSQL, and
  # Microsoft documents how to REQUEST this quota but never how to READ it. The ticket is
  # the read path, and on a fresh subscription a limit of 0 is common.
  manual "PostgreSQL vCore quota in $LOCATION — FILE THIS ON DAY ZERO. It is the only
          lead-time item here: Microsoft processes these in 24 to 48 hours, and everything
          else in the install sequence is minutes-to-hours work.
            Portal > Help + support > New support request
            Issue type   Service and subscription limits (quotas)
            Quota type   Azure Database for PostgreSQL flexible server
            Details      Location $LOCATION / Series Ddsv5 / New Quota 2 (4 with HA)
          FOUR if you set postgres_zone_redundant_ha = true, two without it:
          GP_Standard_D2ds_v5 is a 2-vCore SKU, and the optional zone-redundant standby
          is real compute that Azure provisions and maintains beside it.
          It is FREE — quota adjustment is subscription management, supported on every plan
          including one with no paid support, so nothing blocks filing it immediately.
          Do not hunt for your current limit first: Azure publishes no read path for this
          provider, so the ticket IS the read path."
  manual "Zone-redundant HA availability in $LOCATION, if you set
          postgres_zone_redundant_ha = true (optional, off by default): Azure offers it only
          in availability-zone regions. There is nothing to pre-file: check the regions
          table below, and if the region is marked as temporarily blocked for new
          zone-redundant deployments the documented remedy is a DIFFERENT REGION, not a
          form. Sweden Central is listed as available with no block marker, but that table
          is edited without notice — re-read it the morning you commit to a region.
          https://learn.microsoft.com/azure/postgresql/overview#azure-regions"
fi

# --- 4. Container Apps. Environment-scoped quota does not exist until the environment does.

head2 "Container Apps"
manual "Availability zones in $LOCATION, if you set environment_zone_redundant = true
        (optional, off by default): Azure makes a Container Apps environment zone-redundant
        only in a region with availability zones, and fixes it when it creates the
        environment, so check before the first apply. Sweden Central has them.
        https://learn.microsoft.com/azure/reliability/availability-zones-region-support"
if [[ "$MODE" == "production" ]]; then
  echo "  peak request: 3.0 vCPU / 6 GiB at api_max_replicas=2 (3.5 / 7 at 3)"
else
  echo "  peak request: 2.0 vCPU / 4 GiB"
fi
# TWO quotas, with different scopes, different mechanisms and different lead times. They were
# previously one note, which made the second look filable on day zero when it is not.
manual "Container Apps quota — TWO separate quotas, only one of which you can settle now.
          1. 'Managed Environment Count' — REGION-scoped, INTEGRATED request, minutes.
             Portal Quotas blade, provider 'Azure Container Apps', region $LOCATION.
             Confirm the limit is at least 1. Do this on day zero; it is approved in minutes.
          2. 'Managed Environment Consumption Cores' — ENVIRONMENT-scoped, MANUAL request.
             It CANNOT be requested before your first apply, because it is scoped to the
             managed environment that apply creates. Read it immediately afterwards:
               az containerapp env list-usages -g rg-${NAME_PREFIX}-aca -n aca-${NAME_PREFIX} -o table
             A manual request always opens a support ticket; Microsoft's own wording is that
             approval is often automated but some requests take up to a few days. Ask for
             DOUBLE the peak above, because Container Apps starts a new revision's replicas
             before retiring the old ones and a deploy transiently needs close to twice.
        Your first apply should succeed even against a tight ceiling: the quota counts ACTIVE
        replicas, and the install starts at its minimums, not at the configured maximum. The
        ceiling bites later — at scale-out or on a deploy — where 'Maximum Allowed Cores
        exceeded for the Managed Environment' reads as a regression rather than as quota."

# --- 5. Redis. Not an entitlement question any more (ADR 0071) — a regional capacity one.
#
# Before ADR 0071 this check existed to warn that production required an Azure Cache for Redis
# instance a new customer could no longer create. redis_offering = "managed" removes that
# blocker: Azure Managed Redis is creatable by any tenant. What CAN still stop an apply is that
# the chosen Azure Managed Redis SKU has no capacity in the target region, so that is what we
# look at now. The resource provider is unchanged (Microsoft.Cache), so check 1 already covers
# the registration.

if [[ "$MODE" == "production" ]]; then
  head2 "Redis (Azure Managed Redis)"
  amr_skus="ERROR"
  # Azure Managed Redis is Microsoft.Cache/redisEnterprise. Ask the provider what it will
  # actually accept in THIS region rather than trusting a published availability table.
  amr_skus=$(az provider show --namespace Microsoft.Cache --subscription "$SUBSCRIPTION" \
    --query "resourceTypes[?resourceType=='redisEnterprise'].locations[]" -o tsv 2>/dev/null) \
    || amr_skus="ERROR"
  if [[ "$amr_skus" == "ERROR" ]]; then
    warn "could not read Microsoft.Cache/redisEnterprise locations"
  elif [[ -z "$amr_skus" ]]; then
    warn "Microsoft.Cache reports no locations for redisEnterprise (is the provider registered?)"
  else
    # az reports display names ("Sweden Central"); LOCATION is the short form. Compare
    # case-insensitively with spaces stripped.
    want=$(printf '%s' "$LOCATION" | tr '[:upper:]' '[:lower:]' | tr -d ' ')
    have=$(printf '%s' "$amr_skus" | tr '[:upper:]' '[:lower:]' | tr -d ' ')
    if printf '%s\n' "$have" | grep -qx "$want"; then
      pass "Azure Managed Redis (redisEnterprise) is offered in $LOCATION (region capability, not entitlement)"
    else
      warn "could not confirm redisEnterprise in $LOCATION from the provider's location list"
    fi
  fi
  manual "Azure Managed Redis capacity. mode=production requires enable_redis, and
          redis_offering = \"managed\" is the choice that works for every tenant: Microsoft
          blocked creation of Basic/Standard/Premium Azure Cache for Redis for NEW customers
          on 1 April 2026 (tenant-wide qualification, no self-service exception) and retires
          them on 30 September 2028. What the module cannot check for you is whether the
          chosen SKU has live capacity in your region — Azure returns an allocation failure
          per region and SKU independently of published availability. If your first apply
          fails on capacity, try a different Balanced size or a neighbouring region.
          Set redis_offering = \"cache\" ONLY if you already run an Azure Cache for Redis
          instance you intend to keep.
          https://learn.microsoft.com/azure/redis/overview"
fi

# --- 6. The sign-in app registration. Read-only: one 'az ad app show', a Graph read.
#
# Checks the settings of the Entra registration checklist (docs/identity.md) that the
# registration itself holds. A setting that is missing is a FAIL that prints its fix, because the
# install comes up and then refuses every sign-in. A registration this identity cannot read is a
# WARN: reading it needs Microsoft Graph read on the application (an owner of it, or a directory
# role such as Directory Readers or Application Administrator), which the identity that applies
# often does not have, and that says nothing about the registration.

entra_section() {
  head2 "Sign-in app registration (Microsoft Entra ID)"
  if [[ -z "$OIDC_CLIENT_ID" ]]; then
    manual "Check the sign-in app registration against the Entra registration checklist in
          docs/identity.md, or re-run with --oidc-client-id <application id> (and
          --frontend-host <host> once it is known) to have this script read it."
    return 0
  fi
  if ! command -v jq >/dev/null 2>&1; then
    warn "app registration $OIDC_CLIENT_ID: not checked, jq is not on PATH. Install jq and re-run, or check it against docs/identity.md by hand"
    return 0
  fi

  local app=""
  app=$(az ad app show --id "$OIDC_CLIENT_ID" -o json 2>/dev/null) || app=""
  if [[ -z "$app" ]] || ! jq -e 'type == "object" and has("appId")' >/dev/null 2>&1 <<<"$app"; then
    warn "cannot read app registration $OIDC_CLIENT_ID with 'az ad app show' (it needs Microsoft Graph read on the application: an owner of it, or a role such as Directory Readers). Not checked; ask whoever administers it to confirm the Entra registration checklist in docs/identity.md"
    return 0
  fi

  local fix_portal="Microsoft Entra admin center > App registrations > $OIDC_CLIENT_ID"

  if $BUILTIN_AUTH; then
    if jq -e '.web.implicitGrantSettings.enableIdTokenIssuance == true' >/dev/null 2>&1 <<<"$app"; then
      pass "ID token issuance is on"
    else
      fail "ID token issuance is off: the platform gate (builtin_auth) asks Entra for an ID token, and sign-in fails with AADSTS700054. Fix: $fix_portal > Authentication > tick 'ID tokens (used for implicit and hybrid flows)', or: az ad app update --id $OIDC_CLIENT_ID --enable-id-token-issuance true"
    fi
  fi

  local claim
  for claim in auth_time email; do
    if jq -e --arg c "$claim" '[.optionalClaims.idToken[]?.name] | index($c) != null' >/dev/null 2>&1 <<<"$app"; then
      pass "the ID token carries the optional claim $claim"
    elif [[ "$claim" == "auth_time" ]]; then
      fail "the ID token has no optional claim auth_time: every sign-in is refused with 401 SESSION_EXPIRED_POLICY. Fix: $fix_portal > Token configuration > Add optional claim > ID > auth_time"
    else
      fail "the ID token has no optional claim email: the api signs users in by preferred_username, and the first Owner (initial_owner_email) may never be matched. Fix: $fix_portal > Token configuration > Add optional claim > ID > email, and accept the Microsoft Graph email permission it offers"
    fi
  done

  if jq -e '.api.requestedAccessTokenVersion == 2' >/dev/null 2>&1 <<<"$app"; then
    pass "access tokens are v2.0 (requestedAccessTokenVersion = 2)"
  else
    fail "requestedAccessTokenVersion is not 2: Entra issues v1 access tokens, whose issuer the install does not trust, and with builtin_auth_api every call to ca-api is refused with 401. Fix: $fix_portal > Manifest > set requestedAccessTokenVersion to 2, or: az ad app update --id $OIDC_CLIENT_ID --set api.requestedAccessTokenVersion=2"
  fi

  if [[ -z "$FRONTEND_HOST" ]]; then
    manual "Redirect URIs of app registration $OIDC_CLIENT_ID: not checked, no --frontend-host
          was given. Once the frontend host is known (frontend_custom_domain's hostname, or
          the host of the frontend_url output), re-run with --frontend-host <host>, or confirm
          both Web redirect URIs in docs/identity.md by hand."
    return 0
  fi
  local uri uris=("https://$FRONTEND_HOST/api/auth/callback")
  $BUILTIN_AUTH && uris+=("https://$FRONTEND_HOST/.auth/login/aad/callback")
  for uri in "${uris[@]}"; do
    if jq -e --arg u "$uri" '(.web.redirectUris // []) | index($u) != null' >/dev/null 2>&1 <<<"$app"; then
      pass "Web redirect URI $uri is registered"
    else
      fail "Web redirect URI $uri is not registered: Entra answers the sign-in with AADSTS50011. Fix: $fix_portal > Authentication > Web > Add URI > $uri"
    fi
  done
}

# --- 7. Release ring (the function above), then the summary.

entra_section
ring_section
summary
