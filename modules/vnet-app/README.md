# Application Virtual Network Module (vnet-app)

## Contents

* [Architecture](#architecture)
* [Overview](#overview)
* [Smoke testing](#smoke-testing)
* [Documentation](#documentation)

## Architecture

![vnet-app-diagram](./images/vnet-app-diagram.drawio.svg)

## Overview

This configuration implements a virtual network for applications including:

* A virtual network with pre-configured subnets for hosting various application workloads, including virtual machines and private endpoints implemented using PrivateLink.
  * Pre-configured virtual network peering with the *vnet-shared* virtual network.
* A network isolated Azure Files share to enable secure SMB file sharing between resources in the sandbox environment.
* A network isolated Azure Container Registry
* A Windows Server virtual machine for use as a jumpbox with the following capabilities:
  * Secure RDP access via Bastion using a password stored in Azure Key Vault.
  * Domain joined to the *mysandbox.local* Active Directory domain.
  * Secure AD integrated access to network isolated Azure Files share.
  * Pre-installed Windows features and software packages, including:
    * Remote Server Administration Tools (RSAT)
    * Visual Studio Code
  * Database tools installed only when the related database module is enabled (controlled by the `install_ssms` and `install_mysql_workbench` inputs, which the root module sets automatically):
    * SQL Server Management Studio (SSMS) — when the *mssql* or *vm-mssql-win* module (or both) is enabled.
    * MySQL Workbench — when the *mysql* module is enabled.
  * Enabling a database module on an existing sandbox installs its tool; disabling it does **not** uninstall the tool.
  * When the root module's `vm_image_gallery_id` is set, *jumpwin1* uses the latest version of the `jumpwin` custom image, which already has the Windows features, VS Code, SSMS and MySQL Workbench. The features and software steps are skipped, so `install_ssms` and `install_mysql_workbench` have no effect. See [Custom images](../../README.md#custom-images).

The estimated provisioning time for this module is 15 - 60 minutes depending upon how recently the Windows Server platform image was built which can impact patching freshness.

Before any run command or VM extension touches *jumpwin1*, Terraform first waits for the Windows guest agent to be ready, then installs pending Critical and Security Windows updates on it using the platform [installPatches](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machines/install-patches) action and reboots it if required (wait for agent → patch → reboot → configure). This keeps an update-driven reboot from interrupting later configuration steps. The readiness wait is a run command (*Wait-GuestAgentReady.ps1*): it can't run while a new VM's guest agent is self-updating, so patching never starts mid-update, when the platform would fail it. Patching runs for up to 2 hours. If the patch run reports a status of `Failed` (a patch failed to install, or the window ran out with patches outstanding), the apply fails instead of configuring a partially patched VM. The patch result is also surfaced in the `patch_install_result` output. Because the failed result stays in Terraform state, later plans fail too until you re-run patching with `terraform apply -replace='module.vnet_app[0].azapi_resource_action.install_patches'`. Patching adds time to provisioning that varies with the number of pending updates, so it's short on a current custom image. Adding this step to an existing sandbox patches and may reboot *jumpwin1* on the next apply.

After patching, *jumpwin1* joins the AD domain. The domain join extension doesn't restart the VM itself, because its asynchronous restart could kill configuration steps that had already started. Instead, Terraform restarts *jumpwin1* with the platform [restart](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machines/restart) action, waits for the restart to finish, waits 2 more minutes for the guest agent to settle, and then runs the Azure Files configuration extension (patch → join domain → restart → configure).

After deployment, *jumpwin1* is patched by the sandbox's Azure Update Manager schedule, and Microsoft Update is enabled so other Microsoft products are patched too. See [Patching](../../README.md#patching).

> [!IMPORTANT]
> **OS disk type change (Standard HDD retirement).** The default for `vm_jumpbox_win_storage_account_type` is now `StandardSSD_LRS` and Standard HDD (`Standard_LRS`) is no longer permitted, because [Azure is retiring Standard HDD OS disks on September 8, 2028](https://learn.microsoft.com/en-us/azure/virtual-machines/disks-hdd-os-retirement). Fresh deployments are unaffected. For an **existing** deployment created with `Standard_LRS`, changing `os_disk.storage_account_type` forces Terraform to **replace the VM** (destroy and recreate), which causes downtime; the Windows jumpbox is domain-joined and re-provisioned by its run-command configuration, so the recommended path is to let Terraform recreate it during a maintenance window. To avoid replacement, deallocate the VM and change its OS disk SKU in place (Azure portal/CLI) *before* applying, then set the variable to the new SKU so Terraform detects no change.

## Smoke testing

The steps in this section verify that the Windows jumpbox VM (jumpwin1) is configured correctly.

* From the client environment, navigate to *portal.azure.com* > *Virtual machines* > *jumpwin1*
  * Click *Connect*, then click *Connect via Bastion*
  * For *Authentication Type* choose *VM Password*
  * For *username* enter the UPN of the domain admin, which by default is:
  
    ```plaintext
    bootstrapadmin@mysandbox.local
    ```

  * For *VM Password*, enter the value of the *adminpassword* secret stored in the Azure Key Vault associated with the sandbox environment.
  * Click *Connect*
  * If you see a prompt for allowing access to the clipboard, click *Allow*.
  
* From *jumpwin1*, inspect the *mysandbox.local* Active Directory domain
  * Navigate to *Start* > *Windows Tools* > *Active Directory Users and Computers*.
  * Navigate to *mysandbox.local* and verify that a computer account exists in the root for the storage account, e.g. *stsanddevxxxxxxxx*.
  * Navigate to *mysandbox.local* > *Computers* and verify that *jumpwin1* is listed.
  * Navigate to *mysandbox.local* > *Domain Controllers* and verify that *adds1* is listed.

* From *jumpwin1*, inspect the *mysandbox.local* DNS zone
  * Navigate to *Start* > *Windows Tools* > *DNS*
  * Connect to the DNS Server on *adds1*.
  * Click on *adds1* in the left pane
    * Double-click on *Forwarders* in the right pane.
    * Verify that [168.63.129.16](https://learn.microsoft.com/azure/virtual-network/what-is-ip-address-168-63-129-16) is listed. This ensures that *adds1* forwards any DNS queries it cannot resolve to the Azure Recursive DNS resolver. *vnet-app* itself does not list this address as a DNS server, so all name resolution for this virtual network flows through *adds1*.
    * Click *Cancel*.
    * Navigate to *adds1* > *Forward Lookup Zones* > *mysandbox.local* and verify that there are *Host (A)* records for *adds1* and *jumpwin1*.

* Test DNS queries for Azure Files private endpoint
  * From *jumpwin1*, execute the following command from PowerShell:
  
    ```pwsh
    Resolve-DnsName "<storage-account-name-here>.file.core.windows.net"
    ```

  * Verify the *IP4Address* returned is within the subnet IP address prefix for the centralized private endpoint subnet *snet-privatelink-01* in *vnet-shared*, e.g. `10.1.5.*`.

* From *jumpwin1*, test SMB connectivity with integrated Windows Authentication to Azure Files private endpoint
  * Execute the following command from PowerShell:
  
    ```pwsh
    net use z: \\<storage-account-name-here>.file.core.windows.net\myfileshare
    ```

  * Create some test files and folders on the newly mapped Z: drive.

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

### Module Structure

This module is organized as follows:

```plaintext
├── images/
|   └── vnet-app-diagram.drawio.svg         # Architecture diagram
├── scripts/
|   ├── Enable-MicrosoftUpdate.ps1          # Registers Microsoft Update so other Microsoft products are patched
|   ├── Install-Software.ps1                # Installs software on jumpwin1 (shared with image builds)
|   ├── Install-WindowsFeatures.ps1         # Enables Windows features on jumpwin1 (shared with image builds)
|   ├── Invoke-AzureFilesConfiguration.ps1  # Runs Set-AzureFilesConfiguration.ps1 as domain admin
|   ├── Set-AzureFilesConfiguration.ps1     # Configures Azure Files Kerberos authentication with mysandbox.local AD domain
|   ├── Test-VnetApp.ps1                    # Module unit test script
|   ├── Test-VnetAppLocal.ps1               # Module local (control-plane) unit test script
|   └── Wait-GuestAgentReady.ps1            # Waits for the guest agent to finish any self-update before patching
├── compute.tf                              # Compute resource configurations   
├── locals.tf                               # Local variables
├── main.tf                                 # Resource configurations  
├── network.tf                              # Network resource configurations  
├── outputs.tf                              # Output variables
├── storage.tf                              # Storage resource configurations
├── terraform.tf                            # Terraform configuration block
└── variables.tf                            # Input variables
```

### Input Variables

This section lists the default values for the input variables used in this module. Defaults can be overridden by specifying a different value in the root module.

Variable | Default | Description
--- | --- | ---
adds_domain_name | mysandbox.local | The AD DS domain name defined in the *vnet-shared* module.
admin_password | | The password used when provisioning administrator accounts. This should be a strong password that meets Azure's complexity requirements.
admin_password_secret | adminpassword | The name of the key vault secret that contains the password for the admin account. Defined in the *vnet-shared* module.
admin_username | bootstrapadmin | The user name used when provisioning administrator accounts. This should conform to Windows username requirements (alphanumeric characters, periods, underscores, and hyphens, 1-20 characters).
admin_username_secret | adminuser | The name of the key vault secret that contains the user name for the admin account. Defined in the *vnet-shared* module.
data_collection_endpoint_id | | The ID of the data collection endpoint (DCE) to associate with jumpwin1.
data_collection_rule_windows_id | | The ID of the Windows data collection rule (DCR) to associate with jumpwin1.
dns_server | | The IP address of the DNS server used for the virtual network. Defined in the *vnet-shared* module.
firewall_route_table_id | | The ID of the route table used for the firewall. Defined in the *vnet-shared* module.
install_mysql_workbench | false | Install MySQL Workbench on jumpwin1. Set by the root module to `true` when the *mysql* module is enabled.
install_ssms | false | Install SQL Server Management Studio (SSMS) on jumpwin1. Set by the root module to `true` when the *mssql* or *vm-mssql-win* module is enabled.
key_vault_id | | The ID of the key vault defined in the root module.
key_vault_name | | The name of the key vault defined in the root module.
location | | The Azure region defined in the root module.
log_analytics_workspace_id | | The ID of the shared log analytics workspace.
maintenance_configuration_id | | The ID of the sandbox's Azure Update Manager maintenance configuration from the vnet-shared module. The VM is assigned to it for scheduled patching.
monitor_private_link_scope_id | | The ID of the Azure Monitor Private Link Scope (AMPLS) owned by vnet-shared. Used to register Application Insights as a scoped service.
monitor_private_link_scope_name | | The name of the Azure Monitor Private Link Scope (AMPLS) owned by vnet-shared. Required by azurerm_monitor_private_link_scoped_service.
operator_object_id | | The Microsoft Entra object id of the operator. Defined in the root module.
private_dns_zone_links_complete | | Dependency signal from the *vnet-shared* module indicating all private DNS zone virtual network links are complete.
private_dns_zones | | A map of the private DNS zones defined in the *vnet-shared* module, keyed by zone name.
private_endpoint_subnet_id | | The resource ID of the centralized private endpoint subnet *snet-privatelink-01* in the *vnet-shared* module.
resource_group_name | | The name of the resource group defined in the root module.
sql_admin_uami_id | null | Resource ID of the SQL admin user-assigned managed identity attached to jumpwin1 alongside its system-assigned identity. Set by the root module when the *mssql* or *mysql* module is enabled.
storage_container_name | scripts | The name of the storage container used to store scripts.
storage_share_name | myfileshare | The name of the Azure Files share.
storage_share_quota_gb | 1024 | The quota for the Azure Files share in GB.
subnet_application_address_prefix | 10.2.0.0/24 | The address prefix for the application subnet.
subnet_appservice_address_prefix | 10.2.4.0/24 | The address prefix for the app service subnet.
subnet_database_address_prefix | 10.2.1.0/24 | The address prefix for the database subnet.
subnet_misc_address_prefix | 10.2.3.0/24 | The address prefix for the miscellaneous subnet.
tags | | The tags defined in the root module.
unique_seed | | The unique seed used to generate unique names for resources. Defined in the root module.
virtual_network_shared_id | | The resource ID of the shared services virtual network.  Defined in the *vnet-shared*  module.
virtual_network_shared_name | | The name of the shared services virtual network.  Defined in the *vnet-shared* module.
vm_image_gallery_id | `null` | Resource ID of the Azure Compute Gallery with custom images, or `null` for platform images. Defined by the root module's `vm_image_gallery_id` variable and checked there. When set, the `*_image_*` variables are ignored.
vm_jumpbox_win_image_offer | `WindowsServer` | The offer type of the virtual machine image used to create the VM.
vm_jumpbox_win_image_publisher | `MicrosoftWindowsServer` | The publisher for the virtual machine image used to create VM.
vm_jumpbox_win_image_sku | `2025-datacenter-g2` | The SKU for the virtual machine image used to create the VM.
vm_jumpbox_win_image_version | `Latest` | The version of the virtual machine image used to create the VM.
vm_jumpbox_win_name | jumpwin1 | The name of the VM.
vm_jumpbox_win_size | `Standard_D2ls_v6` | The size of the VM. Defined by the root module's `vm_jumpbox_size` variable. Must be a v6 D-series size (`Standard_D<vCPU>[a][l][d]s_v6`), which supports Trusted Launch, the NVMe disk controller and Accelerated Networking.
vm_jumpbox_win_storage_account_type | `StandardSSD_LRS` | The storage type to be used for the VM's OS disk. Standard HDD (`Standard_LRS`) is not permitted because Azure is retiring Standard HDD OS disks on September 8, 2028.
vnet_address_space | 10.2.0.0/16 | The address space for the application virtual network.
vnet_name | app | The name of the application virtual network.

### Module Resources

This section lists the resources included in this configuration.

Address | Name | Notes
--- | --- | ---
module.vnet_app[0].azapi_resource_action.install_patches | | Installs Critical and Security updates on *jumpwin1* (rebooting if required) within a 2-hour window, failing the apply if the patch run reports `Failed`, after the guest agent readiness wait and before any run command or extension runs on it.
module.vnet_app[0].azapi_resource_action.restart_after_domain_join | | Restarts *jumpwin1* synchronously after it joins the AD domain, so the reboot the join requires can't interrupt later configuration steps.
module.vnet_app[0].azurerm_application_insights.this | appisanddevxxx | Workspace-based Application Insights linked to the shared Log Analytics workspace.
module.vnet_app[0].azurerm_container_registry.this | crsanddevxxxxxxxx | Shared container registry.
module.vnet_app[0].azurerm_maintenance_assignment_virtual_machine.this | | Assigns *jumpwin1* to the sandbox maintenance configuration for scheduled patching. Created as the last step of the VM's deployment so scheduled installs and reboots can't interrupt configuration.
module.vnet_app[0].azurerm_monitor_data_collection_rule_association.jumpwin1_dce | | Data collection endpoint association for jumpwin1.
module.vnet_app[0].azurerm_monitor_data_collection_rule_association.jumpwin1_dcr | | Data collection rule association for jumpwin1.
module.vnet_app[0].azurerm_monitor_diagnostic_setting.container_registry | | Diagnostic settings for container registry.
module.vnet_app[0].azurerm_monitor_diagnostic_setting.storage_blob | Diagnostic Logs | Diagnostic settings streaming blob service StorageWrite/StorageDelete logs and Transaction metrics to the shared Log Analytics workspace. StorageRead is omitted by default to control ingestion cost on high-volume accounts.
module.vnet_app[0].azurerm_monitor_diagnostic_setting.storage_file | Diagnostic Logs | Diagnostic settings streaming file service StorageWrite/StorageDelete logs and Transaction metrics to the shared Log Analytics workspace. StorageRead is omitted by default to control ingestion cost on high-volume accounts.
module.vnet_app[0].azurerm_monitor_private_link_scoped_service.app_insights | | Adds app insights to the AMPLS scoped services.
module.vnet_app[0].azurerm_network_interface.this | nic&#8209;sand&#8209;dev&#8209;jumpwin1 | Network interface for the VM. Configured with accelerated networking enabled.
module.vnet_app[0].azurerm_network_security_group.groups[*] | | NSGs for each subnet.
module.vnet_app[0].azurerm_network_security_rule.rules[*] | | NSG rules for each NSG. See *locals.tf* for rule definitions.
module.vnet_app[0].azurerm_private_endpoint.container_registry | pep&#8209;sand&#8209;dev&#8209;cr | Private endpoint for the container registry. Provisioned in the centralized private endpoint subnet in *vnet-shared*.
module.vnet_app[0].azurerm_private_endpoint.storage_blob | pep&#8209;sand&#8209;dev&#8209;storage&#8209;blob | Private endpoint for the blob storage endpoint. Provisioned in the centralized private endpoint subnet in *vnet-shared*.
module.vnet_app[0].azurerm_private_endpoint.storage_file | pep&#8209;sand&#8209;dev&#8209;storage&#8209;file | Private endpoint for the file storage endpoint. Provisioned in the centralized private endpoint subnet in *vnet-shared*.
module.vnet_app[0].azurerm_role_assignment.assignments_storage[*] | | Role assignments for the storage account as defined in *locals.tf*.
module.vnet_app[0].azurerm_role_assignment.assignments_vm_win[*] | | Role assignments for the VM as defined in *locals.tf*.
module.vnet_app[0].azurerm_storage_account.this | stsanddevxxxxxxxx | Storage account for the blob and file storage.
module.vnet_app[0].azurerm_storage_blob.remote_scripts["orchestrator"] | Invoke&#8209;AzureFilesConfiguration.ps1 | Orchestration script run by custom script extension on the VM to launch Set&#8209;AzureFilesConfiguration.ps1 as a task.
module.vnet_app[0].azurerm_storage_blob.remote_scripts["worker"] | Set&#8209;AzureFilesConfiguration.ps1 | Worker script run by Invoke&#8209;AzureFilesConfiguration.ps1 on the VM to configure Azure Files Kerberos authentication with *mysandbox.local* AD domain.
module.vnet_app[0].azurerm_storage_container.this | scripts | Storage container for scripts.
module.vnet_app[0].azurerm_storage_share.this | myfileshare | Azure Files share for the sandbox environment.
module.vnet_app[0].azurerm_subnet.subnets["snet-app-01"] | | Dedicated subnet for VMs, application servers and web front ends.
module.vnet_app[0].azurerm_subnet.subnets["snet-appservice-01"] | | Dedicated subnet for Azure App Service.
module.vnet_app[0].azurerm_subnet.subnets["snet-db-01"] | | Dedicated subnet for database server VMs.
module.vnet_app[0].azurerm_subnet.subnets["snet-misc-03"] | | Reserved for future use by optional configurations.
module.vnet_app[0].azurerm_subnet_network_security_group_association.associations[*] | | Associates the NSGs with the subnets.
module.vnet_app[0].azurerm_subnet_route_table_association.associations[*] | | Associates the route table with the subnets.
module.vnet_app[0].azurerm_virtual_machine_extension.this | | Custom script extension for the VM. Downloads scripts from the storage container and runs the orchestration script.
module.vnet_app[0].azurerm_virtual_machine_run_command.enable_microsoft_update | vmx&#8209;sand&#8209;dev&#8209;jumpwin1&#8209;EnableMicrosoftUpdate | Registers Microsoft Update on *jumpwin1* so Windows Update and Azure Update Manager also patch other Microsoft products. Runs after the guest agent readiness wait and before `install_patches`.
module.vnet_app[0].azurerm_virtual_machine_run_command.wait_for_guest_agent | vmx&#8209;sand&#8209;dev&#8209;jumpwin1&#8209;WaitForGuestAgent | Waits until the guest agent on *jumpwin1* has finished any self-update and is processing goal states, logging the agent version, before `install_patches` runs.
module.vnet_app[0].azurerm_virtual_network.this | vnet&#8209;sand&#8209;dev&#8209;app | Virtual network for application workloads in the sandbox environment.
module.vnet_app[0].azurerm_virtual_network_peering.app_to_shared | | Virtual network peering from the application virtual network to the shared services virtual network (vnet-shared).
module.vnet_app[0].azurerm_virtual_network_peering.shared_to_app | | Virtual network peering from the *vnet-shared* virtual network to the application virtual network.
module.vnet_app[0].azurerm_windows_virtual_machine.this | jumpwin1 | Domain joined Windows jumpbox VM. Required to establish Azure Files AD integration. Configured with NVMe disk controller, encryption at host, secure boot and vTPM (Trusted Launch).
module.vnet_app[0].time_sleep.wait_for_domain_join_restart | | Waits 2 minutes after the post-domain-join restart so the guest agent and WMI are ready before configuration runs on *jumpwin1*.

### Output Variables

This section includes a list of output variables returned by the module.

Name | Comments
--- | --- | ---
app_insights_connection_string | | Application Insights connection string. Use this in application code instead of the legacy instrumentation key.
fqdns | | A map of fqdns for resources provisioned in the module.
patch_install_result | | The result of the *jumpwin1* patch installation (status, rebootStatus, installed/failed/pending patch counts, maintenanceWindowExceeded).
resource_ids | | A map of resource IDs for key resources in the module.
resource_names | | A map of resource names for key resources in the module.
storage_container_name | scripts | The name of the storage container used to store scripts.
storage_endpoints | | A map of storage endpoints for blob and file storage.
subnets | | A list of subnets provisioned in the application virtual network.
