# Azure SQL Database Module (mssql)

## Contents

* [Architecture](#architecture)
* [Overview](#overview)
* [Smoke Testing](#smoke-testing)
* [Documentation](#documentation)

## Architecture

![mssql-diagram](./images/mssql-diagram.drawio.svg)

## Overview

This configuration implements a network isolated Azure SQL Database using private endpoints.

Enabling this module also causes the *vnet-app* module to install SQL Server Management Studio (SSMS) on *jumpwin1*. SSMS is not uninstalled if this module is later disabled.

Enabling this module also creates, in the root module, an Entra ID group used as the Azure SQL Entra admin and a dedicated SQL admin user-assigned managed identity. The identity is a member of the group and is attached to *jumpwin1* alongside its system-assigned identity. A run command on *jumpwin1* uses it to add *jumpwin1*'s system-assigned identity to *testdb* as a `db_datareader` user. The group and identity are shared with the *mysql* module. They are deleted when both modules are disabled and replaced with new ones when either is re-enabled, so a token cached by a previous identity can never carry a stale group membership.

The server's primary identity is the root module's shared [graph reader identity](../../README.md#graph-reader-identity), whose Microsoft Graph read permissions let the server look up Entra principals, for example for `CREATE USER ... FROM EXTERNAL PROVIDER`. See [User-assigned managed identity in Microsoft Entra ID for Azure SQL](https://learn.microsoft.com/azure/azure-sql/database/authentication-azure-ad-user-assigned-managed-identity).

The estimated provisioning time for this module is 10 minutes.

## Smoke Testing

This section describes how to test the module after deployment.

* Test DNS queries for Azure SQL database private endpoint
  * From *jumpwin1*, run the Windows PowerShell command:
  
    ```powershell
    Resolve-DnsName <azure-sql-server-name-here>.database.windows.net
    ```

  * Verify the *IP4Address* returned is within the subnet IP address prefix for the centralized private endpoint subnet *vnet_shared.subnets["snet-privatelink-01"]*, e.g. `10.1.5.*`.
* From *jumpwin1*, test SQL Server Connectivity with SQL Server Management Studio (SSMS)
  * Navigate to *Start* > *Microsoft SQL Server Tools 22* > *Microsoft SQL Server Management Studio 22*
  * Sign in using the same Entra ID work account you used to log in with Azure CLI / Azure PowerShell
  * Connect to the network isolated Azure SQL Database server
    * Server properties:
      * Server name: *your-azure-sql-server-name-here.database.windows.net*
      * Authentication: *Microsoft Entra MFA*
      * Username: UPN of the Entra ID account you signed in with
      * Encrypt: *Mandatory*
      * Trust Server Certificate: enabled
  * Expand the *Databases* tab and verify you can see *testdb*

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
|   └── mssql-diagram.drawio.svg  # Architecture diagram
├── scripts/
|   └── Test-Mssql.ps1            # Unit test script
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
graph_reader_identity_id | | The resource ID of the user-assigned identity with Microsoft Graph read access, set as the server's primary identity. Defined in the root module.
location | | The name of the Azure Region where resources will be provisioned.
log_analytics_workspace_id | | The ID of the Log Analytics workspace where SQL audit logs will be sent. Defined in the vnet-shared module.
mssql_database_name | testdb | The name of the Azure SQL Database to be provisioned.
private_dns_zone_id | | The ID of the private DNS zone for Azure SQL Database. Defined in the vnet-app module.
resource_group_name | | The name of the resource group defined in the root module.
sql_admin_login_name | | The name of the Entra ID group to be set as the SQL server administrator.
sql_admin_object_id | | The object ID of the Entra ID group to be set as the SQL server administrator.
subnet_id | | The subnet ID defined in the vnet-app module.
tags | |  The tags from the root module.
unique_seed | | The unique seed used to generate unique names for resources. Defined in the root module.

### Module Resources

This section lists the resources included in this module.

Address | Name | Notes
--- | --- | ---
module.mssql[0].azurerm_mssql_database.this | testdb | The Azure SQL Database.
module.mssql[0].azurerm_mssql_server.this | sql&#8209;sand&#8209;dev&#8209;xxxxxxxx | The Azure SQL logical server.
module.mssql[0].azurerm_mssql_server_extended_auditing_policy.this | | The server-level auditing policy that routes audit events to Azure Monitor (remediates VA2061).
module.mssql[0].azurerm_monitor_diagnostic_setting.this | Audit Logs | The diagnostic setting that sends server audit logs (master database) to the Log Analytics workspace.
module.mssql[0].azurerm_private_endpoint.this | pep&#8209;sand&#8209;dev&#8209;mssql&#8209;server | The private endpoint for the Azure SQL logical server.

### Output Variables

This section includes a list of output variables returned by the module.

Name | Default | Comments
--- | --- | ---
fqdns | | A map of fully qualified domain names in the module.
resource_ids | | A map of resource IDs for key resources in the module.
resource_names | | A map of resource names for key resources in the module.
