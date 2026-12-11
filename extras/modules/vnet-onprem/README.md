# On-premises Virtual Network Module (vnet-onprem)

## Contents

* [Architecture](#architecture)
* [Overview](#overview)
* [Smoke testing](#smoke-testing)
* [Documentation](#documentation)

## Architecture

![vnet-onprem-diagram](./images/vnet-onprem-diagram.drawio.svg)

## Overview

This configuration simulates connectivity between the sandbox environment and an on-premises network including:

* A separate virtual network used to simulate an on-premises network, including:
  * A NAT gateway for outbound internet connectivity.
  * A VPN gateway connection to the sandbox environment.
  * A Windows Server virtual machine (adds2) for use as a domain controller and DNS server for a separate *myonprem.local* domain.
  * A Windows Server virtual machine (jumpwin2) for use as a jumpbox, with VS Code always installed and database tools installed only when the related database module is enabled (controlled by the `install_ssms` and `install_mysql_workbench` inputs, which the root module sets automatically):
    * SQL Server Management Studio (SSMS) when the *mssql* or *vm-mssql-win* module is enabled.
    * MySQL Workbench when the *mysql* module is enabled.
* Updates to the existing sandbox environment including:
  * A site-to-site VPN gateway connection to the simulated on-premises network.
  * A DNS private resolver for the following use cases:
    * Resolve DNS queries from *mysandbox.local* to *myonprem.local* and vice versa.
    * Resolve DNS queries from *myonprem.local* to private DNS zones in the sandbox environment.

The estimated provisioning time for this module is 75 minutes.

*adds2* and *jumpwin2* use the same VM baseline as *adds1* and *jumpwin1*: Trusted Launch (Secure Boot and vTPM), the NVMe disk controller, encryption at host, Accelerated Networking and a `StandardSSD_LRS` OS disk. Changing an existing deployment to this baseline replaces both VMs, which rebuilds the *myonprem.local* forest.

Before any run command or VM extension touches *adds2* or *jumpwin2*, Terraform first waits for the Windows guest agent to be ready (*Wait-GuestAgentReady.ps1*), registers Microsoft Update (*Enable-MicrosoftUpdate.ps1*), then installs pending Critical and Security Windows updates using the platform [installPatches](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machines/install-patches) action and reboots the VM if required (wait for agent → patch → reboot → configure). Patching runs for up to 2 hours. If a patch run reports a status of `Failed`, the apply fails instead of configuring a partially patched VM. The patch results are surfaced in the `patch_install_result` output. Because a failed result stays in Terraform state, later plans fail too until you re-run patching with `terraform apply -replace='module.vnet_onprem[0].azapi_resource_action.vm_adds_install_patches'` (or `vm_jumpbox_win_install_patches`).

After patching, *adds2* is promoted to a domain controller for *myonprem.local* and its DNS conditional forwarders are configured. *jumpwin2* then joins the domain. The domain join extension doesn't restart the VM itself, because its asynchronous restart could kill configuration steps that had already started. Instead, Terraform restarts *jumpwin2* with the platform [restart](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machines/restart) action, waits 2 more minutes for the guest agent to settle, and then installs software (patch → join domain → restart → configure).

After deployment, both VMs are assigned to the sandbox's Azure Update Manager maintenance configuration as the last step of their deployment, and are patched on its schedule. See [Patching](../../../README.md#patching).

When the root module's `vm_image_gallery_id` is set, *adds2* uses the latest version of the `adds` custom image and *jumpwin2* uses the latest version of the `jumpwin` custom image. The `adds` image is patched only, so AD DS installation and promotion still run at deployment time. The `jumpwin` image already has the Windows features, VS Code, SSMS and MySQL Workbench, so the features and software steps are skipped and `install_ssms` and `install_mysql_workbench` have no effect. See [Custom images](../../../README.md#custom-images).

## Smoke testing

This smoke testing is divided into two sections:

* [Test connectivity from cloud to on-premises](#test-connectivity-from-cloud-to-on-premises)
* [Test connectivity from on-premises to cloud](#test-connectivity-from-on-premises-to-cloud)

### Test connectivity from cloud to on-premises

#### Test RDP (port 3389) connectivity to *jumpwin2* private endpoint (IaaS)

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

* Test cloud to on-premises private DNS zones from *jumpwin1*.
  * From a Windows PowerShell command prompt, run the following command:

    ```powershell
    Resolve-DnsName jumpwin2.myonprem.local
    ```

  * Verify the *IPAddress* returned is within the IP address prefix for the subnet *snet-misc-04*, e.g. `192.168.2.4`.

* Test cloud to on-premises RDP connectivity (port 3389) from *jumpwin1*
  * Navigate to *Start* > *Windows Accessories* > *Remote Desktop Connection*
  * For *Computer*, enter the following value:
  
    ```plaintext
    jumpwin2.myonprem.local
    ```

  * For *User name*, enter the following value:
  
    ```plaintext
    onprembootstrapadmin@myonprem.local
    ```

  * Click *Connect*
  * For *Password*, enter the value of the *adminpassword* secret in key vault
  * Click *Yes*

### Test connectivity from on-premises to cloud

This smoke testing uses the RDP connection to *jumpwin2* established previously from *jumpwin1* and is divided into the following sections:

* [Test SSH (port 22) connectivity to *jumplinux1* private endpoint (IaaS)](#test-ssh-port-22-connectivity-to-jumplinux1-private-endpoint-iaas)
* [Test SMB (port 445) connectivity to Azure Files private endpoint (PaaS)](#test-smb-port-445-connectivity-to-azure-files-private-endpoint-paas)
* [Test TDS (port 1433) connectivity to *mssqlwin1* private endpoint (IaaS)](#test-tds-port-1433-connectivity-to-mssqlwin1-private-endpoint-iaas)
* [Test TDS (port 1433) connectivity to Azure SQL Database private endpoint (PaaS)](#test-tds-port-1433-connectivity-to-azure-sql-database-private-endpoint-paas)
* [Test port 3306 connectivity to Azure MySQL Flexible Server private endpoint (PaaS)](#test-port-3306-connectivity-to-azure-mysql-flexible-server-private-endpoint-paas)

#### Test SSH (port 22) connectivity to *jumplinux1* private endpoint (IaaS)

* From a Windows PowerShell command prompt, run the following command:

  ```powershell
  Resolve-DnsName jumplinux1.mysandbox.local
  ```

* Verify one of the *A* records returned is within the IP address prefix for the subnet *snet-app-01ss*, e.g. `10.2.0.5`.
* From a Windows PowerShell command prompt, run the following command:

  ```powershell
  ssh bootstrapadmin@mysandbox.local@jumplinux1.mysandbox.local
  ```

* Enter `yes` when prompted `Are you sure you want to continue connecting?`
* Enter the value of the *adminpassword* secret when prompted for a password.
* Verify you are connected to *jumplinux1* by running the following command:

  ```bash
  hostname
  ```

* End the SSH session by entering the following command:

  ```bash
  exit
  ```

#### Test SMB (port 445) connectivity to Azure Files private endpoint (PaaS)

* From a Windows PowerShell command prompt run the following command:

  ```powershell
  Resolve-DnsName <your-storage-account-name>.file.core.windows.net
  ```

* Verify the *IP4Address* returned is in the centralized private endpoint subnet *snet-privatelink-01* in *vnet-shared*, e.g. `10.1.5.5`.

* From a Windows PowerShell command prompt, run the following command:

  ```powershell
  # Replace FQDN with the value copied previously.
  net use z: \\<your-storage-account-name>.file.core.windows.net\myfileshare /USER:bootstrapadmin@mysandbox.local
  ```

* For *Password*, enter the value of the *adminpassword* secret in key vault.
* Create some test files and folders on the newly mapped Z: drive.
* Unmap the z: drive using the following command:

  ```powershell
  net use z: /delete
  ```

#### Test TDS (port 1433) connectivity to *mssqlwin1* private endpoint (IaaS)

* Perform the following steps from *jumpwin1*
  * Launch SQL Server Management Studio
  * Connect to the default instance of SQL Server on *mssqlwin1*
  * Right click in *mssqlwin1* in the object explorer and select *Properties*
  * Select the *Security* tab
  * Select the *SQL Server and Windows Authentication mode* option, then click "OK"
  * Disconnect from *mssqlwin1*
  * Restart the default SQL Server instance on *mssqlwin1*
  * Navigate to *Security* > *Logins* and add a new login
  * Right click on *Logins* and select *New Login...*
    * Set the Login name to:

      ```plaintext
      bootstrapadmin
      ```
  
    * Select *SQL Server authentication*
    * Set the password to the value of the *adminpassword* secret in the sandbox environment key vault.
    * Disable the *User must change password at next login* option.
    * Add the login to the *sysadmin* server role.
    * Click *OK* to create the new login.

* From *jumpwin2*, test connectivity to the default SQL Server instance on *mssqlwin1*.
  * From a Windows PowerShell command prompt, run the following command:

    ```powershell
    # Replace FQDN with the value copied previously.
    Resolve-DnsName mssqlwin1.mysandbox.local
    ```

  * Verify the *IP4Address* returned is within the IP address prefix for the *snet-db-01* subnet, e.g. `10.2.1.4`.
    * Verify the SQL Server Management studio is installed.
  * Navigate to *Start* > *Microsoft SQL Server Tools 22* > *Microsoft SQL Server Management Studio 22*
  * Connect to the default instance of SQL Server installed on *mssqlwin1* using the following values:
    * Server name:

      ```plaintext
      mssqlwin1.mysandbox.local
      ```

    * Authentication: *SQL Server Authentication*
    * Login:

      ```plaintext
      bootstrapadmin
      ```

    * Password: Use the value of the *adminpassword* secret in the sandbox environment key vault.
    * Encryption: *Mandatory*
    * Trust Server Certificate: *Enabled*
  * Click *Connect* and examine the SQL instance in object explorer.
  * Disconnect from the SQL instance.

* From *jumpwin1*, revert the SQL Server instance to use Windows Authentication only.

#### Test TDS (port 1433) connectivity to Azure SQL Database private endpoint (PaaS)

In order to complete this smoke test, SQL Server Management Studio must be installed on *jumpwin2*.

* From a Windows PowerShell command prompt run the following command:

  ```powershell
  Resolve-DnsName <your-mssql-server-name-here>.database.windows.net
  ```

* Verify the *IP4Address* returned is in the centralized private endpoint subnet *snet-privatelink-01* in *vnet-shared*.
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

#### Test port 3306 connectivity to Azure MySQL Flexible Server private endpoint (PaaS)

In order to complete this smoke test, MySQL Workbench must be installed on *jumpwin2*.

* Using Windows PowerShell, run the following command:

  ```powershell
  Resolve-DnsName <your-mysql-server-name-here>.mysql.database.azure.com
  ```

* Verify the *IP4Address* returned is in the centralized private endpoint subnet *snet-privatelink-01* in *vnet-shared*, e.g. `10.1.5.7`.
* Navigate to *Start* > *MySQL Workbench*
* Navigate to *Database* > *Connect to Database* and connect using the following values:
  * Connection method: *Standard (TCP/IP)*
  * Hostname:
  
    ```plaintext
    <your-mysql-server-name-here>.mysql.database.azure.com
    ```

  * Port: *3306*
  * Username:
  
    ```plaintext
    bootstrapadmin
    ```

  * Default Schema:
  
    ```plaintext
    testdb
    ```

* Click *OK* and when prompted for *password* use the value of the *adminpassword* secret in sandbox environment key vault.
* Browse the *testdb* database schema.
* Exit MySQL Workbench.

## Documentation

This section provides additional information on various aspects of this module.

* [Dependencies](#dependencies)
* [Module Structure](#module-structure)
* [Input Variables](#input-variables)
* [Module Resources](#module-resources)
* [Output Variables](#output-variables)

### Dependencies

This module depends upon resources provisioned in the following modules:

* Root
* vnet-shared
* vnet-app
* vm-mssql-win
* mssql
* mysql
* vwan

### Module Structure

This module is organized as follows:

```plaintext
├── images/
|   └── vnet-onprem-diagram.drawio.svg  # Architecture diagram
├── scripts/
|   ├── Configure-Adds.ps1              # Configures Active Directory Domain Services on adds2
|   ├── Configure-AddsDns.ps1           # Configures DNS conditional forwarders on adds2
|   ├── Enable-MicrosoftUpdate.ps1      # Registers Microsoft Update so other Microsoft products are patched
|   ├── Install-Software.ps1            # Installs software on jumpwin2
|   ├── Install-WindowsFeatures.ps1     # Installs Windows features on jumpwin2
|   ├── Test-VnetOnpremAdds.ps1         # Unit tests for AD DS, DNS and Microsoft Update on adds2
|   ├── Test-VnetOnpremJumpbox.ps1      # Unit tests for domain join, software and Microsoft Update on jumpwin2
|   ├── Test-VnetOnpremLocal.ps1        # Unit tests for VNet, VPN, DNS resolver, VM patching and VM baseline via Az PowerShell
|   └── Wait-GuestAgentReady.ps1        # Waits for the guest agent to finish any self-update before patching
├── compute.tf                          # Compute resource configurations   
├── locals.tf                           # Local variables
├── main.tf                             # Resource configurations  
├── network.tf                          # Network resource configurations  
├── outputs.tf                          # Output variables
├── terraform.tf                        # Terraform configuration block
└── variables.tf                        # Input variables
```

### Input Variables

This section lists the default values for the input variables used in this module. Defaults can be overridden by specifying a different value in the root module.

Variable | Default | Description
--- | --- | ---
adds_domain_name | myonprem.local | The AD DS domain name for the simulated on-premises environment.
adds_domain_name_cloud | mysandbox.local | The AD DS domain name for the cloud sandbox environment.
admin_password | | Strong password for admin accounts. Defined in vnet-shared module.
admin_username | bootstrapadmin | The username used for provisioning administrator accounts. *onprem* is prepended to differentiate the accounts in this module.
automation_account_name | aa-sand-dev | The name of the Azure Automation Account used for state configuration (DSC).
dns_server_cloud | `10.1.1.4` | The IP address of the sandbox DNS server.
install_mysql_workbench | false | Install MySQL Workbench on jumpwin2. Set by the root module to `true` when the *mysql* module is enabled.
install_ssms | false | Install SQL Server Management Studio (SSMS) on jumpwin2. Set by the root module to `true` when the *mssql* or *vm-mssql-win* module is enabled.
key_vault_id | | The ID of the key vault defined in the root module.
key_vault_name | | The name of the key vault defined in the root module.
location | | The Azure region defined in the root module.
maintenance_configuration_id | | The ID of the sandbox's Azure Update Manager maintenance configuration from the vnet-shared module. Both VMs are assigned to it for scheduled patching.
resource_group_name | | The name of the resource group defined in the root module.
subnet_adds_address_prefix | `192.168.1.0/24` | The address prefix for the AD Domain Services subnet in the simulated on-premises network.
subnet_GatewaySubnet_address_prefix | `192.168.0.0/24` | The address prefix for the GatewaySubnet subnet in the simulated on-premises network.
subnet_misc_address_prefix | `192.168.2.0/24` | The address prefix for the miscellaneous subnet in the simulated on-premises network.
subnets_cloud | | The subnets in the shared services virtual network in the cloud sandbox environment.
tags | | The tags defined in the root module.
virtual_networks_cloud | | The names and resource ids of the virtual networks in the cloud sandbox environment.
vm_adds_image_offer | WindowsServer | The offer type of the virtual machine image used to create the VM.
vm_adds_image_publisher | MicrosoftWindowsServer | The publisher for the virtual machine image used to create the VM.
vm_adds_image_sku | 2025-datacenter-core-g2 | The sku of the virtual machine image used to create the VM.
vm_adds_image_version | Latest | The version of the virtual machine image used to create the VM.
vm_adds_name | adds2 | The name of the VM.
vm_adds_size | `Standard_D2ls_v6` | The size of the virtual machine. Defined by the root module's `vm_jumpbox_size` variable. Must be a v6 D-series size (`Standard_D<vCPU>[a][l][d]s_v6`), which supports Trusted Launch, the NVMe disk controller and Accelerated Networking.
vm_adds_storage_account_type | `StandardSSD_LRS` | The storage type to be used for the VM's OS disk. Standard HDD (`Standard_LRS`) is not permitted because Azure is retiring Standard HDD OS disks on September 8, 2028.
vm_image_gallery_id | `null` | Resource ID of the Azure Compute Gallery with custom images, or `null` for platform images. Defined by the root module's `vm_image_gallery_id` variable and checked there. When set, the `*_image_*` variables are ignored.
vm_jumpbox_win_image_offer | WindowsServer | The offer type of the virtual machine image used to create the VM.
vm_jumpbox_win_image_publisher | MicrosoftWindowsServer | The publisher for the virtual machine image used to create the VM.
vm_jumpbox_win_image_sku | 2025-datacenter-g2 | The sku of the virtual machine image used to create the VM.
vm_jumpbox_win_image_version | Latest | The version of the virtual machine image used to create the VM.
vm_jumpbox_win_name | jumpwin2 | The name of the VM.
vm_jumpbox_win_size | `Standard_D2ls_v6` | The size of the virtual machine. Defined by the root module's `vm_jumpbox_size` variable. Must be a v6 D-series size (`Standard_D<vCPU>[a][l][d]s_v6`), which supports Trusted Launch, the NVMe disk controller and Accelerated Networking.
vm_jumpbox_win_storage_account_type | `StandardSSD_LRS` | The storage type to be used for the VM's OS disk. Standard HDD (`Standard_LRS`) is not permitted because Azure is retiring Standard HDD OS disks on September 8, 2028.
vnet_address_space | `192.168.0.0/16` | The address space in CIDR notation for the new virtual network used to simulate an on-premises network.
vnet_asn | 65123 | The ASN for the on premises network.
vnet_name | onprem | The name of the virtual network used to simulate the on-premises network.
vwan_hub_id | | The id of the virtual wan hub for the cloud sandbox environment.
vwan_id | | The id of the virtual wan for the cloud sandbox environment.

### Module Resources

This section lists the resources included in this configuration.

Address | Name | Notes
--- | --- | ---
module.vnet_onprem[0].azapi_resource_action.restart_after_domain_join | | Restarts *jumpwin2* after the domain join, so the join's own asynchronous restart can't kill later configuration steps.
module.vnet_onprem[0].azapi_resource_action.vm_adds_install_patches | | Installs Critical and Security updates on *adds2* (rebooting if required) within a 2-hour window, failing the apply if the patch run reports `Failed`, after the guest agent readiness wait and before any other run command runs on it.
module.vnet_onprem[0].azapi_resource_action.vm_jumpbox_win_install_patches | | Installs Critical and Security updates on *jumpwin2* (rebooting if required) within a 2-hour window, failing the apply if the patch run reports `Failed`, after the guest agent readiness wait and before any other run command or extension runs on it.
module.vnet_onprem[0].azurerm_local_network_gateway.this | lgw-sand-dev | Local network gateway for the simulated on-premises network.
module.vnet_onprem[0].azurerm_maintenance_assignment_virtual_machine.vm_adds | | Assigns *adds2* to the sandbox maintenance configuration for scheduled patching. Created as the last step of the VM's deployment.
module.vnet_onprem[0].azurerm_maintenance_assignment_virtual_machine.vm_jumpbox_win | | Assigns *jumpwin2* to the sandbox maintenance configuration for scheduled patching. Created as the last step of the VM's deployment.
module.vnet_onprem[0].azurerm_nat_gateway.this | ngsanddev | NAT gateway for the simulated on-premises network.
module.vnet_onprem[0].azurerm_nat_gateway_public_ip_association.this | | Public IP address association for the NAT gateway in the simulated on-premises network.
module.vnet_onprem[0].azurerm_network_interface.vm_adds | nic-sand-dev-adds2 | Network interface for the adds2 VM.
module.vnet_onprem[0].azurerm_network_interface.vm_jumpbox_win | nic-sand-dev-jumpwin2 | Network interface for the jumpwin2 VM.
module.vnet_onprem[0].azurerm_private_dns_resolver.this | dnspr-sand-dev | Private DNS resolver for the cloud sandbox environment.
module.vnet_onprem[0].azurerm_private_dns_resolver_dns_forwarding_ruleset.this | dnsfrs-sand-dev | DNS forwarding ruleset for the private DNS resolver.
module.vnet_onprem[0].azurerm_private_dns_resolver_forwarding_rule.rule_cloud | | Forwarding rule for DNS queries from the simulated on-premises network to the cloud sandbox environment.
module.vnet_onprem[0].azurerm_private_dns_resolver_forwarding_rule.rule_onprem | | Forwarding rule for DNS queries from the cloud sandbox environment to the simulated on-premises network.
module.vnet_onprem[0].azurerm_private_dns_resolver_inbound_endpoint.this | in-sand-dev | Inbound endpoint for the private DNS resolver.
module.vnet_onprem[0].azurerm_private_dns_resolver_outbound_endpoint.this | out-sand-dev | Outbound endpoint for the private DNS resolver.
module.vnet_onprem[0].azurerm_private_dns_resolver_virtual_network_link.vnet_app | | Virtual network link for the app virtual network in the cloud sandbox environment.
module.vnet_onprem[0].azurerm_private_dns_resolver_virtual_network_link.vnet_shared | | Virtual network link for the shared services virtual network in the cloud sandbox environment.
module.vnet_onprem[0].azurerm_public_ip.nat | pip-sand-dev-nat | Public IP address for the NAT gateway in the simulated on-premises network.
module.vnet_onprem[0].azurerm_public_ip.vpn | pip-sand-dev-vpn | Public IP address for the VPN gateway in the simulated on-premises network.
module.vnet_onprem[0].azurerm_subnet.subnets["GatewaySubnet"] | | Gateway subnet for the VPN gateway in the simulated on-premises network.
module.vnet_onprem[0].azurerm_subnet.subnets["snet-adds-02"] | | Subnet for the adds2 VM in the simulated on-premises network.
module.vnet_onprem[0].azurerm_subnet.subnets["snet-misc-04"] | | Miscellaneous subnet for the jumpbox VM in the simulated on-premises network.
module.vnet_onprem[0].azurerm_subnet_nat_gateway_association.associations["snet-adds-02"] | | NAT gateway association for the adds2 subnet.
module.vnet_onprem[0].azurerm_subnet_nat_gateway_association.associations["snet-misc-04"] | | NAT gateway association for the miscellaneous subnet.
module.vnet_onprem[0].azurerm_virtual_network.this | vnet-sand-dev-onprem | Virtual network for the simulated simulated on-premises network.
module.vnet_onprem[0].azurerm_virtual_network_gateway.this | vgw-sand-dev | VPN gateway for the simulated on-premises network.
module.vnet_onprem[0].azurerm_virtual_network_gateway_connection.this | con-sand-dev | VPN gateway connection to the cloud sandbox environment.
module.vnet_onprem[0].azurerm_vpn_gateway.this | vpng-sand-dev | Site-to-site VPN gateway for the cloud sandbox environment.
module.vnet_onprem[0].azurerm_vpn_gateway_connection.this | cloud-to-onprem | Site-to-site VPN gateway connection to the simulated on-premises network.
module.vnet_onprem[0].azurerm_vpn_site.this | vst-sand-dev | VPN site for the simulated on-premises network.
module.vnet_onprem[0].azurerm_windows_virtual_machine.vm_adds | adds2 | Windows domain controller / DNS server VM in the simulated on-premises network. Configured with NVMe disk controller, encryption at host, secure boot and vTPM (Trusted Launch).
module.vnet_onprem[0].azurerm_windows_virtual_machine.vm_jumpbox_win | jumpwin2 | Windows jumpbox VM in the simulated on-premises network. Configured with NVMe disk controller, encryption at host, secure boot and vTPM (Trusted Launch).

### Output Variables

This section includes a list of output variables returned by the module.

Name | Comments
--- | ---
patch_install_result | A map with the result of the *adds2* and *jumpwin2* patch installations (status, rebootStatus, installed/failed/pending patch counts, maintenanceWindowExceeded).
resource_ids | A map of resource IDs for key resources in the module.
resource_names | A map of resource names for key resources in the module.
