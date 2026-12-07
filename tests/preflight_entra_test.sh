#!/usr/bin/env bash
# Does scripts/preflight.sh read the sign-in app registration the way the install will need it?
#
# The section reads the registration once, with `az ad app show` (a Microsoft Graph read; the
# script writes nothing), and checks what the Entra registration checklist in docs/identity.md
# asks of it. This runs the real script against a fake `az` that answers `ad app show` with a
# fixture JSON from tests/fixtures/entra/, and asserts:
#
#   1. app-complete.json, with --frontend-host: every check PASSes, both redirect URIs included,
#      and the script exits 0.
#   2. app-missing.json (a registration as Entra creates it): ID-token issuance, the optional
#      claims auth_time and email, requestedAccessTokenVersion = 2 and both redirect URIs each
#      FAIL, each with a "Fix:", and the script exits 1.
#   3. A registration the deployer cannot read (az fails): a WARN, no FAIL, exit 0.
#   4. app-complete.json without --frontend-host: no redirect URI is checked, and the manual note
#      asks for --frontend-host.
#   5. --no-builtin-auth: the platform gate's redirect URI and ID-token issuance are not checked.
#   6. Without --oidc-client-id: no `ad app show` call, and a manual note names the checklist.
#
# `--selftest` breaks a copy of the script in the ways a regression would, and insists this suite
# fails on each copy; run it before the suite. Needs bash and jq, no cloud and no credential.
# Run: bash tests/preflight_entra_test.sh

set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$HERE/../scripts/preflight.sh"
FIXTURES="$HERE/fixtures/entra"
APP_ID="22222222-2222-2222-2222-222222222222"
HOST="masterly.example.com"

failures=0
pass() { printf '  ok      %s\n' "$*"; }
fail() { printf '  FAIL    %s\n' "$*"; failures=$((failures + 1)); }

# --- The fake CLI ---------------------------------------------------------------------------
# Everything the rest of the script asks passes (subscription Enabled, providers Registered,
# Azure Managed Redis and the production PostgreSQL SKU offered). `ad app show` prints the
# fixture named in $B/app, or fails when that file says "unreadable"; every call is logged.
make_az() { # make_az <bindir> <fixture path, or "unreadable">
  local bindir="$1" app="$2"
  mkdir -p "$bindir"
  printf '%s\n' "$app" > "$bindir/app"
  : > "$bindir/calls"
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n'
    printf 'B=%q\n' "$bindir"
    cat <<'EOF'
args="$*"
printf '%s\n' "$args" >> "$B/calls"
case "$1 ${2:-} ${3:-}" in
  "account show "*) echo "Enabled" ;;
  "provider show "*)
    if [[ "$args" == *redisEnterprise* ]]; then echo "Sweden Central"; else echo "Registered"; fi ;;
  "postgres flexible-server list-skus") echo '[{"supportedSkus":[{"name":"Standard_D2ds_v5"}]}]' ;;
  "ad app show")
    app=$(<"$B/app")
    if [[ "$app" == "unreadable" ]]; then
      echo "ERROR: Insufficient privileges to complete the operation." >&2; exit 1
    fi
    cat "$app" ;;
  *) echo "fake az: unhandled command: $args" >&2; exit 1 ;;
esac
EOF
  } > "$bindir/az"
  chmod +x "$bindir/az"
}

# run_preflight <script> <fixture|unreadable> <preflight args...> — sets rc, out and calls
run_preflight() {
  local script="$1" app="$2" dir
  shift 2
  dir=$(mktemp -d)
  make_az "$dir/bin" "$app"
  rc=0
  out=$(PATH="$dir/bin:$PATH" bash "$script" --subscription 00000000-0000-0000-0000-000000000000 \
          --location swedencentral --mode production "$@" 2>&1) || rc=$?
  calls=$(<"$dir/bin/calls")
  rm -rf "$dir"
}

has_line() { grep -qE -- "$1" <<<"$out"; }

