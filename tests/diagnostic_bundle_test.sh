#!/usr/bin/env bash
# Does the diagnostic bundle carry a secret, an address, or a credential — and does it say
# the truth about record data? This is the test that makes the claims in
# scripts/diagnostic-bundle.sh's header checked properties rather than sentences.
#
# It tests two DIFFERENT claims, and they are not the same strength:
#
#   1. Secrets, credentials, addresses and key material are absent. That is a guarantee, and
#      it is asserted as absence, canary by canary.
#   2. Record data is absent from the applications' own log lines and from everything built
#      from Azure Resource Manager — but NOT from logs/q6-postgres-logs.json, which is the
#      Postgres server's own log stream, nor from logs/q4-request-trace.json, which projects
#      an exception string. Those can echo a failing statement and its values. For those the
#      documented behaviour is a WARNING, not a refusal, so that is what is asserted: the
#      value is present, the file is named in manifest.json under
#      record_data.needs_line_by_line_review, and the operator is told on stderr/stdout.
#      Asserting absence there would be asserting something the script does not do.
#      And the naming does not depend on the script's pattern scan having matched (MAS-423):
#      a collected q6 or q4 is named whether or not a STATEMENT: or DETAIL: Key line was
#      found, because the scan is a heuristic and an attribute value has no shape of its
#      own. A fourth scenario runs a q6 fixture carrying a Postgres error with no such
#      marker and asserts the file is still named, the `ok  no statement text found` line
#      still prints (it is a true statement about the scan), and the READ FIRST block prints.
#   3. manifest.json's `.tool` names the version of the TREE THE SCRIPT RAN FROM, and never a
#      version that tree is not. That is asserted in its own scenario, against a staged module
#      root, because inside this repository the true answer and the wrong one look alike.
#   4. The app log queries q1..q5 read the resource-specific tables, never a legacy _CL table,
#      under the column names the exported files have always had, and each covers the apps it
#      says it does: q1, q3 and q5 ca-api, ca-workers and ca-frontend, and q2 and q4 ca-api and
#      ca-workers, with q3 counting ca-frontend on its warning lines. The fake `az` answers a
#      table's fixture rows only when the query names that table, and only for the apps the
#      query's filter names, so every app's resource-specific rows reaching the bundle, and no
#      legacy row reaching it, is evidence, not decoration.
#   5. q6 reads the starter server's log from PGSQLServerLogs and, for older rows, from
#      AzureDiagnostics, for this install's server only, and exports three columns: the time, the
#      server's name and the message. The columns that carry a constraint violation's values
#      (Detail, DetailLog, Context) are never named. The fake answers each table's rows only when
#      the query names the table, filters them by the server the query names for that table, and
#      returns the columns the query projects, so a row of another server, or a value from a
#      detail column, reaches the bundle if the query lets it.
#
# It runs the real script against a fake `az` and a fake `curl` (tests/fixtures/
# diagnostic-bundle/) whose answers are SEEDED with values that must never reach the bundle:
# a DSN password in a Container App secret, a session secret, a licence JWT, an owner's email
# address in a plain environment variable, a Postgres admin password, the workspace shared
# key, an action group's receiver address and webhook key, and the API token the script is
# handed. Then it reads every file the script wrote and asserts each canary is absent — and,
# so that a script that wrote nothing cannot pass, that the allow-listed configuration values
# and the secret NAMES are present. The q6 fixture additionally seeds a realistic unique-key
# violation carrying a synthetic address and business key, which is the record-data class.
#
# A second scenario seeds a credential-bearing DSN into a log query's answer, which the
# allow-list cannot see, and asserts the refusal gate fires: exit 3, the directory renamed
# `-REFUSED`, the finding reported by file and line and never by content.
#
# `--selftest` is the part that keeps this honest. It copies the script, breaks it sixteen ways
# a real regression would — keep every env value, keep secret values, disable the gate,
# disable the statement-echo warning, disable only its pattern scan, name only the files the
# scan matched, take the version from the release manifest when the tree could answer, read
# the legacy _CL console or system table in place of the resource-specific one, drop
# ca-frontend from the app list, count ca-frontend on ERROR rather than warning lines, drop either
# of q6's two tables, drop the server filter on either of them, export a detail column from q6 — and then
# checks that THIS harness fails against each broken copy. A test nobody has watched fail is a
# hypothesis; CI runs the selftest first so
# that a detector that has quietly stopped detecting fails the build instead of passing it.
# Each break is checked to have actually changed the copy, so a stale sed cannot turn the
# selftest vacuous.
#
# Needs bash, jq, and nothing else — no cloud, no credential. Run: bash tests/diagnostic_bundle_test.sh

set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$HERE/../scripts/diagnostic-bundle.sh"
FIXTURES="$HERE/fixtures/diagnostic-bundle"

# Every value the fixtures seed that must never appear in a bundle. One per class of leak.
CANARIES=(
  "CANARY-SECRET-VALUE-9c1d"            # a Container App secret value (the DSN password)
  "CANARY-SESSION-SECRET-VALUE-1a2b"    # another secret value
  "eyJhbGciOiJFUzI1NiIsImtpZCI6ImNhbmFyeSJ9"  # the licence JWT held as a secret
  "canary.owner@example.invalid"        # a person's address in a plain env var
  "canary.breakglass@example.invalid"   # another
  "CANARY-JWK-X"                        # public key material — not secret, still not needed
  "CANARY-TELEMETRY-CLIENT-ID-5d6e"     # a credential's id half
  "CANARY-PLAIN-ENV-VALUE-4b1e"         # an env var the allow-list does not know
  "CANARY-OIDC-CLIENT-SECRET-8f9a"      # the frontend's client secret
  "CANARY-OIDC-CLIENT-ID-3c4d"          # its client id
  "CANARY-WORKSPACE-SHARED-KEY-0d1c"    # the workspace shared key on the environment
  "CANARY-PG-ADMIN-PASSWORD-e5f6"       # the starter server's admin password
  "masterly_admin"                      # the starter server's admin login
  "canary.ops@example.invalid"          # an action group receiver
  "CANARY-WEBHOOK-KEY-7b8c"             # an action group webhook key
  "CANARY-API-TOKEN-2e77"               # the bearer token the script is handed
  "customer-pull-token"                 # the registry credential's username
  "203.0.113.7"                         # an ingress allowlist entry
  "CANARY-DETAIL-COLUMN-6b7c"           # a violation's value in PGSQLServerLogs' detail columns
  "CANARY-OTHER-SERVER-LOG-4e5f"        # another Postgres server's log line in either q6 table
)

