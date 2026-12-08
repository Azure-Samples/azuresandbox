variable "adds_domain_name" {
  type        = string
  description = "The AD DS domain name."

  validation {
    condition     = length(var.adds_domain_name) <= 255
    error_message = "Must be a valid domain name with a maximum length of 255 characters."
  }
}

variable "admin_password" {
  type        = string
  description = "The password used when provisioning administrator accounts. This should be a strong password that meets Azure's complexity requirements."
  sensitive   = true

  validation {
    condition     = length(var.admin_password) >= 8 && can(regex("[A-Z]", var.admin_password)) && can(regex("[a-z]", var.admin_password)) && can(regex("[0-9]", var.admin_password)) && can(regex("[!@#$%^&*()_+=\\[\\]{};':\"\\\\|,.<>/?-]", var.admin_password))
    error_message = "Password must be at least 8 characters long and include uppercase, lowercase, number, and special character."
  }
}

variable "admin_password_secret" {
  type        = string
  description = "The name of the key vault secret containing the admin password"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{1,127}$", var.admin_password_secret))
    error_message = "Must conform to Azure Key Vault secret naming requirements: it can only contain alphanumeric characters and hyphens, and must be between 1 and 127 characters long."
  }
}

variable "admin_username" {
  type        = string
  description = "The user name used when provisioning administrator accounts. This should conform to Windows username requirements (alphanumeric characters, periods, underscores, and hyphens, 1-20 characters)."

  validation {
    condition     = can(regex("^[a-zA-Z0-9._-]{1,20}$", var.admin_username))
    error_message = "Must conform to Windows username requirements: it can only contain alphanumeric characters, periods (.), underscores (_), and hyphens (-), and must be between 1 and 20 characters long."
  }
}

variable "admin_username_secret" {
  type        = string
  description = "The name of the key vault secret containing the admin username"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{1,127}$", var.admin_username_secret))
    error_message = "Must conform to Azure Key Vault secret naming requirements: it can only contain alphanumeric characters and hyphens, and must be between 1 and 127 characters long."
  }
}

variable "data_collection_endpoint_id" {
  type        = string
  description = "The ID of the data collection endpoint (DCE) to associate with mssqlwin1."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.Insights/dataCollectionEndpoints/[a-zA-Z0-9-]+$", var.data_collection_endpoint_id))
    error_message = "Must be a valid Azure Data Collection Endpoint resource ID in the format '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.Insights/dataCollectionEndpoints/{dceName}'."
  }
}

variable "data_collection_rule_windows_id" {
  type        = string
  description = "The ID of the Windows data collection rule (DCR) to associate with mssqlwin1."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9._()-]+/providers/Microsoft.Insights/dataCollectionRules/[a-zA-Z0-9-]+$", var.data_collection_rule_windows_id))
    error_message = "Must be a valid Azure Data Collection Rule resource ID in the format '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.Insights/dataCollectionRules/{dcrName}'."
  }
}

variable "graph_reader_identity_id" {
  type        = string
  description = "The resource ID of the shared user-assigned managed identity with Microsoft Graph read access (User.Read.All, GroupMember.Read.All, Application.Read.All). Attached to mssqlwin1 and used by SQL Server for Microsoft Entra authentication."

  validation {
    condition     = can(regex("(?i)^/subscriptions/[0-9a-f-]+/resourceGroups/[^/]+/providers/Microsoft\\.ManagedIdentity/userAssignedIdentities/[^/]+$", var.graph_reader_identity_id))
    error_message = "Must be a user-assigned managed identity resource ID."
  }
}

variable "key_vault_id" {
  type        = string
  description = "The existing key vault where secrets are stored"

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9-_()]+/providers/Microsoft.KeyVault/vaults/[a-zA-Z0-9-]+$", var.key_vault_id))
    error_message = "Must be a valid Azure Resource ID for a Key Vault. It should follow the format '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.KeyVault/vaults/{keyVaultName}'."
  }
}

variable "key_vault_name" {
  type        = string
  description = "The existing key vault where secrets are stored"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{3,24}$", var.key_vault_name))
    error_message = "Must conform to Azure Key Vault naming requirements: it can only contain alphanumeric characters and hyphens, must start with a letter, and must be between 3 and 24 characters long."
  }
}

variable "location" {
  type        = string
  description = "The name of the Azure Region where resources will be provisioned."

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.location))
    error_message = "Must be a valid Azure region name. It should only contain lowercase letters, numbers, and dashes (e.g., 'eastus', 'westus2', 'centralus')."
  }
}