expect() { # expect <ERE> <label>
  if has_line "$1"; then pass "$2"; else fail "$2"; fi
}

expect_rc() { # expect_rc <want> <label>
  if [[ $rc -eq $1 ]]; then pass "$2: exit $rc"; else fail "$2: exit $rc, want $1"; fi
}

expect_not() { # expect_not <ERE> <label>
  if has_line "$1"; then fail "$2"; else pass "$2"; fi
}

check_suite() { # check_suite <script> — non-zero if any assertion failed
  local script="$1"
  failures=0

  # 1. Complete registration, host known.
  run_preflight "$script" "$FIXTURES/app-complete.json" --oidc-client-id "$APP_ID" --frontend-host "$HOST"
  expect_rc 0 "complete"
  expect '^  PASS    ID token issuance is on$' "complete: ID token issuance passes"
  expect '^  PASS    the ID token carries the optional claim auth_time$' "complete: auth_time passes"
  expect '^  PASS    the ID token carries the optional claim email$' "complete: email passes"
  expect '^  PASS    access tokens are v2\.0' "complete: requestedAccessTokenVersion passes"
  expect "^  PASS    Web redirect URI https://$HOST/api/auth/callback is registered$" "complete: the application's redirect URI passes"
  expect "^  PASS    Web redirect URI https://$HOST/\\.auth/login/aad/callback is registered$" "complete: the platform gate's redirect URI passes"
  if grep -qx "ad app show --id $APP_ID -o json" <<<"$calls"; then
    pass "complete: the registration is read with one 'az ad app show'"
  else
    fail "complete: no 'az ad app show --id $APP_ID -o json' call"
  fi
  if grep -qE '^ad app (update|create|delete|credential|permission)' <<<"$calls"; then
    fail "complete: the script called a writing 'az ad app' command"
  else
    pass "complete: no writing 'az ad app' command"
  fi

  # 2. A registration as Entra creates it: everything missing.
  run_preflight "$script" "$FIXTURES/app-missing.json" --oidc-client-id "$APP_ID" --frontend-host "$HOST"
  expect_rc 1 "missing"
  expect '^  FAIL    ID token issuance is off: .*Fix: .*enable-id-token-issuance true' "missing: ID token issuance FAILs with its fix"
  expect '^  FAIL    the ID token has no optional claim auth_time: .*SESSION_EXPIRED_POLICY.*Fix: .*auth_time$' "missing: auth_time FAILs with its fix"
  expect '^  FAIL    the ID token has no optional claim email: .*Fix: .*email' "missing: email FAILs with its fix"
  expect '^  FAIL    requestedAccessTokenVersion is not 2: .*Fix: .*requestedAccessTokenVersion=2$' "missing: requestedAccessTokenVersion FAILs with its fix"
  expect "^  FAIL    Web redirect URI https://$HOST/api/auth/callback is not registered: .*Fix: " "missing: the application's redirect URI FAILs with its fix"
  expect "^  FAIL    Web redirect URI https://$HOST/\\.auth/login/aad/callback is not registered: .*Fix: " "missing: the platform gate's redirect URI FAILs with its fix"
  expect '^Automated checks: 6 failed' "missing: exactly the six registration checks fail"

  # 3. Not readable by the deployer.
  run_preflight "$script" unreadable --oidc-client-id "$APP_ID" --frontend-host "$HOST"
  expect_rc 0 "unreadable"
  expect "^  WARN    cannot read app registration $APP_ID" "unreadable: a WARN names the registration"
  expect_not '^  FAIL' "unreadable: nothing FAILs"

  # 4. Host not known yet.
  run_preflight "$script" "$FIXTURES/app-complete.json" --oidc-client-id "$APP_ID"
  expect_rc 0 "no host"
  expect_not 'Web redirect URI https://' "no host: no redirect URI is checked"
  if grep -qF -- "--frontend-host" <<<"${out#*CONFIRM THESE YOURSELF}"; then
    pass "no host: the manual note asks for --frontend-host"
  else
    fail "no host: no manual note asks for --frontend-host"
  fi

  # 5. The platform gate opted out.
  run_preflight "$script" "$FIXTURES/app-missing.json" --oidc-client-id "$APP_ID" --frontend-host "$HOST" --no-builtin-auth
  expect_not '\.auth/login/aad/callback' "no builtin_auth: the platform gate's redirect URI is not checked"
  expect_not 'ID token issuance' "no builtin_auth: ID token issuance is not checked"
  expect '^Automated checks: 4 failed' "no builtin_auth: the four remaining checks fail"

  # 6. No client id: nothing read.
  run_preflight "$script" "$FIXTURES/app-complete.json"
  expect_rc 0 "no client id"
  if grep -q '^ad app' <<<"$calls"; then
    fail "no client id: the registration was read anyway"
  else
    pass "no client id: no 'az ad app' call"
  fi
  if grep -qF -- "Entra registration checklist" <<<"${out#*CONFIRM THESE YOURSELF}"; then
    pass "no client id: the manual note names the Entra registration checklist"
  else
    fail "no client id: no manual note names the Entra registration checklist"
  fi

  [[ $failures -eq 0 ]]
}