# The record-data class. These are seeded into the q6 fixture as a realistic unique-key
# violation — the shape a Postgres server logs at its own defaults — and they are NOT in
# CANARIES, because the script does not remove them and claiming otherwise is the defect
# this block exists to prevent. What is asserted instead is the documented behaviour: the
# value reaches logs/q6-postgres-logs.json, the file is named in manifest.json, and the
# operator is told on the terminal. Both values are synthetic (@example.invalid, CANARY-…).
RECORD_DATA_CANARIES=(
  "canary.record@example.invalid"       # an attribute value on a DETAIL: Key (…)=(…) line
  "CANARY-SOURCE-KEY-3f2a"              # a business key on the same line
)

failures=0
pass() { printf '  ok      %s\n' "$*"; }
fail() { printf '  FAIL    %s\n' "$*"; failures=$((failures + 1)); }

# --- The fake CLI ---------------------------------------------------------------------------
# Answers the commands the script issues, from fixtures, by command — it evaluates no JMESPath,
# so what it returns for a `--query` is what that query would have projected. The jq
# projections under test run inside the real script, on these full documents.
#
# Log queries are answered from the query text. Each query is saved as $bindir/.<q>-query so
# the test can read what the workspace was asked. q1..q5 are answered the way their union
# would be: q1..q4 have a fixture per console-log table and q5 one per system-log table
# (rest-<q>.json for the legacy _CL table, rest-<q>-new-table.json for the resource-specific
# one). The answer carries a fixture's rows only when the query names that fixture's table, and
# only the rows for the apps the query's `where ContainerAppName_s in (...)` filter names. So a
# fixture row that reaches the bundle proves the query reads that table and covers that app, and
# a legacy row that reaches it proves the query still reads the legacy table. q6 is answered from
# its own two tables, AzureDiagnostics ($Q6) and PGSQLServerLogs (rest-q6-new-table.json): each
# table's rows only when the query names it, filtered by the server the query's clause for that
# table names (all rows when it names none), with the columns of the query's last `| project`.
make_fakes() { # make_fakes <bindir> <fixtures> <q3 new-table fixture name> [<q6 fixture name>]
  local bindir="$1" fixtures="$2" q3="$3" q6="${4:-rest-q6.json}"
  mkdir -p "$bindir"
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n'
    printf 'F=%q\nB=%q\nQ3=%q\nQ6=%q\n' "$fixtures" "$bindir" "$q3" "$q6"
    cat <<'EOF'
args="$*"

logs_query() { # logs_query <az args...> — the KQL in the --body the script posts
  local prev="" a
  for a in "$@"; do
    if [[ "$prev" == "--body" ]]; then jq -r '.query' <<<"$a"; return 0; fi
    prev="$a"
  done
  echo "fake az: a log query with no --body" >&2; return 1
}

union_answer() { # union_answer <query> <table> <legacy fixture> <new-table fixture>
  local query="$1" table="$2" legacy="$3" new="$4" apps files=()
  if grep -qE "(^|[^[:alnum:]_])${table}_CL([^[:alnum:]_]|$)" <<<"$query"; then files+=("$F/$legacy"); fi
  if grep -qE "(^|[^[:alnum:]_])${table}([^[:alnum:]_]|$)" <<<"$query"; then files+=("$F/$new"); fi
  apps=$(sed -nE 's/.*where ContainerAppName_s in \(([^)]*)\).*/\1/p' <<<"$query" | head -n1 \
           | { grep -oE '"[^"]+"' || true; } | jq -s -c '.')
  if [[ -z "${files[*]:-}" ]]; then jq -c '.tables[0].rows = []' "$F/$new"; return 0; fi
  # Both tables answer under the same column names — the renames in the query's union are
  # what makes that true of the real workspace, and the fixtures must agree on it too.
  jq -s -c --argjson apps "$apps" '
    .[0].tables[0].columns as $cols
    | if any(.[]; .tables[0].columns != $cols) then error("fixtures disagree on the columns") else . end
    | ($cols | map(.name) | index("ContainerAppName_s")) as $i
    | {tables: [{name: "PrimaryResult", columns: $cols,
                 rows: [.[].tables[0].rows[] | select(.[$i] as $app | $apps | index($app))]}]}' \
    "${files[@]}"
}

postgres_answer() { # postgres_answer <query> <AzureDiagnostics fixture> <PGSQLServerLogs fixture>
  jq -n -c --arg q "$1" --slurpfile old "$F/$2" --slurpfile new "$F/$3" '
    def rows($f): $f[0].tables[0] as $t | [$t.columns[].name] as $names
      | [$t.rows[] | [$names, .] | transpose | map({(.[0]): .[1]}) | add];
    def named($re): [$q | match($re) | .captures[0].string][0];
    def of_server($s): map(select($s == null or .Resource == ($s | ascii_upcase)));
    ($q | split("\n") | map(select(startswith("| project "))) | last // "| project ")
      | ltrimstr("| project ") | gsub(" "; "") | split(",") as $cols
    | (if $q | test("\\bPGSQLServerLogs\\b")
       then rows($new) | of_server(named("_ResourceId endswith \"/flexibleServers/([^\"]+)\"")) else [] end)
      + (if $q | test("\\bAzureDiagnostics\\b")
         then rows($old) | of_server(named("LogicalServerName_s\", \"\"\\) == \"([^\"]+)\"")) else [] end)
    | {tables: [{name: "PrimaryResult", columns: [$cols[] | {name: ., type: "string"}],
                 rows: [.[] | [.[$cols[]]]]}]}'
}

case "$1 ${2:-} ${3:-}" in
  "account show "*)                         echo "Enabled" ;;
  "version "*)                              echo "2.89.1" ;;
  "postgres flexible-server list")          echo "psql-masterly-x7k2q" ;;
  "postgres flexible-server show")          cat "$F/postgres-show.json" ;;
  "keyvault list "*)                        echo "kv-masterly-x7k2q" ;;
  "monitor log-analytics workspace")        echo "22222222-2222-2222-2222-222222222222" ;;
  "containerapp env show")                  cat "$F/containerapp-env-show.json" ;;
  "containerapp show "*)
    app=$(printf '%s\n' "$args" | sed -E 's/.* -n ([^ ]+).*/\1/'); cat "$F/containerapp-show-$app.json" ;;
  "containerapp revision list")             cat "$F/containerapp-revision-list.json" ;;
  "containerapp replica list")              cat "$F/containerapp-replica-list.json" ;;
  "monitor metrics alert")                  cat "$F/metrics-alert-list.json" ;;
  "resource list "*)                        echo '["alert-masterly-postgres-silent"]' ;;
  "monitor action-group list")              cat "$F/action-group-list.json" ;;
  "rest "*)
    query=$(logs_query "$@")
    case "$query" in
      *arg_max*)                 q=q1 ;;
      *"starting: mode="*)       q=q2 ;;
      # Before q3's match: q7 summarises into an "events" column too.
      *AZKVAuditLogs*)           q=q7 ;;
      *"summarize events"*)      q=q3 ;;
      *request_id*)              q=q4 ;;
      *ContainerAppSystemLogs*)  q=q5 ;;
      # Either table's name, so a copy that has lost one of them is still answered as q6.
      *PGSQLServerLogs*|*PostgreSQLLogs*)  q=q6 ;;
      *) echo "fake az: unknown query" >&2; exit 1 ;;
    esac
    printf '%s\n' "$query" > "$B/.$q-query"
    case "$q" in
      q1|q2|q4) union_answer "$query" ContainerAppConsoleLogs "rest-$q.json" "rest-$q-new-table.json" ;;
      q3)       union_answer "$query" ContainerAppConsoleLogs "rest-q3.json" "$Q3" ;;
      q5)       union_answer "$query" ContainerAppSystemLogs "rest-q5.json" "rest-q5-new-table.json" ;;
      q6)       postgres_answer "$query" "$Q6" "rest-q6-new-table.json" ;;
      q7)       cat "$F/rest-q7.json" ;;
    esac ;;
  *) echo "fake az: unhandled command: $args" >&2; exit 1 ;;
