#region sql-vm
resource "azurerm_windows_virtual_machine" "this" {
  name                = var.vm_mssql_win_name
  resource_group_name = var.resource_group_name
  location            = var.location
  zone                = var.vm_mssql_win_zone

  admin_username             = var.admin_username
  admin_password             = var.admin_password
  disk_controller_type       = "NVMe"
  encryption_at_host_enabled = true
  network_interface_ids      = [azurerm_network_interface.this.id]
  secure_boot_enabled        = true
  size                       = var.vm_mssql_win_size
  source_image_id            = var.vm_image_gallery_id == null ? null : "${var.vm_image_gallery_id}/images/mssqlwin"
  vtpm_enabled               = true

  # Scheduled patching (Customer Managed Schedules): see the vnet-shared maintenance configuration.
  bypass_platform_safety_checks_on_user_schedule_enabled = true
  patch_assessment_mode                                  = "AutomaticByPlatform"
  patch_mode                                             = "AutomaticByPlatform"

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = var.vm_mssql_win_storage_account_type_os_disk
  }

  dynamic "source_image_reference" {
    for_each = var.vm_image_gallery_id == null ? [1] : []

    content {
      publisher = var.vm_mssql_win_image_publisher
      offer     = var.vm_mssql_win_image_offer
      sku       = var.vm_mssql_win_image_sku
      version   = var.vm_mssql_win_image_version
    }
  }

  # The system-assigned identity is the default for unqualified IMDS token requests, so it stays the identity for Key
  # Vault and storage access (Connect-AzAccount -Identity, the CSE's managedIdentity = {}). The graph reader identity is
  # used only by SQL Server, for Microsoft Entra authentication (see sql_virtual_machine_entra_authentication).
  identity {
    type         = "SystemAssigned, UserAssigned"
    identity_ids = [var.graph_reader_identity_id]
  }
}

resource "azurerm_managed_disk" "disks" {
  for_each = local.disks

  resource_group_name = var.resource_group_name
  name                = "${module.naming.names["disk"].name}-${each.value.name}"
  location            = var.location
  zone                = var.vm_mssql_win_zone

  create_option        = "Empty"
  disk_size_gb         = each.value.disk_size_gb
  disk_iops_read_write = each.value.disk_iops_read_write
  disk_mbps_read_write = each.value.disk_mbps_read_write
  storage_account_type = var.vm_mssql_win_storage_account_type_data_disks
}

resource "azurerm_virtual_machine_data_disk_attachment" "attachments" {
  for_each = local.disks

  managed_disk_id    = azurerm_managed_disk.disks[each.key].id
  virtual_machine_id = azurerm_windows_virtual_machine.this.id
  lun                = each.value.lun
  caching            = each.value.caching
}

resource "azurerm_role_assignment" "assignments" {
  for_each = local.roles

  principal_id         = each.value.principal_id
  principal_type       = each.value.principal_type
  role_definition_name = each.value.role_definition_name
  scope                = each.value.scope
}
#endregion

#region sql-vm-configuration
# A new VM's guest agent may self-update at first boot and skip goal states meanwhile, so an
# installPatches request issued then is failed by the platform (#1023). This run command is itself a
# goal state, so it completes only once the agent is processing goal states again. It runs after the
# data disk attachments so those VM operations don't conflict with it or with patching.
resource "azurerm_virtual_machine_run_command" "wait_for_guest_agent" {
  name               = "WaitForGuestAgent"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.this.id
  depends_on         = [azurerm_virtual_machine_data_disk_attachment.attachments]

  source {
    script = file("${path.module}/scripts/Wait-GuestAgentReady.ps1")
  }

  timeouts {
    create = "30m"
    update = "30m"
  }
}

# Opt in to Microsoft Update before patching, so deploy-time and scheduled patching also cover SQL Server.
resource "azurerm_virtual_machine_run_command" "enable_microsoft_update" {
  name               = "EnableMicrosoftUpdate"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.this.id
  depends_on         = [azurerm_virtual_machine_run_command.wait_for_guest_agent]

  source {
    script = file("${path.module}/scripts/Enable-MicrosoftUpdate.ps1")
  }
}

