variable "app_insights_connection_string" {
  type        = string
  description = "The connection string of the shared Application Insights resource. Local (instrumentation key) authentication is disabled, so this is only an endpoint/resource pointer; telemetry is authenticated with Microsoft Entra ID."
  sensitive   = true

  validation {
    condition     = can(regex("InstrumentationKey=", var.app_insights_connection_string))
    error_message = "Must be a valid Application Insights connection string containing 'InstrumentationKey='."
  }
}

variable "app_insights_id" {
  type        = string
  description = "The resource ID of the shared Application Insights resource that the container app publishes telemetry to."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.Insights/components/[a-zA-Z0-9._-]+$", var.app_insights_id))
    error_message = "Must be a valid Application Insights (Microsoft.Insights/components) resource ID."
  }
}

variable "appinsights_agent_version" {
  type        = string
  description = "The version of the Application Insights Java agent to install in the image. Combined with the source image tag to form the image tag."
  default     = "3.7.10"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.appinsights_agent_version))
    error_message = "Must be a valid semantic version (e.g. '3.7.10')."
  }
}

variable "appinsights_role_name" {
  type        = string
  description = "The cloud role name reported to Application Insights (AppRoleName). Defaults to 'petstore'."
  default     = "petstore"

  validation {
    condition     = can(regex("^[a-zA-Z0-9._-]{1,255}$", var.appinsights_role_name))
    error_message = "Must be 1-255 characters and consist of alphanumeric characters, periods (.), underscores (_), or hyphens (-)."
  }
}

variable "container_apps_subnet_id" {
  type        = string
  description = "The resource ID of the subnet for Container Apps infrastructure."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.Network/virtualNetworks/[a-zA-Z0-9-]+/subnets/[a-zA-Z0-9-]+$", var.container_apps_subnet_id))
    error_message = "Must be a valid Azure subnet resource ID."
  }
}

variable "container_registry_id" {
  type        = string
  description = "The ID of an existing Azure Container Registry to use."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.ContainerRegistry/registries/[a-zA-Z0-9-]+$", var.container_registry_id))
    error_message = "Must be a valid Azure Container Registry resource ID in the format '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.ContainerRegistry/registries/{registryName}'."
  }
}

variable "jumplinux1_principal_id" {
  type        = string
  description = "The principal ID of the jumplinux1 system-assigned managed identity, granted AcrPush to build and push the instrumented image."

  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.jumplinux1_principal_id))
    error_message = "Must be a valid GUID."
  }
}

variable "jumplinux1_vm_id" {
  type        = string
  description = "The resource ID of the jumplinux1 virtual machine (from the vm-jumpbox-linux module) used to build and push the instrumented image."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.Compute/virtualMachines/[a-zA-Z0-9._-]+$", var.jumplinux1_vm_id))
    error_message = "Must be a valid Azure virtual machine resource ID."
  }
}

variable "location" {
  type        = string
  description = "The name of the Azure Region where resources will be provisioned."

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.location))
    error_message = "Must be a valid Azure region name. It should only contain lowercase letters, numbers, and dashes."
  }
}

variable "log_analytics_workspace_id" {
  type        = string
  description = "The resource ID of the Log Analytics workspace for Container Apps Environment."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.OperationalInsights/workspaces/[a-zA-Z0-9-]+$", var.log_analytics_workspace_id))
    error_message = "Must be a valid Azure Log Analytics workspace resource ID."
  }
}

variable "private_dns_zone_id" {
  type        = string
  description = "The resource ID of the private DNS zone for Container Apps Environment."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.Network/privateDnsZones/[a-zA-Z0-9.-]+$", var.private_dns_zone_id))
    error_message = "Must be a valid Azure private DNS zone resource ID."
  }
}

variable "private_endpoint_subnet_id" {
  type        = string
  description = "The resource ID of the subnet for private endpoints."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.Network/virtualNetworks/[a-zA-Z0-9-]+/subnets/[a-zA-Z0-9-]+$", var.private_endpoint_subnet_id))
    error_message = "Must be a valid Azure subnet resource ID."
  }
}

variable "resource_group_name" {
  type        = string
  description = "The name of the existing resource group for provisioning resources."

  validation {
    condition     = can(regex("^[a-zA-Z0-9._()-]{1,90}$", var.resource_group_name))
    error_message = "Must conform to Azure resource group naming requirements: it can only contain alphanumeric characters, periods (.), underscores (_), parentheses (()), and hyphens (-), and must be between 1 and 90 characters long."
  }
}

variable "source_container_image" {
  type        = string
  description = "The stock container image used as the base image for the instrumented build. Pin a specific tag: it is part of the image tag, so changing it triggers a rebuild."
  default     = "swaggerapi/petstore31:1.0.11"

  validation {
    condition     = can(regex("^[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+:[a-zA-Z0-9._-]+$", var.source_container_image))
    error_message = "Must be a valid Docker image name in the format 'repository/image:tag'."
  }
}

variable "tags" {
  type        = map(any)
  description = "The tags in map format to be used when creating new resources."

  validation {
    condition = alltrue([
      for key, value in var.tags :
      can(regex("^[a-zA-Z0-9._-]{1,512}$", key)) &&
      can(regex("^[a-zA-Z0-9._ -]{0,256}$", value))
    ])
    error_message = "Each tag key must be 1-512 characters long and consist of alphanumeric characters, periods (.), underscores (_), or hyphens (-). Each tag value must be 0-256 characters long and consist of alphanumeric characters, periods (.), underscores (_), spaces, or hyphens (-)."
  }
}

variable "unique_seed" {
  type        = string
  description = "A unique seed to be used for generating unique names for resources. This should be a string that is unique to the environment or deployment."

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{1,64}$", var.unique_seed))
    error_message = "Must only contain alphanumeric characters and hyphens (-), and must be between 1 and 32 characters long."
  }
}
