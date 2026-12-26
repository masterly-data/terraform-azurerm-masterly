#!/usr/bin/env bash
# Diagnostic bundle for a Masterly self-hosted install — the one action behind "Before you
# contact us" (https://masterlydata.com/docs/self-hosted/operations/#before-you-contact-us).
#
# It collects, from YOUR subscription and YOUR Log Analytics workspace, what a support
# conversation with Masterly starts from: the images actually running, boot posture per
# revision, backend errors and frontend warnings by logger, one request end to end (with
# --request-id), revision provisioning failures, the starter server's Postgres logs, the Key
# Vault operations that failed, the apps' configuration STATE, and the alert set. It writes all
# of it to a directory you read before you send it.
#
# The app log queries, and which apps each one covers:
#   q1 running images         ca-api, ca-workers, ca-frontend
#   q2 boot posture           ca-api, ca-workers
#   q3 errors by logger       ERROR lines from ca-api and ca-workers, WARNING lines from ca-frontend
#   q4 request trace          ca-api, ca-workers
#   q5 revision failures      ca-api, ca-workers, ca-frontend
# q1..q4 read the console logs (ContainerAppConsoleLogs) and q5 the system logs
# (ContainerAppSystemLogs); the columns keep the names the exported files have always had.
#
# What it never carries, by construction rather than by care:
#   * no secret values — Container App secrets are listed by NAME only, and an environment
#     variable's value is copied only when its name is on the allow-list below (the install's
#     mode, ids, bindings and endpoints); every other value is omitted, not masked;
#   * no credential of yours — the API token for /v1/ops/metrics is read from the
#     environment, sent once, and written nowhere;
#   * nothing read from a database or from an API that serves records — this script queries
#     Azure Resource Manager, Log Analytics and /v1/ops/metrics, and none of those return
#     master data.
#
# Record data: guaranteed for the application's own log lines, NOT for logs/q6.
#   The app queries (q1..q3, q5) export lines the apps already redact at the formatter —
#   identifiers, counts and durations — and q7 summarises the vault's audit log (AZKVAuditLogs)
#   to operation names, result codes and counts. logs/q6-postgres-logs.json is a different
#   thing: it is the starter Postgres server's OWN log stream (PGSQLServerLogs, and
#   AzureDiagnostics for rows from before the log moved), which no Masterly formatter touches.
#   q6 takes the time, the server's name and the message, never the columns that carry a
#   constraint violation's values. But the message is the server's own text: a failing
#   statement is logged with its text, and a statement carrying a literal value carries it
#   there; and a server that is not set to TERSE errors, because the module's setting has not
#   been applied or has been changed, also puts a violation's conflicting values on a DETAIL:
#   line in it — so q6 CAN echo attribute values from your data. logs/q4-request-trace.json
#   projects an exception string, which carries the same text when the error came from the
#   database.
#   The script flags those files by name at the end of the run and in manifest.json, and asks
#   you to read them line by line before you send the bundle. It does not delete them: the
#   Postgres log stream is often the only place an incident's cause is visible.
#
# Before it finishes it scans everything it wrote for secret-shaped content (a URL with
# credentials, a JWT, a private key, a key=value that looks like a password) and REFUSES to
# hand over a bundle that trips the scan — that is the last line, not the first. Statement
# echo is a WARNING, not a refusal: refusing a legitimate diagnostic line would make the tool
# useless in the incident it exists to shorten. The scan, the allow-list and the warning are
# exercised by tests/diagnostic_bundle_test.sh, which is what makes the sentences above
# checkable rather than hopeful.
#
# READ-ONLY. Nothing is sent anywhere: this is an export you perform, not reporting the
# install performs. Masterly cannot run it, cannot fetch its output, and receives it only
# when you attach it to a message.
#
# Every item is initialised to "not collected" and only cleared by a command that succeeds,
# so an az error or a denied permission reports as a gap in manifest.json — never as a
# silently empty file. Exit 0 when the bundle was written; 3 when it was refused.
# Usage: ./scripts/diagnostic-bundle.sh --help

set -euo pipefail

SUBSCRIPTION=""
NAME_PREFIX="masterly"
REQUEST_ID=""
SINCE="PT24H"
API_URL=""
OPS_METRICS_FILE=""
OUT_PARENT="."

usage() {
  cat <<'EOF'
Usage: diagnostic-bundle.sh --subscription <id> [options]

  --subscription <id>     The subscription the install runs in (required)
  --name-prefix <slug>    The module's name_prefix (default: masterly) — resolves
                          rg-<prefix>-aca, rg-<prefix>-data, aca-<prefix>, log-<prefix>
  --request-id <id>       X-Request-Id of the failing call — adds the end-to-end trace (Q4)
  --since <ISO 8601>      Window for errors, the request trace and Postgres logs
                          (default: PT24H). Boot posture and revision failures always
                          look back P7D; running images PT2H.
  --api-url <https://…>   Also fetch GET /v1/ops/metrics from the API's URL, with the bearer
                          token in the MASTERLY_API_TOKEN environment variable. The api is
                          reachable from a workstation only with api_ingress_external =
                          true, or from inside the VNet. The token is sent once, never written.
  --ops-metrics <file>    Attach an /v1/ops/metrics body you already fetched, instead.
  --out <dir>             Where to write the bundle directory (default: current directory)
  --help

Read the bundle before you send it. Then attach it to support@masterlydata.com.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subscription) SUBSCRIPTION="${2:-}";      shift 2 ;;
    --name-prefix)  NAME_PREFIX="${2:-}";       shift 2 ;;
    --request-id)   REQUEST_ID="${2:-}";        shift 2 ;;
    --since)        SINCE="${2:-}";             shift 2 ;;
    --api-url)      API_URL="${2:-}";           shift 2 ;;
    --ops-metrics)  OPS_METRICS_FILE="${2:-}";  shift 2 ;;
    --out)          OUT_PARENT="${2:-}";        shift 2 ;;
    --help)         usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$SUBSCRIPTION" ]] || { usage >&2; exit 2; }
[[ "$SINCE" =~ ^P(T?[0-9]+[DHMS])+$ ]] || {
  echo "--since must be an ISO 8601 duration such as PT6H or P3D" >&2; exit 2
}
if [[ -n "$API_URL" && -n "$OPS_METRICS_FILE" ]]; then
  echo "give --api-url or --ops-metrics, not both" >&2; exit 2
