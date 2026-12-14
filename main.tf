#region custom-images
# Custom image checks run at plan time, so a missing gallery, image definition or replicated image version fails the
# plan before any resource changes. VM modules receive var.vm_image_gallery_id and assume these checks have passed.
data "azurerm_shared_image_gallery" "vm_images" {
  count = var.vm_image_gallery_id == null ? 0 : 1

  name                = local.vm_image_gallery.name
  resource_group_name = local.vm_image_gallery.resource_group_name

  lifecycle {
    postcondition {
      condition     = replace(lower(self.location), " ", "") == lower(var.location)
      error_message = "The gallery '${self.name}' is in '${self.location}', but the sandbox is in '${var.location}'. Custom images must be in the same region as the sandbox."
    }

    postcondition {
      condition     = alltrue([for name in keys(local.vm_image_definitions) : contains(self.image_names, name)])
      error_message = "The gallery '${self.name}' is missing image definitions required by the enabled modules: ${join(", ", [for name, module in local.vm_image_definitions : "'${name}' (${module})" if !contains(self.image_names, name)])}."
    }
  }
}

# tflint-ignore: terraform_unused_declarations # Read only for its postcondition, which checks image versions at plan time.
data "azurerm_shared_image_versions" "vm_images" {
  for_each = local.vm_image_definitions

  gallery_name        = data.azurerm_shared_image_gallery.vm_images[0].name
  image_name          = each.key
  resource_group_name = local.vm_image_gallery.resource_group_name

  lifecycle {
    postcondition {
      condition = anytrue([
        for version in self.images : !version.exclude_from_latest && contains([for region in version.target_region : replace(lower(region.name), " ", "")], lower(var.location))
      ])
      error_message = "The image definition '${each.key}' (${each.value}) has no version that is eligible as latest and replicated to '${var.location}'. Build the image in rg-devops-iac first."
    }
  }
}
#endregion

#region graph-reader-identity
# Shared identity for modules whose resources need Microsoft Graph read access, created here only with
# auth_mode = azure_cli. Granting Microsoft Graph application permissions requires the operator to have Privileged Role
# Administrator active. Other auth modes supply a pre-granted identity in var.graph_reader_identity_id, so the deployment
# identity doesn't need AppRoleAssignment.ReadWrite.All.
data "azuread_service_principal" "msgraph" {
  count     = local.create_graph_reader_identity ? 1 : 0
  client_id = "00000003-0000-0000-c000-000000000000"
}

resource "azurerm_user_assigned_identity" "graph_reader" {
  count               = local.create_graph_reader_identity ? 1 : 0
  name                = "${module.naming.names["user_assigned_identity"].name}-graph-reader"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags
}

resource "azuread_app_role_assignment" "graph_reader" {
  for_each            = local.create_graph_reader_identity ? local.graph_reader_permissions : toset([])
  app_role_id         = data.azuread_service_principal.msgraph[0].app_role_ids[each.key]
  principal_object_id = azurerm_user_assigned_identity.graph_reader[0].principal_id
  resource_object_id  = data.azuread_service_principal.msgraph[0].object_id
}
#endregion

#region resources
resource "azuread_group" "sql_admins" {
  count            = local.enable_sql_admins ? 1 : 0
  display_name     = "grp-sql-admins-${var.tags["project"]}-${var.tags["environment"]}-${element(split("-", azurerm_resource_group.this.name), length(split("-", azurerm_resource_group.this.name)) - 1)}"
  security_enabled = true
  members          = [var.operator_object_id, azurerm_user_assigned_identity.sql_admin[0].principal_id]
}

resource "azurerm_resource_group" "this" {
  name     = module.naming.names["resource_group"].name_unique
  location = var.location
  tags     = local.tags
}

