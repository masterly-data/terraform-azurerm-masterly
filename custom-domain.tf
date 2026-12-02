# ca-frontend on the customer's own hostname (frontend_custom_domain), in one of two forms. Off by
# default: unset, nothing here is created and the frontend answers on its Container Apps FQDN
# only, exactly as before the input existed. ca-edge gets the Key Vault form, on a hostname of its
# own, with edge_custom_domain (below).
#
# The Key Vault form: the customer's own certificate, read from the customer's Key Vault. The
# certificate's private key never passes through Terraform. The input carries a reference, the
# versionless secret id, and no certificate or password; the environment reads the key from the
# vault itself, as a dedicated identity, and because the reference names no version it picks up a
# certificate renewed in the vault without an apply. It works on a public and an internal
# environment (aca_internal_load_balancer), where a customer's Application Gateway terminates in
# front of the install.
#
# The managed form (managed_certificate = true): a certificate Container Apps issues and renews
# for the hostname, on a public environment only. Azure cannot issue one for an app on an internal
# environment, so variables-custom-domain.tf refuses that at plan. No identity, no grant and no
# vault: nothing of the Key Vault form is created, and no certificate or key passes through
# Terraform either. Azure validates the hostname by a CNAME record to ca-frontend
# (domain_control_validation = "CNAME"), so the hostname must be a subdomain: an apex name cannot
# hold a CNAME. The DNS records, asuid.<hostname> TXT and then the CNAME, must exist before the
# apply that binds the hostname (docs/networking.md).

locals {
  frontend_custom_domain   = var.frontend_custom_domain != null
  frontend_custom_hostname = local.frontend_custom_domain ? var.frontend_custom_domain.hostname : null

  # The two forms; variables-custom-domain.tf has checked that the input names exactly one source.
  frontend_custom_domain_managed   = local.frontend_custom_domain ? var.frontend_custom_domain.managed_certificate : false
  frontend_custom_domain_key_vault = local.frontend_custom_domain && !local.frontend_custom_domain_managed

  # The certificate's secret name, the last segment of the versionless id (variables-custom-domain.tf has
  # checked its shape), for the role assignment's scope. The Key Vault form only: the managed form
  # has no secret id, and split() never sees a null.
  frontend_certificate_secret_name = local.frontend_custom_domain_key_vault ? element(split("/", var.frontend_custom_domain.certificate_key_vault_secret_id), 4) : null
}

# --- The Key Vault form ----------------------------------------------------------------------

# The identity the environment reads the certificate as. Its own, never the frontend's: the
# frontend runs code an attacker reaches first, and a read on the certificate would hand them the
# private key of the customer's hostname. It is attached to the environment ca-frontend runs in
# (module.aca_env, or the front environment with frontend_environment = "front") and to no
# Container App, and holds one role, below.
module "frontend_certificate_identity" {
  source = "./modules/user-assigned-identity"
  count  = local.frontend_custom_domain_key_vault ? 1 : 0