variable "maintenance_configuration_id" {
  type        = string
  description = "The ID of the Azure Update Manager maintenance configuration owned by vnet-shared. The VM is assigned to it as the module's last deployment step, so it's patched on the sandbox schedule."

  validation {
    condition     = can(regex("(?i)^/subscriptions/[0-9a-f-]+/resourceGroups/[^/]+/providers/Microsoft\\.Maintenance/maintenanceConfigurations/[^/]+$", var.maintenance_configuration_id))
    error_message = "Must be a maintenance configuration resource ID: '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.Maintenance/maintenanceConfigurations/{name}'."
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

variable "sql_admin_login_name" {
  type        = string
  description = "The display name of the Entra ID group to be created as a Microsoft Entra login on mssqlwin1 and added to the sysadmin role."

  validation {
    condition     = length(var.sql_admin_login_name) > 0 && length(var.sql_admin_login_name) <= 128
    error_message = "Must be a non-empty string with a maximum length of 128 characters (the SQL Server login name limit)."
  }

  validation {
    condition     = !strcontains(var.sql_admin_login_name, "]") && !strcontains(var.sql_admin_login_name, "'")
    error_message = "Must not contain ']' or a single quote, because it's used as a SQL Server identifier."
  }
}

variable "sql_admin_object_id" {
  type        = string
  description = "The object ID of the Entra ID group to be created as a Microsoft Entra login on mssqlwin1 and added to the sysadmin role."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.sql_admin_object_id))
    error_message = "Must be a valid GUID in the format 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx'."
  }
}

variable "storage_account_id" {
  type        = string
  description = "The ID of the existing storage account where the remote scripts are stored."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9-_()]+/providers/Microsoft.Storage/storageAccounts/[a-zA-Z0-9]{3,24}$", var.storage_account_id))
    error_message = "Must be a valid Azure Resource ID for a storage account. It should follow the format '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.Storage/storageAccounts/{storageAccountName}'."
  }

}

variable "storage_container_id" {
  type        = string
  description = "The ID of the storage container where the remote scripts are stored."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9-_()]+/providers/Microsoft.Storage/storageAccounts/[a-zA-Z0-9]{3,24}/blobServices/default/containers/[a-z0-9]{3,63}$", var.storage_container_id))
    error_message = "Must be a valid Azure Resource ID for a storage container. It should follow the format '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.Storage/storageAccounts/{storageAccountName}/blobServices/default/containers/{containerName}'."
  }
}

variable "storage_container_name" {
  type        = string
  description = "The name of the storage container where remote scripts are stored."

  validation {
    condition     = can(regex("^[a-z0-9]{3,63}$", var.storage_container_name))
    error_message = "Must conform to Azure storage container naming requirements: it can only contain lowercase letters and numbers, and must be between 3 and 63 characters long."
  }
}

variable "storage_blob_endpoint" {
  type        = string
  description = "The endpoint for the storage blob."

  validation {
    condition     = can(regex("^https://[a-zA-Z0-9-]+\\.blob\\.core\\.windows\\.net/$", var.storage_blob_endpoint))
    error_message = "Must be a valid Azure Storage Blob endpoint. It should follow the format 'https://{storageAccountName}.blob.core.windows.net/'."
  }
}

variable "subnet_id" {
  type        = string
  description = "The ID of the existing subnet where the nic will be provisioned."

  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]+/resourceGroups/[a-zA-Z0-9-_()]+/providers/Microsoft.Network/virtualNetworks/[a-zA-Z0-9-_()]+/subnets/[a-zA-Z0-9-_()]+$", var.subnet_id))
    error_message = "Must be a valid Azure Resource ID for a subnet. It should follow the format '/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.Network/virtualNetworks/{vnetName}/subnets/{subnetName}'."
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

variable "vm_image_gallery_id" {
  type        = string
  description = "Optional resource ID of an Azure Compute Gallery with custom images. When set, mssqlwin1 uses the latest version of the 'mssqlwin' image definition and the 'vm_mssql_win_image_*' variables are ignored. Checked by the root module."
  default     = null
}

variable "vm_mssql_win_image_offer" {
  type        = string
  description = "The offer type of the virtual machine image used to create the database server VM"
  default     = "sql2025-ws2025"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-._]{1,64}$", var.vm_mssql_win_image_offer))
    error_message = "Must conform to Azure Marketplace image offer naming requirements: it can only contain alphanumeric characters, periods (.), underscores (_), and hyphens (-), and must be between 1 and 64 characters long."
  }
}

variable "vm_mssql_win_image_publisher" {
  type        = string
  description = "The publisher for the virtual machine image used to create the database server VM"
  default     = "MicrosoftSQLServer"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-._]{1,64}$", var.vm_mssql_win_image_publisher))
    error_message = "Must conform to Azure Marketplace image publisher naming requirements: it can only contain alphanumeric characters, periods (.), underscores (_), and hyphens (-), and must be between 1 and 64 characters long."
  }
}

variable "vm_mssql_win_image_sku" {
  type        = string
  description = "The sku of the virtual machine image used to create the database server VM"
  default     = "entdev-gen2"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-._]{1,64}$", var.vm_mssql_win_image_sku))
    error_message = "Must conform to Azure Marketplace image SKU naming requirements: it can only contain alphanumeric characters, periods (.), underscores (_), and hyphens (-), and must be between 1 and 64 characters long."
  }
}