resource "azurerm_virtual_machine_run_command" "create_mssql_db_user" {
  count              = var.enable_module_mssql ? 1 : 0
  name               = "${module.naming.names["virtual_machine_extension"].name}-${module.vnet_app[0].resource_names.virtual_machine_jumpwin1}-CreateMssqlDbUser"
  location           = azurerm_resource_group.this.location
  virtual_machine_id = module.vnet_app[0].resource_ids.virtual_machine_jumpwin1

  source {
    script = file("${path.module}/scripts/Create-AzSqlDbUser.ps1")
  }

  parameter {
    name  = "MssqlServerFqdn"
    value = module.mssql[0].fqdns.mssql_server
  }

  parameter {
    name  = "MssqlDatabaseName"
    value = module.mssql[0].resource_names.mssql_db
  }

  parameter {
    name  = "VmName"
    value = module.vnet_app[0].resource_names.virtual_machine_jumpwin1
  }

  parameter {
    name  = "SqlAdminUamiClientId"
    value = azurerm_user_assigned_identity.sql_admin[0].client_id
  }

  parameter {
    name  = "SqlAdminGroupObjectId"
    value = azuread_group.sql_admins[0].object_id
  }

  depends_on = [
    module.mssql,
    module.vnet_app,
  ]
}

resource "azurerm_virtual_machine_run_command" "create_mysql_db_user" {
  count              = var.enable_module_mysql ? 1 : 0
  name               = "${module.naming.names["virtual_machine_extension"].name}-${module.vnet_app[0].resource_names.virtual_machine_jumpwin1}-CreateMysqlDbUser"
  location           = azurerm_resource_group.this.location
  virtual_machine_id = module.vnet_app[0].resource_ids.virtual_machine_jumpwin1

  source {
    script = file("${path.module}/scripts/Create-AzMySqlDbUser.ps1")
  }

  parameter {
    name  = "MysqlServerFqdn"
    value = module.mysql[0].fqdns.mysql_server
  }

  parameter {
    name  = "MysqlDatabaseName"
    value = module.mysql[0].resource_names.mysql_db
  }

  parameter {
    name  = "VmName"
    value = module.vnet_app[0].resource_names.virtual_machine_jumpwin1
  }

  parameter {
    name  = "SqlAdminUamiClientId"
    value = azurerm_user_assigned_identity.sql_admin[0].client_id
  }

  parameter {
    name  = "SqlAdminLoginName"
    value = azuread_group.sql_admins[0].display_name
  }

  parameter {
    name  = "SqlAdminGroupObjectId"
    value = azuread_group.sql_admins[0].object_id
  }

  # Serialized after create_mssql_db_user so the two run commands never run on jumpwin1 at once.
  depends_on = [
    module.mysql,
    module.vnet_app,
    azurerm_virtual_machine_run_command.create_mssql_db_user,
  ]
}

# Dedicated SQL admin identity, attached to jumpwin1 and used only by create_mssql_db_user,
# create_mysql_db_user and the mssqlwin1 Entra integration test. It is created and destroyed with the
# mssql, mysql and vm_mssql_win modules, like sql_admins, so each re-enable gets a new identity with no
# cached tokens carrying a stale groups claim (#772).
resource "azurerm_user_assigned_identity" "sql_admin" {
  count               = local.enable_sql_admins ? 1 : 0
  name                = "${module.naming.names["user_assigned_identity"].name}-sqladmin"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags
}
#endregion

#region public-access-management

# Centralized disable of public access on shared resources using implicit dependency barriers.
# Each barrier collects completion signals from all modules that perform data plane operations
# requiring public access. The disable resource references the barrier's output, creating an
# implicit dependency chain — no explicit depends_on needed.

resource "terraform_data" "key_vault_access_barrier" {
  input = {
    key_vault_id     = module.vnet_shared.resource_ids["key_vault"]
    vnet_shared      = module.vnet_shared.key_vault_operations_complete
    vm_jumpbox_linux = var.enable_module_vm_jumpbox_linux ? module.vm_jumpbox_linux[0].key_vault_operations_complete : null
    vwan             = var.enable_module_vwan ? module.vwan[0].key_vault_operations_complete : null
  }
}

