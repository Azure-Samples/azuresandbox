variable "additional_tags" {
  type        = map(string)
  description = "Extra tags merged over the base tags map."
  default     = {}
}

variable "auth_mode" {
  type        = string
  description = "How Terraform authenticates the azurerm, azapi and azuread providers: azure_cli (the user signed in with Azure CLI, the default), client_secret (service principal and secret), managed_identity (user-assigned managed identity on the Terraform execution host) or oidc (GitHub Actions OIDC token federated to a user-assigned managed identity or app registration)."
  default     = "azure_cli"

  validation {
    condition     = contains(["azure_cli", "client_secret", "managed_identity", "oidc"], var.auth_mode)
    error_message = "auth_mode must be one of: azure_cli, client_secret, managed_identity or oidc."
  }
}

variable "client_id" {
  type        = string
  description = "The client id of the identity Terraform authenticates as: the service principal appId when auth_mode is client_secret, the user-assigned managed identity client id when auth_mode is managed_identity, or the client id of the identity with the GitHub federated identity credentials when auth_mode is oidc. Must not be set when auth_mode is azure_cli."
  default     = null

  validation {
    condition     = var.client_id == null || can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.client_id))
    error_message = "client_id must be a valid GUID in the format 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx'."
  }

  validation {
    condition     = var.auth_mode != "azure_cli" || var.client_id == null
    error_message = "client_id should not be set when auth_mode = azure_cli."
  }

  validation {
    condition     = var.auth_mode == "azure_cli" || var.client_id != null
    error_message = "client_id must be set when auth_mode = client_secret, managed_identity or oidc."
  }
}

variable "client_secret" {
  type        = string
  description = "The service principal secret. Required only when auth_mode is client_secret. Set it with the TF_VAR_client_secret environment variable, never in a file."
  default     = null
  sensitive   = true

  validation {
    condition     = var.auth_mode != "client_secret" || try(length(var.client_secret), 0) >= 8
    error_message = "client_secret must be at least 8 characters long when auth_mode is client_secret. Set it with TF_VAR_client_secret."
  }
}

variable "enable_module_avd" {
  type        = bool
  description = "Set to true to enable the Azure Virtual Desktop (AVD) module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_avd || var.enable_module_vnet_app
    error_message = "enable_module_vnet_app must be true when enable_module_avd is true because the avd module references resources from the vnet_app module."
  }
}


variable "enable_module_mssql" {
  type        = bool
  description = "Set to true to enable the Azure SQL Database (mssql) module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_mssql || var.enable_module_vnet_app
    error_message = "enable_module_vnet_app must be true when enable_module_mssql is true because the mssql module references resources from the vnet_app module."
  }
}

variable "enable_module_mysql" {
  type        = bool
  description = "Set to true to enable the Azure Database for MySQL (mysql) module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_mysql || var.enable_module_vnet_app
    error_message = "enable_module_vnet_app must be true when enable_module_mysql is true because the mysql module references resources from the vnet_app module."
  }
}

variable "enable_module_petstore" {
  type        = bool
  description = "Set to true to enable the petstore module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_petstore || (var.enable_module_vnet_app && var.enable_module_vm_jumpbox_linux)
    error_message = "enable_module_vnet_app and enable_module_vm_jumpbox_linux must be true when enable_module_petstore is true because the petstore module references resources from the vnet_app module and builds its image on jumplinux1."
  }
}

variable "enable_module_vm_jumpbox_linux" {
  type        = bool
  description = "Set to true to enable the vm_jumpbox_linux module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_vm_jumpbox_linux || var.enable_module_vnet_app
    error_message = "enable_module_vnet_app must be true when enable_module_vm_jumpbox_linux is true because the vm_jumpbox_linux module references resources from the vnet_app module."
  }
}

variable "enable_module_vm_mssql_win" {
  type        = bool
  description = "Set to true to enable the vm_mssql_win module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_vm_mssql_win || var.enable_module_vnet_app
    error_message = "enable_module_vnet_app must be true when enable_module_vm_mssql_win is true because the vm_mssql_win module references resources from the vnet_app module."
  }
}

variable "enable_module_vnet_app" {
  type        = bool
  description = "Set to true to enable the vnet_app module, false to skip it."
  default     = false
}

