#region data

# Used to get the signed-in operator's object ID for role assignments
data "azurerm_client_config" "current" {}

#endregion

#region key-vault
resource "azurerm_resource_group" "this" {
  name     = module.naming.names["resource_group"].name_unique
  location = var.location
  tags     = var.tags
}

resource "azurerm_key_vault" "this" {
  name                          = module.naming.names["key_vault_vault"].name_unique
  location                      = var.location
  resource_group_name           = azurerm_resource_group.this.name
  tenant_id                     = var.entra_tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  public_network_access_enabled = true # Note: The barrier pattern will disable this on apply.

  lifecycle {
    ignore_changes = [public_network_access_enabled]
  }
}

# Audit events include secret reads
resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name                       = "Audit Logs"
  target_resource_id         = azurerm_key_vault.this.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "audit"
  }

  enabled_metric {
    category = "AllMetrics"
  }
}

resource "azurerm_role_assignment" "key_vault_secrets_officer" {
  principal_id         = data.azurerm_client_config.current.object_id
  role_definition_name = "Key Vault Secrets Officer"
  scope                = azurerm_key_vault.this.id
}

resource "time_sleep" "wait_for_roles" {
  create_duration = "2m"
  depends_on      = [azurerm_role_assignment.key_vault_secrets_officer]
}
#endregion

#region azure-monitor
resource "azurerm_log_analytics_workspace" "this" {
  name                           = module.naming.names["operational_insights_workspace"].name_unique
  location                       = var.location
  resource_group_name            = azurerm_resource_group.this.name
  sku                            = "PerGB2018"
  retention_in_days              = var.log_analytics_workspace_retention_days
  internet_ingestion_access_type = "Enabled" # Note: The barrier pattern will disable this on apply.
  internet_query_access_type     = "Enabled" # Note: The barrier pattern will disable this on apply.

  lifecycle {
    ignore_changes = [internet_ingestion_access_type, internet_query_access_type]
  }
}

resource "azurerm_monitor_private_link_scope" "this" {
  name                  = "ampls-${var.tags["project"]}-${var.tags["environment"]}"
  resource_group_name   = azurerm_resource_group.this.name
  ingestion_access_mode = "Open" # Note: The barrier pattern will set this to PrivateOnly on apply.
  query_access_mode     = "Open" # Note: The barrier pattern will set this to PrivateOnly on apply.

  lifecycle {
    ignore_changes = [ingestion_access_mode, query_access_mode]
  }
}

resource "azurerm_monitor_private_link_scoped_service" "log_analytics" {
  name                = "ampls-scope-log-analytics"
  resource_group_name = azurerm_resource_group.this.name
  scope_name          = azurerm_monitor_private_link_scope.this.name
  linked_resource_id  = azurerm_log_analytics_workspace.this.id
}

resource "azurerm_monitor_private_link_scoped_service" "dce" {
  name                = "ampls-scope-dce"
  resource_group_name = azurerm_resource_group.this.name
  scope_name          = azurerm_monitor_private_link_scope.this.name
  linked_resource_id  = azurerm_monitor_data_collection_endpoint.this.id
}

resource "azurerm_monitor_data_collection_endpoint" "this" {
  name                = module.naming.names["data_collection_endpoint"].name_unique
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  kind                = "Linux"
  tags                = var.tags
}

resource "azurerm_monitor_data_collection_rule" "linux" {
  name                        = "${module.naming.names["data_collection_rule"].name}-linux"
  location                    = var.location
  resource_group_name         = azurerm_resource_group.this.name
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.this.id
  kind                        = "Linux"
  tags                        = var.tags

  destinations {
    log_analytics {
      workspace_resource_id = azurerm_log_analytics_workspace.this.id
      name                  = "law-destination"
    }
  }

  data_flow {
    streams      = ["Microsoft-Syslog", "Microsoft-Perf"]
    destinations = ["law-destination"]
  }

  data_sources {
    performance_counter {
      name                          = "perfCounters"
      streams                       = ["Microsoft-Perf"]
      sampling_frequency_in_seconds = 60
      counter_specifiers = [
        "Processor(*)\\% Processor Time",
        "Memory(*)\\% Used Memory",
        "Logical Disk(*)\\% Used Space",
        "Network(*)\\Total Bytes"
      ]
    }

    # Sign-in and sudo activity (sshd, sudo) is logged at the Info level.
    syslog {
      name           = "syslog-auth"
      streams        = ["Microsoft-Syslog"]
      facility_names = ["auth", "authpriv"]
      log_levels     = ["Info", "Notice", "Warning", "Error", "Critical", "Alert", "Emergency"]
    }

    syslog {
      name           = "syslog"
      streams        = ["Microsoft-Syslog"]
      facility_names = ["cron", "daemon", "kern", "syslog", "user"]
      log_levels     = ["Warning", "Error", "Critical", "Alert", "Emergency"]
    }
  }
}