# Patch first: install pending Critical/Security updates (and reboot if required) before any run
# command or extension runs, so update-driven reboots don't interrupt guest configuration.
# Runs after the guest agent readiness gate (and so after the data disk attachments) and the Microsoft Update opt-in.
# The apply fails if the patch run reports status "Failed" (e.g. a patch failed to install or the
# maximumDuration window ran out with patches outstanding), so configuration never runs on a
# partially patched VM. The patch result is also exported.
resource "azapi_resource_action" "install_patches" {
  type        = "Microsoft.Compute/virtualMachines@2025-04-01"
  resource_id = azurerm_windows_virtual_machine.this.id
  action      = "installPatches"
  method      = "POST"
  depends_on  = [azurerm_virtual_machine_run_command.enable_microsoft_update]

  body = {
    maximumDuration = "PT2H"
    rebootSetting   = "IfRequired"
    windowsParameters = {
      classificationsToInclude = ["Critical", "Security"]
    }
  }

  response_export_values = ["status", "rebootStatus", "installedPatchCount", "failedPatchCount", "pendingPatchCount", "maintenanceWindowExceeded"]

  timeouts {
    create = "135m"
  }

  lifecycle {
    postcondition {
      condition     = try(self.output.status, "") != "Failed"
      error_message = "Patch installation on ${azurerm_windows_virtual_machine.this.name} reported status Failed (maintenanceWindowExceeded=${try(self.output.maintenanceWindowExceeded, "unknown")}, installed=${try(self.output.installedPatchCount, "unknown")}, failed=${try(self.output.failedPatchCount, "unknown")}, pending=${try(self.output.pendingPatchCount, "unknown")}, rebootStatus=${try(self.output.rebootStatus, "unknown")})."
    }
  }
}

resource "azurerm_virtual_machine_extension" "join_domain" {
  name                       = "${module.naming.names["virtual_machine_extension"].name}-${var.vm_mssql_win_name}-JsonADDomainExtension"
  virtual_machine_id         = azurerm_windows_virtual_machine.this.id
  publisher                  = "Microsoft.Compute"
  type                       = "JsonADDomainExtension"
  type_handler_version       = "1.3"
  auto_upgrade_minor_version = true
  depends_on                 = [azapi_resource_action.install_patches]

  settings = jsonencode({
    Name    = var.adds_domain_name
    User    = "${local.adds_domain_name_netbios}\\${var.admin_username}"
    Restart = "false"
    Options = "3"
  })

  protected_settings = jsonencode({
    Password = var.admin_password
  })
}

# The domain join requires a reboot. With Restart = "true" the extension only schedules it and
# reports success, so run commands started next can be killed mid-run by the shutdown (#1024).
# Instead, restart synchronously and wait for the guest agent and WMI to settle before configuring.
resource "azapi_resource_action" "restart_after_domain_join" {
  type        = "Microsoft.Compute/virtualMachines@2025-04-01"
  resource_id = azurerm_windows_virtual_machine.this.id
  action      = "restart"
  method      = "POST"
  depends_on  = [azurerm_virtual_machine_extension.join_domain]

  timeouts {
    create = "30m"
  }
}

resource "time_sleep" "wait_for_domain_join_restart" {
  create_duration = "2m"
  depends_on      = [azapi_resource_action.restart_after_domain_join]
}

resource "azurerm_virtual_machine_run_command" "configure_firewall_rules" {
  name               = "ConfigureFirewallRules"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.this.id
  depends_on         = [time_sleep.wait_for_domain_join_restart]

  source {
    script = file("${path.module}/scripts/Configure-FirewallRules.ps1")
  }
}

resource "azurerm_virtual_machine_run_command" "configure_sql_login" {
  name               = "ConfigureSqlLogin"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.this.id
  depends_on         = [time_sleep.wait_for_domain_join_restart]

  source {
    script = file("${path.module}/scripts/Configure-SqlLogin.ps1")
  }

  parameter {
    name  = "DomainAdminUser"
    value = "${local.adds_domain_name_netbios}\\${var.admin_username}"
  }
}
#endregion

