# Outputs of identity.tf: the image references and the identities' ids.

# What the install pulls and how, after the deprecated inputs and the release channel are
# resolved: the answer to "which images will this plan seed, from where, with what credential",
# without reading the plan's container blocks. No credential material, only the mode.
output "image_references" {
  value = {
    api                      = local.api_image
    frontend                 = local.frontend_image
    registry_server          = local.registry_server
    registry_credential_mode = local.registry_credential_mode
    release_channel          = var.release_channel
    release_version          = local.release_channel_version
  }
  description = "The api and frontend image references the apps are created with, the registry server they pull from (empty when the apps have no registry block, as when registry_location, registry_credential_mode, a pull credential and acr_id are all omitted), the resolved registry_credential_mode, and the release channel with the MANIFEST.json release it resolved to. The release names where the default references came from; an image set explicitly is reported as given."
}

output "apps_identity_principal_id" {
  value       = module.apps_identity.principal_id
  description = "Principal (object) id of ca-api's user-assigned identity, id-<prefix>-apps (ca-workers runs as it too only with migrations = \"start\" on database_auth = \"entra\" on the starter server) — grant AcrPull on your registry scope to this principal when acr_id is left null in the managed_identity or customer_registry mode. The frontend, the migrate job with migrations = \"job\", and the workers wherever workers_identity_principal_id is set have their own; grant each. With registry_identity_id set, no app pulls as its own identity, and only that identity needs the grant."
}

output "apps_identity_client_id" {
  value       = module.apps_identity.client_id
  description = "Client id of ca-api's user-assigned identity, id-<prefix>-apps (DefaultAzureCredential's AZURE_CLIENT_ID)."
}

output "frontend_identity_principal_id" {
  value       = module.frontend_identity.principal_id
  description = "Principal (object) id of the frontend's own user-assigned identity — image pull only. Grant AcrPull on your registry scope to this principal too when acr_id is left null, unless registry_identity_id is set (the frontend then pulls as that identity)."
}

output "migrate_identity_principal_id" {
  value       = one(module.migrate_identity[*].principal_id)
  description = "Principal (object) id of the migrate job's own user-assigned identity (id-<prefix>-migrate, the job caj-migrate runs as), with migrations = \"job\"; null otherwise. Grant AcrPull on your registry scope to this principal too when acr_id is left null in the managed_identity or customer_registry mode, or the job cannot pull the api image; not with registry_identity_id set, when the job pulls as that identity."
}

output "workers_identity_principal_id" {
  value       = one(module.workers_identity[*].principal_id)
  description = "Principal (object) id of ca-workers' own user-assigned identity (id-<prefix>-workers, which ca-workers runs and pulls as), wherever ca-workers exists, except migrations = \"start\" with database_auth = \"entra\" on the starter server and an install without the Key Vault that pulls as its identities with acr_id null and registry_identity_id null; null otherwise, where ca-workers runs as the apps identity. Grant AcrPull on your registry scope to this principal before applying when acr_id is left null in the managed_identity or customer_registry mode, or ca-workers cannot pull the api image; not with registry_identity_id set, when ca-workers pulls as that identity."
}

output "serve_identity_principal_id" {
  value       = one(module.serve_identity[*].principal_id)
  description = "Principal (object) id of ca-serve's own user-assigned identity (id-<prefix>-serve), with mode = \"production\"; null otherwise. ca-serve runs as it once a serve image is known; it holds image pull (in the token mode, read of the registry-password secret instead) and, with migrations = \"job\" on the starter server, read of ca-serve's two database URL secrets alone, and on database_auth = \"entra\" it is the read-only Postgres role masterly_serve. Grant AcrPull on your registry scope to this principal too when acr_id is left null in the managed_identity or customer_registry mode, or ca-serve cannot pull its image; not with registry_identity_id set, when ca-serve pulls as that identity."
}

output "serve_identity_client_id" {
  value       = one(module.serve_identity[*].client_id)
  description = "Client id of ca-serve's own user-assigned identity, id-<prefix>-serve (DefaultAzureCredential's AZURE_CLIENT_ID), with mode = \"production\"; null otherwise."
}

output "serve_audit_identity_principal_id" {
  value       = one(module.serve_audit_identity[*].principal_id)
  description = "Principal (object) id of ca-serve's audit identity (id-<prefix>-serve-audit), the identity the migrate job binds the Postgres role masterly_serve_audit to (INSERT only on audit_events, audit_event_scopes and dbu_events). Created only with ca-serve on migrations = \"job\" on the starter server and database_auth = \"entra\"; null otherwise. It holds no Azure role, and needs none: grant it nothing."
}
