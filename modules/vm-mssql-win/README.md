# SQL Server Virtual Machine Module (vm-mssql-win)

## Contents

* [Architecture](#architecture)
* [Overview](#overview)
* [Smoke Testing](#smoke-testing)
* [Documentation](#documentation)

## Architecture

![vm-mssql-diagram](./images/vm-mssql-diagram.drawio.svg)

## Overview

This configuration implements a SQL Server virtual machine. The VM is pre-configured with the following capabilities:

* Domain joined to the *mysandbox.local* Active Directory domain.
* Pre-configured [temporary disk(s)](https://learn.microsoft.com/en-us/azure/virtual-machines/managed-disks-overview#temporary-disk) to host SQL Server tempdb and system paging file.
* Pre-configured SQL Server data and log disks on [Azure Premium SSD v2 managed disks](https://learn.microsoft.com/en-us/azure/virtual-machines/disks-deploy-premium-v2?tabs=azure-cli)
* Pre-configured SQL Server instance for the above storage configurations.
* Registered with the [SQL IaaS Agent extension](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/sql-server-iaas-agent-extension-automate-management), so *mssqlwin1* appears in the Azure portal's SQL virtual machines view.
* [Microsoft Entra authentication](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/configure-azure-ad-authentication-for-sql-vm) enabled alongside Windows and SQL authentication, with the SQL admins Entra group as a sysadmin login.

Enabling this module also causes the *vnet-app* module to install SQL Server Management Studio (SSMS) on *jumpwin1*. SSMS is not uninstalled if this module is later disabled.

**Note:** Only [Ddsv6](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/general-purpose/ddsv6-series?tabs=sizebasic) and [Edsv6](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/memory-optimized/edsv6-series?tabs=sizebasic) virtual machine sizes with a minimum of 4 vCPUs are supported by this module.

The estimated provisioning time for this module is 15-60 minutes depending upon how recently the SQL Server platform image was built which can impact patching freshness.

Before any run command or VM extension touches *mssqlwin1*, Terraform first waits for the Windows guest agent to be ready, then installs pending Critical and Security Windows updates on it using the platform [installPatches](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machines/install-patches) action and reboots it if required (wait for agent → patch → reboot → configure). This keeps an update-driven reboot from interrupting later configuration steps. The readiness wait is a run command (*Wait-GuestAgentReady.ps1*): it can't run while a new VM's guest agent is self-updating, so patching never starts mid-update, when the platform would fail it. Patching runs for up to 2 hours. If the patch run reports a status of `Failed` (a patch failed to install, or the window ran out with patches outstanding), the apply fails instead of configuring a partially patched VM. The patch result is also surfaced in the `patch_install_result` output. Because the failed result stays in Terraform state, later plans fail too until you re-run patching with `terraform apply -replace='module.vm_mssql_win[0].azapi_resource_action.install_patches'`. Patching adds time to provisioning that varies with the number of pending updates, so it's short on a current custom image. Adding this step to an existing sandbox patches and may reboot *mssqlwin1* on the next apply.

After patching, *mssqlwin1* joins the AD domain. The domain join extension doesn't restart the VM itself, because its asynchronous restart could kill configuration steps that had already started. Instead, Terraform restarts *mssqlwin1* with the platform [restart](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machines/restart) action, waits for the restart to finish, waits 2 more minutes for the guest agent to settle, and then runs the *ConfigureFirewallRules* and *ConfigureSqlLogin* run commands (patch → join domain → restart → configure).

After deployment, *mssqlwin1* is patched by the sandbox's Azure Update Manager schedule, and Microsoft Update is enabled so other Microsoft products are patched too. See [Patching](../../README.md#patching). SQL Server updates are installed by the schedule through Microsoft Update.

When the root module's `vm_image_gallery_id` is set, *mssqlwin1* uses the latest version of the `mssqlwin` custom image instead of a platform image. SQL Server configuration still runs at deployment time. See [Custom images](../../README.md#custom-images).

Terraform registers *mssqlwin1* with the [SQL IaaS Agent extension](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/sql-server-iaas-agent-extension-automate-management), which creates a SQL virtual machine resource for it in the Azure portal. From there you can view SQL Server instance details, manage the license type and edition, and turn on agent features such as the [SQL best practices assessment](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/sql-assessment-for-sql-vm), [automated backup](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/automated-backup) and [Azure Key Vault integration](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/azure-key-vault-integration-configure). None of these features are turned on by default, apart from Microsoft Entra authentication (see below). The agent runs in least privilege mode, so it gets only the SQL Server permissions each feature you turn on needs. The license type comes from the root module's `vm_mssql_win_sql_license_type` variable (`PAYG` by default). Registration uses the `azapi` provider instead of `azurerm_mssql_virtual_machine`, because the `azurerm` resource can't set least privilege mode and always sends SQL Server connectivity settings for the agent to apply, which this module already configures.

After registration, Terraform enables [Microsoft Entra authentication](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/configure-azure-ad-authentication-for-sql-vm) on *mssqlwin1* through the SQL IaaS Agent extension. SQL Server uses the root module's [graph reader identity](../../README.md#graph-reader-identity), attached to *mssqlwin1* as a user-assigned identity, to look up Microsoft Entra users and groups in Microsoft Graph. The VM's system-assigned identity remains the default identity, used for Key Vault and storage access. Then the *ConfigureSqlEntraLogin* run command (*Configure-SqlEntraLogin.ps1*) creates a login for the root module's SQL admins Entra group (`grp-sql-admins-*`, whose members are the operator and the SQL admin user-assigned identity attached to *jumpwin1*) with `CREATE LOGIN ... FROM EXTERNAL PROVIDER` and adds it to the `sysadmin` server role. Like *ConfigureSqlLogin*, it runs as `NT AUTHORITY\SYSTEM`, which isn't a SQL Server sysadmin, so it restarts SQL Server briefly in single-user mode restricted to its own connections.

**Note:** Microsoft Entra authentication can't be disabled once it's enabled. To remove it, re-provision *mssqlwin1* by disabling and re-enabling this module.

After a stop/deallocate, the `Set-MssqlStartupConfiguration` startup task rebuilds the temp disk volume, and if that requires a restart it restarts the VM and exits without starting SQL Server. SQL Server is started by the task on the following boot.

## Smoke testing

This section describes how to test the module after deployment.

* From *jumpwin1*, test DNS queries for SQL Server (IaaS)
  * Execute the following command from PowerShell:

    ```powershell
    Resolve-DnsName mssqlwin1
    ```

  * Verify the IPAddress returned is within the subnet IP address prefix for *vnet_app[0].subnets["snet-db-01"]*, e.g. `10.2.1.*`.
* From *jumpwin1*, test SQL Server Connectivity with SQL Server Management Studio (SSMS)
  * Navigate to *Start* > *Microsoft SQL Server Tools 22* > *Microsoft SQL Server Management Studio 22*
  * Connect to the default instance of SQL Server installed on the SQL Server virtual machine using the following connection properties:
    * Server name: *mssqlwin1*
    * Authentication: *Windows Authentication*
    * User Name: *MYSANDBOX\bootstrapadmin*
    * Database Name *default*
    * Encryption: *Mandatory*
    * Trust Server Certificate: *enabled*
      * Note: In a production environment it is recommended to disable this and use certificate validation when connecting to SQL Server.
  * Create a new database named *testdb*.
    * Verify the data files were stored on the *M:* drive
    * Verify the log file were stored on the *L:* drive
* From *jumpwin1*, test Microsoft Entra authentication with SSMS
  * Connect to *mssqlwin1* using the following connection properties:
    * Server name: *mssqlwin1*
    * Authentication: *Microsoft Entra MFA*
    * User Name: your Microsoft Entra user principal name (the operator, a member of the `grp-sql-admins-*` group)
    * Encryption: *Mandatory*
    * Trust Server Certificate: *enabled*
  * Run `SELECT SUSER_NAME(), IS_SRVROLEMEMBER('sysadmin')` and verify it returns your user principal name and `1`.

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
|   └── vm-mssql-diagram.drawio.svg       # Architecture diagram
├── scripts/
|   ├── Configure-FirewallRules.ps1       # Configures Windows firewall rules for SQL Server
|   ├── Configure-SqlEntraLogin.ps1       # Creates SQL Server login for the SQL admins Entra group and adds it to sysadmin server role
|   ├── Configure-SqlLogin.ps1            # Creates SQL Server login for domain admin and adds it to sysadmin server role
|   ├── Enable-MicrosoftUpdate.ps1        # Registers Microsoft Update so SQL Server and other Microsoft products are patched
|   ├── Invoke-MssqlConfiguration.ps1     # Runs Set-MssqlConfiguration.ps1 as domain admin (Terraform then restarts the VM)
|   ├── Set-MssqlConfiguration.ps1        # Prepares data and log disks and configures SQL Server instance (runs as domain admin); registers the AtStartup task below to run as NT AUTHORITY\SYSTEM
|   ├── Set-MssqlStartupConfiguration.ps1 # Re-configures the SQL Server tempdb folder after a VM stop/deallocate event and starts SQL Server (exits early if it restarts the VM); runs as NT AUTHORITY\SYSTEM (local-only work, reliable at boot)
|   ├── Test-VmMssqlWin.ps1               # Unit test script
|   ├── Test-VmMssqlWinLocal.ps1          # Local (control-plane) unit test script
|   └── Wait-GuestAgentReady.ps1          # Waits for the guest agent to finish any self-update before patching
├── compute.tf                            # Compute resource configurations
├── locals.tf                             # Local variables
├── main.tf                               # Resource configurations
├── network.tf                            # Network resource configurations
├── outputs.tf                            # Output variables
├── storage.tf                            # Storage resource configurations
├── terraform.tf                          # Terraform configuration block
└── variables.tf                          # Input variables
```

### Input Variables

This section lists input variables used in this module. Defaults can be overridden by specifying a different value in the root module.

Variable | Default | Description
--- | --- | ---
adds_domain_name | mysandbox.local | The domain name defined in the vnet-shared module.
admin_password | | The password used when provisioning administrator accounts. This should conform to Windows password requirements (uppercase, lowercase, number, special character, 8 characters minimum). Defined in the vnet-shared module.
admin_password_secret | adminpassword | The name of the key vault secret that contains the password for the admin account. Defined in the vnet-shared module.
admin_username | bootstrapadmin | The user name used when provisioning administrator accounts. This should conform to Windows username requirements (alphanumeric characters, periods, underscores, and hyphens, 1-20 characters). Defined in the vnet-shared module.
admin_username_secret | adminuser | The name of the key vault secret that contains the user name for the admin account. Defined in the vnet-shared module.
data_collection_endpoint_id | | The resource ID for the DCE used by mssqlwin1.
data_collection_rule_windows_id | | The resource ID for DCR rules used by mssqlwin1.
graph_reader_identity_id | | Resource ID of the root module's [graph reader identity](../../README.md#graph-reader-identity). Attached to mssqlwin1 as a user-assigned identity and used by SQL Server for Microsoft Entra authentication.
key_vault_id | | The ID of the key vault defined in the root module.
key_vault_name | | The name of the key vault defined in the root module.
location | | The name of the Azure Region where resources will be provisioned.
maintenance_configuration_id | | The ID of the sandbox's Azure Update Manager maintenance configuration from the vnet-shared module. The VM is assigned to it for scheduled patching.
resource_group_name | | The name of the resource group defined in the root module.
sql_admin_login_name | | Display name of the root module's SQL admins Entra group, created as a sysadmin login on mssqlwin1.
sql_admin_object_id | | Object ID of the root module's SQL admins Entra group.
storage_account_id | | The ID of the storage account defined in the vnet-app module.
storage_container_id | | The ID of the storage container defined in the vnet-app module.
storage_container_name | scripts | The name of the storage container defined in the vnet-app module.
storage_blob_endpoint | | The blob endpoint for the storage account defined in the vnet-app module.
subnet_id | | The subnet ID defined in the vnet-app module.
tags | | The tags from the root module.
vm_image_gallery_id | `null` | Resource ID of the Azure Compute Gallery with custom images, or `null` for platform images. Defined by the root module's `vm_image_gallery_id` variable and checked there. When set, the `*_image_*` variables are ignored.
vm_mssql_win_image_offer | `sql2025-ws2025` | The offer type of the virtual machine image used to create the SQL Server VM.
vm_mssql_win_image_publisher | `MicrosoftSQLServer` | The publisher for the virtual machine image used to create the SQL Server VM.
vm_mssql_win_image_sku | `entdev-gen2` | The SKU of the virtual machine image used to create the SQL Server VM.
vm_mssql_win_image_version | `Latest` | The version of the virtual machine image used to create the SQL Server VM.
vm_mssql_win_name | mssqlwin1 | The name of the SQL Server VM.
vm_mssql_win_size | `Standard_D4ds_v6` | The size of the virtual machine. Defined by the root module's `vm_mssql_win_size` variable. Officially supported series are [Ddsv6](https://learn.microsoft.com/azure/virtual-machines/sizes/general-purpose/ddsv6-series) (general purpose) and [Edsv6](https://learn.microsoft.com/azure/virtual-machines/sizes/memory-optimized/edsv6-series) (memory optimized) — both Diskful series with local NVMe temp disks. All local NVMe temp disks are striped into a single `T:` volume via Windows [Storage Spaces](https://learn.microsoft.com/azure/azure-sql/virtual-machines/windows/storage-configuration?view=azuresql#disk-striping) (Simple resiliency, NumberOfColumns = N, 64 KB interleave) and used for tempdb. Storage Spaces is used uniformly for all temp-disk counts (including N=1) so that VM resize across SKUs with different temp-disk counts is handled by the same code path on the next boot.
vm_mssql_win_sql_license_type | `PAYG` | The SQL Server license type used to register the VM with the SQL IaaS Agent extension: `PAYG`, `AHUB` (Azure Hybrid Benefit) or `DR`. Defined by the root module's `vm_mssql_win_sql_license_type` variable.
vm_mssql_win_storage_account_type_data_disks | `PremiumV2_LRS` | The storage type to be used for the VM's data disks.
vm_mssql_win_storage_account_type_os_disk | `Premium_LRS` | The storage type to be used for the VM's OS disk.
vm_mssql_win_zone | 2 | The availability zone to to provision the VM. Defined by the root module's `vm_mssql_win_zone` variable.

### Module Resources

This section lists the resources included in this module.

Address | Name | Notes
--- | --- | ---
module.vm_mssql_win[0].azapi_resource.sql_virtual_machine | mssqlwin1 | Registers *mssqlwin1* with the SQL IaaS Agent extension (SQL virtual machine resource `Microsoft.SqlVirtualMachine/sqlVirtualMachines`) in Full mode with least privilege mode, automatic extension upgrades and the configured license type. Created after the Azure Monitor Agent and before the maintenance assignment.
module.vm_mssql_win[0].azapi_resource_action.install_patches | | Installs Critical and Security updates on *mssqlwin1* (rebooting if required) within a 2-hour window, failing the apply if the patch run reports `Failed`, after the data disks are attached and the guest agent readiness wait, and before any run command or extension runs on it.
module.vm_mssql_win[0].azapi_resource_action.restart_after_domain_join | | Restarts *mssqlwin1* synchronously after it joins the AD domain, so the reboot the join requires can't interrupt later configuration steps.
module.vm_mssql_win[0].azapi_resource_action.restart_after_sql_configuration | | Restarts *mssqlwin1* synchronously after the SQL Server configuration extension, so the reboot the new page file settings require can't interrupt later extensions such as the SQL IaaS Agent registration.
module.vm_mssql_win[0].azapi_update_resource.sql_virtual_machine_entra_authentication | mssqlwin1 | Enables Microsoft Entra authentication on the SQL virtual machine with the client ID of the graph reader identity, after registration. Can't be disabled once enabled.
module.vm_mssql_win[0].azurerm_maintenance_assignment_virtual_machine.this | | Assigns *mssqlwin1* to the sandbox maintenance configuration for scheduled patching. Created as the last step of the VM's deployment so scheduled installs and reboots can't interrupt configuration.
module.vm_mssql_win[0].azurerm_managed_disk.disks["sqldata"] | disk&#8209;sand&#8209;dev&#8209;vol_sqldata_M | The managed disk for SQL Server data. The format of the *vol_* portion is used by automation to locate SQL Server data files vs. log files and set the drive letter mapping.
module.vm_mssql_win[0].azurerm_managed_disk.disks["sqllog"] | disk&#8209;sand&#8209;dev&#8209;vol_sqllog_L | The managed disk for SQL Server logs. The format of the *vol_* portion is used by automation to locate SQL Server data files vs. log files and set the drive letter mapping.
module.vm_mssql_win[0].azurerm_network_interface.this | nic&#8209;sand&#8209;dev&#8209;mssqlwin1 | The network interface associated with the SQL Server VM. Configured with accelerated networking enabled for improved performance.
module.vm_mssql_win[0].azurerm_role_assignment.assignments[*] | | Key vault and storage role assignments for the SQL Server VM. See *locals.tf* for definitions.
module.vm_mssql_win[0].azurerm_storage_blob.remote_scripts["orchestrator"] | Invoke&#8209;MssqlConfiguration.ps1 | The script that starts the SQL Server configuration task.
module.vm_mssql_win[0].azurerm_storage_blob.remote_scripts["startup"] | Set&#8209;MssqlStartupConfiguration.ps1 | The script that re-creates the Storage Spaces stripe across all local NVMe temp disks and re-configures the SQL Server tempdb folder after VM stop/deallocate.
module.vm_mssql_win[0].azurerm_storage_blob.remote_scripts["worker"] | Set&#8209;MssqlConfiguration.ps1 | The script that prepares data and log disks and configures SQL Server instance.
module.vm_mssql_win[0].azurerm_virtual_machine_data_disk_attachment.attachments[*] | | The data and log disk attachments for the SQL Server VM.
module.vm_mssql_win[0].azurerm_virtual_machine_run_command.configure_sql_entra_login | ConfigureSqlEntraLogin | Creates a login for the SQL admins Entra group on *mssqlwin1* and adds it to the `sysadmin` server role, after Microsoft Entra authentication is enabled and before the maintenance assignment.
module.vm_mssql_win[0].azurerm_virtual_machine_run_command.enable_microsoft_update | EnableMicrosoftUpdate | Registers Microsoft Update on *mssqlwin1* so Windows Update and Azure Update Manager also patch other Microsoft products. Runs after the guest agent readiness wait and before `install_patches`.
module.vm_mssql_win[0].azurerm_virtual_machine_run_command.wait_for_guest_agent | WaitForGuestAgent | Waits until the guest agent on *mssqlwin1* has finished any self-update and is processing goal states, logging the agent version, before `install_patches` runs.
module.vm_mssql_win[0].azurerm_windows_virtual_machine.this | mssqlwin1 | The SQL Server VM resource. Has a system-assigned identity and the graph reader user-assigned identity. Configured with NVMe disk controller, encryption at host, secure boot, vTPM, and automatic patch assessment for enhanced security and performance.
module.vm_mssql_win[0].time_sleep.wait_for_domain_join_restart | | Waits 2 minutes after the post-domain-join restart so the guest agent and WMI are ready before configuration runs on *mssqlwin1*.
module.vm_mssql_win[0].time_sleep.wait_for_sql_configuration_restart | | Waits 2 minutes after the post-configuration restart so the guest agent, WMI and SQL Server are ready before the Azure Monitor Agent and SQL IaaS Agent extensions are installed on *mssqlwin1*.

### Output Variables

This section includes a list of output variables returned by the module.

Name | Description
--- | ---
patch_install_result | The result of the *mssqlwin1* patch installation (status, rebootStatus, installed/failed/pending patch counts, maintenanceWindowExceeded).
resource_ids | A map of resource IDs for key resources in the module.
resource_names | A map of resource names for key resources in the module.
