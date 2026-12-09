### Changed

- Internal CI: the module's formatting, validation and mock-provider tests now also run on Terraform 1.17.3, the newest stable release, besides 1.10.5 (the `required_version` floor) and 1.12.2. The infrastructure scan moves to Trivy 0.77.0, which reports nothing new against the module, and every workflow sets up the same Python, 3.12. No input, output or resource changes, so an install plans no change.
- The nested `aca-env-consumption` module now requires `Azure/azapi` `~> 2.14`, the constraint the root module sets, rather than `~> 2.0`. A configuration using the module already resolves 2.14 or later through the root, so nothing it installs changes.
