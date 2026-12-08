locals {
  # Provider authentication settings by auth_mode:
  #   azure_cli        - use_cli; signed-in Azure CLI user, no client_id
  #   client_secret    - client_id + client_secret; service principal
  #   managed_identity - client_id + use_msi; user-assigned managed identity on the host
  #   oidc             - client_id + use_oidc; GitHub Actions OIDC token
  provider_auth = {
    client_id     = var.auth_mode == "azure_cli" ? null : var.client_id
    client_secret = var.auth_mode == "client_secret" ? var.client_secret : null
    tenant_id     = var.entra_tenant_id
    use_cli       = var.auth_mode == "azure_cli"
    use_msi       = var.auth_mode == "managed_identity"
    use_oidc      = var.auth_mode == "oidc"
  }

  tags = merge(var.tags, var.additional_tags)

  # The SQL admin group and identity are the Entra administrator for mssql and mysql, and a sysadmin Entra login on
  # mssqlwin1 (vm_mssql_win).
  enable_sql_admins = var.enable_module_mssql || var.enable_module_mysql || var.enable_module_vm_mssql_win

  # Modules that use the shared graph reader identity. Keep in sync with the graph_reader_identity_id validation and the
  # root README "Graph Reader Identity" table.
  enable_graph_reader_identity = var.enable_module_mssql || var.enable_module_mysql || var.enable_module_vm_mssql_win

  # With auth_mode = azure_cli and no pre-created identity, Terraform creates the identity and grants it Microsoft Graph
  # permissions. Other auth modes must supply var.graph_reader_identity_id (enforced by its validation).
  create_graph_reader_identity = local.enable_graph_reader_identity && var.graph_reader_identity_id == null && var.auth_mode == "azure_cli"

  graph_reader_permissions = toset(["Application.Read.All", "GroupMember.Read.All", "User.Read.All"])

  # The graph reader identity passed to modules that use it, from one of two sources:
  #   * Created here: auth_mode = azure_cli with var.graph_reader_identity_id unset. Referencing the app role assignments
  #     makes the modules wait for the Microsoft Graph permissions, so their resources get Graph tokens with them.
  #   * Pre-created: var.graph_reader_identity_id, required for client_secret, managed_identity and oidc, and optional
  #     for azure_cli. Created outside this configuration (by the azure administrator for client_secret, or by
  #     rg-devops-iac for managed_identity and oidc) and granted its permissions by the entra administrator.
  graph_reader_identity_id = local.create_graph_reader_identity ? (
    length(azuread_app_role_assignment.graph_reader) > 0 ? azurerm_user_assigned_identity.graph_reader[0].id : null
  ) : var.graph_reader_identity_id

  # Custom images (var.vm_image_gallery_id set): image definitions required by the enabled modules.
  vm_image_gallery = var.vm_image_gallery_id == null ? null : {
    name                = split("/", var.vm_image_gallery_id)[8]
    resource_group_name = split("/", var.vm_image_gallery_id)[4]
  }

  vm_image_definitions = var.vm_image_gallery_id == null ? {} : merge(
    { adds = "vnet_shared" },
    var.enable_module_vnet_app ? { jumpwin = "vnet_app" } : {},
    var.enable_module_vm_jumpbox_linux ? { jumplinux = "vm_jumpbox_linux" } : {},
    var.enable_module_vm_mssql_win ? { mssqlwin = "vm_mssql_win" } : {},
  )
}