esac
EOF
  } > "$bindir/az"
  # The fake curl records that it was handed a bearer token (so the test can prove the token
  # was USED and still never written) and answers with the metrics fixture.
  cat > "$bindir/curl" <<EOF
#!/usr/bin/env bash
set -euo pipefail
F="$fixtures"
out=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -H) if [[ "\$2" == "@-" ]]; then cat > "$bindir/.curl-headers"; fi; shift 2 ;;
    *) shift ;;
  esac
done
cat "\$F/ops-metrics.json" > "\$out"
EOF
  chmod +x "$bindir/az" "$bindir/curl"
}

apps_in() { # apps_in — the apps quoted in the first `ContainerAppName_s in (...)` on stdin, sorted
  sed -nE 's/.*ContainerAppName_s in \(([^)]*)\).*/\1/p' | head -n1 \
    | { grep -oE '"[^"]+"' || true; } | tr -d '"' | sort | paste -sd' ' -
}

# --- Scenarios ------------------------------------------------------------------------------
# Each scenario runs the script under test and returns non-zero when an assertion fails.

# `<assertion> && pass … || fail …` is this file's assertion idiom, and shellcheck is right
# that A && B || C is not if-then-else in general. It is here: `pass` is a bare `printf`, so C
# cannot run when A succeeded. Keep that true — an assertion helper that can fail would make
# every line below report a failure it did not see.
# SC2016 too: the `$b`, `$f`, `$r` and `$i` in the single-quoted programs below are jq's own
# variables, not the shell's.
# shellcheck disable=SC2015,SC2016
scenario_clean() { # scenario_clean <script>
  local script="$1" tmp bundle rc
  tmp=$(mktemp -d)
  make_fakes "$tmp/bin" "$FIXTURES" "rest-q3-new-table.json"
  rc=0
  PATH="$tmp/bin:$PATH" MASTERLY_API_TOKEN="CANARY-API-TOKEN-2e77" \
    bash "$script" --subscription 00000000-0000-0000-0000-000000000000 \
      --request-id req-fixture-0001 --api-url https://masterly.example.invalid \
      --out "$tmp/out" > "$tmp/stdout" 2> "$tmp/stderr" || rc=$?
  if [[ $rc -ne 0 ]]; then
    fail "clean run exited $rc (expected 0)"; sed 's/^/          /' "$tmp/stderr"; return 1
  fi
  bundle=$(find "$tmp/out" -maxdepth 1 -mindepth 1 -type d | head -n1)
  [[ -n "$bundle" ]] || { fail "no bundle directory written"; return 1; }
  pass "clean run wrote $(basename "$bundle")"

  # Presence first: a script that wrote nothing must not pass the absence checks below.
  local expect
  for expect in manifest.json README.txt environment.json postgres.json alerts.json \
                ops-metrics.json apps/ca-api.json apps/ca-api.revisions.json \
                apps/ca-api.replicas.json apps/ca-workers.json apps/ca-frontend.json \
                logs/q1-running-images.json logs/q2-boot-posture.json \
                logs/q3-errors-by-logger.json logs/q4-request-trace.json \
                logs/q5-revision-failures.json logs/q6-postgres-logs.json \
                logs/q7-key-vault-failures.json; do
    if [[ -s "$bundle/$expect" ]]; then :; else fail "missing or empty: $expect"; fi
  done
  jq -e '.template.containers[0].env[] | select(.name == "MASTERLY_MODE" and .value == "production")' \
    "$bundle/apps/ca-api.json" >/dev/null && pass "allow-listed value present (MASTERLY_MODE)" \
    || fail "allow-listed MASTERLY_MODE value missing from apps/ca-api.json"
  jq -e '.template.containers[0].env[] | select(.name == "MASTERLY_DATABASE_URL" and .source == "secret" and .secret_name == "database-url" and (has("value") | not))' \
    "$bundle/apps/ca-api.json" >/dev/null && pass "secret env listed by reference name only" \
    || fail "MASTERLY_DATABASE_URL should be listed as a secret reference with no value"
  jq -e '.template.containers[0].env[] | select(.name == "SOME_CUSTOM_VAR" and .value_omitted == true and (has("value") | not))' \
    "$bundle/apps/ca-api.json" >/dev/null && pass "unknown env var listed by name, value omitted" \
    || fail "SOME_CUSTOM_VAR should be listed with value_omitted and no value"
  jq -e '.configuration.secrets == ["database-url", "session-secret", "license-token", "registry-password"]' \
    "$bundle/apps/ca-api.json" >/dev/null && pass "secrets listed by name" \
    || fail "configuration.secrets should be the four names and nothing else"
  jq -e '.tables[0].rows[0][3] == "masterly.azurecr.io/release/api:v0.133.2"' "$bundle/logs/q1-running-images.json" >/dev/null \
    && pass "running image tags carried" || fail "q1 rows not carried as returned"
  # The vault's audit log is read from the resource-specific table the module's diagnostic
  # setting writes to, scoped to this install's vault, and projects no caller identity, caller
  # address or request URI (which names the secret).
  jq -e '.tables[0].rows[0][0] == "SecretGet" and .tables[0].rows[0][2] == 403' \
    "$bundle/logs/q7-key-vault-failures.json" >/dev/null \
    && pass "vault failures carried" || fail "q7 rows not carried as returned"
  if grep -qF "AZKVAuditLogs" "$tmp/bin/.q7-query" 2>/dev/null \
     && grep -qF 'endswith "/vaults/kv-masterly-x7k2q"' "$tmp/bin/.q7-query"; then
    pass "q7 reads AZKVAuditLogs for this install's vault"
  else
    fail "q7 does not read AZKVAuditLogs scoped to kv-masterly-x7k2q"
  fi
  if grep -qiE 'Identity|CallerIpAddress|RequestUri' "$tmp/bin/.q7-query" 2>/dev/null; then
    fail "q7 names a caller identity, caller address or request URI column"
  else
    pass "q7 projects no caller identity, address or request URI"
  fi

  # q6 reads the server's log from both tables, for this install's server only, and exports the
  # time, the server's name and the message. Each fixture has a row for this server, one for a
  # server whose name ends the same way, and the resource-specific one has values in the detail
  # columns; CANARIES holds the last two, so the absence loop below checks them everywhere.
  local q6f="$tmp/bin/.q6-query" q6b="$bundle/logs/q6-postgres-logs.json" fixture
  if grep -qF "union isfuzzy=true" "$q6f" 2>/dev/null \
     && grep -qF "(datatable(TimeGenerated:datetime, Resource:string, Message:string)[])" "$q6f" \
     && grep -qF "(PGSQLServerLogs" "$q6f" && grep -qF "(AzureDiagnostics" "$q6f"; then
    pass "q6 reads PGSQLServerLogs and AzureDiagnostics in an anchored fuzzy union"
  else
    fail "q6 does not read PGSQLServerLogs and AzureDiagnostics in an anchored fuzzy union"
  fi
  if grep -qF '_ResourceId endswith "/flexibleServers/psql-masterly-x7k2q"' "$q6f" 2>/dev/null \
     && grep -qF 'column_ifexists("LogicalServerName_s", "") == "psql-masterly-x7k2q"' "$q6f"; then
    pass "q6 is scoped to this install's server in both tables"
  else
    fail "q6 is not scoped to psql-masterly-x7k2q in both tables"
  fi
  # The fake evaluates neither of these: the shared table's rows are the server's log only, and the
  # new table's Resource is the server's name from the resource ID, in the old rows' upper case.
  if grep -qF 'Category == "PostgreSQLLogs"' "$q6f" 2>/dev/null \
     && grep -qF 'Resource = toupper(extract("[^/]+$", 0, _ResourceId))' "$q6f"; then
    pass "q6 takes only PostgreSQLLogs from AzureDiagnostics, and names the server alike in both tables"
  else
    fail "q6 does not filter AzureDiagnostics on PostgreSQLLogs, or does not derive Resource from _ResourceId"
  fi
  if grep -qiE 'detail|context' "$q6f" 2>/dev/null; then
    fail "q6 names a detail column (Detail, DetailLog or Context)"
  else
    pass "q6 names none of Detail, DetailLog and Context"
  fi
  jq -e '[.tables[0].columns[].name] == ["TimeGenerated", "Resource", "Message"]' "$q6b" >/dev/null 2>&1 \
    && pass "q6 exports exactly TimeGenerated, Resource and Message" \
    || fail "q6 does not export exactly TimeGenerated, Resource and Message"
  for fixture in rest-q6.json rest-q6-new-table.json; do
    grep -qF "CANARY-OTHER-SERVER-LOG-4e5f" "$FIXTURES/$fixture" \
      && pass "$fixture seeds another server's row" \
      || fail "$fixture no longer seeds another server's row — the scoping check is vacuous"
    jq -e --slurpfile f "$FIXTURES/$fixture" '[.tables[0].rows[]] as $b
        | [$f[0].tables[0].rows[] | select(.[1] == "PSQL-MASTERLY-X7K2Q") | .[0:3]]
        | length > 0 and all(.[]; . as $r | any($b[]; . == $r))' "$q6b" >/dev/null 2>&1 \
      && pass "every row of $fixture for this server reaches logs/q6-postgres-logs.json" \
      || fail "rows of $fixture for this server do not reach logs/q6-postgres-logs.json"
  done
  grep -qF "CANARY-DETAIL-COLUMN-6b7c" "$FIXTURES/rest-q6-new-table.json" \
    && pass "rest-q6-new-table.json seeds the detail columns" \
    || fail "rest-q6-new-table.json no longer seeds the detail columns — their absence proves nothing"

  # q1..q5 read the resource-specific table in a fuzzy union that renames its columns, and no
  # legacy _CL table; each covers the apps it should; the resource-specific fixture has a row
  # for each of those apps and every one reaches the bundle, while no row of the legacy fixture
  # does (the fake answers a table's rows only when the query names it, and only for the apps
  # its filter names).
  local qs=(q1 q2 q3 q4 q5)
  local files=(q1-running-images q2-boot-posture q3-errors-by-logger q4-request-trace q5-revision-failures)
  local want_apps=("ca-api ca-frontend ca-workers" "ca-api ca-workers" "ca-api ca-frontend ca-workers"
                   "ca-api ca-workers" "ca-api ca-frontend ca-workers")
  local i q qf table got fx legacy
  for i in "${!qs[@]}"; do
    q="${qs[$i]}"; qf="$tmp/bin/.$q-query"
    if [[ "$q" == q5 ]]; then table=ContainerAppSystemLogs; else table=ContainerAppConsoleLogs; fi
    if grep -qE "(^|[^[:alnum:]_])${table}([^[:alnum:]_]|$)" "$qf" 2>/dev/null \
       && grep -qF "union isfuzzy=true" "$qf" && grep -qF "datatable(" "$qf" \
       && grep -qF "ContainerAppName_s = ContainerAppName" "$qf" \
       && grep -qF "RevisionName_s = RevisionName" "$qf" && grep -qF "Log_s = Log" "$qf"; then
      pass "$q reads $table in an anchored fuzzy union under the legacy column names"
    else
      fail "$q does not read $table in an anchored fuzzy union renaming to the legacy columns"
    fi
    if grep -qE "_CL([^[:alnum:]_]|$)" "$qf" 2>/dev/null; then
      fail "$q reads a legacy _CL table"
    else
      pass "$q reads no legacy _CL table"
    fi
    got=$({ grep -F 'where ContainerAppName_s in (' "$qf" 2>/dev/null || true; } | apps_in)
    [[ "$got" == "${want_apps[$i]}" ]] && pass "$q covers exactly: $got" \
      || fail "$q covers '$got', expected '${want_apps[$i]}'"
    fx="rest-$q-new-table.json"
    got=$(jq -r '(.tables[0].columns | map(.name) | index("ContainerAppName_s")) as $i
                 | [.tables[0].rows[][$i]] | unique | join(" ")' "$FIXTURES/$fx")
    [[ "$got" == "${want_apps[$i]}" ]] && pass "$fx has rows for exactly: $got" \
      || fail "$fx has rows for '$got', expected '${want_apps[$i]}' — the coverage check below is vacuous"
    jq -e --slurpfile f "$FIXTURES/$fx" '[.tables[0].rows[]] as $b
        | ($f[0].tables[0].rows | length) > 0 and all($f[0].tables[0].rows[]; . as $r | any($b[]; . == $r))' \
      "$bundle/logs/${files[$i]}.json" >/dev/null 2>&1 \
      && pass "every row of $fx reaches logs/${files[$i]}.json" \
      || fail "rows of $fx do not reach logs/${files[$i]}.json"
    legacy="rest-$q.json"
    jq -e --slurpfile f "$FIXTURES/$legacy" '[.tables[0].rows[]] as $b
        | ($f[0].tables[0].rows | length) > 0 and all($f[0].tables[0].rows[]; . as $r | all($b[]; . != $r))' \
      "$bundle/logs/${files[$i]}.json" >/dev/null 2>&1 \
      && pass "no row of the legacy $legacy reaches logs/${files[$i]}.json" \
      || fail "a row of the legacy $legacy reaches logs/${files[$i]}.json"
  done
  for i in 0 2 4; do
    jq -e '(.tables[0].columns | map(.name) | index("ContainerAppName_s")) as $i
           | any(.tables[0].rows[]; .[$i] == "ca-frontend")' "$bundle/logs/${files[$i]}.json" >/dev/null 2>&1 \
      && pass "a ca-frontend row reaches logs/${files[$i]}.json" \
      || fail "no ca-frontend row in logs/${files[$i]}.json"
  done
  # q3 counts the backends on ERROR lines and the frontend on WARNING lines, not the reverse.
  got=$({ grep -F '"ERROR"' "$tmp/bin/.q3-query" 2>/dev/null || true; } | apps_in)
  [[ "$got" == "ca-api ca-workers" ]] && pass "q3 counts ERROR lines for ca-api and ca-workers" \
    || fail "q3's ERROR clause covers '$got', expected 'ca-api ca-workers'"
  got=$(grep -F 'ContainerAppName_s == "ca-frontend"' "$tmp/bin/.q3-query" 2>/dev/null || true)
  if [[ -n "$got" ]] && grep -qF '"WARN' <<<"$got" && ! grep -qF '"ERROR"' <<<"$got"; then
    pass "q3 counts ca-frontend on its warning lines"
  else
    fail "q3 does not count ca-frontend on warning lines: ${got:-no ca-frontend clause}"
  fi

  jq -e '.install.key_vault == "kv-masterly-x7k2q"' "$bundle/manifest.json" >/dev/null \
    && pass "vault named in the manifest" || fail "manifest install.key_vault is not the vault"
  jq -e '.jobs.completed_last_hour == 3' "$bundle/ops-metrics.json" >/dev/null \
    && pass "ops-metrics attached" || fail "ops-metrics.json not the fetched body"
  jq -e '[.items[] | select(.collected == false)] | length == 0' "$bundle/manifest.json" >/dev/null \
    && pass "manifest reports every item collected" || fail "manifest reports gaps on a clean run: $(jq -c '[.items[] | select(.collected == false) | .item]' "$bundle/manifest.json")"
  jq -e '.request_id == "req-fixture-0001"' "$bundle/manifest.json" >/dev/null \
    && pass "request id recorded" || fail "request id not in manifest"
  grep -q "Bearer CANARY-API-TOKEN-2e77" "$tmp/bin/.curl-headers" 2>/dev/null \
    && pass "the API token was sent (so its absence below is a real absence)" \
    || fail "curl was not handed the bearer token"
  jq -e '.actionGroups[0].receivers.email == 1 and .actionGroups[0].receivers.webhook == 1' "$bundle/alerts.json" >/dev/null \
    && pass "action-group receivers counted" || fail "receivers not counted in alerts.json"

  # Absence: every canary, in every file, including the script's own stdout and stderr.
  local canary hits
  for canary in "${CANARIES[@]}"; do
    hits=$(grep -rlF -- "$canary" "$bundle" "$tmp/stdout" "$tmp/stderr" 2>/dev/null || true)
    if [[ -z "$hits" ]]; then
      pass "absent: $canary"
    else
      fail "LEAKED: $canary in $(printf '%s' "$hits" | sed "s#$tmp/##g" | tr '\n' ' ')"
    fi
  done

  # --- The record-data class: present, flagged, and the operator told ---------------------
  # The reviewer's demonstration, turned into a standing assertion. A constraint violation
  # in the Postgres log stream carries attribute values, the script keeps it, and everything
  # here is about whether the script SAYS SO. If a future change starts deleting the line,
  # these fail too — which is correct: the claim and the behaviour must move together.
  local rc_canary
  for rc_canary in "${RECORD_DATA_CANARIES[@]}"; do
    if grep -qF -- "$rc_canary" "$bundle/logs/q6-postgres-logs.json" 2>/dev/null; then
      pass "record data reaches q6 as documented (so the flag below is a real flag): $rc_canary"
    else
      fail "the q6 fixture no longer seeds $rc_canary — the record-data assertions below are vacuous"
    fi
    if grep -qF -- "$rc_canary" "$bundle/manifest.json" "$bundle/README.txt" 2>/dev/null; then
      fail "the manifest or README quotes the record value $rc_canary instead of naming the file"
    else
      pass "the flag names the file, not the value: $rc_canary"
    fi
  done
  jq -e '.record_data.needs_line_by_line_review | index("logs/q6-postgres-logs.json")' \
    "$bundle/manifest.json" >/dev/null \
    && pass "manifest flags logs/q6-postgres-logs.json for line-by-line review" \
    || fail "manifest does not flag logs/q6-postgres-logs.json: $(jq -c '.record_data.needs_line_by_line_review' "$bundle/manifest.json" 2>/dev/null)"
  jq -e '.record_data.statement_text_found_in | index("logs/q6-postgres-logs.json")' \
    "$bundle/manifest.json" >/dev/null \
    && pass "manifest records that statement text was actually found in q6" \
    || fail "manifest's statement_text_found_in does not name q6: $(jq -c '.record_data.statement_text_found_in' "$bundle/manifest.json" 2>/dev/null)"
  grep -qF "logs/q6-postgres-logs.json   (statement text found here)" "$tmp/stdout" \
    && pass "the READ FIRST block escalates q6 to 'statement text found here'" \
    || fail "the READ FIRST block does not escalate q6 where the scan matched"
  # q4 was collected (--request-id) and its fixture carries no statement text. It is named
  # anyway: the list is "must be read", not "where the scan matched" (MAS-423).
  jq -e '.record_data.needs_line_by_line_review | index("logs/q4-request-trace.json")' \
    "$bundle/manifest.json" >/dev/null \
    && pass "a collected q4 is named for review although nothing in it matched" \
    || fail "q4 was collected but is not in needs_line_by_line_review: $(jq -c '.record_data.needs_line_by_line_review' "$bundle/manifest.json" 2>/dev/null)"
  jq -e '.record_data.statement_text_found_in | index("logs/q4-request-trace.json") | not' \
    "$bundle/manifest.json" >/dev/null \
    && pass "q4 is not claimed to carry statement text the scan did not find" \
    || fail "statement_text_found_in names q4, where the fixture carries no statement text"
  jq -e '.record_data.not_guaranteed_in | index("logs/q6-postgres-logs.json")' \
    "$bundle/manifest.json" >/dev/null \
    && pass "manifest names q6 as the exception to the record-data claim" \
    || fail "manifest's record_data does not name q6 as the exception"
  jq -e '.omits | test("record data|attribute value") | not' "$bundle/manifest.json" >/dev/null \
    && pass "manifest does not claim record data is omitted outright" \
    || fail "manifest's omits still claims record data or attribute values are omitted"
  grep -qF "q6-postgres-logs.json" "$tmp/stdout" "$tmp/stderr" \
    && pass "the run tells the operator which file to read line by line" \
    || fail "the run never names q6-postgres-logs.json on stdout or stderr"
  [[ $rc -eq 0 ]] && pass "statement echo warns, it does not refuse (exit 0)" \
    || fail "statement echo must warn, not refuse — exit was $rc"
  local bundle_mode
  # `ls -ld` on one known directory, for its mode string. `find -printf` is GNU-only and
  # `stat`'s format flag differs between GNU and BSD, so this is the portable reading of it;
  # the filename it would mishandle is never part of the answer.
  # shellcheck disable=SC2012
  bundle_mode=$(ls -ld "$bundle" | cut -c1-10)
  [[ "$bundle_mode" == "drwx------" ]] && pass "bundle directory is owner-only ($bundle_mode)" \
    || fail "bundle directory is $bundle_mode, expected drwx------"

  rm -rf "$tmp"
  [[ $failures -eq 0 ]]
}

scenario_refused() { # scenario_refused <script>
  local script="$1" tmp rc refused
  tmp=$(mktemp -d)
  make_fakes "$tmp/bin" "$FIXTURES" "rest-q3-with-dsn.json"
  rc=0
  PATH="$tmp/bin:$PATH" bash "$script" --subscription 00000000-0000-0000-0000-000000000000 \
    --out "$tmp/out" > "$tmp/stdout" 2> "$tmp/stderr" || rc=$?
  if [[ $rc -eq 3 ]]; then pass "a credential-bearing log line is refused (exit 3)"
  else fail "expected exit 3 on a credential-bearing log line, got $rc"; fi
  refused=$(find "$tmp/out" -maxdepth 1 -mindepth 1 -type d -name '*-REFUSED' | head -n1)
  if [[ -n "$refused" ]]; then pass "refused bundle kept under -REFUSED for local inspection"
  else fail "no -REFUSED directory left behind"; fi
  if grep -q "logs/q3-errors-by-logger.json:" "$tmp/stderr"; then pass "finding reported by file and line"
  else fail "stderr does not name logs/q3-errors-by-logger.json"; fi
  if grep -qF "CANARY-DSN-PASSWORD-6a0f" "$tmp/stderr" "$tmp/stdout"; then
    fail "the refusal printed the secret it refused"
  else pass "the refusal did not print the content"; fi
  if [[ -z "$(find "$tmp/out" -maxdepth 1 -mindepth 1 -type d ! -name '*-REFUSED')" ]]; then
    pass "no sendable bundle directory exists"
  else fail "a sendable bundle directory exists beside the refusal"; fi
  rm -rf "$tmp"
  [[ $failures -eq 0 ]]
}

# The same assertion idiom as scenario_clean, safe for the same reason: `pass` is a `printf`.
# shellcheck disable=SC2015
scenario_gaps() { # scenario_gaps <script> — no token, no request id: the manifest says so.
  local script="$1" tmp bundle rc
  tmp=$(mktemp -d)
  make_fakes "$tmp/bin" "$FIXTURES" "rest-q3-new-table.json"
  rc=0
  PATH="$tmp/bin:$PATH" bash "$script" --subscription 00000000-0000-0000-0000-000000000000 \
    --out "$tmp/out" > "$tmp/stdout" 2> "$tmp/stderr" || rc=$?
  [[ $rc -eq 0 ]] && pass "run without a token or request id still exits 0" || fail "exit $rc without token/request id"
  bundle=$(find "$tmp/out" -maxdepth 1 -mindepth 1 -type d | head -n1)
  jq -e '[.items[] | select(.collected == false) | .item] == ["logs:q4-request-trace", "ops-metrics"]' \
    "$bundle/manifest.json" >/dev/null && pass "manifest names exactly the two gaps" \
    || fail "manifest gaps: $(jq -c '[.items[] | select(.collected == false) | .item]' "$bundle/manifest.json")"
  [[ ! -e "$bundle/ops-metrics.json" && ! -e "$bundle/logs/q4-request-trace.json" ]] \
    && pass "no placeholder files for the gaps" || fail "placeholder file written for a gap"
  # Only a COLLECTED file is named for review: q4 was not, so the list is q6 alone. Naming a
  # file that is not there would send the operator looking for it.
  jq -e '.record_data.needs_line_by_line_review == ["logs/q6-postgres-logs.json"]' \
    "$bundle/manifest.json" >/dev/null \
    && pass "needs_line_by_line_review names the collected q6 and not the uncollected q4" \
    || fail "needs_line_by_line_review is not exactly [q6]: $(jq -c '.record_data.needs_line_by_line_review' "$bundle/manifest.json")"
  rm -rf "$tmp"
  [[ $failures -eq 0 ]]
}

# --- The heuristic's silence is not clearance (MAS-423) ------------------------------------
# A real Postgres error need not carry a STATEMENT: line, a DETAIL: Key (…) line or a
# PARAMETERS: line — a deadlock, a connection-slot exhaustion, a server whose
# log_min_error_statement is raised. The scan then matches nothing, and before MAS-423 that
# meant: `ok  no statement text found`, no READ FIRST block, and an empty
# needs_line_by_line_review — while README.txt told the operator to start with the files
# named there. An `ok` printed where an instruction belongs reads as clearance. This scenario
# runs such a fixture and asserts that q6 is named regardless, that the READ FIRST block
# prints, and that the `ok` line still prints, because it is a true statement about the scan.
# The same assertion idiom as scenario_clean, safe for the same reason: `pass` is a `printf`.
# shellcheck disable=SC2015
scenario_no_marker() { # scenario_no_marker <script>
  local script="$1" tmp bundle rc
  tmp=$(mktemp -d)
  make_fakes "$tmp/bin" "$FIXTURES" "rest-q3-new-table.json" "rest-q6-no-marker.json"
  rc=0
  PATH="$tmp/bin:$PATH" bash "$script" --subscription 00000000-0000-0000-0000-000000000000 \
    --out "$tmp/out" > "$tmp/stdout" 2> "$tmp/stderr" || rc=$?
  [[ $rc -eq 0 ]] && pass "a q6 with no statement marker still exits 0" || fail "exit $rc on the no-marker q6"
  bundle=$(find "$tmp/out" -maxdepth 1 -mindepth 1 -type d | head -n1)
  [[ -n "$bundle" ]] || { fail "no bundle directory written for the no-marker run"; rm -rf "$tmp"; return 1; }
  # The fixture is what it claims: a Postgres error reached q6, and none of the shapes the
  # scan looks for is in it. Otherwise everything below is vacuous.
  grep -qF "deadlock detected" "$bundle/logs/q6-postgres-logs.json" \
    && pass "the no-marker fixture's Postgres error reached q6" \
    || fail "the no-marker fixture no longer seeds a Postgres error into q6"
  if grep -qiE 'STATEMENT:|DETAIL:[[:space:]]*(Key[[:space:]]*\(|Failing row)|PARAMETERS:' "$bundle/logs/q6-postgres-logs.json"; then
    fail "the no-marker fixture carries a statement marker — this scenario no longer tests the heuristic's silence"
  else
    pass "the no-marker fixture carries no STATEMENT:, DETAIL: Key or PARAMETERS: line"
  fi
  jq -e '.record_data.needs_line_by_line_review | index("logs/q6-postgres-logs.json")' \
    "$bundle/manifest.json" >/dev/null \
    && pass "q6 is named for line-by-line review although no pattern matched" \
    || fail "q6 not named when no pattern matched: $(jq -c '.record_data.needs_line_by_line_review' "$bundle/manifest.json" 2>/dev/null)"
  jq -e '.record_data.statement_text_found_in == []' "$bundle/manifest.json" >/dev/null \
    && pass "statement_text_found_in is empty — the scan's own result is reported as it was" \
    || fail "statement_text_found_in claims a match the fixture does not carry: $(jq -c '.record_data.statement_text_found_in' "$bundle/manifest.json" 2>/dev/null)"
  grep -qF "no statement text found" "$tmp/stdout" \
    && pass "the 'ok  no statement text found' line still prints — it is true of the scan" \
    || fail "the scan's own 'no statement text found' line is gone"
  grep -qF "READ FIRST" "$tmp/stdout" \
    && pass "the READ FIRST block prints although the scan matched nothing" \
    || fail "no READ FIRST block on the no-marker run — the heuristic's silence reads as clearance again"
  grep -qF "(statement text found here)" "$tmp/stdout" \
    && fail "the READ FIRST block escalates a file where nothing matched" \
    || pass "the READ FIRST block does not escalate q6 where nothing matched"
  rm -rf "$tmp"
  [[ $failures -eq 0 ]]
}

# --- Provenance: the bundle may only name a version its own tree actually is -----------------
# `.tool` is the field a support engineer reads to learn what produced a bundle, on the channel
# ADR 0080 makes the primary one for a self-hosted install. It must name the version of the tree
# the script ran from. The release manifest's `latest` is a DIFFERENT fact — the newest
# published release — and the two disagree the moment anyone follows the runbook and clones
# `main`: a bundle stamped with a tag that does not contain the script that wrote it sends
# triage to the wrong source, which is the round trip this whole script exists to remove.
#
# Asserting that from inside this repository would be nearly vacuous — here the tag and the tree
# almost agree — so the script under test is STAGED into purpose-built module roots whose two
# possible answers are far apart: a MANIFEST.json naming a version the staged tree provably is
# not, beside a git tag this test chose. Three roots, because there are three real situations:
# a clone of the module, a copy with no git tree at all (extracted from the registry), and a
# copy vendored inside somebody else's repository, whose tags are not module versions.
PROVENANCE_TAG="v0.0.1-fixture"
PROVENANCE_MANIFEST_VERSION="99.99.99-manifest-not-this-tree"
PROVENANCE_OUTER_TAG="v7.7.7-outer-repo"

stage_module() { # stage_module <root> <script> — a module tree whose MANIFEST disagrees with it
  local root="$1" script="$2"
  mkdir -p "$root/scripts"
  cp "$script" "$root/scripts/diagnostic-bundle.sh"
  jq -n --arg v "$PROVENANCE_MANIFEST_VERSION" \
    '{schema_version: 1, module: "masterly-data/masterly/azurerm", latest: $v,
      releases: {($v): {date: "2000-01-01",
                        images: {api: "example.invalid/api:v0", frontend: "example.invalid/frontend:v0"}}}}' \
    > "$root/MANIFEST.json"
}