resource "azapi_update_resource" "key_vault_disable_public_access" {
  type        = "Microsoft.KeyVault/vaults@2024-11-01"
  resource_id = terraform_data.key_vault_access_barrier.output.key_vault_id

  body = { properties = { publicNetworkAccess = "Disabled" } }
}

resource "terraform_data" "storage_access_barrier" {
  count = var.enable_module_vnet_app ? 1 : 0

  input = {
    storage_account_id = module.vnet_app[0].resource_ids["storage_account"]
    vnet_app           = module.vnet_app[0].storage_operations_complete
    vm_mssql_win       = var.enable_module_vm_mssql_win ? module.vm_mssql_win[0].storage_operations_complete : null
    # ai_foundry         = var.enable_module_ai_foundry ? module.ai_foundry[0].storage_operations_complete : null
    # vm_devops_win      = var.enable_module_vm_devops_win ? module.vm_devops_win[0].storage_operations_complete : null
  }
}

resource "azapi_update_resource" "storage_disable_public_access" {
  count = var.enable_module_vnet_app ? 1 : 0

  type        = "Microsoft.Storage/storageAccounts@2023-05-01"
  resource_id = terraform_data.storage_access_barrier[0].output.storage_account_id

  body = { properties = { publicNetworkAccess = "Disabled" } }
}

# Barrier for AMPLS + Log Analytics public-access disable. Collects completion signals from
# every module that installs Azure Monitor Agent or wires diagnostic settings into the
# shared workspace. Downstream `azapi_update_resource` blocks reference this barrier's
# output, creating an implicit dependency chain — no explicit depends_on needed.
# Do not flip AMPLS/LA to PrivateOnly until every enabled module has confirmed its
# telemetry pipeline is wired up, otherwise agents cannot complete initial onboarding.
#
# NOTE: This is root batch #1 of the incremental rollout (see AMPLS_IMPLEMENTATION_PLAN.md
# Section 9, step 1f). Only `vnet_shared` is wired in at this stage. Subsequent batches
# (1j, 1m, 1p) will append `vnet_app`, `vm_jumpbox_linux`, and `vm_mssql_win` signals as
# each module is onboarded with AMA + DCR/DCE associations.
resource "terraform_data" "ampls_access_barrier" {
  input = {
    ampls_id                   = module.vnet_shared.resource_ids["monitor_private_link_scope"]
    log_analytics_workspace_id = module.vnet_shared.resource_ids["log_analytics_workspace"]

    # Signal from vnet-shared: AMPLS scoped services + AMA/DCR/DCE on adds1 + Key Vault diag setting.
    vnet_shared = module.vnet_shared.log_analytics_operations_complete

    # Signal from vnet-app (conditional): AMPLS DNS zone links on vnet-app + AMA/DCR/DCE on jumpwin1 + ACR diag setting.
    vnet_app = var.enable_module_vnet_app ? module.vnet_app[0].log_analytics_operations_complete : null

    # Signal from vm-mssql-win (conditional): AMA/DCR/DCE on mssqlwin1.
    vm_mssql_win = var.enable_module_vm_mssql_win ? module.vm_mssql_win[0].log_analytics_operations_complete : null

    # Signal from vm-jumpbox-linux (conditional): AMA/DCR/DCE on jumplinux1.
    vm_jumpbox_linux = var.enable_module_vm_jumpbox_linux ? module.vm_jumpbox_linux[0].log_analytics_operations_complete : null
  }
}

# Flip AMPLS access mode to PrivateOnly. All AMA agents must use the private endpoint for
# ingestion and queries from this point on.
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