  name                = "id-${var.name_prefix}-frontend-cert"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# Key Vault Secrets User on the certificate's secret alone, never the vault: the customer's vault
# may hold anything else. A certificate's key is readable only through its secret, so this is the
# narrowest grant that loads it. Scoped by the secret's ARM id, built from the vault id and the
# name, as kv_byo_database_reader_migrate (keyvault.tf) does for a secret this module does not
# manage. The principal that applies needs the right to create it on that vault.
resource "azurerm_role_assignment" "frontend_certificate_reader" {
  count = local.frontend_custom_domain_key_vault ? 1 : 0

  scope                = "${var.frontend_custom_domain.key_vault_id}/secrets/${local.frontend_certificate_secret_name}"
  role_definition_name = "Key Vault Secrets User"
  principal_id         = module.frontend_certificate_identity[0].principal_id
}

resource "azurerm_container_app_environment_certificate" "frontend" {
  count = local.frontend_custom_domain_key_vault ? 1 : 0

  name = "cert-${var.name_prefix}-frontend"
  # The environment ca-frontend runs in (frontend_environment): a binding takes a certificate
  # from its app's own environment only.
  container_app_environment_id = local.frontend_environment_id

  # A reference only: no certificate_blob_base64, no certificate_password.
  certificate_key_vault {
    identity            = module.frontend_certificate_identity[0].id
    key_vault_secret_id = var.frontend_custom_domain.certificate_key_vault_secret_id
  }

  tags = local.tags

  # The read must be granted before the environment loads the certificate. Entra RBAC is
  # eventually consistent, so a first apply can still land inside the propagation window and
  # fail here; re-running the apply is the remedy, as for the install's own vault (keyvault.tf).
  depends_on = [azurerm_role_assignment.frontend_certificate_reader]
}

# The hostname on ca-frontend, by SNI, with the certificate above. A resource of its own rather
# than a block on the app, so the app's own configuration (module "frontend") is unchanged by it:
# the same ingress, the same ingress_allowed_cidrs, still HTTPS only. Azure checks the
# asuid.<hostname> TXT record (custom_domain_verification_id) when it creates this, so the record
# must exist before the apply that does; docs/networking.md says when the A or CNAME record can.
resource "azurerm_container_app_custom_domain" "frontend" {
  count = local.frontend_custom_domain_key_vault ? 1 : 0

  name                                     = local.frontend_custom_hostname
  container_app_id                         = module.frontend.id
  container_app_environment_certificate_id = azurerm_container_app_environment_certificate.frontend[0].id
  certificate_binding_type                 = "SniEnabled"
}

# --- The managed form (managed_certificate = true) -------------------------------------------
# Azure issues a managed certificate only for a hostname already on the app, so it takes three
# steps: the hostname on ca-frontend with no certificate, the certificate, then the binding of the
# one to the other by SNI. The same app configuration as the Key Vault form: module "frontend" is
# unchanged by any of them, with the same ingress, the same ingress_allowed_cidrs, still HTTPS only.

# The hostname on ca-frontend, its binding disabled until the certificate exists. Azure checks the
# asuid.<hostname> TXT record when it adds the hostname, and the CNAME when it issues the
# certificate below, so both must exist before the apply that creates this. Once bound below,
# Azure reports the binding type and certificate the binding step set, which this resource does
# not manage: ignore_changes keeps a later plan from replacing the hostname to clear them.
resource "azurerm_container_app_custom_domain" "frontend_managed" {
  count = local.frontend_custom_domain_managed ? 1 : 0

  name             = local.frontend_custom_hostname
  container_app_id = module.frontend.id

  lifecycle {
    ignore_changes = [certificate_binding_type, container_app_environment_certificate_id]
  }
}

# The certificate Azure issues and renews for the hostname, in the environment ca-frontend runs in
# (frontend_environment): a binding takes a certificate from its app's own environment only. CNAME
# validation: Azure checks that the hostname is a CNAME to ca-frontend, so it must be a subdomain.
resource "azurerm_container_app_environment_managed_certificate" "frontend" {
  count = local.frontend_custom_domain_managed ? 1 : 0

  name                         = "mcert-${var.name_prefix}-frontend"
  container_app_environment_id = local.frontend_environment_id
  subject_name                 = local.frontend_custom_hostname
  domain_control_validation    = "CNAME"

  tags = local.tags

  depends_on = [azurerm_container_app_custom_domain.frontend_managed]
}

# The binding: the hostname on ca-frontend, by SNI, with the managed certificate. azurerm binds a
# hostname to a certificate only when it adds it, which is before Azure can issue this one, so the
# binding is a PATCH of the app (JSON merge patch): it sets ingress.customDomains alone, to this one
# hostname, and leaves the rest of the app as module "frontend" configured it. Done again if the
# hostname is added again (a new hostname, or a move between environments).
resource "azapi_resource_action" "frontend_managed_certificate_binding" {
  count = local.frontend_custom_domain_managed ? 1 : 0

  type        = "Microsoft.App/containerApps@2025-01-01"
  resource_id = module.frontend.id
  method      = "PATCH"

  body = {
    properties = {
      configuration = {
        ingress = {
          customDomains = [{
            name          = local.frontend_custom_hostname
            bindingType   = "SniEnabled"
            certificateId = azurerm_container_app_environment_managed_certificate.frontend[0].id
          }]
        }
      }
    }
  }

  lifecycle {
    replace_triggered_by = [azurerm_container_app_custom_domain.frontend_managed[count.index].id, azurerm_container_app_environment_managed_certificate.frontend[count.index].id]
  }
}

# Azure does not delete a certificate a hostname is bound to. When the managed form is removed, or
# its certificate replaced, this disables the binding first (it acts on destroy only, with the
# values it was created with), so the certificate can go before the hostname does.
resource "azapi_resource_action" "frontend_managed_certificate_unbinding" {
  count = local.frontend_custom_domain_managed ? 1 : 0

  type        = "Microsoft.App/containerApps@2025-01-01"
  resource_id = module.frontend.id
  method      = "PATCH"
  when        = "destroy"

  body = {
    properties = {
      configuration = {
        ingress = {
          customDomains = [{
            name        = local.frontend_custom_hostname
            bindingType = "Disabled"
          }]
        }
      }
    }
  }

  depends_on = [azurerm_container_app_environment_managed_certificate.frontend]

  lifecycle {
    replace_triggered_by = [azurerm_container_app_environment_managed_certificate.frontend[count.index].id]
  }
}

# ca-edge on the customer's own hostname (edge_custom_domain): the same four resources, with a
# certificate identity of their own. Not the frontend's, so neither app's certificate is readable
# through the other's grant; and never the edge's own identity (id-<prefix>-edge), which faces the
# internet and holds no secret role (ADR 0120).

locals {
  # edge_custom_domain's validation refuses it without edge; the second operand only keeps the
  # binding's azurerm_container_app.edge[0] from being read while that refusal is reported.
  edge_custom_domain   = var.edge_custom_domain != null && local.edge_enabled
  edge_custom_hostname = local.edge_custom_domain ? var.edge_custom_domain.hostname : null

  edge_certificate_secret_name = local.edge_custom_domain ? element(split("/", var.edge_custom_domain.certificate_key_vault_secret_id), 4) : null
}

# Attached to the environment ca-edge runs in and to no Container App, ca-edge included.
module "edge_certificate_identity" {
  source = "./modules/user-assigned-identity"
  count  = local.edge_custom_domain ? 1 : 0

