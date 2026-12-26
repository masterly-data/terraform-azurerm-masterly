# The grants of one worker pool's identity (ADR 0120 §6), each modelled on its ca-workers sibling in
# the root (the `*_workers` grants). Every scope is a resource: none is a resource group or a
# subscription. No pool gets the app secrets role, Key Vault Secrets Officer or Crypto Officer, or the
# signing key reader, audit head reader or delivery secrets writer roles. Only the integration pool
# gets the delivery secrets reader role; the core pool gets nothing on the delivery vault (ADR 0120
# §6). On the erasure vault the core pool gets the signing keys role and the integration pool the
# erasure secret reader role (getSecret alone), and nothing else. On the Service Bus binding a pool
# receives and scales on its own queues alone (its continuous_worker queue and, with its
# run_to_completion job, its run_to_completion queue), and publishes at namespace scope (ADR 0102
# §1, A2, A3).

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

# The core pool's signing keys grants, as kv_signing_keys_workers, audit_kv_signing_keys_workers and
# erasure_kv_signing_keys_workers (keyvault.tf). On the main vault this role reaches every key and
# secret in it, setSecret included, except the install-* secrets other than the pool's own, which its
# condition keeps it off. That grant stays until an application release reads the erasure vault.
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

# On the erasure vault, for the erasure job. Whoever holds this role there can sign an erasure
# listing, replace the suppression key or move the mark, so no other pool gets it. No condition: the
# vault holds no install-* names.
resource "azurerm_role_assignment" "erasure_kv_signing_keys" {
  count = var.signing_keys ? 1 : 0

  scope              = var.erasure_key_vault_id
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

# The integration pool reads the suppression key and the mark, for the suppression check, as
# erasure_kv_secret_reader does for ca-api (keyvault.tf): getSecret alone, on the erasure vault
# alone. No key right and no write there.
resource "azurerm_role_assignment" "erasure_kv_secret_reader" {
  count = var.erasure_secret_reader ? 1 : 0

  scope              = var.erasure_key_vault_id
  role_definition_id = var.erasure_secret_reader_role_definition_id
  principal_id       = var.principal_id
}

# The Service Bus binding (ADR 0102 §1, A3). A pool publishes a job's signal to whichever pool runs
# it, after the commit that queues the job, so it sends at namespace scope, as sb_sender_workers
# (main.tf). Sender carries no receive, peek or manage right on any queue.
resource "azurerm_role_assignment" "sb_sender" {
  count = var.service_bus ? 1 : 0

  scope                = var.service_bus_namespace_id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = var.principal_id
}

# The pool's own queues, each the scope of the pair below: its continuous_worker queue first (index
# 0, as before), then, with the pool's run_to_completion job (ADR 0102 A2), its run_to_completion
# queue, which that job receives and settles one message from, and whose length its event trigger
# reads. The list's length is known at plan, as both switches are.
locals {
  service_bus_queue_ids = var.service_bus ? concat(
    [var.service_bus_queue_id],
    var.run_to_completion ? [var.run_to_completion_queue_id] : [],
  ) : []
}

# It receives from its own queues alone, never the namespace, the masterly-jobs queue or another
# pool's queue, so no pool, and no pool's run_to_completion job, can drain or dead-letter another's
# signals. The namespace-scope Data Sender above covers the sweep's re-signal to the
# run_to_completion queue.
resource "azurerm_role_assignment" "sb_receiver" {
  count = length(local.service_bus_queue_ids)

  scope                = local.service_bus_queue_ids[count.index]
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = var.principal_id
}

# The pool's scale rule, and its run_to_completion job's trigger, read their queue's message count,
# which needs the Manage right that only Data Owner carries, as sb_scaler_workers (workers.tf). On
# the pool's own queues alone, so it can create, delete or purge no other entity. Data Owner
# includes receive, so it overlaps the grant above; the two are kept apart so that the scaler's
# grant can change without touching receive.
resource "azurerm_role_assignment" "sb_scaler" {
  count = length(local.service_bus_queue_ids)

  scope                = local.service_bus_queue_ids[count.index]
  role_definition_name = "Azure Service Bus Data Owner"
  principal_id         = var.principal_id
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
