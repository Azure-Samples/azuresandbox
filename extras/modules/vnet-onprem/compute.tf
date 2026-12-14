#region domain controller vm
resource "azurerm_windows_virtual_machine" "vm_adds" {
  name                       = var.vm_adds_name
  resource_group_name        = var.resource_group_name
  location                   = var.location
  size                       = var.vm_adds_size
  admin_username             = "onprem${var.admin_username}"
  admin_password             = var.admin_password
  disk_controller_type       = "NVMe"
  encryption_at_host_enabled = true
  network_interface_ids      = [azurerm_network_interface.vm_adds.id]
  secure_boot_enabled        = true
  source_image_id            = var.vm_image_gallery_id == null ? null : "${var.vm_image_gallery_id}/images/adds"
  vtpm_enabled               = true

  # Scheduled patching (Customer Managed Schedules): see the vnet-shared maintenance configuration.
  bypass_platform_safety_checks_on_user_schedule_enabled = true
  patch_assessment_mode                                  = "AutomaticByPlatform"
  patch_mode                                             = "AutomaticByPlatform"

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = var.vm_adds_storage_account_type
  }

  dynamic "source_image_reference" {
    for_each = var.vm_image_gallery_id == null ? [1] : []

    content {
      publisher = var.vm_adds_image_publisher
      offer     = var.vm_adds_image_offer
      sku       = var.vm_adds_image_sku
      version   = var.vm_adds_image_version
    }
  }
}
#endregion

#region domain controller vm configuration
# A new VM's guest agent may self-update at first boot and skip goal states meanwhile, so an
# installPatches request issued then is failed by the platform (#1023). This run command is itself a
# goal state, so it completes only once the agent is processing goal states again.
resource "azurerm_virtual_machine_run_command" "vm_adds_wait_for_guest_agent" {
  name               = "WaitForGuestAgent"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_adds.id

  source {
    script = file("${path.module}/scripts/Wait-GuestAgentReady.ps1")
  }

  timeouts {
    create = "30m"
    update = "30m"
  }
}

# Opt in to Microsoft Update before patching, so deploy-time and scheduled patching also cover other Microsoft products.
resource "azurerm_virtual_machine_run_command" "vm_adds_enable_microsoft_update" {
  name               = "EnableMicrosoftUpdate"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_adds.id
  depends_on         = [azurerm_virtual_machine_run_command.vm_adds_wait_for_guest_agent]

  source {
    script = file("${path.module}/scripts/Enable-MicrosoftUpdate.ps1")
  }
}

# Patch first: install pending Critical/Security updates (and reboot if required) before any run
# command or extension configures the VM, so update-driven reboots don't interrupt guest configuration.
# The apply fails if the patch run reports status "Failed", so configuration never runs on a
# partially patched VM. The patch result is also exported.
resource "azapi_resource_action" "vm_adds_install_patches" {
  type        = "Microsoft.Compute/virtualMachines@2025-04-01"
  resource_id = azurerm_windows_virtual_machine.vm_adds.id
  action      = "installPatches"
  method      = "POST"
  depends_on  = [azurerm_virtual_machine_run_command.vm_adds_enable_microsoft_update]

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
      error_message = "Patch installation on ${azurerm_windows_virtual_machine.vm_adds.name} reported status Failed (maintenanceWindowExceeded=${try(self.output.maintenanceWindowExceeded, "unknown")}, installed=${try(self.output.installedPatchCount, "unknown")}, failed=${try(self.output.failedPatchCount, "unknown")}, pending=${try(self.output.pendingPatchCount, "unknown")}, rebootStatus=${try(self.output.rebootStatus, "unknown")})."
    }
  }
}

resource "azurerm_virtual_machine_run_command" "configure_adds" {
  name               = "ConfigureAdds"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_adds.id
  depends_on         = [azapi_resource_action.vm_adds_install_patches]

  source {
    script = file("${path.module}/scripts/Configure-Adds.ps1")
  }

  parameter {
    name  = "Domain"
    value = var.adds_domain_name
  }

  parameter {
    name  = "AdminUsername"
    value = "onprem${var.admin_username}"
  }

  parameter {
    name  = "ComputerName"
    value = var.vm_adds_name
  }

  protected_parameter {
    name  = "AdminPwd"
    value = var.admin_password
  }
}