variable "enable_module_vnet_onprem" {
  type        = bool
  description = "Set to true to enable the vnet_onprem module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_vnet_onprem || (var.enable_module_vnet_app && var.enable_module_vwan)
    error_message = "enable_module_vnet_app and enable_module_vwan must both be true when enable_module_vnet_onprem is true because the vnet_onprem module references resources from both."
  }
}

variable "enable_module_vwan" {
  type        = bool
  description = "Set to true to enable the vwan module, false to skip it."
  default     = false

  validation {
    condition     = !var.enable_module_vwan || var.enable_module_vnet_app
    error_message = "enable_module_vnet_app must be true when enable_module_vwan is true because the vwan module references resources from the vnet_app module."
  }
}

variable "entra_tenant_id" {
  type        = string
  description = "The Microsoft Entra tenant id."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.entra_tenant_id))
    error_message = "Must be a valid GUID in the format 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx'."
  }
}

variable "graph_reader_identity_id" {
  type        = string
  description = "Optional resource ID of a pre-created user-assigned managed identity that has the Microsoft Graph application permissions User.Read.All, GroupMember.Read.All and Application.Read.All. Modules attach it to Azure resources that look up Microsoft Entra users, groups and service principals. Required when auth_mode isn't azure_cli and a module that uses it is enabled. When null with auth_mode = azure_cli, Terraform creates the identity and grants the permissions, which requires the operator to have Privileged Role Administrator active. The identity must be in the same subscription as the sandbox."
  default     = null

  validation {
    condition     = var.graph_reader_identity_id == null || can(regex("(?i)^/subscriptions/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/resourceGroups/[^/]+/providers/Microsoft\\.ManagedIdentity/userAssignedIdentities/[^/]+$", var.graph_reader_identity_id))
    error_message = "Must be null or a user-assigned managed identity resource ID: '/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.ManagedIdentity/userAssignedIdentities/<identity-name>'."
  }

  validation {
    condition     = var.graph_reader_identity_id == null || try(lower(split("/", var.graph_reader_identity_id)[2]) == lower(var.subscription_id), false)
    error_message = "The graph reader identity must be in the same subscription as the sandbox ('subscription_id')."
  }

  # Keep the module list in sync with local.enable_graph_reader_identity.
  validation {
    condition     = var.auth_mode == "azure_cli" || !(var.enable_module_mssql || var.enable_module_mysql || var.enable_module_vm_mssql_win) || var.graph_reader_identity_id != null
    error_message = "graph_reader_identity_id must be set when auth_mode isn't azure_cli and a module that uses the graph reader identity is enabled. See 'Graph Reader Identity' in the root README for the modules that use it and how the entra administrator creates and grants it."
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

variable "operator_object_id" {
  type        = string
  description = "The Microsoft Entra object id of the operator: the signed-in user who provisions this configuration. The operator is granted data-plane role assignments on the resources it creates."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.operator_object_id))
    error_message = "Must be a valid GUID in the format 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx'."
  }
}

variable "patch_schedule_duration" {
  type        = string
  description = "The length of the Azure Update Manager maintenance window for scheduled patching of all sandbox VMs, in 'HH:mm' format. Must be between '01:30' and '03:55'."
  default     = "03:55"

  validation {
    condition = (
      can(regex("^[0-9]{2}:[0-5][0-9]$", var.patch_schedule_duration)) &&
      try(tonumber(split(":", var.patch_schedule_duration)[0]) * 60 + tonumber(split(":", var.patch_schedule_duration)[1]) >= 90, false) &&
      try(tonumber(split(":", var.patch_schedule_duration)[0]) * 60 + tonumber(split(":", var.patch_schedule_duration)[1]) <= 235, false)
    )
    error_message = "Must be in 'HH:mm' format and between '01:30' and '03:55', the limits for in-guest patching maintenance windows."
  }
}

variable "patch_schedule_linux_classifications" {
  type        = list(string)
  description = "The update classifications installed on Linux VMs by the scheduled patching maintenance configuration. Valid values are 'Critical', 'Security' and 'Other'."
  default     = ["Critical", "Security"]

  validation {
    condition     = length(var.patch_schedule_linux_classifications) > 0 && alltrue([for c in var.patch_schedule_linux_classifications : contains(["Critical", "Security", "Other"], c)])
    error_message = "Must contain one or more of 'Critical', 'Security' and 'Other'."
  }
}

