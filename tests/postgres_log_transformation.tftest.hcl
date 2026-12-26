# The starter server's log reaches PGSQLServerLogs with the columns that carry a constraint
# violation's values emptied: the workspace transformation rule, its link to the workspace, and the
# order they come and go in (mock providers — no cloud access; runs in CI via `terraform test`).
#
# This is its own file, and an apply, because the rule's id is computed: a plan cannot compare the
# link's body to it (see edge_availability_routing.tftest.hcl). Where neither the rule nor the link
# may exist is asserted in diagnostics.tftest.hcl.
#
# What no run here can show is what Azure does with them: that the columns are emptied, that the
# link survives a workspace update, and that it is cleared on destroy. That needs a live install.

mock_provider "azurerm" {
  source = "./tests/mocks/migrate"
}
mock_provider "random" {}
mock_provider "azapi" {}
mock_provider "time" {}

variables {
  location              = "swedencentral"
  org_id                = "org_test"
  install_id            = "test"
  api_image             = "masterly.azurecr.io/release/api:v0.138.0"
  frontend_image        = "masterly.azurecr.io/release/frontend:v0.0.0"
  acr_login_server      = ""
  ingress_allowed_cidrs = ["203.0.113.7/32"]
  enable_diagnostics    = true
}

run "postgres_log_detail_columns_are_emptied_before_the_log_is_sent" {
  command = apply

  # Only the setting and what it depends on, which is the rule, the link and the unlink: they are
  # here because the setting depends on them.
  plan_options {
    target = [azurerm_monitor_diagnostic_setting.postgres]
  }

  override_module {
    target = module.logs
    outputs = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-masterly-aca/providers/Microsoft.OperationalInsights/workspaces/log-masterly"
    }
  }

  assert {
    condition = (
      length(azurerm_monitor_diagnostic_setting.postgres) == 1 &&
      azurerm_monitor_diagnostic_setting.postgres[0].log_analytics_workspace_id == module.logs.id &&
      azurerm_monitor_diagnostic_setting.postgres[0].log_analytics_destination_type == "Dedicated" &&
      [for l in azurerm_monitor_diagnostic_setting.postgres[0].enabled_log : l.category] == ["PostgreSQLLogs"]
    )
    error_message = "The Postgres setting must send PostgreSQLLogs and no other log category, to the resource-specific table (log_analytics_destination_type = Dedicated)."
  }

  # The rule: one flow, on the one table, to the install's own workspace.
  assert {
    condition = (
      length(azurerm_monitor_data_collection_rule.postgres_log) == 1 &&
      azurerm_monitor_data_collection_rule.postgres_log[0].name == "dcr-masterly-postgres-log" &&
      azurerm_monitor_data_collection_rule.postgres_log[0].kind == "WorkspaceTransforms" &&
      azurerm_monitor_data_collection_rule.postgres_log[0].location == "swedencentral" &&
      length(azurerm_monitor_data_collection_rule.postgres_log[0].data_flow) == 1 &&
      tolist(azurerm_monitor_data_collection_rule.postgres_log[0].data_flow[0].streams) == tolist(["Microsoft-Table-PGSQLServerLogs"]) &&
      tolist(azurerm_monitor_data_collection_rule.postgres_log[0].data_flow[0].destinations) == tolist([azurerm_monitor_data_collection_rule.postgres_log[0].destinations[0].log_analytics[0].name]) &&
      length(azurerm_monitor_data_collection_rule.postgres_log[0].destinations[0].log_analytics) == 1 &&
      azurerm_monitor_data_collection_rule.postgres_log[0].destinations[0].log_analytics[0].workspace_resource_id == module.logs.id
    )
    error_message = "The rule must be a WorkspaceTransforms rule with one flow, for Microsoft-Table-PGSQLServerLogs, to the install's workspace."
  }

  # Equality, not a match: anything else in the query could drop a row, change another column or
  # leave one of the three with its value.
  assert {
    condition     = azurerm_monitor_data_collection_rule.postgres_log[0].data_flow[0].transform_kql == "source | extend Detail = \"\", DetailLog = \"\", Context = \"\""
    error_message = "The rule's query must empty Detail, DetailLog and Context, and change nothing else."
  }

  # The link: on the install's workspace, to this rule, and to nothing else about the workspace.
  assert {
    condition = (
      length(azapi_update_resource.postgres_log_link) == 1 &&
      startswith(azapi_update_resource.postgres_log_link[0].type, "Microsoft.OperationalInsights/workspaces@") &&
      azapi_update_resource.postgres_log_link[0].resource_id == module.logs.id &&
      azapi_update_resource.postgres_log_link[0].body.properties.defaultDataCollectionRuleResourceId == azurerm_monitor_data_collection_rule.postgres_log[0].id &&
      endswith(azapi_update_resource.postgres_log_link[0].body.properties.defaultDataCollectionRuleResourceId, "/dataCollectionRules/dcr-masterly-postgres-log") &&
      keys(azapi_update_resource.postgres_log_link[0].body) == ["properties"] &&
      keys(azapi_update_resource.postgres_log_link[0].body.properties) == ["defaultDataCollectionRuleResourceId"]
    )
    error_message = "The link must set the install's workspace's defaultDataCollectionRuleResourceId to the rule, and set nothing else."
  }

  # A workspace that has lost the link must plan a change, not read as linked.
  assert {
    condition     = azapi_update_resource.postgres_log_link[0].ignore_missing_property == false
    error_message = "The link must not ignore a missing property: a cleared link would then go unnoticed."
  }

  # The unlink: on destroy only, on the same workspace, and it clears that one property.
  assert {
    condition = (
      length(azapi_resource_action.postgres_log_unlink) == 1 &&
      azapi_resource_action.postgres_log_unlink[0].when == "destroy" &&
      azapi_resource_action.postgres_log_unlink[0].method == "PATCH" &&
      azapi_resource_action.postgres_log_unlink[0].resource_id == module.logs.id &&
      keys(azapi_resource_action.postgres_log_unlink[0].body.properties) == ["defaultDataCollectionRuleResourceId"] &&
      azapi_resource_action.postgres_log_unlink[0].body.properties.defaultDataCollectionRuleResourceId == null
    )
    error_message = "On destroy, the workspace's defaultDataCollectionRuleResourceId, and nothing else, must be cleared."
  }

  # The order, read from the source because a test cannot see an edge of the graph. The setting
  # comes after the link and goes before the unlink; the unlink runs before the rule is deleted.
  assert {
    condition = (
      can(regex("(?s)depends_on = \\[\\s*azapi_update_resource\\.postgres_log_link,\\s*azapi_resource_action\\.postgres_log_unlink,\\s*\\]", regex("(?s)\\nresource \"azurerm_monitor_diagnostic_setting\" \"postgres\" \\{.*?\\n\\}\\n", file("${path.module}/diagnostics.tf")))) &&
      can(regex("(?s)depends_on = \\[\\s*azurerm_monitor_data_collection_rule\\.postgres_log,\\s*azapi_update_resource\\.postgres_log_link,\\s*\\]", regex("(?s)\\nresource \"azapi_resource_action\" \"postgres_log_unlink\" \\{.*?\\n\\}\\n", file("${path.module}/diagnostics.tf"))))
    )
    error_message = "The Postgres setting must depend on the link and the unlink, and the unlink on the rule, or rows arrive untransformed and the workspace is left pointing at a deleted rule."
  }

  # azurerm's workspace has its own argument for the linked rule, which the module leaves unset.
  # Unless it is ignored, the next plan clears the link.
  assert {
    condition     = can(regex("ignore_changes = \\[data_collection_rule_id\\]", file("${path.module}/modules/log-analytics-workspace/main.tf")))
    error_message = "The workspace must ignore data_collection_rule_id, or the next plan clears the link."
  }
}
