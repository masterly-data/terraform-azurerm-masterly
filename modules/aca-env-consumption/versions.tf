terraform {
  required_version = ">= 1.10"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.0"
    }
    # The workload-profile read (main.tf). The same constraint as the root module's versions.tf,
    # which gives the reasoning; move the two together.
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.14"
    }
  }
}
