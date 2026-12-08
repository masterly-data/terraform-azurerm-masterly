variable "masterly_region" {
  type        = string
  description = "The install's Masterly geo (the root module's masterly_region): \"eu\" or \"us\". A geo this module version has no table for returns no control-plane hosts."

  validation {
    condition     = can(regex("^[a-z]{2,}$", var.masterly_region))
    error_message = "masterly_region must be a lowercase geo such as \"eu\" or \"us\"."
  }
}

variable "location" {
  type        = string
  default     = null
  description = "The Azure region the install is created in (the root module's location), such as \"swedencentral\" or \"Sweden Central\". It names the Storage.<region> service tag of the platform set. Null leaves that one entry out, for a caller that does not know the region yet."
}
