# Provider authentication is selected by var.auth_mode and applied identically to every provider.
# The Terraform state backend (backend.tf, when used) authenticates independently of these settings.
#
# auth_mode        | client_id                          | credential
# ---------------- | ---------------------------------- | -------------------------------------------
# azure_cli        | Not set (the signed-in user)       | Azure CLI token cache (az login)
# client_secret    | Service principal appId            | var.client_secret (TF_VAR_client_secret)
# managed_identity | User-assigned managed identity id  | Managed identity endpoint of the host
# oidc             | Federated identity client id       | GitHub Actions ID token (ACTIONS_ID_TOKEN_REQUEST_URL/TOKEN)
#
# use_cli, use_msi and use_oidc are always set explicitly, so the providers don't fall back to ARM_USE_MSI, which the
# state backend on jumplinux2 uses, or to Azure CLI in the other modes.
provider "azuread" {
  tenant_id     = local.provider_auth.tenant_id
  client_id     = local.provider_auth.client_id
  client_secret = local.provider_auth.client_secret
  use_cli       = local.provider_auth.use_cli
  use_msi       = local.provider_auth.use_msi
  use_oidc      = local.provider_auth.use_oidc
}

provider "azapi" {
  subscription_id = var.subscription_id
  tenant_id       = local.provider_auth.tenant_id
  client_id       = local.provider_auth.client_id
  client_secret   = local.provider_auth.client_secret
  use_cli         = local.provider_auth.use_cli
  use_msi         = local.provider_auth.use_msi
  use_oidc        = local.provider_auth.use_oidc
}

provider "azurerm" {
  subscription_id                 = var.subscription_id
  tenant_id                       = local.provider_auth.tenant_id
  client_id                       = local.provider_auth.client_id
  client_secret                   = local.provider_auth.client_secret
  use_cli                         = local.provider_auth.use_cli
  use_msi                         = local.provider_auth.use_msi
  use_oidc                        = local.provider_auth.use_oidc
  resource_provider_registrations = "extended"

  # The "extended" set does not include the resource providers required by some
  # optional modules. 'Microsoft.DesktopVirtualization' (avd) is only included in
  # the "all" set, and 'Microsoft.App' (petstore) and 'Microsoft.SqlVirtualMachine'
  # (vm_mssql_win) are not included in any built-in set, so they are registered
  # explicitly here. Registering them additively is preferred over using "all",
  # which would still omit them while registering namespaces this configuration
  # never uses.
  resource_providers_to_register = [
    "Microsoft.App",                   # Container Apps, used by the petstore module
    "Microsoft.DesktopVirtualization", # Azure Virtual Desktop, used by the avd module
    "Microsoft.SqlVirtualMachine"      # SQL IaaS Agent extension registration, used by the vm_mssql_win module
  ]

  storage_use_azuread = true

  features {
    resource_group {
      prevent_deletion_if_contains_resources = false # This is to handle policy driven resource creation.
    }
  }
}
