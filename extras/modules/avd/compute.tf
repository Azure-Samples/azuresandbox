#region personal
resource "azurerm_windows_virtual_machine" "personal" {
  name                = var.vm_name_personal
  location            = var.location
  resource_group_name = var.resource_group_name
  size                = var.vm_avd_size
  admin_username      = var.admin_username
  admin_password      = var.admin_password
  license_type        = "Windows_Client"

  disk_controller_type       = "NVMe"
  encryption_at_host_enabled = true

  network_interface_ids = [
    azurerm_network_interface.personal.id
  ]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsDesktop"
    offer     = "office-365"
    sku       = var.vm_image_sku
    version   = "latest"
  }

  identity {
    type = "SystemAssigned"
  }

  secure_boot_enabled = true
  vtpm_enabled        = true

  boot_diagnostics {
    storage_account_uri = null
  }

  additional_capabilities {
    hibernation_enabled = false
  }
}

resource "azurerm_virtual_machine_extension" "guest_attestation_personal" {
  name                       = "GuestAttestation"
  virtual_machine_id         = azurerm_windows_virtual_machine.personal.id
  publisher                  = "Microsoft.Azure.Security.WindowsAttestation"
  type                       = "GuestAttestation"
  type_handler_version       = "1.0"
  auto_upgrade_minor_version = true

  settings = jsonencode({
    AttestationConfig = {
      MaaSettings = {
        maaEndpoint   = ""
        maaTenantName = "GuestAttestation"
      }
      AscSettings = {
        ascReportingEndpoint  = ""
        ascReportingFrequency = ""
      }
      useCustomToken = "false"
      disableAlerts  = "false"
    }
  })
}

# Microsoft Entra join must finish before the session host registers with its host pool.
resource "azurerm_virtual_machine_extension" "aad_login_personal" {
  name                       = "AADLoginForWindows"
  virtual_machine_id         = azurerm_windows_virtual_machine.personal.id
  publisher                  = "Microsoft.Azure.ActiveDirectory"
  type                       = "AADLoginForWindows"
  type_handler_version       = "2.0"
  auto_upgrade_minor_version = true

  depends_on = [
    azurerm_virtual_machine_extension.guest_attestation_personal
  ]
}

resource "azurerm_virtual_machine_run_command" "register_session_host_personal" {
  name               = "RegisterSessionHost"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.personal.id
  depends_on         = [azurerm_virtual_machine_extension.aad_login_personal]

  source {
    script = file("${path.module}/scripts/Register-SessionHost.ps1")
  }

  protected_parameter {
    name  = "RegistrationToken"
    value = azurerm_virtual_desktop_host_pool_registration_info.personal.token
  }

  timeouts {
    create = "30m"
    update = "30m"
  }

  # The registration token rotates (see time_rotating.registration_token in main.tf). The script only needs a valid
  # token when the session host is first created, and a replaced VM also replaces this run command.
  lifecycle {
    ignore_changes = [protected_parameter]
  }
}
#endregion

#region remoteapp
resource "azurerm_windows_virtual_machine" "remoteapp" {
  name                = var.vm_name_remoteapp
  location            = var.location
  resource_group_name = var.resource_group_name
  size                = var.vm_avd_size
  admin_username      = var.admin_username
  admin_password      = var.admin_password
  license_type        = "Windows_Client"

  disk_controller_type       = "NVMe"
  encryption_at_host_enabled = true

  network_interface_ids = [
    azurerm_network_interface.remoteapp.id
  ]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsDesktop"
    offer     = "office-365"
    sku       = var.vm_image_sku
    version   = "latest"
  }

  identity {
    type = "SystemAssigned"
  }

  secure_boot_enabled = true
  vtpm_enabled        = true

  boot_diagnostics {
    storage_account_uri = null
  }

  additional_capabilities {
    hibernation_enabled = false
  }
}

resource "azurerm_virtual_machine_extension" "guest_attestation_remoteapp" {
  name                       = "GuestAttestation"
  virtual_machine_id         = azurerm_windows_virtual_machine.remoteapp.id
  publisher                  = "Microsoft.Azure.Security.WindowsAttestation"
  type                       = "GuestAttestation"
  type_handler_version       = "1.0"
  auto_upgrade_minor_version = true

  settings = jsonencode({
    AttestationConfig = {
      MaaSettings = {
        maaEndpoint   = ""
        maaTenantName = "GuestAttestation"
      }
      AscSettings = {
        ascReportingEndpoint  = ""
        ascReportingFrequency = ""
      }
      useCustomToken = "false"
      disableAlerts  = "false"
    }
  })
}

# Microsoft Entra join must finish before the session host registers with its host pool.
resource "azurerm_virtual_machine_extension" "aad_login_remoteapp" {
  name                       = "AADLoginForWindows"
  virtual_machine_id         = azurerm_windows_virtual_machine.remoteapp.id
  publisher                  = "Microsoft.Azure.ActiveDirectory"
  type                       = "AADLoginForWindows"
  type_handler_version       = "2.0"
  auto_upgrade_minor_version = true

  depends_on = [
    azurerm_virtual_machine_extension.guest_attestation_remoteapp
  ]
}

resource "azurerm_virtual_machine_run_command" "register_session_host_remoteapp" {
  name               = "RegisterSessionHost"
  location           = var.location
  virtual_machine_id = azurerm_windows_virtual_machine.remoteapp.id
  depends_on         = [azurerm_virtual_machine_extension.aad_login_remoteapp]

  source {
    script = file("${path.module}/scripts/Register-SessionHost.ps1")
  }

  protected_parameter {
    name  = "RegistrationToken"
    value = azurerm_virtual_desktop_host_pool_registration_info.remoteapp.token
  }

  timeouts {
    create = "30m"
    update = "30m"
  }

  # The registration token rotates (see time_rotating.registration_token in main.tf). The script only needs a valid
  # token when the session host is first created, and a replaced VM also replaces this run command.
  lifecycle {
    ignore_changes = [protected_parameter]
  }
}
#endregion
