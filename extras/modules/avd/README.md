# Azure Virtual Desktop Module (avd)

## Contents

* [Architecture](#architecture)
* [Overview](#overview)
* [Smoke Testing](#smoke-testing)
* [Documentation](#documentation)

## Architecture

![avd-diagram](./images/avd-diagram.drawio.svg)

## Overview

This module deploys Azure Virtual Desktop (AVD) with both personal desktop and RemoteApp configurations. It creates a single shared workspace with two host pools and application groups. The personal desktop host pool provides full Windows desktop access (max 2 sessions), while the RemoteApp host pool streams individual applications like Microsoft Edge (max 10 sessions).

Each session host is a Windows 11 Enterprise multi-session VM from the Azure Virtual Desktop quickstart platform image (`MicrosoftWindowsDesktop` / `office-365`, Microsoft 365 Apps included). It's joined to Microsoft Entra ID with the `AADLoginForWindows` extension and then registered with its host pool by the `RegisterSessionHost` run command, which installs the Azure Virtual Desktop Agent and Agent Boot Loader as described in [Add session hosts to a host pool](https://learn.microsoft.com/azure/virtual-desktop/add-session-hosts-host-pool#register-session-hosts-to-a-host-pool). The session hosts follow the sandbox VM baseline: Trusted Launch with Secure Boot and vTPM, the NVMe disk controller, encryption at host and Accelerated Networking.

Differences from the base module VMs:

* **Patching:** Azure Update Manager and automatic VM guest patching [don't support Windows client multi-session](https://learn.microsoft.com/azure/virtual-desktop/windows-update-management-methodologies-session-hosts#monthly-security-and-quality-updates), so the session hosts keep the image's default Windows Update behavior (patch mode `AutomaticByOS`). They aren't assigned to the sandbox maintenance configuration and aren't patched at deployment time. See [Patching](../../../README.md#patching).
* **Custom images:** the session hosts always use the platform image published by the Azure Virtual Desktop team; `vm_image_gallery_id` doesn't apply to them.

The estimated provisioning time for this module is 15 minutes.

## Smoke Testing

* From the client environment, launch the [Windows App](https://apps.microsoft.com/detail/9N1F85V9T8BN?hl=en-us&gl=US&ocid=pdpshare)
* Sign in as the Azure CLI signed in user
* Connect to the sample desktop, then disconnect
* Connect to the sample Microsoft Edge RemoteApp, then disconnect

## Documentation

Additional information about this module.

* [Dependencies](#dependencies)
* [Module Structure](#module-structure)
* [Input Variables](#input-variables)
* [Module Resources](#module-resources)
* [Output Variables](#output-variables)

### Dependencies

This module depends upon resources provisioned in the following modules:

* Root
* vnet-shared
* vnet-app (subnets)

Additional requirements:

* Azure AD user/group object IDs for role assignments
* The *adds1* domain controller / DNS server in *vnet-shared* must be running. Session hosts are deployed in *vnet-app*, which uses *adds1* as its only DNS server. Private DNS zones, including `privatelink.file.core.windows.net`, are linked to *vnet-shared* only, so *adds1* performs all Azure Files name resolution on behalf of the session hosts. If it is unavailable, FSLogix profile load fails. Use `./scripts/manage-vms.sh start` to start all sandbox VMs before testing.

### Module Structure

```plaintext
├── images/
|   └── avd-diagram.drawio.svg  # Architecture diagram for module
├── scripts/
|   ├── Register-SessionHost.ps1 # Installs the AVD agents and registers a session host with its host pool
|   └── Test-Avd.ps1            # Unit test script
├── compute.tf                  # Virtual machines and extensions for both host pools
├── locals.tf                   # Local values (RDP properties, session host role assignments)
├── main.tf                     # AVD control plane resources (workspaces, host pools, app groups)
├── network.tf                  # Network interfaces for session hosts
├── outputs.tf                  # Module outputs
├── terraform.tf                # Terraform configuration block
└── variables.tf                # Input variables
```

### Input Variables

Variable | Default | Description
--- | --- | ---
admin_password | | Administrator password for session host VMs (sensitive).
admin_username | | Administrator username for session host VMs.
key_vault_id | | The resource id for the shared key vault.
location | | Azure region where resources will be created.
resource_group_id | | Resource ID of the existing resource group.
resource_group_name | | Name of the existing resource group.
security_principal_object_ids | | Azure AD object IDs for role assignments.
subnet_id | | Resource ID of existing subnet for session hosts.
tags | | Map of resource tags.
unique_seed | | Seed value for Azure naming module.
vm_avd_size | `Standard_D4s_v6` | Azure VM size for session host VMs. Defined by the root module's `vm_avd_size` variable. Must be a v6 D-series size (`Standard_D<vCPU>[a][l][d]s_v6`). A size without a local temp disk is sufficient because the session hosts do not use local temp storage.
vm_image_sku | win11-26h2-avd-m365 | Marketplace image SKU for session host VMs.
vm_name_personal | sessionhost1 | Name of the personal desktop session host virtual machine.
vm_name_remoteapp | sessionhost2 | Name of the RemoteApp session host virtual machine.

### Module Resources

Address | Name | Notes
--- | --- | ---
azurerm_network_interface.personal | nic-sand-dev-sessionhost1 | Nic for sessionhost1 VM
azurerm_network_interface.remoteapp | nic-sand-dev-sessionhost2 | Nic for sessionhost2 VM
azurerm_role_assignment.personal | | Grants access to personal app group
azurerm_role_assignment.remoteapp | | Grants access to remoteapp app group
azurerm_role_assignment.session_host_roles | | Grants Key Vault secrets user rights to sessionhost1 VM
azurerm_role_assignment.vm_users | | Grants sign in privileges to session host VMs
azurerm_virtual_desktop_application.edge | | Publishes Microsoft Edge for use with RemoteApp
azurerm_virtual_desktop_application_group.personal | vdag-sand-dev-u28d-personal | Application group for personal desktops
azurerm_virtual_desktop_application_group.remoteapp | vdag-sand-dev-u28d-remoteapp | Application group for remote apps
azurerm_virtual_desktop_host_pool.personal | vdpool-sand-dev-u28d-personal | Host pool for personal desktops
azurerm_virtual_desktop_host_pool.remoteapp | vdpool-sand-dev-u28d-remoteapp | Host pool for remote apps
azurerm_virtual_desktop_host_pool_registration_info.personal | | Registration token, renewed every 2 hours by `time_rotating.registration_token`
azurerm_virtual_desktop_host_pool_registration_info.remoteapp | | Registration token, renewed every 2 hours by `time_rotating.registration_token`
azurerm_virtual_desktop_workspace.this | vdws-sand-dev-u28d | Azure virtual desktop workspace
azurerm_virtual_desktop_workspace_application_group_association.personal | | Associates the personal desktop app group with the workspace
azurerm_virtual_desktop_workspace_application_group_association.remoteapp | | Associates the RemoteApp app group with the workspace
azurerm_virtual_machine_extension.aad_login_personal | | Joins personal desktop host pool VMs to Entra ID
azurerm_virtual_machine_extension.aad_login_remoteapp | | Joins RemoteApp host pool VMs to Entra ID
azurerm_virtual_machine_extension.guest_attestation_personal | | Enables trusted launch functionality for personal desktop host pool VMs
azurerm_virtual_machine_extension.guest_attestation_remoteapp | | Enables trusted launch functionality for RemoteApp host pool VMs
azurerm_virtual_machine_run_command.register_session_host_personal | | Installs the AVD agents and registers sessionhost1 with the personal host pool
azurerm_virtual_machine_run_command.register_session_host_remoteapp | | Installs the AVD agents and registers sessionhost2 with the RemoteApp host pool
azurerm_windows_virtual_machine.personal | | Personal desktop host pool VM
azurerm_windows_virtual_machine.remoteapp | | RemoteApp host pool VM
time_rotating.registration_token | | Renews the host pool registration tokens every 2 hours, so a session host created on a later apply gets a valid token

### Output Variables

Name | Description
--- | ---
resource_ids | Map of AVD resource IDs including the shared workspace, personal and RemoteApp host pools, application groups, and both session host VMs.
resource_names | Map of AVD resource names including the shared workspace, personal and RemoteApp host pools, application groups, and both session host VMs.