variable "vm_mssql_win_image_version" {
  type        = string
  description = "The version of the virtual machine image used to create the database server VM"
  default     = "Latest"

  validation {
    condition     = can(regex("^(Latest|[0-9]+\\.[0-9]+\\.[0-9]+)$", var.vm_mssql_win_image_version))
    error_message = "Must conform to Azure Marketplace image version naming requirements: it must be 'Latest' or in the format 'Major.Minor.Patch' (e.g., '1.0.0')."
  }
}

variable "vm_mssql_win_name" {
  type        = string
  description = "The name of the database server VM"
  default     = "mssqlwin1"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{1,15}$", var.vm_mssql_win_name))
    error_message = "Must conform to Azure virtual machine naming conventions: it can only contain alphanumeric characters and hyphens (-), must start and end with an alphanumeric character, and must be between 1 and 15 characters long."
  }
}

variable "vm_mssql_win_size" {
  type        = string
  description = "The size of the virtual machine. Must be a Diskful Ddsv6 (general purpose) or Edsv6 (memory optimized) size with local NVMe temp disks and a minimum of 4 vCPUs."
  # default     = "Standard_D4ds_v6" # Now sourced from root variable 'vm_mssql_win_size'; see main.tf. (use az-vm list-skus to determine if this size is available in your region)

  validation {
    condition     = can(regex("^Standard_(D|E)[0-9]+ds_v6$", var.vm_mssql_win_size))
    error_message = "The 'vm_mssql_win_size' must be a Ddsv6 or Edsv6 Diskful size matching the pattern 'Standard_(D|E)<vCPU>ds_v6' (e.g. 'Standard_D4ds_v6', 'Standard_D8ds_v6', 'Standard_E4ds_v6', 'Standard_E16ds_v6'). Other Azure VM sizes are not currently supported by this module."
  }

  validation {
    condition     = !can(regex("^Standard_(D|E)[0-9]+ds_v6$", var.vm_mssql_win_size)) || tonumber(regex("^Standard_[DE]([0-9]+)ds_v6$", var.vm_mssql_win_size)[0]) >= 4
    error_message = "The 'vm_mssql_win_size' must specify a minimum of 4 vCPUs (e.g. 'Standard_D4ds_v6' or larger). Smaller sizes such as 'Standard_D2ds_v6' are not supported by this module."
  }
}

variable "vm_mssql_win_sql_license_type" {
  type        = string
  description = "The SQL Server license type used to register the virtual machine with the SQL IaaS Agent extension: 'PAYG', 'AHUB' or 'DR'."
  # default     = "PAYG" # Now sourced from root variable 'vm_mssql_win_sql_license_type'; see main.tf.

  validation {
    condition     = contains(["PAYG", "AHUB", "DR"], var.vm_mssql_win_sql_license_type)
    error_message = "The 'vm_mssql_win_sql_license_type' must be one of 'PAYG', 'AHUB' or 'DR'."
  }
}

variable "vm_mssql_win_storage_account_type_data_disks" {
  type        = string
  description = "The storage type to be used for the VMs data disks."
  default     = "PremiumV2_LRS"

  validation {
    condition     = contains(["Standard_LRS", "StandardSSD_ZRS", "Premium_LRS", "PremiumV2_LRS", "Premium_ZRS", "StandardSSD_LRS", "UltraSSD_LRS"], var.vm_mssql_win_storage_account_type_data_disks)
    error_message = "The 'vm_mssql_win_storage_account_type_data_disks' must be one of the valid Azure storage SKUs for managed disks: 'Standard_LRS', 'StandardSSD_LRS', 'StandardSSD_ZRS', 'Premium_LRS', 'PremiumV2_LRS', 'Premium_ZRS', or 'UltraSSD_LRS'."
  }
}

variable "vm_mssql_win_storage_account_type_os_disk" {
  type        = string
  description = "The storage type to be used for the VMs OS disk"
  default     = "Premium_LRS"

  validation {
    condition     = contains(["Standard_LRS", "StandardSSD_LRS", "Premium_LRS", "StandardSSD_ZRS", "Premium_ZRS"], var.vm_mssql_win_storage_account_type_os_disk)
    error_message = "The 'vm_mssql_win_storage_account_type' must be one of the valid Azure storage SKUs for managed disks: 'Standard_LRS', 'Premium_LRS', 'StandardSSD_LRS', 'Premium_ZRS', or 'StandardSSD_ZRS'."
  }
}

variable "vm_mssql_win_zone" {
  type        = string
  description = "The availability zone for the virtual machine."
  # default     = "2" # Now sourced from root variable 'vm_mssql_win_zone'; see main.tf. (use az-vm list-skus to determine if this zone is available in your region)

  validation {
    condition     = contains(["1", "2", "3"], var.vm_mssql_win_zone)
    error_message = "Must be a valid Azure availability zone: '1', '2', or '3'."
  }
}