# Disable public network access on the Log Analytics workspace itself. AMPLS PrivateOnly
# alone does not prevent ingestion from outside the scope; this closes that path too.
resource "azapi_update_resource" "log_analytics_disable_public_ingestion" {
  type        = "Microsoft.OperationalInsights/workspaces@2023-09-01"
  resource_id = terraform_data.ampls_access_barrier.output.log_analytics_workspace_id

  body = {
    properties = {
      publicNetworkAccessForIngestion = "Disabled"
      publicNetworkAccessForQuery     = "Disabled"
    }
  }
}

# Disable public network access on the workspace-based Application Insights resource owned by
# vnet-app. AMPLS PrivateOnly does not by itself prevent App Insights ingestion or queries
# from public networks; flipping these App Insights flags closes that path. The implicit
# dependency on the AMPLS access barrier ensures the App Insights resource and its scoped
# service exist before public access is removed (the barrier triggers on
# module.vnet_app.log_analytics_operations_complete which includes both signals).
resource "azapi_update_resource" "app_insights_disable_public_access" {
  count = var.enable_module_vnet_app ? 1 : 0

  type        = "Microsoft.Insights/components@2020-02-02"
  resource_id = module.vnet_app[0].resource_ids["application_insights"]

  body = {
    properties = {
      publicNetworkAccessForIngestion = "Disabled"
      publicNetworkAccessForQuery     = "Disabled"
    }
  }

  depends_on = [terraform_data.ampls_access_barrier]
}
#endregion

#region required-modules
module "naming" {
  source                 = "Azure/avm-utl-naming/azure"
  version                = "~> 0.3.0"
  suffix                 = [var.tags["project"], var.tags["environment"]]
  unique_include_numbers = true
  unique_length          = 8
}

module "vnet_shared" {
  source = "./modules/vnet-shared"

  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
  unique_seed         = module.naming.names["resource_group"].unique_seed
  operator_object_id  = var.operator_object_id
  vm_adds_size        = var.vm_jumpbox_size
  vm_image_gallery_id = var.vm_image_gallery_id

  deployment_identity_is_operator = var.auth_mode == "azure_cli"

  patch_schedule = {
    duration                = var.patch_schedule_duration
    linux_classifications   = var.patch_schedule_linux_classifications
    reboot                  = var.patch_schedule_reboot
    recurrence              = var.patch_schedule_recurrence
    start_time              = var.patch_schedule_start_time
    time_zone               = var.patch_schedule_time_zone
    windows_classifications = var.patch_schedule_windows_classifications
  }
}
#endregion

#region optional-modules
module "vnet_app" {
  source = "./modules/vnet-app"

  count = var.enable_module_vnet_app ? 1 : 0

  adds_domain_name                = module.vnet_shared.adds_domain_name
  admin_password                  = module.vnet_shared.admin_password
  admin_password_secret           = module.vnet_shared.admin_password_secret
  admin_username                  = module.vnet_shared.admin_username
  admin_username_secret           = module.vnet_shared.admin_username_secret
  data_collection_endpoint_id     = module.vnet_shared.resource_ids["data_collection_endpoint"]
  data_collection_rule_windows_id = module.vnet_shared.resource_ids["data_collection_rule_windows"]
  dns_server                      = module.vnet_shared.dns_server
  firewall_route_table_id         = module.vnet_shared.resource_ids["firewall_route_table"]
  install_mysql_workbench         = var.enable_module_mysql
  install_ssms                    = var.enable_module_mssql || var.enable_module_vm_mssql_win
  key_vault_id                    = module.vnet_shared.resource_ids["key_vault"]
  key_vault_name                  = module.vnet_shared.resource_names["key_vault"]
  location                        = azurerm_resource_group.this.location
  log_analytics_workspace_id      = module.vnet_shared.resource_ids["log_analytics_workspace"]
  maintenance_configuration_id    = module.vnet_shared.resource_ids["maintenance_configuration"]
  monitor_private_link_scope_id   = module.vnet_shared.resource_ids["monitor_private_link_scope"]
  monitor_private_link_scope_name = module.vnet_shared.resource_names["monitor_private_link_scope"]
  private_dns_zone_links_complete = module.vnet_shared.private_dns_zone_links_complete
  private_dns_zones               = module.vnet_shared.private_dns_zones
  private_endpoint_subnet_id      = module.vnet_shared.resource_ids["subnet_privatelink"]
  resource_group_name             = azurerm_resource_group.this.name
  sql_admin_uami_id               = local.enable_sql_admins ? azurerm_user_assigned_identity.sql_admin[0].id : null
  tags                            = local.tags
  unique_seed                     = module.naming.names["resource_group"].unique_seed
  operator_object_id              = var.operator_object_id
  virtual_network_shared_id       = module.vnet_shared.resource_ids["virtual_network_shared"]
  virtual_network_shared_name     = module.vnet_shared.resource_names["virtual_network_shared"]
  vm_image_gallery_id             = var.vm_image_gallery_id
  vm_jumpbox_win_size             = var.vm_jumpbox_size

