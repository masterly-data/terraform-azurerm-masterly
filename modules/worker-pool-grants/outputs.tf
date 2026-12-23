# Every role assignment and Redis policy this module makes, so that `terraform test` can assert the
# pool's whole grant set from the root.

output "role_assignments" {
  value = [
    for ra in concat(
      azurerm_role_assignment.acr_pull,
      [azurerm_role_assignment.kv_secrets_user],
      azurerm_role_assignment.kv_signing_keys,
      azurerm_role_assignment.audit_kv_signing_keys,
      azurerm_role_assignment.erasure_kv_signing_keys,
      azurerm_role_assignment.acs_email_sender,
      azurerm_role_assignment.delivery_kv_reader,
      azurerm_role_assignment.erasure_kv_secret_reader,
      azurerm_role_assignment.sb_sender,
      azurerm_role_assignment.sb_receiver,
      azurerm_role_assignment.sb_scaler,
      ) : {
      scope                = ra.scope
      role_definition_name = ra.role_definition_name
      role_definition_id   = ra.role_definition_id
      principal_id         = ra.principal_id
      condition            = ra.condition
      condition_version    = ra.condition_version
    }
  ]
  description = "The pool identity's role assignments: scope, role definition name and id, principal, and condition."
}

output "redis_access_policy_object_ids" {
  value = concat(
    azurerm_managed_redis_access_policy_assignment.this[*].object_id,
    azurerm_redis_cache_access_policy_assignment.this[*].object_id,
  )
  description = "Object ids the pool's Redis access policy assignments name: the pool's principal, or none without redis_auth = \"entra\"."
}