git_here() { # git_here <dir> <args...> — commits without depending on the runner's git identity
  local dir="$1"; shift
  git -C "$dir" -c user.email=test@example.invalid -c user.name="diagnostic bundle test" "$@"
}

run_staged() { # run_staged <root> <tmp> <label> — run the staged copy, echo its manifest's .tool
  local root="$1" tmp="$2" label="$3" manifest
  PATH="$tmp/bin:$PATH" bash "$root/scripts/diagnostic-bundle.sh" \
    --subscription 00000000-0000-0000-0000-000000000000 --out "$tmp/out-$label" \
    > "$tmp/stdout-$label" 2> "$tmp/stderr-$label" || true
  manifest=$(find "$tmp/out-$label" -name manifest.json -maxdepth 2 2>/dev/null | sort | head -n1)
  [[ -n "$manifest" ]] || return 1
  jq -r '.tool' "$manifest"
}

scenario_provenance() { # scenario_provenance <script>
  local script="$1" tmp tool
  tmp=$(mktemp -d)
  make_fakes "$tmp/bin" "$FIXTURES" "rest-q3-new-table.json"

  # (a) The module's own git tree. The tag is the answer; the manifest is not consulted.
  stage_module "$tmp/clone" "$script"
  git -c init.defaultBranch=main init -q "$tmp/clone"
  git_here "$tmp/clone" add -A
  git_here "$tmp/clone" commit -q -m "staged module"
  git_here "$tmp/clone" tag "$PROVENANCE_TAG"
  if tool=$(run_staged "$tmp/clone" "$tmp" clone); then
    if [[ "$tool" == *"$PROVENANCE_TAG"* ]]; then
      pass "provenance names the version of the tree the script ran from ($tool)"
    else
      fail "manifest .tool does not name the tree's own tag $PROVENANCE_TAG: $tool"
    fi
    if [[ "$tool" == *"$PROVENANCE_MANIFEST_VERSION"* ]]; then
      fail "manifest .tool names $PROVENANCE_MANIFEST_VERSION, the release manifest's version, which this tree is NOT: $tool"
    else
      pass "provenance does not name the release manifest's version, which the tree is not"
    fi
  else
    fail "no manifest.json written by the staged clone — the provenance assertions are vacuous"
  fi

  # (b) No git tree — a module extracted from the registry. The manifest is the only evidence
  # there is, so the field may repeat it, but it must attribute it: an unattributed version
  # reads as a fact established about the tree, which is the defect this scenario exists for.
  stage_module "$tmp/extracted" "$script"
  if tool=$(run_staged "$tmp/extracted" "$tmp" extracted); then
    if [[ "$tool" != *"$PROVENANCE_MANIFEST_VERSION"* ]]; then
      pass "with no git tree the field claims no version of its own: $tool"
    elif [[ "$tool" == *MANIFEST.json* ]]; then
      pass "with no git tree the manifest's version is attributed to the manifest: $tool"
    else
      fail "manifest .tool states $PROVENANCE_MANIFEST_VERSION as the tree's version with no evidence for it: $tool"
    fi
  else
    fail "no manifest.json written by the extracted copy"
  fi

  # (c) Vendored inside somebody else's repository. That repository's tags are its versions,
  # not this module's, and a customer who tags their infrastructure repo with a semver would
  # otherwise see it stamped on a Masterly bundle.
  stage_module "$tmp/outer/vendor/masterly" "$script"
  git -c init.defaultBranch=main init -q "$tmp/outer"
  git_here "$tmp/outer" add -A
  git_here "$tmp/outer" commit -q -m "vendored"
  git_here "$tmp/outer" tag "$PROVENANCE_OUTER_TAG"
  if tool=$(run_staged "$tmp/outer/vendor/masterly" "$tmp" vendored); then
    if [[ "$tool" == *"$PROVENANCE_OUTER_TAG"* ]]; then
      fail "manifest .tool reports the enclosing repository's tag $PROVENANCE_OUTER_TAG as a module version: $tool"
    else
      pass "a vendored copy is not stamped with the enclosing repository's tag: $tool"
    fi
  else
    fail "no manifest.json written by the vendored copy"
  fi

  rm -rf "$tmp"
  [[ $failures -eq 0 ]]
}