  deployment_identity_is_operator = var.auth_mode == "azure_cli"

  depends_on = [module.vnet_shared.log_analytics_operations_complete] # Transitively waits for AD DS config + all vnet-shared AMPLS-touching writes (PE, scoped services, DNS links, adds1 DCR/DCE). Eliminates 409 race on vnet-app's AMPLS scoped service. Limits taint blast radius. See AMPLS_IMPLEMENTATION_PLAN.md Phase 2a.
}

module "vm_jumpbox_linux" {
  source = "./modules/vm-jumpbox-linux"

  count = var.enable_module_vm_jumpbox_linux ? 1 : 0

  adds_domain_name              = module.vnet_shared.adds_domain_name
  admin_username                = module.vnet_shared.admin_username
  data_collection_endpoint_id   = module.vnet_shared.resource_ids["data_collection_endpoint"]
  data_collection_rule_linux_id = module.vnet_shared.resource_ids["data_collection_rule_linux"]
  dns_server                    = module.vnet_shared.dns_server
  key_vault_id                  = module.vnet_shared.resource_ids["key_vault"]
  key_vault_name                = module.vnet_shared.resource_names["key_vault"]
  location                      = azurerm_resource_group.this.location
  maintenance_configuration_id  = module.vnet_shared.resource_ids["maintenance_configuration"]
  resource_group_name           = azurerm_resource_group.this.name
  storage_account_name          = module.vnet_app[0].resource_names["storage_account"]
  storage_share_name            = module.vnet_app[0].resource_names["storage_share"]
  subnet_id                     = module.vnet_app[0].subnets["snet-app-01"].id
  tags                          = local.tags
  vm_image_gallery_id           = var.vm_image_gallery_id
  vm_jumpbox_linux_size         = var.vm_jumpbox_size

  depends_on = [module.vnet_app[0].configure_azure_files_id] # Ensures that Azure Files is configured
}

module "vm_mssql_win" {
  source = "./modules/vm-mssql-win"

  count = var.enable_module_vm_mssql_win ? 1 : 0

  adds_domain_name                = module.vnet_shared.adds_domain_name
  admin_password                  = module.vnet_shared.admin_password
  admin_password_secret           = module.vnet_shared.admin_password_secret
  admin_username                  = module.vnet_shared.admin_username
  admin_username_secret           = module.vnet_shared.admin_username_secret
  data_collection_endpoint_id     = module.vnet_shared.resource_ids["data_collection_endpoint"]
  data_collection_rule_windows_id = module.vnet_shared.resource_ids["data_collection_rule_windows"]
  graph_reader_identity_id        = local.graph_reader_identity_id
  key_vault_id                    = module.vnet_shared.resource_ids["key_vault"]
  key_vault_name                  = module.vnet_shared.resource_names["key_vault"]
  location                        = azurerm_resource_group.this.location
  maintenance_configuration_id    = module.vnet_shared.resource_ids["maintenance_configuration"]
  resource_group_name             = azurerm_resource_group.this.name
  sql_admin_login_name            = azuread_group.sql_admins[0].display_name
  sql_admin_object_id             = azuread_group.sql_admins[0].object_id
  storage_account_id              = module.vnet_app[0].resource_ids["storage_account"]
  storage_blob_endpoint           = module.vnet_app[0].storage_endpoints["blob"]
  storage_container_id            = module.vnet_app[0].resource_ids["storage_container"]
  storage_container_name          = module.vnet_app[0].storage_container_name
  subnet_id                       = module.vnet_app[0].subnets["snet-db-01"].id
  tags                            = local.tags
  vm_image_gallery_id             = var.vm_image_gallery_id
  vm_mssql_win_size               = var.vm_mssql_win_size
  vm_mssql_win_sql_license_type   = var.vm_mssql_win_sql_license_type
  vm_mssql_win_zone               = var.vm_mssql_win_zone

