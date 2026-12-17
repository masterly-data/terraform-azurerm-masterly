# The aca-container-app submodule's own guards, run against the submodule directly (mock
# providers — no cloud access). The root module always passes a scale rule an identity it
# attaches, so these refusals cannot be reached through it; they are proven here instead.

mock_provider "azurerm" {}

variables {
  name                       = "ca-test"
  resource_group_name        = "rg-test"
  environment_id             = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.App/managedEnvironments/aca-test"
  image                      = "registry.example.invalid/api:v0.0.0"
  ingress_enabled            = false
  user_assigned_identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-attached"]
}

# A scale rule authenticates as an identity attached to the app; one that is not attached is
# refused at plan rather than by Azure at apply.
run "a_scale_rule_identity_not_attached_to_the_app_is_refused" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    custom_scale_rules = [{
      name             = "jobs-queue"
      custom_rule_type = "azure-servicebus"
      metadata         = { queueName = "jobs", namespace = "sb-test", messageCount = "5" }
      identity_id      = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-other"
    }]
  }

  expect_failures = [azurerm_container_app.this]
}

# The same rule with the attached identity, and one with no identity, plan.
run "a_scale_rule_with_the_attached_identity_or_none_plans" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    custom_scale_rules = [
      {
        name             = "jobs-queue"
        custom_rule_type = "azure-servicebus"
        metadata         = { queueName = "jobs", namespace = "sb-test", messageCount = "5" }
        identity_id      = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-attached"
      },
      {
        name             = "no-identity"
        custom_rule_type = "azure-servicebus"
        metadata         = { queueName = "jobs", namespace = "sb-test", messageCount = "5" }
      },
    ]
  }

  assert {
    condition     = length(output.scale.custom_scale_rules) == 2
    error_message = "Both scale rules must reach the app."
  }
}

# Threat: a published app serves plain HTTP, so a bearer token crosses the network in clear.
# The root never asks for it (security_profile.tftest.hcl asserts every app it publishes), so the
# refusal is proven here, where it can be reached.
run "external_ingress_with_plain_http_is_refused" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    ingress_enabled        = true
    ingress_external       = true
    ingress_target_port    = 8001
    ingress_allow_insecure = true
  }

  expect_failures = [var.ingress_allow_insecure]
}

# Plain HTTP on internal ingress (ca-api's in-environment hop), and external ingress without it,
# both plan.
run "internal_ingress_with_plain_http_plans" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    ingress_enabled        = true
    ingress_external       = false
    ingress_target_port    = 8001
    ingress_allow_insecure = true
  }

  assert {
    condition     = output.ingress_external == false && output.ingress_allow_insecure == true
    error_message = "Internal ingress may keep plain HTTP for the hop inside the environment."
  }
}

run "external_ingress_without_plain_http_plans" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    ingress_enabled     = true
    ingress_external    = true
    ingress_target_port = 3000
  }

  assert {
    condition     = output.ingress_external == true && output.ingress_allow_insecure == false
    error_message = "External ingress must default to HTTPS only."
  }
}

# With probe_port unset both probes target the ingress target port, as they did before the input
# existed, so every existing caller plans unchanged.
run "probes_default_to_the_ingress_target_port" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    ingress_enabled      = true
    ingress_target_port  = 3000
    liveness_probe_path  = "/healthz"
    readiness_probe_path = "/readyz"
  }

  assert {
    condition = (
      azurerm_container_app.this.template[0].container[0].liveness_probe[0].port == 3000 &&
      azurerm_container_app.this.template[0].container[0].readiness_probe[0].port == 3000 &&
      output.liveness_probe.port == 3000 &&
      output.readiness_probe.port == 3000
    )
    error_message = "With probe_port unset both probes must target ingress_target_port."
  }
}

# An app with no ingress probes its own port: probe_port, with no ingress block rendered.
run "probe_port_sets_the_port_of_an_app_without_ingress" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    ingress_enabled      = false
    probe_port           = 8001
    liveness_probe_path  = "/healthz"
    readiness_probe_path = "/readyz"
  }

  assert {
    condition = (
      azurerm_container_app.this.template[0].container[0].liveness_probe[0].port == 8001 &&
      azurerm_container_app.this.template[0].container[0].readiness_probe[0].port == 8001 &&
      output.liveness_probe.port == 8001 &&
      output.readiness_probe.port == 8001 &&
      output.ingress_enabled == false
    )
    error_message = "probe_port must set both probes' port, with ingress off."
  }
}

# probe_port wins over ingress_target_port when both are set.
run "probe_port_overrides_the_ingress_target_port" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    ingress_enabled      = true
    ingress_target_port  = 3000
    probe_port           = 8001
    liveness_probe_path  = "/healthz"
    readiness_probe_path = "/readyz"
  }

  assert {
    condition     = output.liveness_probe.port == 8001 && output.readiness_probe.port == 8001
    error_message = "probe_port must take precedence over ingress_target_port."
  }
}

run "probe_port_zero_is_refused" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    probe_port = 0
  }

  expect_failures = [var.probe_port]
}

run "probe_port_above_65535_is_refused" {
  command = plan

  module {
    source = "./modules/aca-container-app"
  }

  variables {
    probe_port = 65536
  }

  expect_failures = [var.probe_port]
}