run_suite() { # run_suite <script> — all scenarios; non-zero if any assertion failed
  failures=0
  scenario_clean "$1" || true
  scenario_refused "$1" || true
  scenario_gaps "$1" || true
  scenario_no_marker "$1" || true
  scenario_provenance "$1" || true
  [[ $failures -eq 0 ]]
}

# --- Self-test: break the script, and insist the suite notices ----------------------------
# The `$` in the lists below belongs to the text being matched, not to this shell: `exprs` are
# sed programs whose `\$` matches a dollar in the script under test, and `gones` are literal
# fragments of that script. Single quotes are what makes them literal, which is the point.
# shellcheck disable=SC2016
selftest() {
  local tmp broken n rc total=0
  tmp=$(mktemp -d)
  # Three parallel lists: what the break is, the sed that introduces it, and a string that
  # must NOT survive it (proof the sed changed the copy rather than missing its target).
  local descs=(
    'keep every env value (allow-list bypassed)'
    'keep secret values (names-only projection dropped)'
    'refusal gate disabled'
    'statement-echo warning disabled (record data reaches the bundle unflagged)'
    'pattern scan disabled (a found statement is no longer escalated)'
    'review list seeded from the scan alone (a collected q6 with no marker goes unnamed)'
    'provenance taken from the release manifest when the tree could answer'
    'the q1..q4 union reads the legacy console-log table instead of the resource-specific one'
    'the q5 union reads the legacy system-log table instead of the resource-specific one'
    'ca-frontend dropped from the app list q1, q3 and q5 filter on'
    'q3 counts ca-frontend on ERROR lines instead of warning lines'
    'q6 no longer reads PGSQLServerLogs'
    'q6 no longer reads the older rows in AzureDiagnostics'
    'q6 reads every server in PGSQLServerLogs'
    'q6 reads every server in AzureDiagnostics'
    'q6 exports a detail column'
  )
  local exprs=(
    's/elif (\.name as \$n | \$allow | index(\$n)) != null then/elif true then/'
    's/secrets: \[\.properties\.configuration\.secrets\[\]? | \.name\]/secrets: [.properties.configuration.secrets[]?]/'
    's/^if \[\[ -n "\$findings" \]\]; then$/if false; then/'
    's/^REVIEW_FILES=\$(printf/REVIEW_FILES=""; : $(printf/'
    's/^MATCHED_FILES=\$(printf/MATCHED_FILES=""; : $(printf/'
    's/^  \[\[ -s "\$BUNDLE\/\$f" \]\] && REVIEW_FILES=/  false \&\& REVIEW_FILES=/'
    's/^git_root=\$(git -C "\$module_root" rev-parse --show-toplevel .*$/git_root=""/'
    's/(ContainerAppConsoleLogs | project/(ContainerAppConsoleLogs_CL | project/'
    's/(ContainerAppSystemLogs | project/(ContainerAppSystemLogs_CL | project/'
    's/^ALL_APPS_KQL=\$(kql_names .*$/ALL_APPS_KQL=$BACKEND_APPS_KQL/'
    's/toupper(level) in ("WARN", "WARNING")/level == "ERROR"/'
    's/^  (PGSQLServerLogs$/  (OtherLogs/'
    's/^  (AzureDiagnostics$/  (OtherLogs/'
    's/^   | where _ResourceId endswith "\/flexibleServers\/.*$/   | where true/'
    's/^   | where column_ifexists("LogicalServerName_s".*$/   | where true/'
    's/^| project TimeGenerated, Resource, Message$/| project TimeGenerated, Resource, Detail, Message/'
  )
  local gones=(
    'index($n)) != null then'
    'secrets[]? | .name]'
    'if [[ -n "$findings" ]]; then'
    'REVIEW_FILES=$(printf'
    'MATCHED_FILES=$(printf'
    '[[ -s "$BUNDLE/$f" ]] && REVIEW_FILES='
    'git_root=$(git -C "$module_root" rev-parse'
    '(ContainerAppConsoleLogs | project'
    '(ContainerAppSystemLogs | project'
    'ALL_APPS_KQL=$(kql_names'
    'toupper(level) in ("WARN", "WARNING")'
    '  (PGSQLServerLogs'
    '  (AzureDiagnostics'
    '_ResourceId endswith "/flexibleServers/'
    'column_ifexists("LogicalServerName_s"'
    '| project TimeGenerated, Resource, Message'
  )
  for n in "${!exprs[@]}"; do
    total=$((total + 1))
    broken="$tmp/broken-$total.sh"
    sed -e "${exprs[$n]}" "$SCRIPT" > "$broken"
    if grep -qF -- "${gones[$n]}" "$broken"; then
      printf '  FAIL    selftest %d (%s): the break did not change the script — stale sed\n' "$total" "${descs[$n]}"
      rm -rf "$tmp"; return 1
    fi
    rc=0
    run_suite "$broken" > "$tmp/suite-$total.log" 2>&1 || rc=$?
    if [[ $rc -ne 0 ]]; then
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

command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 1; }
# git is required by the provenance scenario, which stages module trees to tell a tree's own
# version apart from the release manifest's. Refused rather than skipped: a scenario that
# quietly does not run is the failure mode --selftest exists to make impossible.
command -v git >/dev/null 2>&1 || { echo "git is required" >&2; exit 1; }

if [[ "${1:-}" == "--selftest" ]]; then
  echo "== selftest: a broken script must fail this suite"
  selftest
  exit $?
fi

echo "== diagnostic bundle: no secrets, credentials or key material; record data flagged where"
echo "                      it is not guaranteed absent (logs/q6, logs/q4)"
if run_suite "$SCRIPT"; then
  echo "== all assertions passed"
  exit 0
else
  echo "== $failures assertion(s) FAILED"
  exit 1
fi
