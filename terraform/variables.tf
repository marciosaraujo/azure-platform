variable "project" {
  type        = string
  description = "Short name used in every resource name."
  default     = "azplat"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,11}$", var.project))
    error_message = "Use 3 to 12 lowercase letters or digits, starting with a letter."
  }
}

variable "location" {
  type        = string
  description = "Azure region. It must have three availability zones."
  default     = "eastus2"
}

variable "allowed_cidrs" {
  type        = list(string)
  description = "Public ranges allowed to reach the app, for example [\"203.0.113.10/32\"]."

  validation {
    condition     = length(var.allowed_cidrs) > 0 && alltrue([for c in var.allowed_cidrs : can(cidrhost(c, 0)) && !endswith(c, "/0")])
    error_message = "Provide at least one valid CIDR. /0 is rejected: the lab serves plain HTTP and must not be open to everyone."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "Azure requires a key on Linux VMs. Port 22 stays closed; use az vm run-command instead."
}

variable "alert_email" {
  type        = string
  description = "Receives health and budget alerts."
}

variable "monthly_budget" {
  type        = number
  description = "Budget alert threshold, in the billing currency. It notifies; it does not stop resources."
  default     = 30
}

variable "vm_size" {
  type        = string
  description = "VM size for the web tier."
  default     = "Standard_B2ats_v2"
}