variable "patch_schedule_reboot" {
  type        = string
  description = "The reboot setting for scheduled patching of all sandbox VMs: 'IfRequired', 'Never' or 'Always'."
  default     = "IfRequired"

  validation {
    condition     = contains(["IfRequired", "Never", "Always"], var.patch_schedule_reboot)
    error_message = "Must be 'IfRequired', 'Never' or 'Always'."
  }
}

variable "patch_schedule_recurrence" {
  type        = string
  description = "How often scheduled patching runs, in maintenance configuration recurrence syntax, e.g. '1Week Sunday', '1Day' or '1Month Second Tuesday Offset4'."
  default     = "1Week Sunday"

  validation {
    condition     = can(regex("^[0-9]*(Day|Week|Month)s?( .+)?$", var.patch_schedule_recurrence))
    error_message = "Must use maintenance configuration recurrence syntax, e.g. '1Week Sunday', '1Day' or '1Month Second Tuesday Offset4'."
  }
}

variable "patch_schedule_start_time" {
  type        = string
  description = "The time of day scheduled patching starts, in 'HH:mm' (24-hour) format, in the time zone set by 'patch_schedule_time_zone'."
  default     = "03:00"

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.patch_schedule_start_time))
    error_message = "Must be a 24-hour time in 'HH:mm' format, e.g. '03:00'."
  }
}

variable "patch_schedule_time_zone" {
  type        = string
  description = "The Windows time zone ID used for the scheduled patching start time, e.g. 'UTC' or 'Pacific Standard Time'."
  default     = "UTC"

  validation {
    condition     = can(regex("^[A-Za-z0-9 .+()-]{1,64}$", var.patch_schedule_time_zone))
    error_message = "Must be a Windows time zone ID, e.g. 'UTC' or 'Pacific Standard Time'."
  }
}

variable "patch_schedule_windows_classifications" {
  type        = list(string)
  description = "The update classifications installed on Windows VMs by the scheduled patching maintenance configuration. Valid values are 'Critical', 'Security', 'UpdateRollup', 'FeaturePack', 'ServicePack', 'Definition', 'Tools' and 'Updates'."
  default     = ["Critical", "Security", "UpdateRollup", "Definition", "Updates"]

  validation {
    condition     = length(var.patch_schedule_windows_classifications) > 0 && alltrue([for c in var.patch_schedule_windows_classifications : contains(["Critical", "Security", "UpdateRollup", "FeaturePack", "ServicePack", "Definition", "Tools", "Updates"], c)])
    error_message = "Must contain one or more of 'Critical', 'Security', 'UpdateRollup', 'FeaturePack', 'ServicePack', 'Definition', 'Tools' and 'Updates'."
  }
}

variable "subscription_id" {
  type        = string
  description = "The Azure subscription id used to provision resources."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.subscription_id))
    error_message = "Must be a valid GUID in the format 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx'."
  }
}

variable "tags" {
  type        = map(any)
  description = "The tags in map format to be used when creating new resources."
  default     = { costcenter = "mycostcenter", environment = "dev", project = "sand" }

  validation {
    condition = alltrue([
      for key, value in var.tags :
      can(regex("^[a-zA-Z0-9._-]{1,512}$", key)) &&
      can(regex("^[a-zA-Z0-9._ -]{0,256}$", value))
    ])
    error_message = "Each tag key must be 1-512 characters long and consist of alphanumeric characters, periods (.), underscores (_), or hyphens (-). Each tag value must be 0-256 characters long and consist of alphanumeric characters, periods (.), underscores (_), spaces, or hyphens (-)."
  }

  validation {
    condition = alltrue([
      for key in ["project", "environment"] :
      trimspace(tostring(lookup(var.tags, key, ""))) != ""
    ])
    error_message = "The 'tags' variable must include non-empty 'project' and 'environment' keys, which are used in resource names."
  }
}

variable "vm_avd_size" {
  type        = string
  description = "The size of the Azure Virtual Desktop session host virtual machines: 'sessionhost1' and 'sessionhost2'. Must be a v6 D-series size (Dsv6, Dlsv6, Ddsv6, Dldsv6 or the AMD 'a' variants), which support Trusted Launch, the NVMe disk controller and Accelerated Networking."
  default     = "Standard_D4s_v6"

  validation {
    condition     = can(regex("^Standard_D[0-9]+a?l?d?s_v6$", var.vm_avd_size))
    error_message = "The 'vm_avd_size' must be a v6 D-series size matching the pattern 'Standard_D<vCPU>[a][l][d]s_v6' (e.g. 'Standard_D4s_v6', 'Standard_D4ds_v6', 'Standard_D4as_v6'). These sizes support Trusted Launch, the NVMe disk controller and Accelerated Networking."
  }
}

