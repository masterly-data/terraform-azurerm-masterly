#!/usr/bin/env bash
# Does the Release ring section of scripts/preflight.sh refuse a build below the licensed ring,
# and never PASS on anything it could not verify?
#
# ADR 0107 section 4: a build with no verifiable ring record counts as Canary, and it is
# permitted when rank(record.ring) >= rank(licence release_ring), canary 0, beta 1, stable 2.
# This suite builds its own P-256 keys, a JWKS, a licence and ring records with openssl and jq,
# then runs the real script with --ring-only and asserts:
#
#   1. a stable licence refuses a beta record, naming latest, commit, beta and stable (exit 1);
#   2. the permitted pairs PASS, and a licence with no release_ring acts as stable;
#   3. a malformed or unverifiable licence is never read as a ring (wrong case, bad signature,
#      wrong kid, wrong typ);
#   4. a tampered or wrongly signed record counts as canary and FAILs (payload byte, unknown
#      key, alg none, alg HS256, typ JWT, a licence kid, crit);
#   5. a record for another build is refused, and a build with no commit source names
#      --module-commit;
#   6. a record that breaks the schema or a rule within one record is refused;
#   7. unknown payload members and header parameters are ignored;
#   8. a withdrawn record WARNs; no licence WARNs with a MANUAL note;
#   9. a licence with no record means canary;
#  10. a missing openssl or jq FAILs and is never skipped;
#  11. the licence never reaches output or the argv of a child process;
#  12. --ring-only needs no Azure arguments and calls neither az nor curl;
#  13. a kid that no key matches is named only when it is plain (1 to 64 of A-Z a-z 0-9 . _ -),
#      so a forged token cannot put a newline or a control character into the output.
#
# `--selftest` breaks copies of the script in the ways a regression would, and insists this
# suite fails on each; run it before the suite.
#
# Needs bash, openssl and jq, and nothing else — no cloud, no credential, no network, and no
# key material in the repository: every key is made fresh for the run.
# Run: bash tests/preflight_ring_test.sh

set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$HERE/../scripts/preflight.sh"
BASH_BIN=$(command -v bash)

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
BIN="$W/bin"
MOD="$W/mod"
mkdir -p "$BIN" "$MOD/scripts"
MOD=$(cd "$MOD" && pwd -P)

LATEST="9.9.9"
COMMIT=$(printf '%040d' 0 | tr 0 a)
OTHER_COMMIT=$(printf '%040d' 0 | tr 0 b)
DIGEST="sha256:$(printf '%064d' 0)"
HDR_LIC='{"alg":"ES256","typ":"JWT","kid":"license-signing-v1"}'
HDR_REC='{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"ring-signing-v1"}'

failures=0
rc=0
out=""
LIC_ENV=""
MC="$COMMIT"
RUN_PATH=""
ok()  { printf '  ok      %s\n' "$*"; }
bad() { printf '  FAIL    %s\n' "$*"; failures=$((failures + 1)); }

