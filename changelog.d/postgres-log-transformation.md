### Security

- **The columns of the starter Postgres server's log that carry a constraint violation's values
  are emptied before the workspace stores them.** The module sets the server to
  `log_error_verbosity = TERSE` and said that this kept those values out of the log. It keeps them
  out of the log's text, but Azure also sends them to the workspace in columns of their own, where
  anyone who can read the workspace can read them.
  With Postgres diagnostics on, the module now creates a workspace transformation rule,
  `dcr-<prefix>-postgres-log`, that empties the `Detail`, `DetailLog` and `Context` columns before
  a row is stored, and links it to the install's workspace before the log is sent there. `Message`
  is stored unchanged, so a failing statement's text still carries any literal value written into
  it. Azure can take some time to start applying a newly linked rule, and a row stored in that time
  keeps its values. Rows already stored are not changed. A database you bring (`external_database_url`) gets no
  rule.

### Changed

- **The starter server's log moves to another table.** It goes to the resource-specific
  `PGSQLServerLogs` table (`log_analytics_destination_type = "Dedicated"`) instead of
  `AzureDiagnostics`. A query, workbook or alert of your own that reads the Postgres log from
  `AzureDiagnostics` has to move to `PGSQLServerLogs`, whose columns have other names. Rows
  written before the apply stay in `AzureDiagnostics`, with the values they arrived with, until the
  workspace's retention removes them. The diagnostic bundle's `q6` reads both tables, and none of
  the detail columns.
- **A transformation rule you linked to the install's workspace is replaced.** A workspace has one
  default data collection rule; with Postgres diagnostics on it is now the module's. If you linked
  one of your own to `log-<prefix>`, its transformations stop at this apply. On an install where
  the module creates no rule (diagnostics off, or `external_database_url` set), the module no
  longer clears one you linked.
- Turn `enable_diagnostics` off in an apply of its own, not together with a change to the
  workspace such as `log_retention_days`: the workspace's update can write the rule's ID back after
  the module has cleared it. If you did change both at once, turn `enable_diagnostics` on and off
  again, each in an apply of its own.