resource "time_sleep" "wait_for_adds_reboot" {
  create_duration = "2m"
  depends_on      = [azurerm_virtual_machine_run_command.configure_adds]

  triggers = {
    configure_adds_id = azurerm_virtual_machine_run_command.configure_adds.id
  }
}

resource "azurerm_virtual_machine_run_command" "configure_adds_dns" {
  name               = "ConfigureAddsDns"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_adds.id
  depends_on         = [time_sleep.wait_for_adds_reboot]

  source {
    script = file("${path.module}/scripts/Configure-AddsDns.ps1")
  }

  parameter {
    name  = "Domain"
    value = var.adds_domain_name
  }

  parameter {
    name  = "AdminUsername"
    value = "onprem${var.admin_username}"
  }

  parameter {
    name  = "ComputerName"
    value = var.vm_adds_name
  }

  parameter {
    name  = "DnsResolverCloud"
    value = cidrhost(var.subnets_cloud["snet-misc-01"].address_prefixes[0], 4)
  }

  parameter {
    name  = "AddsDomainNameCloud"
    value = var.adds_domain_name_cloud
  }
}
#endregion

#region jumpbox VM
resource "azurerm_windows_virtual_machine" "vm_jumpbox_win" {
  name                       = var.vm_jumpbox_win_name
  resource_group_name        = var.resource_group_name
  location                   = var.location
  size                       = var.vm_jumpbox_win_size
  admin_username             = "onprem${var.admin_username}"
  admin_password             = var.admin_password
  disk_controller_type       = "NVMe"
  encryption_at_host_enabled = true
  network_interface_ids      = [azurerm_network_interface.vm_jumpbox_win.id]
  secure_boot_enabled        = true
  source_image_id            = var.vm_image_gallery_id == null ? null : "${var.vm_image_gallery_id}/images/jumpwin"
  vtpm_enabled               = true

  # Scheduled patching (Customer Managed Schedules): see the vnet-shared maintenance configuration.
  bypass_platform_safety_checks_on_user_schedule_enabled = true
  patch_assessment_mode                                  = "AutomaticByPlatform"
  patch_mode                                             = "AutomaticByPlatform"

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = var.vm_jumpbox_win_storage_account_type
  }

  dynamic "source_image_reference" {
    for_each = var.vm_image_gallery_id == null ? [1] : []

    content {
      publisher = var.vm_jumpbox_win_image_publisher
      offer     = var.vm_jumpbox_win_image_offer
      sku       = var.vm_jumpbox_win_image_sku
      version   = var.vm_jumpbox_win_image_version
    }
  }

  depends_on = [azurerm_windows_virtual_machine.vm_adds]
}
#endregion

#region jumpbox VM configuration
# See the matching adds2 resources above for why the guest agent gate runs before patching.
resource "azurerm_virtual_machine_run_command" "vm_jumpbox_win_wait_for_guest_agent" {
  name               = "WaitForGuestAgent"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_jumpbox_win.id

  source {
    script = file("${path.module}/scripts/Wait-GuestAgentReady.ps1")
  }

  timeouts {
    create = "30m"
    update = "30m"
  }
}

resource "azurerm_virtual_machine_run_command" "vm_jumpbox_win_enable_microsoft_update" {
  name               = "EnableMicrosoftUpdate"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_jumpbox_win.id
  depends_on         = [azurerm_virtual_machine_run_command.vm_jumpbox_win_wait_for_guest_agent]

  source {
    script = file("${path.module}/scripts/Enable-MicrosoftUpdate.ps1")
  }
}