  depends_on = [module.vnet_app[0].configure_azure_files_id] # Ensures that Azure Files is configured
}

module "mssql" {
  source = "./modules/mssql"

  count = var.enable_module_mssql ? 1 : 0

  graph_reader_identity_id   = local.graph_reader_identity_id
  location                   = azurerm_resource_group.this.location
  log_analytics_workspace_id = module.vnet_shared.resource_ids["log_analytics_workspace"]
  private_dns_zone_id        = module.vnet_shared.private_dns_zones["privatelink.database.windows.net"].id
  resource_group_name        = azurerm_resource_group.this.name
  sql_admin_login_name       = azuread_group.sql_admins[0].display_name
  sql_admin_object_id        = azuread_group.sql_admins[0].object_id
  subnet_id                  = module.vnet_shared.resource_ids["subnet_privatelink"]
  tags                       = local.tags
  unique_seed                = module.naming.names["resource_group"].unique_seed

  depends_on = [module.vnet_app[0].configure_azure_files_id] # Ensures that Azure Files is configured
}

module "mysql" {
  source = "./modules/mysql"

  count = var.enable_module_mysql ? 1 : 0

  admin_password             = module.vnet_shared.admin_password
  admin_username             = module.vnet_shared.admin_username
  graph_reader_identity_id   = local.graph_reader_identity_id
  location                   = azurerm_resource_group.this.location
  log_analytics_workspace_id = module.vnet_shared.resource_ids["log_analytics_workspace"]
  private_dns_zone_id        = module.vnet_shared.private_dns_zones["privatelink.mysql.database.azure.com"].id
  resource_group_name        = azurerm_resource_group.this.name
  sql_admin_login_name       = azuread_group.sql_admins[0].display_name
  sql_admin_object_id        = azuread_group.sql_admins[0].object_id
  subnet_id                  = module.vnet_shared.resource_ids["subnet_privatelink"]
  tags                       = local.tags
  unique_seed                = module.naming.names["resource_group"].unique_seed

  depends_on = [module.vnet_app[0].configure_azure_files_id] # Ensures that Azure Files is configured
}

module "vwan" {
  source = "./modules/vwan"

  count = var.enable_module_vwan ? 1 : 0

  dns_server                 = module.vnet_shared.dns_server
  key_vault_id               = module.vnet_shared.resource_ids["key_vault"]
  location                   = azurerm_resource_group.this.location
  log_analytics_workspace_id = module.vnet_shared.resource_ids["log_analytics_workspace"]
  resource_group_name        = azurerm_resource_group.this.name
  tags                       = local.tags

  virtual_networks = {
    virtual_network_shared = module.vnet_shared.resource_ids["virtual_network_shared"]
    virtual_network_app    = module.vnet_app[0].resource_ids["virtual_network_app"]
  }

  depends_on = [module.vnet_app[0].configure_azure_files_id] # Ensures that Azure Files is configured
}
#endregion

#region extra-modules
module "petstore" {
  source = "./extras/modules/petstore"

  count = var.enable_module_petstore ? 1 : 0