# --- Self-test: break the script, and insist the suite notices ----------------------------
# The `$` in the lists below belongs to the text being matched, not to this shell.
# shellcheck disable=SC2016
selftest() {
  local tmp broken n src total=0
  tmp=$(mktemp -d)
  local descs=(
    'ID-token issuance accepted when off'
    'the auth_time claim no longer checked'
    'requestedAccessTokenVersion 1 accepted'
    'an unreadable registration reported as a FAIL'
    'the platform gate redirect URI no longer checked'
    'a missing redirect URI reported as a WARN'
    'the section never runs'
  )
  local exprs=(
    's/\.web\.implicitGrantSettings\.enableIdTokenIssuance == true/true/'
    's/for claim in auth_time email; do/for claim in email; do/'
    's/\.api\.requestedAccessTokenVersion == 2/.api.requestedAccessTokenVersion != 1/'
    's/^    warn "cannot read app registration/    fail "cannot read app registration/'
    's|^  \$BUILTIN_AUTH \&\& uris+=("https://\$FRONTEND_HOST/.auth/login/aad/callback")$|  :|'
    's/^      fail "Web redirect URI \$uri is not registered/      warn "Web redirect URI $uri is not registered/'
    's/^entra_section$/:/'
  )
  local gones=(
    '.web.implicitGrantSettings.enableIdTokenIssuance == true'
    'for claim in auth_time email; do'
    '.api.requestedAccessTokenVersion == 2'
    '    warn "cannot read app registration'
    '$BUILTIN_AUTH && uris+=("https://$FRONTEND_HOST/.auth/login/aad/callback")'
    '      fail "Web redirect URI $uri is not registered'
    'LINE:entra_section'
  )
  for n in "${!exprs[@]}"; do
    total=$((total + 1))
    broken="$tmp/broken-$total.sh"
    sed -e "${exprs[$n]}" "$SCRIPT" > "$broken"
    # A LINE: entry must be gone as a whole line (its text is also part of other lines).
    if { [[ "${gones[$n]}" == LINE:* ]] && grep -qxF -- "${gones[$n]#LINE:}" "$broken"; } ||
       { [[ "${gones[$n]}" != LINE:* ]] && grep -qF -- "${gones[$n]}" "$broken"; }; then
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

command -v jq >/dev/null 2>&1 || { echo "jq is required on PATH" >&2; exit 2; }

if [[ "${1:-}" == "--selftest" ]]; then
  echo "== selftest: a broken script must fail this suite"
  selftest
  exit $?
fi

echo "== preflight: the sign-in app registration"
if check_suite "$SCRIPT"; then
  echo "== all assertions passed"
  exit 0
else
  echo "== $failures assertion(s) FAILED"
  exit 1
fi
