# Each switch below drives a count, so the root passes values known at plan: the pool's key and
# the install's inputs, never an id.

variable "principal_id" {
  type        = string
  description = "Object id of the pool's own identity (id-<prefix>-workers-<pool>). Every grant here names it, and no other principal."
}

variable "identity_name" {
  type        = string
  description = "Name of the pool's identity: the display alias of its Azure Cache for Redis access policy."
}

variable "assignment_name" {
  type        = string
  description = "Name of the Azure Cache for Redis access policy assignment, unique within the cache, e.g. masterly-workers-core."
}

variable "acr_pull" {
  type        = bool
  description = "Grant AcrPull on acr_id: the module grants pull to its own identities (acr_id set, no token, no registry_identity_id)."
}

variable "acr_id" {
  type        = string
  default     = null
  description = "Resource id of the container registry, the scope of AcrPull. Read only with acr_pull."
}

variable "key_vault_id" {
  type        = string
  description = "Resource id of the install's main Key Vault, the scope of Key Vault Secrets User and of the main vault's signing keys grant."
}

variable "secrets_user_condition" {
  type        = string
  description = "The role assignment condition (version 2.0) on the pool's Key Vault Secrets User grant: getSecret only outside install-* or on the pool's own install-* secrets."
}

variable "signing_keys_condition" {
  type        = string
  default     = null
  description = "The role assignment condition (version 2.0) on the core pool's signing keys grant on the main vault. Required when signing_keys is true."
}

variable "signing_keys" {
  type        = bool
  description = "Grant the signing keys role on the main vault, on the audit vault and on the erasure vault. The root sets it for the core pool alone."
}

variable "signing_keys_role_definition_id" {
  type        = string
  default     = null
  description = "Role definition resource id of the install's signing keys role (azurerm_role_definition.signing_keys). Read only with signing_keys."
}

variable "audit_key_vault_id" {
  type        = string
  default     = null
  description = "Resource id of the audit Key Vault. Read only with signing_keys."
}

variable "erasure_key_vault_id" {
  type        = string
  default     = null
  description = "Resource id of the erasure Key Vault. Read only with signing_keys or erasure_secret_reader."
}

variable "erasure_secret_reader" {
  type        = bool
  description = "Grant the erasure secret reader role (getSecret alone: the suppression key and the mark) on the erasure vault. The root sets it for the integration pool alone."
}

variable "erasure_secret_reader_role_definition_id" {
  type        = string
  default     = null
  description = "Role definition resource id of the install's erasure secret reader role (azurerm_role_definition.erasure_secret_reader). Read only with erasure_secret_reader."
}

variable "acs_email" {
  type        = bool
  description = "Grant the install's email sender role on communication_service_id. The root sets it for the integration pool alone, with email_acs_enabled."
}

variable "acs_email_sender_role_definition_id" {
  type        = string
  default     = null
  description = "Role definition resource id of the install's email sender role (azurerm_role_definition.acs_email_sender). Read only with acs_email."
}

variable "communication_service_id" {
  type        = string
  default     = null
  description = "Resource id of the install's Azure Communication Services resource. Read only with acs_email."
}

variable "delivery_reader" {
  type        = bool
  description = "Grant the delivery secrets reader role (getSecret alone) on the delivery vault. The root sets it for the integration pool alone."
}

variable "delivery_key_vault_id" {
  type        = string
  default     = null
  description = "Resource id of the delivery Key Vault. Read only with delivery_reader."
}

variable "delivery_reader_role_definition_id" {
  type        = string
  default     = null
  description = "Role definition resource id of the install's delivery secrets reader role (azurerm_role_definition.delivery_reader). Read only with delivery_reader."
}

variable "service_bus" {
  type        = bool
  default     = false
  description = "Grant the Service Bus binding's roles: Azure Service Bus Data Sender on service_bus_namespace_id, and Data Receiver and Data Owner on service_bus_queue_id, the pool's own queue. The root sets it with enable_service_bus."
}

variable "service_bus_namespace_id" {
  type        = string
  default     = null
  description = "Resource id of the install's Service Bus namespace, the scope of Data Sender alone. Read only with service_bus."
}

variable "service_bus_queue_id" {
  type        = string
  default     = null
  description = "Resource id of the pool's own Service Bus queue (masterly-jobs-<pool>-continuous_worker), the scope of Data Receiver and Data Owner. Read only with service_bus."
}

variable "run_to_completion" {
  type        = bool
  default     = false
  description = "Grant Azure Service Bus Data Receiver and Data Owner on run_to_completion_queue_id too, the pool's run_to_completion queue, for the pool's run_to_completion job. Read only with service_bus; the root sets it when the pool's run_to_completion is set on the Service Bus binding."
}

variable "run_to_completion_queue_id" {
  type        = string
  default     = null
  description = "Resource id of the pool's run_to_completion queue (masterly-jobs-<pool>-run_to_completion), the scope of that pair. Read only with run_to_completion."
}

variable "managed_redis" {
  type        = bool
  description = "Assign the Azure Managed Redis access policy: redis_auth = \"entra\" on the managed offering."
}

variable "managed_redis_id" {
  type        = string
  default     = null
  description = "Resource id of the Azure Managed Redis instance. Read only with managed_redis."
}

variable "legacy_redis" {
  type        = bool
  description = "Assign the Azure Cache for Redis Data Contributor access policy: redis_auth = \"entra\" on the cache offering."
}

variable "redis_cache_id" {
  type        = string
  default     = null
  description = "Resource id of the Azure Cache for Redis instance. Read only with legacy_redis."
}