resource "azurerm_monitor_diagnostic_setting" "data_collection_rule_linux" {
  name                       = "Diagnostic Logs"
  target_resource_id         = azurerm_monitor_data_collection_rule.linux.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category_group = "allLogs"
  }

  enabled_metric {
    category = "AllMetrics"
  }
}
#endregion

#region public-access-management
resource "terraform_data" "key_vault_access_barrier" {
  input = {
    key_vault_id     = azurerm_key_vault.this.id
    vm_jumpbox_linux = module.vm_jumpbox_linux.key_vault_operations_complete
  }
}

resource "azapi_update_resource" "key_vault_disable_public_access" {
  type        = "Microsoft.KeyVault/vaults@2024-11-01"
  resource_id = terraform_data.key_vault_access_barrier.output.key_vault_id

  body = {
    properties = {
      publicNetworkAccess = "Disabled"
    }
  }
}

resource "terraform_data" "storage_access_barrier" {
  input = {
    storage_account_id = azurerm_storage_account.this.id
    storage_container  = azurerm_storage_container.this.id
  }
}

resource "azapi_update_resource" "storage_disable_public_access" {
  type        = "Microsoft.Storage/storageAccounts@2023-05-01"
  resource_id = terraform_data.storage_access_barrier.output.storage_account_id

  body = {
    properties = {
      publicNetworkAccess = "Disabled"
    }
  }
}

# Waits for every Azure Monitor write that targets the AMPLS, data collection endpoint or workspace
# (scoped services, private endpoint, DNS zone links, diagnostic settings, jumplinux2 agent and
# associations) before switching the AMPLS to PrivateOnly and closing the workspace to public networks.
resource "terraform_data" "ampls_access_barrier" {
  input = {
    ampls_id                   = azurerm_monitor_private_link_scope.this.id
    log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id
    ampls_scope_log_analytics  = azurerm_monitor_private_link_scoped_service.log_analytics.id
    ampls_scope_dce            = azurerm_monitor_private_link_scoped_service.dce.id
    ampls_private_endpoint     = azurerm_private_endpoint.ampls.id
    ampls_dns_zone_links       = terraform_data.private_dns_zone_links_complete.id
    diagnostic_settings = join(",", [
      azurerm_monitor_diagnostic_setting.bastion.id,
      azurerm_monitor_diagnostic_setting.data_collection_rule_linux.id,
      azurerm_monitor_diagnostic_setting.key_vault.id,
      azurerm_monitor_diagnostic_setting.storage_account.id,
      azurerm_monitor_diagnostic_setting.storage_blob.id,
    ])
    vm_jumpbox_linux = module.vm_jumpbox_linux.log_analytics_operations_complete
  }
}

# Agents must use the AMPLS private endpoint for ingestion, and queries must come from the devops virtual network.
resource "azapi_update_resource" "ampls_disable_public_access" {
  type        = "microsoft.insights/privateLinkScopes@2021-07-01-preview"
  resource_id = terraform_data.ampls_access_barrier.output.ampls_id

  body = {
    properties = {
      accessModeSettings = {
        ingestionAccessMode = "PrivateOnly"
        queryAccessMode     = "PrivateOnly"
      }
    }
  }
}

# AMPLS PrivateOnly alone does not block ingestion or queries from outside the scope; this closes that path too.
resource "azapi_update_resource" "log_analytics_disable_public_access" {
  type        = "Microsoft.OperationalInsights/workspaces@2023-09-01"
  resource_id = terraform_data.ampls_access_barrier.output.log_analytics_workspace_id

  body = {
    properties = {
      publicNetworkAccessForIngestion = "Disabled"
      publicNetworkAccessForQuery     = "Disabled"
    }
  }
}
#endregion

#region deployment-identity