# --- Keys, tokens ---------------------------------------------------------------------------
b64u()    { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
bin_hex() { od -An -v -tx1 | tr -d ' \n'; }
hex_bin() { local esc; esc=$(printf '%s' "$1" | sed 's/../\\x&/g'); printf '%b' "$esc"; }

mkkey() { openssl ecparam -name prime256v1 -genkey -noout -out "$W/$1.key" 2>/dev/null; }

jwk() { # jwk <key name> <kid> — the public JWK; x and y sit after the 26-byte SPKI header and 04
  local hex x y
  hex=$(openssl ec -in "$W/$1.key" -pubout -outform DER 2>/dev/null | bin_hex)
  x=$(hex_bin "${hex:54:64}" | b64u)
  y=$(hex_bin "${hex:118:64}" | b64u)
  jq -cn --arg kid "$2" --arg x "$x" --arg y "$y" \
    '{kty: "EC", crv: "P-256", x: $x, y: $y, kid: $kid, use: "sig", alg: "ES256"}'
}

sign() { # sign <key name> <signing input> — base64url of the raw r||s
  local der rl sp sl r s
  der=$(printf '%s' "$2" | openssl dgst -sha256 -sign "$W/$1.key" | bin_hex)
  rl=$(( 0x${der:6:2} ))
  r=${der:8:$((rl * 2))}
  sp=$(( 8 + rl * 2 ))
  sl=$(( 0x${der:$((sp + 2)):2} ))
  s=${der:$((sp + 4)):$((sl * 2))}
  while [[ ${#r} -gt 64 ]]; do r=${r:2}; done
  while [[ ${#s} -gt 64 ]]; do s=${s:2}; done
  r=$(printf '%64s' "$r" | tr ' ' 0)
  s=$(printf '%64s' "$s" | tr ' ' 0)
  hex_bin "$r$s" | b64u
}

mktok() { # mktok <key name> <header json> <payload json>
  local h p
  h=$(printf '%s' "$2" | b64u)
  p=$(printf '%s' "$3" | b64u)
  printf '%s.%s.%s' "$h" "$p" "$(sign "$1" "$h.$p")"
}

swap_payload() { # swap_payload <token> <new payload json> — the old signature stays
  local rest="${1#*.}"
  printf '%s.%s.%s' "${1%%.*}" "$(printf '%s' "$2" | b64u)" "${rest#*.}"
}

swap_sig() { # swap_sig <token> <token to take the signature from>
  printf '%s.%s' "${1%.*}" "${2##*.}"
}

licpay() { # licpay <release_ring value | none>
  if [[ "$1" == "none" ]]; then
    printf '%s' '{"sub":"install-1"}'
  else
    jq -cn --arg r "$1" '{sub: "install-1", release_ring: $r}'
  fi
}

rec() { # rec <ring> [jq filter] — a valid payload for this build, then the filter applied
  local hist
  case "$1" in
    canary) hist='[{"ring":"canary","at":"2026-10-01T10:00:00Z","run":"r1"}]' ;;
    beta)   hist='[{"ring":"canary","at":"2026-10-01T10:00:00Z","run":"r1"},{"ring":"beta","at":"2026-10-02T10:00:00Z","run":"r2"}]' ;;
    *)      hist='[{"ring":"canary","at":"2026-10-01T10:00:00Z","run":"r1"},{"ring":"beta","at":"2026-10-02T10:00:00Z","run":"r2"},{"ring":"stable","at":"2026-10-03T10:00:00Z","run":"r3"}]' ;;
  esac
  jq -cn --arg c "$COMMIT" --arg v "$LATEST" --arg d "$DIGEST" --arg ring "$1" --argjson h "$hist" \
    '{module_commit: $c, version: $v, api_digest: $d, frontend_digest: $d, ring: $ring,
      withdrawn: false, sequence: 1, history: $h, iat: 1790000000}' | jq -c "${2:-.}"
}

# --- The fixture module, the stubs, the runner ------------------------------------------------
# The `$*` below is written into the stub, to be expanded when the stub runs.
# shellcheck disable=SC2016
mkstub() { # mkstub <name> <body> — a stub that records its argv
  {
    printf '#!/usr/bin/env bash\n'
    printf 'echo "%s $*" >> %q/argv.log\n' "$1" "$W"
    printf '%s\n' "$2"
  } > "$BIN/$1"
  chmod +x "$BIN/$1"
}

setup() {
  mkkey lic; mkkey ring; mkkey other
  jq -cn --argjson a "$(jwk lic license-signing-v1)" --argjson b "$(jwk ring ring-signing-v1)" \
    '{keys: [$a, $b]}' > "$W/keys.json"
  # az and curl must never run: --ring-only makes no network call. git answers only when
  # git.ok exists, so a build has a commit source only when the test says so.
  mkstub az   ": > '$W/forbidden'; exit 1"
  mkstub curl ": > '$W/forbidden'; exit 1"
  mkstub git  "[[ -f '$W/git.ok' ]] || exit 1
case \"\$*\" in
  *--show-toplevel*) echo '$MOD' ;;
  *'rev-parse HEAD'*) echo '$COMMIT' ;;
  *) exit 1 ;;
esac"
}