resource "azapi_resource_action" "vm_jumpbox_win_install_patches" {
  type        = "Microsoft.Compute/virtualMachines@2025-04-01"
  resource_id = azurerm_windows_virtual_machine.vm_jumpbox_win.id
  action      = "installPatches"
  method      = "POST"
  depends_on  = [azurerm_virtual_machine_run_command.vm_jumpbox_win_enable_microsoft_update]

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
      error_message = "Patch installation on ${azurerm_windows_virtual_machine.vm_jumpbox_win.name} reported status Failed (maintenanceWindowExceeded=${try(self.output.maintenanceWindowExceeded, "unknown")}, installed=${try(self.output.installedPatchCount, "unknown")}, failed=${try(self.output.failedPatchCount, "unknown")}, pending=${try(self.output.pendingPatchCount, "unknown")}, rebootStatus=${try(self.output.rebootStatus, "unknown")})."
    }
  }
}

# Custom images already include the Windows features and software, so these steps run only on platform images.
resource "azurerm_virtual_machine_run_command" "install_windows_features" {
  count = var.vm_image_gallery_id == null ? 1 : 0

  name               = "InstallWindowsFeatures"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_jumpbox_win.id
  depends_on         = [azapi_resource_action.vm_jumpbox_win_install_patches]

  source {
    script = file("${path.module}/scripts/Install-WindowsFeatures.ps1")
  }
}

resource "azurerm_virtual_machine_extension" "join_domain" {
  name                       = "JsonADDomainExtension"
  virtual_machine_id         = azurerm_windows_virtual_machine.vm_jumpbox_win.id
  publisher                  = "Microsoft.Compute"
  type                       = "JsonADDomainExtension"
  type_handler_version       = "1.3"
  auto_upgrade_minor_version = true

  depends_on = [
    azapi_resource_action.vm_jumpbox_win_install_patches,
    azurerm_virtual_machine_run_command.install_windows_features,
    azurerm_virtual_machine_run_command.configure_adds_dns
  ]

  settings = jsonencode({
    Name    = var.adds_domain_name
    User    = "${upper(replace(var.adds_domain_name, ".local", ""))}\\onprem${var.admin_username}"
    Restart = "false"
    Options = "3"
  })

  protected_settings = jsonencode({
    Password = var.admin_password
  })
}

# The domain join requires a reboot. With Restart = "true" the extension only schedules it and
# reports success, so steps started next can be killed mid-run by the shutdown (#1024).
# Instead, restart synchronously and wait for the guest agent and WMI to settle before configuring.
resource "azapi_resource_action" "restart_after_domain_join" {
  type        = "Microsoft.Compute/virtualMachines@2025-04-01"
  resource_id = azurerm_windows_virtual_machine.vm_jumpbox_win.id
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

resource "azurerm_virtual_machine_run_command" "install_software" {
  count = var.vm_image_gallery_id == null ? 1 : 0

  name               = "InstallSoftware"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.vm_jumpbox_win.id
  depends_on         = [time_sleep.wait_for_domain_join_restart]

  source {
    script = file("${path.module}/scripts/Install-Software.ps1")
  }

  # Optional tools are driven by database module enablement. Changing a flag updates
  # this run command in place, which re-runs the script; already-installed packages
  # are treated as success, so only newly requested tools are installed.
  parameter {
    name  = "InstallSsms"
    value = tostring(var.install_ssms)
  }

  parameter {
    name  = "InstallMysqlWorkbench"
    value = tostring(var.install_mysql_workbench)
  }

  timeouts {
    create = "60m"
    update = "60m"
  }
}
#endregion

#region patching
# Assigned last, so scheduled installs and reboots can't interrupt deploy-time configuration.
resource "azurerm_maintenance_assignment_virtual_machine" "vm_adds" {
  location                     = var.location
  maintenance_configuration_id = var.maintenance_configuration_id
  virtual_machine_id           = azurerm_windows_virtual_machine.vm_adds.id

  depends_on = [azurerm_virtual_machine_run_command.configure_adds_dns]
}

resource "azurerm_maintenance_assignment_virtual_machine" "vm_jumpbox_win" {
  location                     = var.location
  maintenance_configuration_id = var.maintenance_configuration_id
  virtual_machine_id           = azurerm_windows_virtual_machine.vm_jumpbox_win.id

  depends_on = [
    time_sleep.wait_for_domain_join_restart,
    azurerm_virtual_machine_run_command.install_software,
  ]
}
#endregion
