locals {
  # Custom RDP properties applied to both host pools. Joined into the "name:type:value;" string the host pool expects.
  # See https://learn.microsoft.com/azure/virtual-desktop/rdp-properties
  rdp_properties = "${join(";", [
    "drivestoredirect:s:*",     # Redirect all local drives, including ones connected later
    "audiomode:i:0",            # Play remote audio on the local device
    "videoplaybackmode:i:1",    # Use RDP efficient multimedia streaming for video playback
    "redirectclipboard:i:1",    # Share the clipboard between the local device and the session
    "redirectprinters:i:1",     # Make local printers available in the session
    "devicestoredirect:s:*",    # Redirect all supported Plug and Play devices (e.g. MTP/PTP cameras), including ones connected later
    "redirectcomports:i:1",     # Redirect local serial (COM) ports
    "redirectsmartcards:i:1",   # Redirect local smart cards
    "usbdevicestoredirect:s:*", # Redirect all USB devices not already handled by another redirection
    "enablecredsspsupport:i:1", # Use CredSSP for authentication when available
    "redirectwebauthn:i:1",     # Redirect WebAuthn requests (passkeys, Windows Hello, security keys) to the local device
    "use multimon:i:1",         # Allow the session to span multiple local monitors
    "enablerdsaadauth:i:1",     # Use Microsoft Entra authentication to sign in to the Entra-joined session hosts (single sign-on)
  ])};"

  # Role assignments for session host VMs (follows vm_win_roles pattern from vnet-app)
  session_host_roles = {
    kv_secrets_user_personal = {
      principal_id         = azurerm_windows_virtual_machine.personal.identity[0].principal_id
      principal_type       = "ServicePrincipal"
      role_definition_name = "Key Vault Secrets User"
      scope                = var.key_vault_id
    }
  }
}