variable "vm_image_gallery_id" {
  type        = string
  description = "Optional resource ID of an Azure Compute Gallery with custom images built by the rg-devops-iac image-gallery module. When null (the default), the sandbox VMs use platform images and install their software at deployment time. When set, the VMs of enabled modules use the latest version of the matching custom image ('adds', 'jumpwin', 'jumplinux', 'mssqlwin'). The gallery must be in the same subscription and region as the sandbox."
  default     = null

  validation {
    condition     = var.vm_image_gallery_id == null || can(regex("(?i)^/subscriptions/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/resourceGroups/[^/]+/providers/Microsoft\\.Compute/galleries/[^/]+$", var.vm_image_gallery_id))
    error_message = "Must be null or an Azure Compute Gallery resource ID: '/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.Compute/galleries/<gallery-name>'."
  }

  validation {
    condition     = var.vm_image_gallery_id == null || try(lower(split("/", var.vm_image_gallery_id)[2]) == lower(var.subscription_id), false)
    error_message = "The gallery must be in the same subscription as the sandbox ('subscription_id')."
  }
}

variable "vm_jumpbox_size" {
  type        = string
  description = "The size of the jumpbox and domain controller virtual machines: 'jumpwin1', 'jumplinux1', and 'adds1', as well as 'jumpwin2' and 'adds2' when the vnet_onprem module is enabled. Must be a v6 D-series size (Dsv6, Dlsv6, Ddsv6, Dldsv6 or the AMD 'a' variants), which support Trusted Launch, the NVMe disk controller and Accelerated Networking."
  default     = "Standard_D2ls_v6"

  validation {
    condition     = can(regex("^Standard_D[0-9]+a?l?d?s_v6$", var.vm_jumpbox_size))
    error_message = "The 'vm_jumpbox_size' must be a v6 D-series size matching the pattern 'Standard_D<vCPU>[a][l][d]s_v6' (e.g. 'Standard_D2ls_v6', 'Standard_D2s_v6', 'Standard_D2ds_v6', 'Standard_D2als_v6'). These sizes support Trusted Launch, the NVMe disk controller and Accelerated Networking."
  }
}

variable "vm_mssql_win_size" {
  type        = string
  description = "The size of the database server virtual machine 'mssqlwin1'. Must be a Diskful Ddsv6 (general purpose) or Edsv6 (memory optimized) size with local NVMe temp disks and a minimum of 4 vCPUs."
  default     = "Standard_D4ds_v6" # use az-vm list-skus to determine if this size is available in your region

  validation {
    condition     = can(regex("^Standard_(D|E)[0-9]+ds_v6$", var.vm_mssql_win_size))
    error_message = "The 'vm_mssql_win_size' must be a Ddsv6 or Edsv6 Diskful size matching the pattern 'Standard_(D|E)<vCPU>ds_v6' (e.g. 'Standard_D4ds_v6', 'Standard_D8ds_v6', 'Standard_E4ds_v6', 'Standard_E16ds_v6'). Other Azure VM sizes are not currently supported by this module."
  }
}

variable "vm_mssql_win_sql_license_type" {
  type        = string
  description = "The SQL Server license type used to register 'mssqlwin1' with the SQL IaaS Agent extension: 'PAYG' (pay-as-you-go), 'AHUB' (Azure Hybrid Benefit) or 'DR' (free disaster recovery replica). The default SQL Server Developer edition image has no SQL Server license charge."
  default     = "PAYG"

  validation {
    condition     = contains(["PAYG", "AHUB", "DR"], var.vm_mssql_win_sql_license_type)
    error_message = "The 'vm_mssql_win_sql_license_type' must be one of 'PAYG', 'AHUB' or 'DR'."
  }
}

variable "vm_mssql_win_zone" {
  type        = string
  description = "The availability zone for the database server virtual machine 'mssqlwin1'. Required because the module's SQL Server data and log disks use Premium SSD v2 (PremiumV2_LRS), which is a zonal-only disk type."
  default     = "2" # use az-vm list-skus to determine if this zone is available in your region/subscription

  validation {
    condition     = contains(["1", "2", "3"], var.vm_mssql_win_zone)
    error_message = "Must be a valid Azure availability zone: '1', '2', or '3'."
  }
}