resource "azurerm_virtual_machine_extension" "configure_sql_server" {
  name                       = "${module.naming.names["virtual_machine_extension"].name}-${var.vm_mssql_win_name}-ConfigureSqlServer"
  virtual_machine_id         = azurerm_windows_virtual_machine.this.id
  publisher                  = "Microsoft.Compute"
  type                       = "CustomScriptExtension"
  type_handler_version       = "1.10"
  auto_upgrade_minor_version = true

  depends_on = [
    azurerm_virtual_machine_data_disk_attachment.attachments,
    azurerm_virtual_machine_run_command.configure_sql_login,
    time_sleep.wait_for_roles,
    azurerm_storage_blob.remote_scripts
  ]

  settings = jsonencode({
    fileUris = [
      for script_key, script in local.remote_scripts : "${var.storage_blob_endpoint}${var.storage_container_name}/${script.name}"
    ]
  })

  protected_settings = jsonencode({
    commandToExecute = "powershell.exe -ExecutionPolicy Unrestricted -Command \"$params = @{ ${join(" ", local.remote_scripts["orchestrator"].parameters)}}; .\\${local.remote_scripts["orchestrator"].name} @params\""
    managedIdentity  = {}
  })
}

# The new page file settings need a reboot. The extension can't reboot the VM itself without failing, and a reboot it
# schedules can interrupt the extensions that follow (the SQL IaaS Agent registration failed this way). Instead,
# restart synchronously and wait for the guest agent, WMI and the SQL Server startup task to settle, as after the
# domain join (#1024).
resource "azapi_resource_action" "restart_after_sql_configuration" {
  type        = "Microsoft.Compute/virtualMachines@2025-04-01"
  resource_id = azurerm_windows_virtual_machine.this.id
  action      = "restart"
  method      = "POST"
  depends_on  = [azurerm_virtual_machine_extension.configure_sql_server]

  timeouts {
    create = "30m"
  }
}

resource "time_sleep" "wait_for_sql_configuration_restart" {
  create_duration = "2m"
  depends_on      = [azapi_resource_action.restart_after_sql_configuration]
}
#endregion

#region azure-monitor-agent
resource "azurerm_virtual_machine_extension" "ama" {
  name                       = "AzureMonitorWindowsAgent"
  virtual_machine_id         = azurerm_windows_virtual_machine.this.id
  publisher                  = "Microsoft.Azure.Monitor"
  type                       = "AzureMonitorWindowsAgent"
  type_handler_version       = "1.2"
  auto_upgrade_minor_version = true
  automatic_upgrade_enabled  = true

  # Install AMA after domain join and configuration extensions to avoid extension sequencing
  # conflicts (see AMPLS_IMPLEMENTATION_PLAN.md Section 10, risk table).
  depends_on = [time_sleep.wait_for_sql_configuration_restart]
}

resource "azurerm_monitor_data_collection_rule_association" "mssqlwin1_dcr" {
  name                    = "${module.naming.names["data_collection_rule_association"].name}-${var.vm_mssql_win_name}"
  target_resource_id      = azurerm_windows_virtual_machine.this.id
  data_collection_rule_id = var.data_collection_rule_windows_id

  depends_on = [azurerm_virtual_machine_extension.ama]
}

resource "azurerm_monitor_data_collection_rule_association" "mssqlwin1_dce" {
  target_resource_id          = azurerm_windows_virtual_machine.this.id
  data_collection_endpoint_id = var.data_collection_endpoint_id

  depends_on = [azurerm_virtual_machine_extension.ama]
}
#endregion

