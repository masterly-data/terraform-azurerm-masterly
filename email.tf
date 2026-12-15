# Email delivery via the customer's own Azure Communication Services (ADR 0040) — the self-hosted
# email provider. Opt-in (default off): when enabled, this provisions ACS + an Azure-managed sender
# domain and grants the apps managed identity permission to send via Entra ID (no secret). The
# endpoint + sender are auto-wired into the api's env (MASTERLY_ACS_ENDPOINT / MASTERLY_ACS_SENDER)
# — no manual entry; a per-Environment row under Notifications -> Integrations -> Email still
# overrides them. Air-gapped installs leave this off and use SMTP.
#
# Kept in its own file (not main.tf / variables-*.tf / outputs-*.tf) so it composes cleanly — Terraform
# merges every *.tf in the module.

variable "email_acs_enabled" {
  type        = bool
  default     = false
  description = "Provision Azure Communication Services email (ADR 0040). Off by default; air-gapped installs use SMTP."
}

variable "email_acs_data_location" {
  type        = string
  default     = "Europe"
  description = "ACS data-at-rest geo — must match the install's geo (data residency, ADR 0003). E.g. Europe, United States."

  # The residency guard: an install in one geo must not park email data in another. Geos
  # outside the known map pass (set the matching ACS location deliberately).
  validation {
    condition = (
      !var.email_acs_enabled ||
      lookup({ eu = "Europe", us = "United States" }, var.masterly_region, var.email_acs_data_location) == var.email_acs_data_location
    )
    error_message = "email_acs_data_location must match the install's geo: masterly_region=eu -> \"Europe\", us -> \"United States\"."
  }
}

module "acs_email" {
  count               = var.email_acs_enabled ? 1 : 0
  source              = "./modules/acs-email"
  name_prefix         = var.name_prefix
  resource_group_name = azurerm_resource_group.aca.name
  data_location       = var.email_acs_data_location
  tags                = local.tags
}

locals {
  # Merged into the api's env in main.tf: the app's acs_endpoint/acs_sender settings.
  acs_email_env = var.email_acs_enabled ? {
    MASTERLY_ACS_ENDPOINT = module.acs_email[0].endpoint
    MASTERLY_ACS_SENDER   = module.acs_email[0].sender_address
  } : {}
}

# The role the apps send email with (ADR 0040): Entra ID (DefaultAzureCredential), no connection
# string. It holds the three actions Microsoft documents for sending with a Microsoft Entra
# identity in place of the built-in "Communication and Email Service Owner": read and write on the
# Communication Service, and write on email services. Unlike that built-in role it carries no
# listKeys, regenerateKey or delete, so an app identity cannot take the service's access keys (a
# connection string that works from anywhere, with no identity, until someone rotates it), rotate
# them, or delete the service. CommunicationServices/Write still lets it change the service's own
# settings, which sending needs; no narrower set is documented.
#
# Role definition names are unique across an Entra tenant, so the name carries the install suffix,
# as the vault roles' do (keyvault.tf). The role is defined on, and assignable only within, the
# resource group the Communication Service lives in. Creating it needs
# Microsoft.Authorization/roleDefinitions/write, which Owner and User Access Administrator carry
# and Role Based Access Control Administrator does not; scripts/preflight.sh says so.
resource "azurerm_role_definition" "acs_email_sender" {
  count = var.email_acs_enabled ? 1 : 0

  name        = "Masterly email sender (${var.name_prefix}-${random_string.install.result})"
  scope       = azurerm_resource_group.aca.id
  description = "Send email through the Masterly install's Azure Communication Services resource with a Microsoft Entra identity. No access keys, key rotation or delete."

  permissions {
    actions = [
      "Microsoft.Communication/CommunicationServices/Read",
      "Microsoft.Communication/CommunicationServices/Write",
      "Microsoft.Communication/EmailServices/write",
    ]
    data_actions = []
  }

  assignable_scopes = [azurerm_resource_group.aca.id]
}

# ca-api sends with it. ca-api keeps the grant although ADR 0120 §6 gives email to the workers:
# api v0.138.0 sends organization invitations and notification verification codes from ca-api,
# inside the request. It was "Communication and Email Service Owner"; a role change forces a new
# assignment, so an upgrade replaces this grant at its address, destroy then create, and a send in
# the seconds between the two, or before Azure propagates the new grant, can be refused.
resource "azurerm_role_assignment" "acs_email_sender" {
  count              = var.email_acs_enabled ? 1 : 0
  scope              = module.acs_email[0].communication_service_id
  role_definition_id = azurerm_role_definition.acs_email_sender[0].role_definition_resource_id
  principal_id       = module.apps_identity.principal_id
}

# The same role for ca-workers' own identity, when it runs as it (workers.tf): email delivery
# runs in the workers process.
resource "azurerm_role_assignment" "acs_email_sender_workers" {
  count              = local.workers_own_identity && var.email_acs_enabled ? 1 : 0
  scope              = module.acs_email[0].communication_service_id
  role_definition_id = azurerm_role_definition.acs_email_sender[0].role_definition_resource_id
  principal_id       = module.workers_identity[0].principal_id
}

output "acs_email_endpoint" {
  value       = var.email_acs_enabled ? module.acs_email[0].endpoint : null
  description = "ACS endpoint to enter under Notifications -> Integrations -> Email (provider azure-acs)."
}

output "acs_email_sender_address" {
  value       = var.email_acs_enabled ? module.acs_email[0].sender_address : null
  description = "Default ACS sender (from) for the azure-acs email provider."
}