fi
if [[ -n "$API_URL" && -z "${MASTERLY_API_TOKEN:-}" ]]; then
  echo "--api-url needs the bearer token in MASTERLY_API_TOKEN (an environment variable," >&2
  echo "not an argument — arguments are visible to every process on the machine)." >&2
  exit 2
fi

# --- Names the module fixes per install (main.tf, environment.tf, workers.tf) -------------------------
RG_ACA="rg-${NAME_PREFIX}-aca"
RG_DATA="rg-${NAME_PREFIX}-data"
ACA_ENV="aca-${NAME_PREFIX}"
WORKSPACE="log-${NAME_PREFIX}"
# The one list of app names. Every app filter in the log queries below is built from it, so a
# query cannot name an app the module does not create, or quietly miss one it does.
APPS=(ca-api ca-workers ca-frontend)
# By position in APPS: the two apps that run the api image, and write the JSON log envelope
# q2..q4 parse, and the frontend.
BACKEND_APPS=("${APPS[0]}" "${APPS[1]}")
FRONTEND_APP="${APPS[2]}"

# Environment variables whose VALUE is copied into the bundle. Everything else the apps
# carry is listed by name only. The rule for adding one: it must be configuration state a
# diagnosis turns on — a mode, an id, a binding, an endpoint — and never a person's address,
# a credential, or material that only makes sense next to a credential.
ENV_VALUE_ALLOWLIST='[
  "MASTERLY_MODE", "MASTERLY_REGION", "MASTERLY_ORG_ID", "MASTERLY_INSTALL_ID",
  "MASTERLY_ALLOWED_REGIONS", "MASTERLY_CONTROLPLANE_STORE", "MASTERLY_SECRET_STORE",
  "MASTERLY_SESSION_REGISTRY", "MASTERLY_IDENTITY_BINDING", "MASTERLY_IDP_BINDING",
  "MASTERLY_ALLOW_DEV_BINDING", "MASTERLY_BUS_BINDING", "MASTERLY_SERVICEBUS_NAMESPACE",
  "MASTERLY_SERVICEBUS_QUEUE", "MASTERLY_INPROCESS_WORKER", "MASTERLY_API_BASE_URL",
  "MASTERLY_KEYVAULT_URL", "MASTERLY_AUDIT_KEYVAULT_URL", "MASTERLY_DELIVERY_KEYVAULT_URL",
  "MASTERLY_ERASURE_KEYVAULT_URL", "MASTERLY_ACS_ENDPOINT",
  "MASTERLY_OIDC_ALLOWED_ISSUERS", "MASTERLY_OIDC_AUDIENCE", "MASTERLY_OIDC_JWKS_URI", "MASTERLY_OIDC_AUTHORITY",
  "MASTERLY_OIDC_REDIRECT_URI", "MASTERLY_OIDC_SCOPES", "MASTERLY_LICENSE_ISSUER_URL",
  "MASTERLY_TELEMETRY_URL", "MASTERLY_ERASURE_BACKUP_RETENTION_DAYS"
]'

# --- Output helpers -------------------------------------------------------------------
say()   { printf '%s\n' "$*"; }
item()  { printf '  %-8s %s\n' "$1" "$2"; }
head2() { printf '\n== %s\n' "$*"; }
rel()   { printf '%s' "${1#"$BUNDLE"/}"; }  # a path as the bundle's reader sees it, never the operator's home directory

# Each collected item is recorded in manifest.json as collected true/false with a reason,
# so the reader can tell a quiet install from a permission that was denied.
MANIFEST_ITEMS="[]"
record() { # record <item> <collected true|false> <detail>
  MANIFEST_ITEMS=$(jq -c --arg i "$1" --argjson c "$2" --arg d "$3" \
    '. + [{"item": $i, "collected": $c, "detail": $d}]' <<<"$MANIFEST_ITEMS")
  if [[ "$2" == "true" ]]; then item "ok" "$1 — $3"; else item "MISSING" "$1 — $3"; fi
}

# --- 0. Tooling and access. Hard exit: nothing below is meaningful without it. ---------
head2 "Tooling and access"
for tool in az jq; do
  command -v "$tool" >/dev/null 2>&1 || { say "  FAIL    $tool is not on PATH." >&2; exit 1; }
done
account_state="UNKNOWN"
account_state=$(az account show --subscription "$SUBSCRIPTION" --query state -o tsv 2>/dev/null) \
  || account_state="UNKNOWN"
if [[ "$account_state" != "Enabled" ]]; then
  say "  FAIL    cannot read subscription $SUBSCRIPTION (state: $account_state)." >&2
  say "          Run 'az login' and confirm the subscription id and your tenant." >&2
  exit 1
fi
item "ok" "subscription $SUBSCRIPTION is readable and Enabled"

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
BUNDLE="${OUT_PARENT%/}/masterly-diagnostics-${NAME_PREFIX}-${STAMP}"
# Owner-only from the first byte. The bundle can hold a Postgres log line echoing a failing
# statement (see the header), so a world-readable directory on a shared workstation would
# widen the disclosure this script exists to keep narrow. umask before mkdir, not chmod
# after, so no file is ever briefly readable.
umask 077
mkdir -p "$BUNDLE/apps" "$BUNDLE/logs"
chmod 700 "$BUNDLE" "$BUNDLE/apps" "$BUNDLE/logs"
item "ok" "writing to $BUNDLE (owner-only, mode 700)"

# azj <item> <outfile> <jq filter> -- <az args…>
# Runs an az command with JSON output, projects it through the jq filter, and writes the
# result. The projection is the redaction: only what the filter names reaches the file.
azj() {
  local item_name="$1" outfile="$2" filter="$3"; shift 3
  if [[ "${1:-}" == "--" ]]; then shift; fi
  local raw
  if raw=$(az "$@" --subscription "$SUBSCRIPTION" -o json 2>/dev/null) && [[ -n "$raw" ]]; then
    if jq --argjson allow "$ENV_VALUE_ALLOWLIST" "$filter" <<<"$raw" > "$outfile" 2>/dev/null; then
      record "$item_name" true "$(rel "$outfile")"
      return 0
    fi
  fi
  rm -f "$outfile"
  record "$item_name" false "az ${1:-} ${2:-} failed or returned nothing — check your access to $RG_ACA / $RG_DATA"
  return 1
}

# --- 1. The install's shape --------------------------------------------------------------
head2 "Install"