# User-assigned managed identity (UAMI) that Terraform configurations, such as Azure Sandbox, authenticate as for their providers.
# The VM's (jumplinux2) system-assigned managed identity, not the UAMI, is used for the Terraform state backend.
# The UAMI depends on the deployment_identity setting:
# - "none" (default): no deployment UAMI is created.
# - "managed_identity": the deployment UAMI is attached to jumplinux2 and used by Terraform running there, from a terminal or a GitHub Actions job on its self-hosted runner.
# - "oidc": the deployment UAMI is NOT attached to jumplinux2. Instead, the github-runner module adds federated identity credentials so approved GitHub Actions jobs on jumplinux2's self-hosted runner can sign in as it.
# In both modes it holds no standing Azure RBAC role. Before each apply, the devops administrator grants time-bound Contributor and Role Based Access Control Administrator,
# restricted by an ABAC condition built from the Azure Sandbox scripts/deployment-identity-roles.yaml (scripts/grant-jit-roles.sh).
resource "azurerm_user_assigned_identity" "deployment" {
  count = var.deployment_identity != "none" ? 1 : 0

  name                = "${module.naming.names["user_assigned_identity"].name}-deployment"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}
#endregion

#region graph-reader-identity

# Graph reader identity for Azure Sandbox. Sandbox modules attach it (var.graph_reader_identity_id) to Azure resources
# that look up Microsoft Entra principals. The entra administrator grants it Microsoft Graph read permissions with
# scripts/grant-graph-permissions.sh, so the deployment identity never needs AppRoleAssignment.ReadWrite.All.
# The deployment identity's Contributor role on the subscription lets it attach the identity.
resource "azurerm_user_assigned_identity" "graph_reader" {
  count = var.enable_graph_reader_identity ? 1 : 0

  name                = "${module.naming.names["user_assigned_identity"].name}-graph-reader"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}
#endregion

#region modules
module "naming" {
  source                 = "Azure/avm-utl-naming/azure"
  version                = "~> 0.3.0"
  suffix                 = [var.tags["project"], var.tags["environment"]]
  unique_include_numbers = true
  unique_length          = 8
}

module "vm_jumpbox_linux" {
  source = "./modules/vm-jumpbox-linux"

  data_collection_endpoint_id   = azurerm_monitor_data_collection_endpoint.this.id
  data_collection_rule_linux_id = azurerm_monitor_data_collection_rule.linux.id
  key_vault_id                  = azurerm_key_vault.this.id
  location                      = azurerm_resource_group.this.location
  resource_group_name           = azurerm_resource_group.this.name
  storage_account_id            = azurerm_storage_account.this.id
  subnet_id                     = azurerm_subnet.subnets[var.subnet_devops_name].id
  tags                          = var.tags
  user_assigned_identity_ids    = var.deployment_identity == "managed_identity" ? [azurerm_user_assigned_identity.deployment[0].id] : []
  vm_jumpbox_linux_size         = var.vm_jumpbox_linux_size

  # The VM needs the NAT gateway for outbound access during cloud-init, and its NIC must not be created while the
  # subnet associations are still being written.
  depends_on = [
    azurerm_subnet_nat_gateway_association.associations,
    time_sleep.wait_for_roles
  ]
}

module "image_gallery" {
  source = "./modules/image-gallery"
  count  = var.enable_image_gallery ? 1 : 0

  image_build_vm_size       = var.image_build_vm_size
  location                  = azurerm_resource_group.this.location
  resource_group_id         = azurerm_resource_group.this.id
  resource_group_name       = azurerm_resource_group.this.name
  subnet_devops_id          = azurerm_subnet.subnets[var.subnet_devops_name].id
  subnet_image_build_aci_id = azurerm_subnet.subnets[var.subnet_image_build_aci_name].id
  tags                      = var.tags
  unique_seed               = module.naming.names["resource_group"].unique_seed
  virtual_network_id        = azurerm_virtual_network.this.id

  depends_on = [
    azurerm_subnet_nat_gateway_association.associations,
    azurerm_subnet_network_security_group_association.associations,
  ]
}

module "github_runner" {
  source = "./modules/github-runner"
  count  = var.enable_github_runner ? 1 : 0

  deployment_identity                     = var.deployment_identity
  deployment_identity_github_environments = var.deployment_identity_github_environments
  deployment_identity_id                  = var.deployment_identity != "none" ? azurerm_user_assigned_identity.deployment[0].id : null
  github_repository_id                    = var.github_repository_id
  github_repository_owner_id              = var.github_repository_owner_id
  github_runner_labels                    = var.github_runner_labels
  github_runner_power_state_environment   = var.github_runner_power_state_environment
  github_runner_token                     = var.github_runner_token
  github_runner_token_version             = var.github_runner_token_version
  github_runner_url                       = var.github_runner_url
  location                                = azurerm_resource_group.this.location
  resource_group_name                     = azurerm_resource_group.this.name
  tags                                    = var.tags
  virtual_machine_id                      = module.vm_jumpbox_linux.virtual_machine_extensions_complete
  virtual_machine_name                    = module.vm_jumpbox_linux.resource_names["virtual_machine_jumplinux2"]
}
#endregion
