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
  description = "Principal (object) id of ca-serve's own user-assigned identity (id-<prefix>-serve), with mode = \"production\"; null otherwise. ca-serve runs as it once a serve image is known; it holds image pull only (in the token mode, read of the registry-password secret instead). Grant AcrPull on your registry scope to this principal too when acr_id is left null in the managed_identity or customer_registry mode, or ca-serve cannot pull its image; not with registry_identity_id set, when ca-serve pulls as that identity."
}

# Every role identity the module creates, in one place. Keys are fixed strings and pool names,
# so they are known at plan; each value carries identifiers only, never a credential.
output "identities" {
  value = {
    apps = {
      id           = module.apps_identity.id
      name         = module.apps_identity.name
      principal_id = module.apps_identity.principal_id
      client_id    = module.apps_identity.client_id
    }
    frontend = {
      id           = module.frontend_identity.id
      name         = module.frontend_identity.name
      principal_id = module.frontend_identity.principal_id
      client_id    = module.frontend_identity.client_id
    }
    migrate = one([for i in module.migrate_identity : {
      id           = i.id
      name         = i.name
      principal_id = i.principal_id
      client_id    = i.client_id
    }])
    workers = one([for i in module.workers_identity : {
      id           = i.id
      name         = i.name
      principal_id = i.principal_id
      client_id    = i.client_id
    }])
    serve = one([for i in module.serve_identity : {
      id           = i.id
      name         = i.name
      principal_id = i.principal_id
      client_id    = i.client_id
    }])
    edge = one([for i in module.edge_identity : {
      id           = i.id
      name         = i.name
      principal_id = i.principal_id
      client_id    = i.client_id
    }])
    worker_pools = { for pool, i in module.worker_pool_identity : pool => {
      id           = i.id
      name         = i.name
      principal_id = i.principal_id
      client_id    = i.client_id
    } }
  }
  description = "The user-assigned identities the apps run as, as a map keyed apps (ca-api, id-<prefix>-apps), frontend (ca-frontend), migrate (the migrate job, with migrations = \"job\"), workers (id-<prefix>-workers, exactly where workers_identity_principal_id is set), serve (ca-serve, with mode = \"production\"), edge (ca-edge, with edge set) and worker_pools. Each value is an object of id (the identity's resource id), name, principal_id (its object id, for role assignments) and client_id (its AZURE_CLIENT_ID), or null where the module creates no such identity. worker_pools maps each worker_pools key to the same object, and is empty without worker_pools. For granting the identities access from your own root, for example AcrPull on your registry or a role on a resource of yours, or for referencing them by id. Identifiers only, never a credential. The per-identity *_principal_id and *_client_id outputs carry the same values and stay."
}

output "serve_identity_client_id" {
  value       = one(module.serve_identity[*].client_id)
  description = "Client id of ca-serve's own user-assigned identity, id-<prefix>-serve (DefaultAzureCredential's AZURE_CLIENT_ID), with mode = \"production\"; null otherwise."
}