go() { # go <script> <args...> — sets rc and out
  local script="$1"
  shift
  cp "$script" "$MOD/scripts/preflight.sh"
  printf '{"latest":"%s"}\n' "$LATEST" > "$MOD/MANIFEST.json"
  rm -f "$W/forbidden"
  : > "$W/argv.log"
  rc=0
  out=$(env MASTERLY_LICENSE="$LIC_ENV" PATH="${RUN_PATH:-$BIN:$PATH}" \
          "$BASH_BIN" "$MOD/scripts/preflight.sh" "$@" 2>&1) || rc=$?
}

has_line() { grep -qE -- "$1" <<<"$out"; }

show() { printf '%s\n' "$out" | grep -E '^  (FAIL|WARN|PASS)' | sed 's/^/            /' || true; }

ring_case() { # ring_case <script> <label> <PASS|WARN|FAIL> <ERE> <licence token> <record token> [args]
  local script="$1" label="$2" kind="$3" re="$4" lic="$5" recd="$6" k want=0
  shift 6
  local args=(--ring-only --ring-keys "$W/keys.json")
  if [[ -n "$lic" ]]; then
    printf '%s\n' "$lic" > "$W/lic.jwt"
    args+=(--license-file "$W/lic.jwt")
  fi
  if [[ -n "$recd" ]]; then
    printf '%s\n' "$recd" > "$W/rec.jwt"
    args+=(--ring-record "$W/rec.jwt")
  fi
  if [[ -n "$MC" ]]; then args+=(--module-commit "$MC"); fi
  go "$script" "${args[@]}" "$@"
  if [[ "$kind" == "FAIL" ]]; then want=1; fi
  if [[ $rc -ne $want ]]; then
    bad "$label: exit $rc, want $want"; show; return 0
  fi
  if ! has_line "^  $kind    release ring: .*$re"; then
    bad "$label: no $kind line matching: $re"; show; return 0
  fi
  for k in PASS WARN FAIL; do
    if [[ "$k" != "$kind" ]] && has_line "^  $k    release ring"; then
      bad "$label: unexpected $k line"; show; return 0
    fi
  done
  if [[ -e "$W/forbidden" ]]; then
    bad "$label: az or curl was invoked"; return 0
  fi
  ok "$label"
}

manual_note() { # manual_note <label> — the note after CONFIRM THESE YOURSELF names the ring check
  local tail="${out#*CONFIRM THESE YOURSELF}"
  if [[ "$tail" != "$out" && "$tail" == *"release ring against your licence"* ]]; then
    ok "$1: MANUAL note tells the operator to confirm the ring against their licence"
  else
    bad "$1: no MANUAL note about confirming the ring"
  fi
}

no_leak() { # no_leak <label> <licence token> — it is nowhere in the last run's output or argv
  local tok="$2" rest seg n
  rest="${tok#*.}"
  seg="${rest%%.*}"
  for n in "$tok" "$seg"; do
    if [[ "$out" == *"$n"* ]]; then bad "$1: the licence reached stdout or stderr"; return 0; fi
    if grep -qF -- "$n" "$W/argv.log"; then bad "$1: the licence reached a child process argv"; return 0; fi
  done
  ok "$1"
}

no_ctl() { # no_ctl <label> — the last run's output holds no control character but the newline
  local hex
  hex=$(printf '%s' "$out" | tr -d '\n' | bin_hex)
  if grep -qE '^(..)*(0[0-9a-f]|1[0-9a-f]|7f)' <<<"$hex"; then
    bad "$1: a control character reached the output"
  else
    ok "$1"
  fi
}