  name                = "id-${var.name_prefix}-edge-cert"
  resource_group_name = azurerm_resource_group.aca.name
  location            = var.location
  tags                = local.tags
}

# Key Vault Secrets User on the certificate's secret alone, never the vault.
resource "azurerm_role_assignment" "edge_certificate_reader" {
  count = local.edge_custom_domain ? 1 : 0

  scope                = "${var.edge_custom_domain.key_vault_id}/secrets/${local.edge_certificate_secret_name}"
  role_definition_name = "Key Vault Secrets User"
  principal_id         = module.edge_certificate_identity[0].principal_id
}

resource "azurerm_container_app_environment_certificate" "edge" {
  count = local.edge_custom_domain ? 1 : 0

  name = "cert-${var.name_prefix}-edge"
  # The environment ca-edge runs in (edge_environment).
  container_app_environment_id = local.edge_environment_id

  # A reference only: no certificate_blob_base64, no certificate_password.
  certificate_key_vault {
    identity            = module.edge_certificate_identity[0].id
    key_vault_secret_id = var.edge_custom_domain.certificate_key_vault_secret_id
  }

  tags = local.tags

  # As for the frontend's: the read is granted first, and a first apply inside RBAC's propagation
  # window is re-run.
  depends_on = [azurerm_role_assignment.edge_certificate_reader]
}

# The hostname on ca-edge, by SNI. A resource of its own, so ca-edge's ingress (edge.tf) is
# unchanged by it: the same allowlist, still HTTPS only. Azure checks the asuid.<hostname> TXT
# record when it creates this, as for the frontend.
resource "azurerm_container_app_custom_domain" "edge" {
  count = local.edge_custom_domain ? 1 : 0

  name                                     = local.edge_custom_hostname
  container_app_id                         = azurerm_container_app.edge[0].id
  container_app_environment_certificate_id = azurerm_container_app_environment_certificate.edge[0].id
  certificate_binding_type                 = "SniEnabled"
}
