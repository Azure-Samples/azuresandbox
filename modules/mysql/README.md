# Azure MySQL Database Module (mysql)

## Contents

* [Architecture](#architecture)
* [Overview](#overview)
* [Smoke Testing](#smoke-testing)
* [Documentation](#documentation)

## Architecture

![mysql-diagram](./images/mysql-diagram.drawio.svg)

## Overview

This configuration implements a network isolated Azure Database for MySQL using private endpoints.

The server uses Microsoft Entra-only authentication (`aad_auth_only = ON`), so native MySQL sign-in with the admin user name and password is disabled. Entra authentication on MySQL Flexible Server requires a user-assigned server identity with Microsoft Graph read access. The server uses the root module's shared [graph reader identity](../../README.md#graph-reader-identity).

Enabling this module also causes the *vnet-app* module to install MySQL Workbench on *jumpwin1*. MySQL Workbench is not uninstalled if this module is later disabled.

Enabling this module also creates, in the root module, the same Entra ID group and dedicated SQL admin user-assigned managed identity that the *mssql* module uses (they are shared when both modules are enabled). The group is set as the MySQL Entra administrator, and its members (the operator and the SQL admin identity) sign in with the group name as the MySQL user name. A run command on *jumpwin1* uses the SQL admin identity to add *jumpwin1*'s system-assigned identity to the server as an Entra user with `SELECT` on *testdb*. The user is created with `CREATE AADUSER ... IDENTIFIED BY '<client-id>'`, which the server validates through Microsoft Graph, so it fails with error 9127 if the server identity lacks Graph read access.

The graph reader identity holds the Microsoft Graph permissions `User.Read.All`, `GroupMember.Read.All` and `Application.Read.All` described in [Microsoft Entra authentication for Azure Database for MySQL - Flexible Server](https://learn.microsoft.com/azure/mysql/flexible-server/concepts-azure-ad-authentication#permissions). Who creates and grants it depends on `auth_mode`. See [Graph Reader Identity](../../README.md#graph-reader-identity).

The Entra ID group name is the MySQL administrator user name, which is limited to 32 characters. With the default `project` and `environment` tag values (`sand` and `dev`) the name is exactly 32 characters, so longer tag values cause a validation error when this module is enabled.

The estimated provisioning time for this module is 10 minutes.

## Smoke Testing

This section describes how to test the module after deployment.

* Test DNS queries for Azure Database for MySQL private endpoint
  * From *jumpwin1*, execute the following PowerShell command:
  
    ```powershell
    Resolve-DnsName <mysql-server-name-here>.mysql.database.azure.com
    ```

  * Verify the *IP4Address* returned is within the subnet IP address prefix for the centralized private endpoint subnet *vnet_shared.subnets["snet-privatelink-01"]*, e.g. `10.1.5.*`.
* From *jumpwin1*, test network isolated MySQL connectivity with Entra authentication using MySQL Workbench.
  * Get an access token for the Entra ID account you used to log in with Azure CLI / Azure PowerShell. Your account is a member of the *grp-sql-admins-sand-dev-xxxxxxxx* group, which is the MySQL Entra administrator. For example, from PowerShell on *jumpwin1*:

    ```powershell
    Connect-AzAccount
    $token = (Get-AzAccessToken -ResourceUrl https://ossrdbms-aad.database.windows.net -AsSecureString).Token
    [System.Net.NetworkCredential]::new('', $token).Password | Set-Clipboard
    ```

  * Navigate to *Start* > *MySQL Workbench*
  * Navigate to *Database Connections* > *New Connection* and connect using the following values:
    * Caption: `<mysql-server-name-here>.mysql.database.azure.com`
    * Connection method: `mysql`
    * Hostname or IP address: `<mysql-server-name-here>.mysql.database.azure.com`
    * Port: *3306*
    * User Name: the name of the Entra ID group, e.g. *grp-sql-admins-sand-dev-xxxxxxxx*
    * Default Schema: *testdb*
    * Advanced tab: enable *Enable Cleartext Authentication Plugin*
    * Click *OK*
  * Click on the newly created Database Connection
    * When prompted for *password*, paste the access token. Tokens are valid for 5 to 60 minutes.
    * Create a table, insert some data and run some sample queries to verify functionality.

## Documentation

This section provides additional information on various aspects of this module.

* [Dependencies](#dependencies)
* [Module Structure](#module-structure)
* [Input Variables](#input-variables)
* [Module Resources](#module-resources)
* [Output Variables](#output-variables)

### Dependencies

This module depends upon resources provisioned in the following modules:

* Root module
* vnet-shared module
* vnet-app module

### Module Structure

The module is organized as follows:

```plaintext
├── images/
|   └── mysql-diagram.drawio.svg  # Architecture diagram
├── scripts/
|   └── Test-Mysql.ps1            # Unit test script
├── main.tf                       # Resource configurations
├── network.tf                    # Network resource configurations
├── outputs.tf                    # Output variables
├── terraform.tf                  # Terraform configuration block
└── variables.tf                  # Input variables
```

### Input Variables

This section lists input variables used in this module. Defaults can be overridden by specifying a different value in the root module.

Variable | Default | Description
--- | --- | ---
admin_password |  | A strong password used for admin accounts. Defined in the vnet-shared module. Native MySQL sign-in is disabled by Entra-only authentication.
admin_username | bootstrapadmin | The user name used for admin accounts. Defined in the vnet-shared module. Native MySQL sign-in is disabled by Entra-only authentication.
graph_reader_identity_id | | The resource ID of the user-assigned server identity with Microsoft Graph read access, used for Entra authentication. Defined in the root module.
location | | The name of the Azure Region where resources will be provisioned. Defined in the root module.
log_analytics_workspace_id | | The ID of the Log Analytics workspace where MySQL diagnostic logs and metrics will be sent. Defined in the vnet-shared module.
mysql_database_name | testdb | The name of the Azure MySQL Database to be provisioned.
mysql_sku_name | B_Standard_B1ms | The SKU name for the Azure MySQL Flexible Server.
private_dns_zone_id | | The ID of the private DNS zone for Azure Database for MySQL. Defined in the vnet-app module.
resource_group_name | | The name of the resource group defined in the root module.
sql_admin_login_name | | The name of the Entra ID group to be set as the MySQL Entra administrator (1–32 characters). Defined in the root module.
sql_admin_object_id | | The object ID of the Entra ID group to be set as the MySQL Entra administrator. Defined in the root module.
subnet_id | | The subnet ID defined in the vnet-app module.
tags | | The tags from the root module.
unique_seed | | The unique seed used to generate unique names for resources. Defined in the root module.

### Module Resources

This section lists the resources included in this module.

Address | Name | Notes
--- | --- | ---
module.mysql[0].azurerm_mysql_flexible_database.this | testdb | The Azure MySQL Database.
module.mysql[0].azurerm_mysql_flexible_server.this | mysql&#8209;sand&#8209;dev&#8209;xxxxxxxx | The Azure MySQL flexible server.
module.mysql[0].azurerm_mysql_flexible_server_active_directory_administrator.this | grp&#8209;sql&#8209;admins&#8209;sand&#8209;dev&#8209;xxxxxxxx | Sets the root module's Entra ID SQL admin group as the MySQL Entra administrator.
module.mysql[0].azurerm_mysql_flexible_server_configuration.aad_auth_only | aad_auth_only | Enables Entra-only authentication.
module.mysql[0].azurerm_mysql_flexible_server_configuration.slow_query_log | slow_query_log | Enables slow query logging so the *MySqlSlowLogs* diagnostic category produces data.
module.mysql[0].azurerm_mysql_flexible_server_configuration.audit_log_enabled | audit_log_enabled | Enables audit logging so the *MySqlAuditLogs* diagnostic category produces data.
module.mysql[0].azurerm_mysql_flexible_server_configuration.audit_log_events | audit_log_events | Selects the audit event classes (CONNECTION, DML, DDL, DCL) to be logged.
module.mysql[0].azurerm_monitor_diagnostic_setting.this | Diagnostic Logs | The diagnostic setting that sends MySQL slow/audit logs and metrics to the Log Analytics workspace.
module.mysql[0].azurerm_private_endpoint.this | pep&#8209;sand&#8209;dev&#8209;mysql&#8209;server | The private endpoint for the Azure MySQL flexible server.

### Output Variables

This section includes a list of output variables returned by the module.

Name | Comments
--- | ----
fqdns | A map of fqdns for resources provisioned in the module.
resource_ids | A map of resource IDs for key resources in the module.
resource_names | A map of resource names for key resources in the module.