#region sql-iaas-agent
# Register mssqlwin1 with the SQL IaaS Agent extension, for platform images and custom images alike. A custom image
# isn't registered automatically, and registration can't be baked into the image because the SQL virtual machine
# resource belongs to the VM's resource ID. Registration creates the SQL virtual machine resource (portal view) and
# installs SqlIaasExtension, so it runs after the other VM extensions to avoid concurrent extension operations.
# * sqlManagement = "Full" installs the agent services, so agent features can be turned on later. Although the API
#   reference marks sqlManagement as no longer used, without it the registration is lightweight (no agent) and the
#   service ignores leastPrivilegeMode, leaving it "NotSet".
# * leastPrivilegeMode = "Enabled" gives the agent's query service a custom SQL role per enabled feature instead of
#   sysadmin, which self-installed SQL Server (including custom images) would otherwise get.
# * No other connectivity settings (serverConfigurationsManagementSettings), so SQL Server isn't reconfigured.
#   Microsoft Entra authentication is enabled separately, by sql_virtual_machine_entra_authentication.
# * No Automated Patching (autoPatchingSettings): it's retiring and conflicts with Update Manager, which patches this
#   VM. See https://learn.microsoft.com/azure/azure-sql/virtual-machines/azure-update-manager-sql-vm
# * sqlImageSku (edition) is detected by the agent.
# See https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/sql-server-iaas-agent-extension-automate-management#permission-models
resource "azapi_resource" "sql_virtual_machine" {
  type      = "Microsoft.SqlVirtualMachine/sqlVirtualMachines@2023-10-01"
  name      = azurerm_windows_virtual_machine.this.name # Must match the VM name
  parent_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/${var.resource_group_name}"
  location  = var.location

  body = {
    properties = {
      virtualMachineResourceId = azurerm_windows_virtual_machine.this.id
      sqlServerLicenseType     = var.vm_mssql_win_sql_license_type
      sqlManagement            = "Full"
      leastPrivilegeMode       = "Enabled"
      enableAutomaticUpgrade   = true
    }
  }

  depends_on = [azurerm_virtual_machine_extension.ama]
}

# Enable Microsoft Entra authentication on the registered instance, like 'az sql vm enable-azure-ad-auth'. SQL Server uses
# the graph reader identity, attached to the VM, to look up Microsoft Entra principals in Microsoft Graph; the service
# validates its permissions. With least privilege mode, the agent gets a role for this feature only.
# Microsoft Entra authentication can't be disabled once enabled: removing it requires re-provisioning mssqlwin1.
# See https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/configure-azure-ad-authentication-for-sql-vm
resource "azapi_update_resource" "sql_virtual_machine_entra_authentication" {
  type        = "Microsoft.SqlVirtualMachine/sqlVirtualMachines@2023-10-01"
  resource_id = azapi_resource.sql_virtual_machine.id

  body = {
    properties = {
      serverConfigurationsManagementSettings = {
        azureAdAuthenticationSettings = {
          clientId = data.azurerm_user_assigned_identity.graph_reader.client_id
        }
      }
    }
  }

  timeouts {
    create = "30m"
    update = "30m"
  }
}

# Create the SQL admins Entra group as a sysadmin login. CREATE LOGIN ... FROM EXTERNAL PROVIDER works only after
# Microsoft Entra authentication is enabled, so this runs after it, unlike configure_sql_login.
resource "azurerm_virtual_machine_run_command" "configure_sql_entra_login" {
  name               = "ConfigureSqlEntraLogin"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.this.id
  depends_on         = [azapi_update_resource.sql_virtual_machine_entra_authentication]

  source {
    script = file("${path.module}/scripts/Configure-SqlEntraLogin.ps1")
  }

  parameter {
    name  = "EntraLoginName"
    value = var.sql_admin_login_name
  }

  parameter {
    name  = "EntraLoginObjectId"
    value = var.sql_admin_object_id
  }

  timeouts {
    create = "30m"
    update = "30m"
  }
}
#endregion

#region patching
# Assigned last, so scheduled installs and reboots can't interrupt deploy-time configuration.
resource "azurerm_maintenance_assignment_virtual_machine" "this" {
  location                     = var.location
  maintenance_configuration_id = var.maintenance_configuration_id
  virtual_machine_id           = azurerm_windows_virtual_machine.this.id

  depends_on = [
    azapi_resource.sql_virtual_machine,
    azurerm_monitor_data_collection_rule_association.mssqlwin1_dce,
    azurerm_monitor_data_collection_rule_association.mssqlwin1_dcr,
    azurerm_virtual_machine_run_command.configure_firewall_rules,
    azurerm_virtual_machine_run_command.configure_sql_entra_login,
  ]
}
#endregion