  app_insights_connection_string = module.vnet_app[0].app_insights_connection_string
  app_insights_id                = module.vnet_app[0].resource_ids["application_insights"]
  container_apps_subnet_id       = module.vnet_app[0].subnets["snet-containerapps-01"].id
  container_registry_id          = module.vnet_app[0].resource_ids["container_registry"]
  jumplinux1_principal_id        = module.vm_jumpbox_linux[0].virtual_machine_jumplinux1_identity.principal_id
  jumplinux1_vm_id               = module.vm_jumpbox_linux[0].resource_ids["virtual_machine_jumplinux1"]
  location                       = azurerm_resource_group.this.location
  log_analytics_workspace_id     = module.vnet_shared.resource_ids["log_analytics_workspace"]
  private_dns_zone_id            = module.vnet_shared.private_dns_zones["privatelink.${var.location}.azurecontainerapps.io"].id
  private_endpoint_subnet_id     = module.vnet_shared.resource_ids["subnet_privatelink"]
  resource_group_name            = azurerm_resource_group.this.name
  tags                           = local.tags
  unique_seed                    = module.naming.names["resource_group"].unique_seed

  depends_on = [
    module.vnet_app[0].configure_azure_files_id, # Ensures that Azure Files is configured
    module.vm_jumpbox_linux,                     # Ensures jumplinux1 has finished cloud-init (docker, Azure CLI) before the image build
  ]
}

module "avd" {
  source = "./extras/modules/avd"

  count = var.enable_module_avd ? 1 : 0

  admin_password                = module.vnet_shared.admin_password
  admin_username                = module.vnet_shared.admin_username
  key_vault_id                  = module.vnet_shared.resource_ids["key_vault"]
  location                      = azurerm_resource_group.this.location
  resource_group_id             = azurerm_resource_group.this.id
  resource_group_name           = azurerm_resource_group.this.name
  security_principal_object_ids = [var.operator_object_id]
  subnet_id                     = module.vnet_app[0].subnets["snet-app-01"].id
  tags                          = local.tags
  unique_seed                   = module.naming.names["resource_group"].unique_seed
  vm_avd_size                   = var.vm_avd_size

  depends_on = [module.vnet_app[0].configure_azure_files_id] # Ensures that Azure Files is configured
}

module "vnet_onprem" {
  source = "./extras/modules/vnet-onprem"

  count = var.enable_module_vnet_onprem ? 1 : 0

  adds_domain_name_cloud       = module.vnet_shared.adds_domain_name
  admin_password               = module.vnet_shared.admin_password
  admin_username               = module.vnet_shared.admin_username
  dns_server_cloud             = module.vnet_shared.dns_server
  install_mysql_workbench      = var.enable_module_mysql
  install_ssms                 = var.enable_module_mssql || var.enable_module_vm_mssql_win
  location                     = azurerm_resource_group.this.location
  maintenance_configuration_id = module.vnet_shared.resource_ids["maintenance_configuration"]
  resource_group_name          = azurerm_resource_group.this.name
  subnets_cloud                = module.vnet_shared.subnets
  tags                         = local.tags
  vm_adds_size                 = var.vm_jumpbox_size
  vm_image_gallery_id          = var.vm_image_gallery_id
  vm_jumpbox_win_size          = var.vm_jumpbox_size

  virtual_networks_cloud = {
    virtual_network_shared = {
      id   = module.vnet_shared.resource_ids["virtual_network_shared"]
      name = module.vnet_shared.resource_names["virtual_network_shared"]
    }
    virtual_network_app = {
      id   = module.vnet_app[0].resource_ids["virtual_network_app"]
      name = module.vnet_app[0].resource_names["virtual_network_app"]
    }
  }

  vwan_hub_id = module.vwan[0].resource_ids["virtual_wan_hub"]
  vwan_id     = module.vwan[0].resource_ids["virtual_wan"]

  depends_on = [module.vwan[0].resource_ids] # Ensure vwan module resources are provisioned
}

#endregion