check_suite() { # check_suite <script> — every case; non-zero if any assertion failed
  local script="$1" t rb long_kid_hdr
  local L_STABLE L_BETA L_CANARY L_NONE R_STABLE R_BETA
  failures=0
  L_STABLE=$(mktok lic "$HDR_LIC" "$(licpay stable)")
  L_BETA=$(mktok lic "$HDR_LIC" "$(licpay beta)")
  L_CANARY=$(mktok lic "$HDR_LIC" "$(licpay canary)")
  L_NONE=$(mktok lic "$HDR_LIC" "$(licpay none)")
  R_STABLE=$(mktok ring "$HDR_REC" "$(rec stable)")
  R_BETA=$(mktok ring "$HDR_REC" "$(rec beta)")
  MC="$COMMIT"; LIC_ENV=""; RUN_PATH=""; rm -f "$W/git.ok"

  echo "-- a build below the licensed ring"
  ring_case "$script" "stable licence, beta record: refused, naming latest, commit, beta, stable" FAIL \
    "$LATEST.*$COMMIT.*beta.*stable" "$L_STABLE" "$R_BETA"

  echo "-- permitted pairs"
  ring_case "$script" "canary licence, beta record" PASS "permitted" "$L_CANARY" "$R_BETA"
  ring_case "$script" "canary licence, stable record" PASS "permitted" "$L_CANARY" "$R_STABLE"
  ring_case "$script" "beta licence, stable record" PASS "permitted" "$L_BETA" "$R_STABLE"
  ring_case "$script" "beta licence, beta record" PASS "permitted" "$L_BETA" "$R_BETA"
  ring_case "$script" "no release_ring claim acts as stable: beta record refused" FAIL "beta.*stable" "$L_NONE" "$R_BETA"
  ring_case "$script" "no release_ring claim acts as stable: stable record" PASS "permitted" "$L_NONE" "$R_STABLE"

  echo "-- a malformed or unverifiable licence is never a ring"
  ring_case "$script" "release_ring 'Beta' (wrong case)" FAIL "licence is unverifiable" \
    "$(mktok lic "$HDR_LIC" "$(licpay Beta)")" "$R_STABLE"
  ring_case "$script" "release_ring null" FAIL "licence is unverifiable" \
    "$(mktok lic "$HDR_LIC" '{"release_ring":null}')" "$R_STABLE"
  ring_case "$script" "a licence signature that fails" FAIL "licence is unverifiable" \
    "$(swap_sig "$L_CANARY" "$L_STABLE")" "$R_BETA"
  ring_case "$script" "a licence whose kid is not license-signing-" FAIL "licence is unverifiable" \
    "$(mktok ring '{"alg":"ES256","typ":"JWT","kid":"ring-signing-v1"}' "$(licpay canary)")" "$R_BETA"
  ring_case "$script" "a licence whose typ is not JWT" FAIL "licence is unverifiable" \
    "$(mktok lic '{"alg":"ES256","typ":"at+jwt","kid":"license-signing-v1"}' "$(licpay canary)")" "$R_BETA"

  echo "-- a tampered or wrongly signed record counts as canary"
  ring_case "$script" "one payload byte changed" FAIL "counts as canary" \
    "$L_STABLE" "$(swap_payload "$R_STABLE" "$(rec stable '.sequence = 2')")"
  ring_case "$script" "signed by a key not in the keys file" FAIL "counts as canary" \
    "$L_STABLE" "$(mktok other '{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"ring-signing-v9"}' "$(rec stable)")"
  ring_case "$script" "alg none" FAIL "counts as canary" \
    "$L_STABLE" "$(mktok ring '{"alg":"none","typ":"masterly-ring-record+jwt","kid":"ring-signing-v1"}' "$(rec stable)")"
  ring_case "$script" "alg none, no signature at all" FAIL "counts as canary" \
    "$L_STABLE" "$(printf '%s' '{"alg":"none","typ":"masterly-ring-record+jwt","kid":"ring-signing-v1"}' | b64u).$(rec stable | b64u)."
  ring_case "$script" "alg HS256" FAIL "counts as canary" \
    "$L_STABLE" "$(mktok ring '{"alg":"HS256","typ":"masterly-ring-record+jwt","kid":"ring-signing-v1"}' "$(rec stable)")"
  ring_case "$script" "typ JWT" FAIL "counts as canary" \
    "$L_STABLE" "$(mktok ring '{"alg":"ES256","typ":"JWT","kid":"ring-signing-v1"}' "$(rec stable)")"
  ring_case "$script" "a license-signing- kid" FAIL "counts as canary" \
    "$L_STABLE" "$(mktok lic '{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"license-signing-v1"}' "$(rec stable)")"
  ring_case "$script" "a crit header" FAIL "counts as canary" \
    "$L_STABLE" "$(mktok ring '{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"ring-signing-v1","crit":["exp"],"exp":1}' "$(rec stable)")"

  echo "-- a kid no key matches is named only when it is plain"
  # The injected text is harmless if a failing case shows it: a forged line, and an SGR reset.
  ring_case "$script" "a plain unknown record kid is named" FAIL "no key with kid ring-signing-v9 in the keys file" \
    "$L_STABLE" "$(mktok other '{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"ring-signing-v9"}' "$(rec stable)")"
  ring_case "$script" "a record kid holding a newline and a forged PASS line is not shown" FAIL \
    "no key with kid [(]not shown[)] in the keys file" "$L_STABLE" \
    "$(mktok ring '{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"ring-signing-x\n  PASS    release ring: forged"}' "$(rec stable)")"
  no_ctl "the newline in that kid is not in the output"
  ring_case "$script" "a record kid holding an escape sequence is not shown" FAIL \
    "no key with kid [(]not shown[)] in the keys file" "$L_STABLE" \
    "$(mktok ring '{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"ring-signing-x\u001b[0m"}' "$(rec stable)")"
  no_ctl "the escape sequence in that kid is not in the output"
  ring_case "$script" "a licence kid holding an escape sequence is not shown" FAIL \
    "licence is unverifiable [(]no key with kid [(]not shown[)] in the keys file" \
    "$(mktok lic '{"alg":"ES256","typ":"JWT","kid":"license-signing-x\u001b[0m"}' "$(licpay stable)")" "$R_STABLE"
  no_ctl "the escape sequence in that licence kid is not in the output"
  long_kid_hdr=$(jq -cn --arg k "ring-signing-$(printf '%052d' 0)" \
    '{alg: "ES256", typ: "masterly-ring-record+jwt", kid: $k}')
  ring_case "$script" "a plain record kid of 65 characters is not shown" FAIL \
    "no key with kid [(]not shown[)] in the keys file" "$L_STABLE" "$(mktok ring "$long_kid_hdr" "$(rec stable)")"

  echo "-- a record for another build"
  MC="$OTHER_COMMIT"
  ring_case "$script" "module_commit differs from --module-commit" FAIL "counts as canary.*record is for commit" "$L_STABLE" "$R_STABLE"
  MC="$COMMIT"
  ring_case "$script" "version differs from MANIFEST.json latest" FAIL "counts as canary.*version" \
    "$L_STABLE" "$(mktok ring "$HDR_REC" "$(rec stable '.version = "1.2.3"')")"
  MC=""
  ring_case "$script" "no --module-commit and no git tree: the FAIL names --module-commit" FAIL "[-][-]module-commit" "$L_STABLE" "$R_STABLE"
  : > "$W/git.ok"
  ring_case "$script" "no --module-commit, the module root is a git checkout: HEAD binds the record" PASS "permitted" "$L_STABLE" "$R_STABLE"
  rm -f "$W/git.ok"
  MC="$COMMIT"

  echo "-- the schema and the rules within one record"
  ring_case "$script" "a missing ring" FAIL "breaks its schema.*ring" \
    "$L_STABLE" "$(mktok ring "$HDR_REC" "$(rec stable 'del(.ring)')")"
  ring_case "$script" "an empty history" FAIL "breaks its schema.*history" \
    "$L_STABLE" "$(mktok ring "$HDR_REC" "$(rec stable '.history = []')")"
  ring_case "$script" "a last history ring that is not ring" FAIL "breaks its schema.*last history ring" \
    "$L_STABLE" "$(mktok ring "$HDR_REC" "$(rec stable '.history[-1].ring = "beta"')")"
  ring_case "$script" "a decreasing at" FAIL "breaks its schema.*back in time" \
    "$L_STABLE" "$(mktok ring "$HDR_REC" "$(rec stable '.history[1].at = "2026-09-01T10:00:00Z"')")"
  ring_case "$script" "a module_commit that is not 40 lowercase hex" FAIL "breaks its schema.*module_commit" \
    "$L_STABLE" "$(mktok ring "$HDR_REC" "$(rec stable '.module_commit |= ascii_upcase')")"

  echo "-- unknown fields are ignored"
  ring_case "$script" "an unknown payload member and an unknown header parameter (x5t)" PASS "permitted" "$L_STABLE" \
    "$(mktok ring '{"alg":"ES256","typ":"masterly-ring-record+jwt","kid":"ring-signing-v1","x5t":"abc"}' "$(rec stable '.future_member = {"a": 1}')")"

  echo "-- withdrawn, and no licence"
  ring_case "$script" "withdrawn, permitted: WARN" WARN "withdrawn" "$L_STABLE" \
    "$(mktok ring "$HDR_REC" "$(rec stable '.withdrawn = true')")"
  ring_case "$script" "withdrawn, below the licence: FAIL" FAIL "beta.*stable" "$L_STABLE" \
    "$(mktok ring "$HDR_REC" "$(rec beta '.withdrawn = true')")"
  ring_case "$script" "no licence and no record: WARN" WARN "not checked" "" ""
  manual_note "no licence and no record"
  ring_case "$script" "a verified record and no licence: WARN" WARN "no licence to compare" "" "$R_STABLE"
  manual_note "a record and no licence"
  ring_case "$script" "an unverifiable record and no licence: FAIL" FAIL "counts as canary" "" \
    "$(swap_payload "$R_STABLE" "$(rec stable '.sequence = 2')")"

  echo "-- a licence with no record means canary"
  ring_case "$script" "canary licence, no record" PASS "canary" "$L_CANARY" ""
  ring_case "$script" "stable licence, no record: the FAIL names the missing ring record" FAIL "[-][-]ring-record" "$L_STABLE" ""

  echo "-- missing tools never skip the check"
  for t in openssl jq; do
    rb="$W/rb-$t"
    mkdir -p "$rb"
    for tool in openssl jq od sed tr mktemp rm; do
      if [[ "$tool" != "$t" ]]; then ln -sf "$(command -v "$tool")" "$rb/$tool"; fi
    done
    RUN_PATH="$rb"
    ring_case "$script" "$t absent from PATH" FAIL "missing on PATH.*$t" "$L_CANARY" "$R_BETA"
    RUN_PATH=""
  done

  echo "-- the licence never leaks"
  : > "$W/git.ok"
  MC=""
  LIC_ENV="$L_CANARY"
  ring_case "$script" "MASTERLY_LICENSE: canary licence, beta record" PASS "permitted" "" "$R_BETA"
  no_leak "MASTERLY_LICENSE value is absent from output and argv" "$L_CANARY"
  LIC_ENV=""
  ring_case "$script" "--license-file: canary licence, beta record" PASS "permitted" "$L_CANARY" "$R_BETA"
  no_leak "--license-file value is absent from output and argv" "$L_CANARY"
  ring_case "$script" "--license-file: stable licence, beta record (a FAIL)" FAIL "beta.*stable" "$L_STABLE" "$R_BETA"
  no_leak "a failing run does not print the licence either" "$L_STABLE"
  if [[ -s "$W/argv.log" ]]; then
    ok "the stubs recorded argv (git was asked for the commit), so the absence checks mean something"
  else
    bad "the git stub recorded nothing, so the argv checks prove nothing"
  fi
  rm -f "$W/git.ok"
  MC="$COMMIT"

  echo "-- --ring-only"
  go "$script" --ring-only
  if [[ $rc -eq 0 ]] && has_line '^  WARN    release ring' && ! has_line '^  (PASS|FAIL)    ' && [[ ! -e "$W/forbidden" ]]; then
    ok "--ring-only needs no --subscription and no --location, runs only the ring section, exits 0"
  else
    bad "--ring-only with no Azure arguments (exit $rc)"; show
  fi
  go "$script" --ring-keys "$W/keys.json"
  if [[ $rc -eq 2 ]]; then
    ok "without --ring-only, --subscription and --location are still required (exit 2)"
  else
    bad "a normal run without --subscription exited $rc, want 2"
  fi
  go "$script" --ring-only --module-commit abc123
  if [[ $rc -eq 2 ]]; then
    ok "an abbreviated --module-commit is a usage error (exit 2)"
  else
    bad "an abbreviated --module-commit exited $rc, want 2"
  fi

  [[ $failures -eq 0 ]]
}

# --- Self-test: break the script, and insist the suite notices ----------------------------
# The `$` in the lists below belongs to the text being matched, not to this shell.
# shellcheck disable=SC2016
selftest() {
  local tmp broken n src total=0
  tmp=$(mktemp -d)
  # Three parallel lists: what the break is, the sed that introduces it, and a string that
  # must NOT survive it (proof the sed changed the copy rather than missing its target).
  local descs=(
    'the rank comparison is inverted'
    'the typ check is removed'
    'the kid check is removed'
    'the binding check on module_commit is removed'
    'the binding check on version is removed'
    'an unverifiable record is read as stable'
    'a kid no key matches is shown whatever it holds'
  )
  local exprs=(
    's/if (( have >= need )); then/if (( have < need )); then/'
    's/\[\[ "\$v" == "\$want_typ" ]] ||/true ||/'
    's/\[\[ "\$kid" == "\$kid_prefix"\* ]] ||/true ||/'
    's/elif \[\[ "\$rec_commit" != "\$BUILD_COMMIT" ]]; then/elif false; then/'
    's/elif \[\[ "\$rec_version" != "\$latest" ]]; then/elif false; then/'
    's/^  rec_ring="canary"$/  rec_ring="stable"/'
    's/shown="(not shown)"/shown="$kid"/'
  )
  local gones=(
    'if (( have >= need )); then'
    '[[ "$v" == "$want_typ" ]] ||'
    '[[ "$kid" == "$kid_prefix"* ]] ||'
    'elif [[ "$rec_commit" != "$BUILD_COMMIT" ]]; then'
    'elif [[ "$rec_version" != "$latest" ]]; then'
    '  rec_ring="canary"'
    'shown="(not shown)"'
  )
  for n in "${!exprs[@]}"; do
    total=$((total + 1))
    broken="$tmp/broken-$total.sh"
    sed -e "${exprs[$n]}" "$SCRIPT" > "$broken"
    if grep -qF -- "${gones[$n]}" "$broken"; then
      printf '  FAIL    selftest %d (%s): the break did not change the script — stale sed\n' "$total" "${descs[$n]}"
      rm -rf "$tmp"; return 1
    fi
    src=0
    check_suite "$broken" > "$tmp/suite-$total.log" 2>&1 || src=$?
    if [[ $src -ne 0 ]]; then
      printf '  ok      selftest %d: suite FAILS when the script is broken — %s\n' "$total" "${descs[$n]}"
      grep -E '^  FAIL' "$tmp/suite-$total.log" | head -n 3 | sed 's/^/            /'
    else
      printf '  FAIL    selftest %d: suite PASSED a broken script — %s\n' "$total" "${descs[$n]}"
      rm -rf "$tmp"; return 1
    fi
  done
  rm -rf "$tmp"
  return 0
}

for need in openssl jq od sed tr; do
  command -v "$need" >/dev/null 2>&1 || { echo "this suite needs $need on PATH" >&2; exit 2; }
done
setup

if [[ "${1:-}" == "--selftest" ]]; then
  echo "== selftest: a broken script must fail this suite"
  selftest
  exit $?
fi

echo "== preflight: the Release ring section"
if check_suite "$SCRIPT"; then
  echo "== all assertions passed"
  exit 0
else
  echo "== $failures assertion(s) FAILED"
  exit 1
fi
