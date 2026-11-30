variable "deployment_identity" {
  type        = string
  description = "managed_identity or oidc. oidc adds federated identity credentials and the runner power state identity."

  validation {
    condition     = contains(["managed_identity", "oidc"], var.deployment_identity)
    error_message = "deployment_identity must be managed_identity or oidc."
  }
}

variable "deployment_identity_id" {
  type        = string
  description = "The resource id of the root module's deployment identity."

  validation {
    condition     = can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.ManagedIdentity/userAssignedIdentities/[^/]+$", var.deployment_identity_id))
    error_message = "deployment_identity_id must be the resource id of a user-assigned managed identity."
  }
}

variable "deployment_identity_github_environments" {
  type        = list(string)
  description = "The GitHub Actions environments whose jobs can sign in as the deployment identity. One federated identity credential is created per environment. Only used when var.deployment_identity is oidc."

  validation {
    condition     = var.deployment_identity != "oidc" || length(var.deployment_identity_github_environments) > 0
    error_message = "deployment_identity_github_environments must contain at least one environment when deployment_identity is oidc."
  }
}

variable "github_repository_id" {
  type        = number
  description = "The numeric id of the GitHub repository. Only used when var.deployment_identity is oidc. When null, it is looked up from the repository in var.github_runner_url."
  default     = null
}

variable "github_repository_owner_id" {
  type        = number
  description = "The numeric id of the user or organization that owns the GitHub repository. Only used when var.deployment_identity is oidc. When null, it is looked up from the repository in var.github_runner_url."
  default     = null
}

variable "github_runner_labels" {
  type        = list(string)
  description = "Labels that route GitHub Actions workflow jobs to the GitHub Actions self-hosted runner, in addition to the default self-hosted, linux and x64 labels."

  validation {
    condition     = alltrue([for label in var.github_runner_labels : can(regex("^[a-zA-Z0-9._-]{1,64}$", label))])
    error_message = "Each label must be 1-64 characters long and consist of alphanumeric characters, periods (.), underscores (_), or hyphens (-)."
  }
}

variable "github_runner_power_state_environment" {
  type        = string
  description = "The GitHub Actions environment whose jobs can sign in as the runner power state identity. Only used when var.deployment_identity is oidc."

  validation {
    condition     = var.deployment_identity != "oidc" || can(regex("^[A-Za-z0-9._-]{1,255}$", var.github_runner_power_state_environment))
    error_message = "github_runner_power_state_environment must be a valid GitHub environment name when deployment_identity is oidc."
  }
}

variable "github_runner_token" {
  type        = string
  description = "The GitHub runner registration token used to register the self-hosted runner (expires after 1 hour). Ephemeral: delivered to the VM through a write-only Run Command protected parameter and never stored in Terraform state or the saved plan. Required only when the runner is registered (when the Run Command is created or var.github_runner_token_version changes)."
  sensitive   = true
  ephemeral   = true
  default     = null
}

variable "github_runner_token_version" {
  type        = number
  description = "The version of the write-only var.github_runner_token, required because Terraform can't detect changes to write-only values."
  default     = 1
}

variable "github_runner_url" {
  type        = string
  description = "The GitHub repository URL to register the self-hosted runner with, e.g. 'https://github.com/myorg/myrepo'."

  validation {
    condition     = can(regex("^https://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$", var.github_runner_url))
    error_message = "Must be a GitHub repository URL, e.g. 'https://github.com/myorg/myrepo'."
  }
}

variable "github_runner_version" {
  type        = string
  description = "The version of the GitHub Actions runner agent to install, without the leading 'v'."
  default     = "2.338.2"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.github_runner_version))
    error_message = "Must be a semantic version in the format 'Major.Minor.Patch' (e.g., '2.338.0')."
  }
}

variable "location" {
  type        = string
  description = "The name of the Azure Region where resources will be provisioned."
}

variable "resource_group_name" {
  type        = string
  description = "The name of the existing resource group."
}

variable "tags" {
  type        = map(any)
  description = "The tags in map format to be used when creating new resources."
}

variable "virtual_machine_id" {
  type        = string
  description = "The id of the Linux virtual machine (jumplinux2), available only after its apt-based extensions are installed. The runner is installed on it, and the runner power state identity can start and deallocate it."
}

variable "virtual_machine_name" {
  type        = string
  description = "The name of the Linux virtual machine (jumplinux2). The runner is registered with this name."
}