# Which data plane: the starter server exists only when the module provisioned it; on BYO-DB
# the data group holds Redis and the vault but no psql-<prefix>-* server.
POSTGRES_NAME=""
DATA_PLANE="unknown"
pg_list="ERROR"
pg_list=$(az postgres flexible-server list -g "$RG_DATA" --subscription "$SUBSCRIPTION" \
            --query "[?starts_with(name, 'psql-${NAME_PREFIX}-')].name" -o tsv 2>/dev/null) \
  || pg_list="ERROR"
if [[ "$pg_list" == "ERROR" ]]; then
  record "data-plane" false "could not list Postgres servers in $RG_DATA"
elif [[ -z "$pg_list" ]]; then
  DATA_PLANE="byo-db"
  record "data-plane" true "BYO-DB (no starter server in $RG_DATA)"
else
  POSTGRES_NAME=$(printf '%s\n' "$pg_list" | head -n1)
  DATA_PLANE="starter-postgres"
  record "data-plane" true "starter server $POSTGRES_NAME"
fi

# The vault exists only with enable_key_vault. Its name is kv-<first 14 characters of the
# prefix>-<suffix> (keyvault.tf), so the prefix is truncated the same way here.
KEY_VAULT_NAME=""
kv_list="ERROR"
kv_list=$(az keyvault list -g "$RG_DATA" --subscription "$SUBSCRIPTION" \
            --query "[?starts_with(name, 'kv-${NAME_PREFIX:0:14}-')].name" -o tsv 2>/dev/null) \
  || kv_list="ERROR"
if [[ "$kv_list" == "ERROR" ]]; then
  record "key-vault" false "could not list key vaults in $RG_DATA"
elif [[ -z "$kv_list" ]]; then
  record "key-vault" true "no vault in $RG_DATA (enable_key_vault = false)"
else
  KEY_VAULT_NAME=$(printf '%s\n' "$kv_list" | head -n1)
  record "key-vault" true "vault $KEY_VAULT_NAME"
fi

# The workspace's customer id is what the query API addresses; the resource id is what the
# diagnostic settings point at. Both are identifiers.
WORKSPACE_CUSTOMER_ID=""
WORKSPACE_CUSTOMER_ID=$(az monitor log-analytics workspace show -g "$RG_ACA" -n "$WORKSPACE" \
  --subscription "$SUBSCRIPTION" --query customerId -o tsv 2>/dev/null) || WORKSPACE_CUSTOMER_ID=""
if [[ -n "$WORKSPACE_CUSTOMER_ID" ]]; then
  record "workspace" true "$WORKSPACE ($WORKSPACE_CUSTOMER_ID)"
else
  record "workspace" false "cannot read $WORKSPACE in $RG_ACA — the log queries below will be skipped"
fi

azj "environment" "$BUNDLE/environment.json" '{
  name: .name, location: .location,
  provisioningState: .properties.provisioningState,
  defaultDomain: .properties.defaultDomain,
  staticIp: .properties.staticIp,
  internal: .properties.vnetConfiguration.internal,
  infrastructureSubnetId: .properties.vnetConfiguration.infrastructureSubnetId,
  peerTrafficEncryption: .properties.peerTrafficConfiguration.encryption.enabled,
  logsDestination: .properties.appLogsConfiguration.destination,
  workloadProfiles: [.properties.workloadProfiles[]? | {name, workloadProfileType}]
}' -- containerapp env show -g "$RG_ACA" -n "$ACA_ENV" || true

if [[ -n "$POSTGRES_NAME" ]]; then
  azj "postgres" "$BUNDLE/postgres.json" '{
    name: .name, location: .location, state: .state, version: .version,
    sku: .sku, storage: {storageSizeGb: .storage.storageSizeGb, tier: .storage.tier,
                         autoGrow: .storage.autoGrow},
    highAvailability: .highAvailability, backup: .backup,
    availabilityZone: .availabilityZone, publicNetworkAccess: .network.publicNetworkAccess,
    fullyQualifiedDomainName: .fullyQualifiedDomainName
  }' -- postgres flexible-server show -g "$RG_DATA" -n "$POSTGRES_NAME" || true
fi

