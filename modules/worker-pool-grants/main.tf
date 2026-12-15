# The grants of one worker pool's identity (ADR 0120 §6), each modelled on its ca-workers sibling in
# the root (the `*_workers` grants). Every scope is a resource: none is a resource group or a
# subscription. No pool gets the app secrets role, Key Vault Secrets Officer or Crypto Officer, the
# signing key reader, audit head reader or delivery secrets writer roles, or any Service Bus role.
# Only the integration pool gets the delivery secrets reader role; the core pool gets nothing on the
# delivery vault (ADR 0120 §6).

# Image pull, as acr_pull_workers (identity.tf): the app's registry block pulls as its first
# identity, the pool's own, unless registry_identity_id is set.
resource "azurerm_role_assignment" "acr_pull" {
  count = var.acr_pull ? 1 : 0

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = var.principal_id
}

# Read on the main vault, where the pool resolves its Key Vault references as its own identity.
# No write: unlike ca-workers, a pool holds no app secrets role. The condition keeps the read off the
# module's install-* secrets other than the pool's own (install_secret_conditions, keyvault.tf).
resource "azurerm_role_assignment" "kv_secrets_user" {
  scope                = var.key_vault_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = var.principal_id
  condition            = var.secrets_user_condition
  condition_version    = "2.0"
}

# The core pool's signing keys grants, as kv_signing_keys_workers and audit_kv_signing_keys_workers
# (keyvault.tf). On the main vault this role reaches every key and secret in it, setSecret included,
# until the erasure names move to a vault of their own, except the install-* secrets other than the
# pool's own, which its condition keeps it off.
resource "azurerm_role_assignment" "kv_signing_keys" {
  count = var.signing_keys ? 1 : 0

  scope              = var.key_vault_id
  role_definition_id = var.signing_keys_role_definition_id
  principal_id       = var.principal_id
  condition          = var.signing_keys_condition
  condition_version  = "2.0"
}

resource "azurerm_role_assignment" "audit_kv_signing_keys" {
  count = var.signing_keys ? 1 : 0

  scope              = var.audit_key_vault_id
  role_definition_id = var.signing_keys_role_definition_id
  principal_id       = var.principal_id
}

# The integration pool sends email with the install's email sender role, as
# acs_email_sender_workers (email.tf): no access keys, key rotation or delete.
resource "azurerm_role_assignment" "acs_email_sender" {
  count = var.acs_email ? 1 : 0

  scope              = var.communication_service_id
  role_definition_id = var.acs_email_sender_role_definition_id
  principal_id       = var.principal_id
}

# The integration pool reads delivery-target secrets, as delivery_kv_reader_workers (keyvault.tf):
# getSecret alone, on the delivery vault alone.
resource "azurerm_role_assignment" "delivery_kv_reader" {
  count = var.delivery_reader ? 1 : 0

  scope              = var.delivery_key_vault_id
  role_definition_id = var.delivery_reader_role_definition_id
  principal_id       = var.principal_id
}

# The Redis access policy on whichever offering is active, as the workers' (entra-auth.tf).
resource "azurerm_managed_redis_access_policy_assignment" "this" {
  count = var.managed_redis ? 1 : 0

  managed_redis_id = var.managed_redis_id
  object_id        = var.principal_id
}

resource "azurerm_redis_cache_access_policy_assignment" "this" {
  count = var.legacy_redis ? 1 : 0

  name               = var.assignment_name
  redis_cache_id     = var.redis_cache_id
  access_policy_name = "Data Contributor"
  object_id          = var.principal_id
  object_id_alias    = var.identity_name
}