# --- 2. The apps: configuration state, revisions, replicas -------------------------------
head2 "Container Apps"
for app in "${APPS[@]}"; do
  # The filter is a jq program: `$allow` and `$n` are jq's own, bound by --argjson and by
  # `.name as $n`, and the single quotes are what keeps the shell from touching them.
  # shellcheck disable=SC2016
  azj "app:$app" "$BUNDLE/apps/$app.json" '
    def env_entry:
      if .secretRef != null then {name, source: "secret", secret_name: .secretRef}
      elif (.name as $n | $allow | index($n)) != null then {name, source: "plain", value}
      else {name, source: "plain", value_omitted: true} end;
    {
      name: .name, location: .location,
      provisioningState: .properties.provisioningState,
      runningStatus: .properties.runningStatus,
      latestRevisionName: .properties.latestRevisionName,
      latestReadyRevisionName: .properties.latestReadyRevisionName,
      identity: {type: .identity.type,
                 userAssigned: [(.identity.userAssignedIdentities // {}) | keys[]]},
      configuration: {
        activeRevisionsMode: .properties.configuration.activeRevisionsMode,
        ingress: (.properties.configuration.ingress | if . == null then null else {
          external, targetPort, transport, allowInsecure,
          ipSecurityRestrictions: ((.ipSecurityRestrictions // []) | length),
          traffic: [.traffic[]? | {revisionName, latestRevision, weight}]
        } end),
        registries: [.properties.configuration.registries[]? |
          {server, auth: (if .identity != null and .identity != "" then "managed-identity"
                          else "credential" end)}],
        secrets: [.properties.configuration.secrets[]? | .name]
      },
      template: {
        revisionSuffix: .properties.template.revisionSuffix,
        scale: {minReplicas: .properties.template.scale.minReplicas,
                maxReplicas: .properties.template.scale.maxReplicas},
        containers: [.properties.template.containers[] | {
          name, image, resources,
          probes: [.probes[]? | {type, path: (.httpGet.path // null),
                                 periodSeconds, failureThreshold}],
          env: [.env[]? | env_entry]
        }]
      }
    }' -- containerapp show -g "$RG_ACA" -n "$app" || continue

  azj "revisions:$app" "$BUNDLE/apps/$app.revisions.json" '[.[] | {
    name, createdTime: .properties.createdTime, active: .properties.active,
    provisioningState: .properties.provisioningState,
    healthState: .properties.healthState, runningState: .properties.runningState,
    trafficWeight: .properties.trafficWeight, replicas: .properties.replicas,
    images: [.properties.template.containers[]? | .image],
    lastActiveTime: .properties.lastActiveTime
  }]' -- containerapp revision list -g "$RG_ACA" -n "$app" || true

  # Replicas of the latest revision: the "running but never ready" state the alerts cannot
  # see (README, "What the alerts detect, and what they do not") is visible here.
  azj "replicas:$app" "$BUNDLE/apps/$app.replicas.json" '[.[] | {
    name, createdTime: .properties.createdTime, runningState: .properties.runningState,
    containers: [.properties.containers[]? | {name, ready, started, restartCount,
                                              runningState, runningStateDetails}]
  }]' -- containerapp replica list -g "$RG_ACA" -n "$app" || true
done

# --- 3. Alerts: what exists, and whether anything is listening -------------------------
head2 "Alerts"
alerts="[]"
alerts_ok=true
for rg in "$RG_ACA" "$RG_DATA"; do
  part="ERROR"
  part=$(az monitor metrics alert list -g "$rg" --subscription "$SUBSCRIPTION" -o json 2>/dev/null) \
    || part="ERROR"
  if [[ "$part" == "ERROR" ]]; then alerts_ok=false; continue; fi
  alerts=$(jq -c --arg rg "$rg" --argjson add "$part" '. + [$add[] | {
    resourceGroup: $rg, name, enabled, severity, windowSize, evaluationFrequency,
    actions: ((.actions // []) | length), scopes: ((.scopes // []) | length)
  }]' <<<"$alerts")
done
# Scheduled query rules (the postgres-silent alert) — listed by name through the generic
# resource list, which needs no CLI extension.
sqr="ERROR"
sqr=$(az resource list -g "$RG_ACA" --resource-type Microsoft.Insights/scheduledQueryRules \
        --subscription "$SUBSCRIPTION" --query "[].name" -o json 2>/dev/null) || sqr="ERROR"
[[ "$sqr" == "ERROR" ]] && { sqr="[]"; alerts_ok=false; }
ags="ERROR"
ags=$(az monitor action-group list -g "$RG_ACA" --subscription "$SUBSCRIPTION" -o json 2>/dev/null) \
  || ags="ERROR"
if [[ "$ags" == "ERROR" ]]; then
  ags="[]"; alerts_ok=false
else
  # Receivers are COUNTED by kind, never listed: an address is a person's, not a diagnosis.
  ags=$(jq -c '[.[] | {name, enabled,
    receivers: {email: ((.emailReceivers // []) | length), sms: ((.smsReceivers // []) | length),
                webhook: ((.webhookReceivers // []) | length),
                other: (((.armRoleReceivers // []) + (.azureFunctionReceivers // []) +
                         (.logicAppReceivers // []) + (.eventHubReceivers // [])) | length)}}]' <<<"$ags")
fi
jq -n --argjson metricAlerts "$alerts" --argjson scheduledQueryRules "$sqr" --argjson actionGroups "$ags" \
  '{metricAlerts: $metricAlerts, scheduledQueryRules: $scheduledQueryRules, actionGroups: $actionGroups}' \
  > "$BUNDLE/alerts.json"
if $alerts_ok; then
  record "alerts" true "alerts.json"
else
  record "alerts" false "partial — one or more alert listings failed; alerts.json holds what was readable"
fi

# --- 4. Log Analytics: the six published queries, and the vault's failed operations --------
# Through the query REST API with az rest — part of the core CLI, so it needs no extension
# that a locked-down workstation may not be allowed to install. Each answer is written as the
# API returns it: {"tables": [{"name", "columns": [...], "rows": [...]}]}.
head2 "Log Analytics"
LOGS_URL="https://api.loganalytics.azure.com/v1/workspaces/${WORKSPACE_CUSTOMER_ID}/query"

kql() { # kql <item> <outfile> <timespan> <query>
  local item_name="$1" outfile="$2" timespan="$3" query="$4" body out
  if [[ -z "$WORKSPACE_CUSTOMER_ID" ]]; then
    record "$item_name" false "skipped — workspace unreadable"; return 0
  fi
  body=$(jq -n --arg q "$query" --arg t "$timespan" '{query: $q, timespan: $t}')
  if out=$(az rest --method post --url "$LOGS_URL" --resource "https://api.loganalytics.io" \
             --headers "Content-Type=application/json" --body "$body" -o json 2>/dev/null) \
     && jq -e '.tables' <<<"$out" >/dev/null 2>&1; then
    jq '{tables: [.tables[] | {name, columns, rows}]}' <<<"$out" > "$outfile"
    local rows
    rows=$(jq '[.tables[].rows | length] | add // 0' "$outfile")
    record "$item_name" true "$(rel "$outfile") ($rows rows, $timespan)"
  else
    rm -f "$outfile"
    record "$item_name" false "query failed — Log Analytics Reader on $WORKSPACE is what it needs"
  fi
}

# kql_names <app>... — the apps as the inside of a KQL `in (...)` list: "ca-api", "ca-workers"
kql_names() {
  local out="" app
  for app in "$@"; do out="${out:+$out, }\"$app\""; done
  printf '%s' "$out"
}
BACKEND_APPS_KQL=$(kql_names "${BACKEND_APPS[@]}")
ALL_APPS_KQL=$(kql_names "${APPS[@]}")

# The apps' logs are in the resource-specific tables, ContainerAppConsoleLogs and
# ContainerAppSystemLogs, which the diagnostic setting on the Container Apps environment
# writes. q1..q5 read them through one union each:
#
#   * `isfuzzy=true` drops a table that does not exist. A workspace only has the tables that
#     have received data.
#   * The empty `datatable` anchor keeps the union valid when the table does not exist yet. A
#     fuzzy union whose only remaining operand is missing fails with SEM0104 instead of
#     returning nothing. diagnostics.tf uses the same anchor, and explains it there.
#   * The table's columns are renamed to the names the exported files have always carried
#     (ContainerAppName to ContainerAppName_s, and so on).
CONSOLE_LOGS='union isfuzzy=true
  (datatable(TimeGenerated:datetime, ContainerAppName_s:string, RevisionName_s:string,
             ContainerImage_s:string, Log_s:string)[]),
  (ContainerAppConsoleLogs | project TimeGenerated, ContainerAppName_s = ContainerAppName,
                                     RevisionName_s = RevisionName,
                                     ContainerImage_s = ContainerImage, Log_s = Log)'
SYSTEM_LOGS='union isfuzzy=true
  (datatable(TimeGenerated:datetime, ContainerAppName_s:string, RevisionName_s:string,
             Log_s:string)[]),
  (ContainerAppSystemLogs | project TimeGenerated, ContainerAppName_s = ContainerAppName,
                                    RevisionName_s = RevisionName, Log_s = Log)'

kql "logs:q1-running-images" "$BUNDLE/logs/q1-running-images.json" "PT2H" "
$CONSOLE_LOGS"'
| where ContainerAppName_s in ('"$ALL_APPS_KQL"')
| summarize arg_max(TimeGenerated, RevisionName_s, ContainerImage_s) by ContainerAppName_s'

kql "logs:q2-boot-posture" "$BUNDLE/logs/q2-boot-posture.json" "P7D" "
$CONSOLE_LOGS"'
| where ContainerAppName_s in ('"$BACKEND_APPS_KQL"')
| where Log_s has "starting: mode="
| extend b = parse_json(Log_s)
| project TimeGenerated, ContainerAppName_s, RevisionName_s, ContainerImage_s,
          service = tostring(b.service), mode = tostring(b.mode),
          install_id = tostring(b.install_id),
          controlplane_store = tostring(b.controlplane_store),
          secret_store = tostring(b.secret_store),
          session_registry = tostring(b.session_registry),
          bus_binding = tostring(b.bus_binding)
| order by TimeGenerated desc'

# q3 counts the backends' ERROR lines and the frontend's WARNING lines, by app and logger. A
# ca-frontend row therefore counts warnings, and a ca-api or ca-workers row counts errors.
# The frontend's lines count as warnings when they carry a JSON envelope at WARN or WARNING
# level, or, with no envelope, when the line says warn or warning, or is the
# `readiness check failed` line it writes at WARNING on a failing probe (diagnostics.tf).
kql "logs:q3-errors-by-logger" "$BUNDLE/logs/q3-errors-by-logger.json" "$SINCE" "
$CONSOLE_LOGS"'
| where ContainerAppName_s in ('"$ALL_APPS_KQL"')
| extend b = parse_json(Log_s)
| extend level = tostring(b.level)
| where (ContainerAppName_s in ('"$BACKEND_APPS_KQL"') and level == "ERROR")
     or (ContainerAppName_s == "'"$FRONTEND_APP"'" and (toupper(level) in ("WARN", "WARNING")
         or (isempty(level) and (Log_s matches regex @"(?i)\bwarn(ing)?\b"
                                 or Log_s contains "readiness check failed"))))
| summarize events = count(), latest = max(TimeGenerated)
    by ContainerAppName_s, logger = tostring(b.logger)
| order by events desc'

if [[ -n "$REQUEST_ID" ]]; then
  # The request id is interpolated as a KQL string literal; escape the two characters that
  # could end it. It is an identifier the caller typed, and it is recorded in the manifest.
  rid_lit=${REQUEST_ID//\\/\\\\}; rid_lit=${rid_lit//\"/\\\"}
  kql "logs:q4-request-trace" "$BUNDLE/logs/q4-request-trace.json" "$SINCE" "
$CONSOLE_LOGS"'
| where ContainerAppName_s in ('"$BACKEND_APPS_KQL"')
| extend b = parse_json(Log_s)
| where tostring(b.request_id) == "'"$rid_lit"'"
| project TimeGenerated, ContainerAppName_s, RevisionName_s,
          level = tostring(b.level), logger = tostring(b.logger),
          message = tostring(b.message), exception = tostring(b.exception)
| order by TimeGenerated asc'
else
  record "logs:q4-request-trace" false "no --request-id given — the single highest-value item; re-run with the X-Request-Id of the failing call if you have one"
fi

kql "logs:q5-revision-failures" "$BUNDLE/logs/q5-revision-failures.json" "P7D" "
$SYSTEM_LOGS"'
| where ContainerAppName_s in ('"$ALL_APPS_KQL"')
| where Log_s has_any ("Error provisioning revision", "ErrImagePull",
                       "ContainerCrashing", "Timeout")
| project TimeGenerated, ContainerAppName_s, RevisionName_s, Log_s
| order by TimeGenerated desc'

# The server's log is in the resource-specific PGSQLServerLogs table; rows from before the log
# moved there are in AzureDiagnostics until the workspace's retention removes them. One union, on
# the pattern of q1..q5 above. Three columns only: the ones that carry the values of a constraint
# violation are never named here. AzureDiagnostics is shared, so it can exist without the
# Postgres columns; column_ifexists keeps the query valid then. Resource is the server's name in
# upper case in the old rows, and is derived in the same form for the new ones.
if [[ -n "$POSTGRES_NAME" ]]; then
  kql "logs:q6-postgres-logs" "$BUNDLE/logs/q6-postgres-logs.json" "$SINCE" '
union isfuzzy=true
  (datatable(TimeGenerated:datetime, Resource:string, Message:string)[]),
  (PGSQLServerLogs
   | where _ResourceId endswith "/flexibleServers/'"$POSTGRES_NAME"'"
   | project TimeGenerated, Resource = toupper(extract("[^/]+$", 0, _ResourceId)), Message),
  (AzureDiagnostics
   | where Category == "PostgreSQLLogs"
   | where column_ifexists("LogicalServerName_s", "") == "'"$POSTGRES_NAME"'"
   | project TimeGenerated, Resource = column_ifexists("Resource", ""),
             Message = column_ifexists("Message", ""))
| project TimeGenerated, Resource, Message
| order by TimeGenerated desc'
else
  record "logs:q6-postgres-logs" false "skipped — BYO-DB, or the starter server could not be resolved"
fi

# The vault's audit log is in the resource-specific AZKVAuditLogs table (the module's
# diagnostic setting sends AuditEvent there). Only the operations that failed, summarised:
# a 401 or 403 here is the usual reason an app cannot read its secrets. The caller's identity
# and address and the request URI, which names the secret, are deliberately not projected.
if [[ -n "$KEY_VAULT_NAME" ]]; then
  kql "logs:q7-key-vault-failures" "$BUNDLE/logs/q7-key-vault-failures.json" "$SINCE" '
AZKVAuditLogs
| where _ResourceId endswith "/vaults/'"$KEY_VAULT_NAME"'"
| where HttpStatusCode >= 400
| summarize events = count(), latest = max(TimeGenerated)
    by OperationName, ResultSignature, HttpStatusCode
| order by events desc'
else
  record "logs:q7-key-vault-failures" false "skipped — no vault (enable_key_vault = false), or it could not be resolved"
fi

# --- 5. /v1/ops/metrics ------------------------------------------------------------------
head2 "Operational metrics"
if [[ -n "$OPS_METRICS_FILE" ]]; then
  if jq -e '.environments and .jobs' "$OPS_METRICS_FILE" >/dev/null 2>&1; then
    jq '.' "$OPS_METRICS_FILE" > "$BUNDLE/ops-metrics.json"
    record "ops-metrics" true "ops-metrics.json (attached from a file)"
  else
    record "ops-metrics" false "$OPS_METRICS_FILE is not a /v1/ops/metrics body"
  fi
elif [[ -n "$API_URL" ]]; then
  # The token goes in a header, from the environment, once. `-H @-` reads the header line
  # from stdin so it never appears on a command line.
  if printf 'Authorization: Bearer %s\n' "$MASTERLY_API_TOKEN" \
       | curl -sS -f --max-time 30 -H @- -H "Accept: application/json" \
              "${API_URL%/}/v1/ops/metrics" -o "$BUNDLE/ops-metrics.json" 2>/dev/null \
     && jq -e '.environments and .jobs' "$BUNDLE/ops-metrics.json" >/dev/null 2>&1; then
    record "ops-metrics" true "ops-metrics.json (from $API_URL)"
  else
    rm -f "$BUNDLE/ops-metrics.json"
    record "ops-metrics" false "GET ${API_URL%/}/v1/ops/metrics failed — it needs an Organization-scoped token with ops:read"
  fi
else
  record "ops-metrics" false "not collected — pass --api-url with MASTERLY_API_TOKEN set, or --ops-metrics <file>"
fi

# --- 5b. Statement-echo review flag -------------------------------------------------------
# The one place this bundle can carry your data is a log line that echoes a statement: the
# starter Postgres server logs a failing statement's text at its own defaults, and a server
# that is not set to TERSE errors puts a constraint violation's conflicting values on a DETAIL:
# line of the same message. That reaches
# logs/q6-postgres-logs.json verbatim, and reaches logs/q4-request-trace.json when the same
# error arrives as a Python exception string. No allow-list can see it — an attribute value
# has no shape to match on — so the honest answer is to NAME THE FILES and make "read it
# before you send it" a specific instruction rather than a general one.
#
# Two lists, because they answer two different questions:
#
#   * REVIEW_FILES — the files you MUST read before sending. Every file in the manifest's
#     not_guaranteed_in that this run collected is on it, whether or not anything below
#     matched: the patterns are a heuristic for the shapes Postgres writes at its defaults,
#     and a server that logs its errors another way, or an error with no STATEMENT: line,
#     matches none of them and can still carry a value. A read-first instruction that
#     depends on the heuristic firing would go quiet exactly when it is least able to tell.
#   * MATCHED_FILES — the files where a pattern actually matched. These are named with the
#     stronger wording, "statement text found here", and they are on REVIEW_FILES too.
#
# A warning, deliberately, and not a refusal: the statement that failed is very often the
# whole diagnosis, and a tool that refuses to hand over the evidence during the incident it
# exists to shorten would simply not be used.
head2 "Statement echo"
# The files that can carry statement text by construction. This array is also what the
# manifest publishes as record_data.not_guaranteed_in, so the two cannot disagree.
NOT_GUARANTEED_IN=("logs/q6-postgres-logs.json" "logs/q4-request-trace.json")
REVIEW_FILES=""
for f in "${NOT_GUARANTEED_IN[@]}"; do
  [[ -s "$BUNDLE/$f" ]] && REVIEW_FILES="${REVIEW_FILES}${f}"$'\n'
done
# `\$1` below is a regular expression for the literal text a Postgres server writes when it
# logs a statement's bound parameters — not a shell parameter. Single quotes keep it literal.
# shellcheck disable=SC2016
REVIEW_PATTERNS=(
  'DETAIL:[[:space:]]*Key[[:space:]]*\('        # a unique/foreign-key violation and its values
  'DETAIL:[[:space:]]*Failing row contains'     # a check/not-null violation and the whole row
  '^[[:space:]]*STATEMENT:'                     # Postgres echoing the statement that failed
  'STATEMENT:[[:space:]]*(INSERT|UPDATE|DELETE|SELECT|MERGE)'
  'PARAMETERS:[[:space:]]*\$1'                  # bound parameter values
)
MATCHED_FILES=""
for pat in "${REVIEW_PATTERNS[@]}"; do
  hit=$(grep -rlEI --ignore-case "$pat" "$BUNDLE" 2>/dev/null || true)
  [[ -n "$hit" ]] && MATCHED_FILES="${MATCHED_FILES}${hit}"$'\n'
done
MATCHED_FILES=$(printf '%s' "$MATCHED_FILES" | sed "s#^$BUNDLE/##" | sort -u | sed '/^$/d')
REVIEW_FILES=$(printf '%s\n%s' "$REVIEW_FILES" "$MATCHED_FILES" | sort -u | sed '/^$/d')
if [[ -n "$MATCHED_FILES" ]]; then
  item "REVIEW" "statement text found here — it can carry attribute values from your own records:"
  printf '%s\n' "$MATCHED_FILES" | sed 's/^/            /'
else
  item "ok" "no statement text found in the log answers collected"
fi
if [[ -n "$REVIEW_FILES" ]]; then
  item "READ" "read these line by line before you send the bundle — they can carry statement"
  say "           text, and no scan can rule it out:"
  printf '%s\n' "$REVIEW_FILES" | sed 's/^/            /'
  say "            Delete any line you are not willing to send, and say that you did."
fi
REVIEW_JSON=$(printf '%s' "$REVIEW_FILES" | jq -R -s 'split("\n") | map(select(length > 0))')
MATCHED_JSON=$(printf '%s' "$MATCHED_FILES" | jq -R -s 'split("\n") | map(select(length > 0))')
NOT_GUARANTEED_JSON=$(printf '%s\n' "${NOT_GUARANTEED_IN[@]}" | jq -R -s 'split("\n") | map(select(length > 0))')

# --- 6. Manifest and cover note ----------------------------------------------------------
head2 "Manifest"
az_version=$(az version --query '"azure-cli"' -o tsv 2>/dev/null || echo "unknown")
# Resolved physically (`-P`), because the toplevel comparison below is against `git`'s answer
# and git always reports a physical path: on a macOS temp directory the logical form differs.
module_root=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# Which module version produced this bundle. It must describe THE TREE THIS SCRIPT IS IN, and
# nothing else. MANIFEST.json's `latest` is the latest PUBLISHED release, which is a different
# fact: this script reaches a workstation by cloning `main`, so `latest` routinely names a tag
# that does not contain the script that wrote the bundle. A support engineer reading a version
# that cannot contain this file is worse off than one reading nothing, so:
#
#   * the module's own git tree answers for itself — `describe --tags --always --dirty` gives
#     `v0.15.0` on a tag, `v0.15.0-12-gabc1234` on a clone of `main`, a bare commit id when the
#     clone is shallow or untagged, and a `-dirty` suffix when the tree has been edited. The
#     string is git's, untransformed: rewriting it here would be this script inventing a
#     version rather than reporting one;
#   * the toplevel check keeps a copy VENDORED inside someone else's repository from being
#     described by THAT repository's tags, which would read like a module version and not be
#     one;
#   * with no git tree of its own — the ordinary case for a module extracted from the registry
#     — MANIFEST.json is the best available evidence, because the tag build enforces
#     `latest` == the tag being cut, so an extracted release's manifest names that release.
#     That invariant cannot be verified from inside the extracted tree, so the field reports it
#     as the manifest's claim rather than as a fact established about the tree.
module_provenance=""
git_root=$(git -C "$module_root" rev-parse --show-toplevel 2>/dev/null || true)
if [[ -n "$git_root" ]] && [[ "$(cd -P "$git_root" 2>/dev/null && pwd -P)" == "$module_root" ]]; then
  git_describe=$(git -C "$module_root" describe --tags --always --dirty 2>/dev/null || true)
  if [[ -n "$git_describe" ]]; then module_provenance="tree at $git_describe"; fi
fi
if [[ -z "$module_provenance" && -f "$module_root/MANIFEST.json" ]]; then
  manifest_latest=$(jq -r '.latest // empty' "$module_root/MANIFEST.json" 2>/dev/null || true)
  if [[ -n "$manifest_latest" ]]; then
    module_provenance="version not read from a git tree; MANIFEST.json claims $manifest_latest"
  fi
fi
[[ -n "$module_provenance" ]] || module_provenance="version unknown"
jq -n \
  --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg tool "diagnostic-bundle.sh from terraform-azurerm-masterly, $module_provenance" \
  --arg az "$az_version" \
  --arg subscription "$SUBSCRIPTION" --arg prefix "$NAME_PREFIX" \
  --arg rg_aca "$RG_ACA" --arg rg_data "$RG_DATA" --arg env "$ACA_ENV" \
  --arg workspace "$WORKSPACE" --arg workspace_id "$WORKSPACE_CUSTOMER_ID" \
  --arg data_plane "$DATA_PLANE" --arg postgres "$POSTGRES_NAME" --arg key_vault "$KEY_VAULT_NAME" \
  --arg request_id "$REQUEST_ID" --arg since "$SINCE" \
  --argjson review "$REVIEW_JSON" --argjson matched "$MATCHED_JSON" \
  --argjson not_guaranteed "$NOT_GUARANTEED_JSON" \
  --argjson items "$MANIFEST_ITEMS" '{
    generated_at: $generated_at, tool: $tool, azure_cli: $az,
    install: {subscription: $subscription, name_prefix: $prefix,
              resource_groups: [$rg_aca, $rg_data], environment: $env,
              workspace: {name: $workspace, customer_id: $workspace_id},
              data_plane: $data_plane,
              postgres_server: (if $postgres == "" then null else $postgres end),
              key_vault: (if $key_vault == "" then null else $key_vault end)},
    request_id: (if $request_id == "" then null else $request_id end),
    window: $since,
    carries: "identifiers, counts, durations, versions and configuration state",
    omits: "connection strings, secret values, credentials, and every environment variable value not on the allow-list in the script",
    record_data: {
      guaranteed_absent_in: "the log lines the applications themselves write (logs/q1, q2, q3, q5), redacted at the formatter to identifiers, counts and durations; the vault audit summary (logs/q7), which projects operation names, result codes and counts only; plus every file this script builds from Azure Resource Manager or /v1/ops/metrics",
      not_guaranteed_in: $not_guaranteed,
      why: "q6 is the log stream of the Postgres server itself, which no Masterly formatter touches. It holds the time, the server name and the message, not the columns that carry the values of a constraint violation, but the message is not redacted: a failing statement is logged with its text, which carries any literal value in it, and a server not set to TERSE errors also carries the conflicting values of a constraint violation on a DETAIL: line in the message. q4 projects an exception string, which carries the same text when the error came from the database.",
      needs_line_by_line_review: $review,
      statement_text_found_in: $matched,
      what_to_do: "Read the files listed in needs_line_by_line_review before sending this bundle: every collected file from not_guaranteed_in is on that list, whether or not the script found statement text in it, because an attribute value has no shape a scan can rule out. statement_text_found_in is the subset where it did find some. Delete any line you are not willing to send, and say in your message that you did."
    },
    items: $items
  }' > "$BUNDLE/manifest.json"

cat > "$BUNDLE/README.txt" <<EOF
Masterly diagnostic bundle — $STAMP
Install: $NAME_PREFIX in subscription $SUBSCRIPTION ($DATA_PLANE)

Produced by scripts/diagnostic-bundle.sh from the terraform-azurerm-masterly module, run
by you, in your subscription. Nothing in it has been sent anywhere.

What is here
  manifest.json            what was collected, what was not, and why
  environment.json         the Container App Environment
  postgres.json            the starter Postgres server (absent on BYO-DB)
  apps/<app>.json          each app's configuration STATE: images, scale, probes, ingress,
                           secret NAMES, and environment variables — values only for the
                           allow-listed configuration keys, omitted for everything else
  apps/<app>.revisions.json, apps/<app>.replicas.json
                           revisions and their replicas — the image tags actually running
  alerts.json              the alert set, and how many receivers each action group has
  logs/q1..q6-*.json       the six published Log Analytics queries, as the API returned them:
                           q1 running images (ca-api, ca-workers, ca-frontend)
                           q2 boot posture (ca-api, ca-workers)
                           q3 errors by logger: ERROR lines from ca-api and ca-workers, and
                              WARNING lines from ca-frontend, so a ca-frontend row counts warnings
                           q4 request trace (ca-api, ca-workers; only with --request-id)
                           q5 revision failures (ca-api, ca-workers, ca-frontend)
                           q6 the starter server's Postgres logs (absent on BYO-DB), from
                              PGSQLServerLogs and, for older rows, AzureDiagnostics
                           q1..q5 read the resource-specific Container Apps log tables only, and
                           keep the legacy column names
  logs/q7-key-vault-failures.json
                           the vault's failed operations from AZKVAuditLogs, by operation
                           and result code (absent without a vault)
  ops-metrics.json         GET /v1/ops/metrics, when it was fetched or attached

What is not here, by construction
  No secret values, no connection strings, no credentials — including the API token this
  script may have used. Nothing here reads a database or an API that serves records: the
  sources are Azure Resource Manager, Log Analytics and GET /v1/ops/metrics.

Record data — what is guaranteed, and where it is not
  logs/q1, q2, q3 and q5 are the applications' own log lines, redacted at the formatter to
  identifiers, counts and durations. logs/q7 is the vault's audit log reduced to operation
  names, result codes and counts. Those carry no attribute values.

  logs/q6-postgres-logs.json is NOT one of those. It is the starter Postgres server's own
  log stream, which no Masterly formatter touches. It holds the time, the server's name and
  the message, not the columns that carry a constraint violation's values. The message is not
  redacted: a failing statement is logged with its text, which carries any literal value in
  it, and a server not set to TERSE errors also puts a violation's conflicting values on a
  DETAIL: line there.
  logs/q4-request-trace.json projects an exception string, which carries the
  same text when the error came from the database. Either file CAN therefore contain values
  from your own records. They are kept because the failing statement is often the whole
  diagnosis.

  manifest.json -> record_data.needs_line_by_line_review names the files in THIS bundle
  that must be read line by line: every one of those two that this run collected, whether
  or not the script found statement text in it. The script's scan is a heuristic for the
  shapes Postgres writes at its defaults; an attribute value has no shape of its own, so
  the scan finding nothing is not the file being clear. Where it did find statement text,
  record_data.statement_text_found_in says so.

Before you send it
  Read it. It is plain JSON, and it is owner-only (mode 700) where it was written. Start
  with the files named in record_data.needs_line_by_line_review — delete any line you are
  not willing to send, and say in your message that you did. Then attach the bundle to
  support@masterlydata.com. The X-Request-Id and a UTC timestamp of the failing call are the
  two things most worth adding in the text.
EOF
record "manifest" true "manifest.json"

# --- 7. The refusal gate ------------------------------------------------------------------
# Everything written is scanned for secret-shaped content. The allow-list above is what keeps
# secrets out; this is what happens if it did not — a bundle that trips it is renamed, kept
# for you to inspect locally, and NOT handed over. Findings are reported by file and line,
# never by content: printing the match would put the secret on the terminal it was kept off.
head2 "Redaction gate"
GATE_PATTERNS=(
  '[A-Za-z][A-Za-z0-9+.-]*://[^/@[:space:]"'"'"']+@'                    # scheme://user:pass@ — a DSN with credentials
  'eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}'                           # a JWT (two base64url JSON segments)
  '-----BEGIN [A-Z ]*PRIVATE KEY'                                        # PEM private key
  '[Bb]earer [A-Za-z0-9._~+/=-]{20,}'                                    # a bearer token in text
  '(AccountKey|SharedAccessKey|sig)=[^&[:space:]"'"'"']{16,}'            # storage / SAS / Service Bus keys
  '[A-Za-z0-9+/]{86}=='                                                  # a 64-byte base64 key
  '(password|passwd|pwd|secret|token|api[_-]?key|client[_-]?secret)["'"'"']?[[:space:]]*[=:][[:space:]]*["'"'"']?[^[:space:]"'"'"',;]{6,}'
)
findings=""
for pat in "${GATE_PATTERNS[@]}"; do
  hit=$(grep -rEIn --ignore-case "$pat" "$BUNDLE" 2>/dev/null | cut -d: -f1,2 || true)
  [[ -n "$hit" ]] && findings="${findings}${hit}"$'\n'
done
if [[ -n "$findings" ]]; then
  REFUSED="${BUNDLE}-REFUSED"
  mv "$BUNDLE" "$REFUSED"
  say "  REFUSED the bundle carries content shaped like a secret. It has been kept at" >&2
  say "          $REFUSED for you to inspect, and must not be sent." >&2
  say "          File and line of each finding (the content is deliberately not printed):" >&2
  printf '%s' "$findings" | sed "s#^$REFUSED/##" | sort -u | sed 's/^/            /' >&2
  say "          A log line carrying a secret is a defect — report the file and line, not the line." >&2
  exit 3
fi
item "ok" "no secret-shaped content found in $(find "$BUNDLE" -type f | wc -l | tr -d ' ') files"

# --- 8. Hand over ----------------------------------------------------------------------------
head2 "Done"
missing=$(jq -r '[.items[] | select(.collected == false) | .item] | join(", ")' "$BUNDLE/manifest.json")
say "  Bundle:  $BUNDLE"
[[ -n "$missing" ]] && say "  Missing: $missing (see manifest.json for why)"
say ""
if [[ -n "$REVIEW_FILES" ]]; then
  say "  READ FIRST, line by line — these can carry statement text, which can echo your own"
  say "  record values, and no scan can rule it out. They are listed in manifest.json under"
  say "  record_data.needs_line_by_line_review:"
  while IFS= read -r f; do
    if printf '%s\n' "$MATCHED_FILES" | grep -qxF -- "$f"; then
      say "    $f   (statement text found here)"
    else
      say "    $f"
    fi
  done <<<"$REVIEW_FILES"
  say ""
fi
say "  Read it before you send it, then package it:"
say "    tar -czf ${BUNDLE##*/}.tar.gz -C $(dirname "$BUNDLE") ${BUNDLE##*/}"
say "  and attach the archive to support@masterlydata.com with the X-Request-Id and a UTC"
say "  timestamp of the failing call."
exit 0
