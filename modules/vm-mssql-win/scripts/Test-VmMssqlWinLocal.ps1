param(
    [Parameter(Mandatory = $true)]
    [string]$ResourceGroupName,

    [Parameter(Mandatory = $true)]
    [string]$VmName,

    [Parameter(Mandatory = $true)]
    [string]$MaintenanceConfigurationName,

    [ValidateSet('true', 'false')]
    [string]$VerboseResults = 'false'
)

#region functions
function Write-Log {
    param([string]$msg)
    Write-Output "$(Get-Date -Format FileDateTimeUniversal) : $msg"
}

function Write-TestResult {
    param(
        [string]$module,
        [string]$status,
        [string]$msg,
        [string]$SanitizedMessage = 'Check result'
    )
    if ($status -ne 'SUMMARY' -and $VerboseResults -ne 'true') {
        $msg = $SanitizedMessage
    }
    Write-Log ("[MODULE:$module] [$status] $msg")
}
#endregion

#region main
# Client-side (orchestrator) unit tests for control-plane resources in the vm-mssql-win module.
# These run in the orchestrator's authenticated Az session (RunLocal = $true in Invoke-UnitTests.ps1)
# rather than VM-side on mssqlwin1. VM-side checks stay in Test-VmMssqlWin.ps1.
#
# Scheduled patching: every base VM (Windows and Linux, platform image or custom image) uses patch_mode
# AutomaticByPlatform with Customer Managed Schedules (bypass platform safety checks) and is assigned to the
# sandbox's Azure Update Manager maintenance configuration (owned by vnet-shared). With the bypass flag on, an
# unassigned VM is never patched by Azure, so the assignment is checked too.
#
# SQL IaaS Agent: mssqlwin1 is registered with the SQL IaaS Agent extension at deploy time (platform image and custom
# image), which creates a SQL virtual machine resource with the same name as the VM. It's registered in Full mode with
# least privilege mode, which the service applies only in Full mode. Microsoft Entra authentication is enabled on it with
# the graph reader identity, a user-assigned identity attached to the VM.
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$moduleName = 'vm-mssql-win'

Write-Log "Starting local (control-plane) unit tests for module '$moduleName'..."
Write-Log ("Parameters: ResourceGroupName='$ResourceGroupName' VmName='$VmName' MaintenanceConfigurationName='$MaintenanceConfigurationName'")

$passed = 0
$failed = 0

# Test 1: The VM uses AutomaticByPlatform patching with Customer Managed Schedules and periodic assessment.
$vm = $null
try {
    $vm = Get-AzResource -ResourceGroupName $ResourceGroupName -ResourceType 'Microsoft.Compute/virtualMachines' -Name $VmName -ErrorAction Stop
    $response = Invoke-AzRestMethod -Method GET -Path "$($vm.ResourceId)?api-version=2024-07-01" -ErrorAction Stop
    if ($response.StatusCode -ne 200) {
        throw "GET virtual machine returned HTTP $($response.StatusCode)"
    }

    $osProfile = ($response.Content | ConvertFrom-Json).properties.osProfile
    $patchSettings = if ($osProfile.windowsConfiguration) { $osProfile.windowsConfiguration.patchSettings } else { $osProfile.linuxConfiguration.patchSettings }

    $patchIssues = @()
    if ($patchSettings.patchMode -ne 'AutomaticByPlatform') {
        $patchIssues += "patchMode is '$($patchSettings.patchMode)', expected 'AutomaticByPlatform'"
    }
    if ($patchSettings.automaticByPlatformSettings.bypassPlatformSafetyChecksOnUserSchedule -ne $true) {
        $patchIssues += "bypassPlatformSafetyChecksOnUserSchedule is '$($patchSettings.automaticByPlatformSettings.bypassPlatformSafetyChecksOnUserSchedule)', expected 'True'"
    }
    if ($patchSettings.assessmentMode -ne 'AutomaticByPlatform') {
        $patchIssues += "assessmentMode is '$($patchSettings.assessmentMode)', expected 'AutomaticByPlatform'"
    }

    if ($patchIssues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' "VM '$VmName' patch settings: AutomaticByPlatform with Customer Managed Schedules and AutomaticByPlatform assessment" -SanitizedMessage 'VM patch settings: AutomaticByPlatform with Customer Managed Schedules and AutomaticByPlatform assessment'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("VM '$VmName' patch settings: " + ($patchIssues -join '; ')) -SanitizedMessage 'VM patch settings: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify patch settings for VM '$VmName'" -SanitizedMessage 'Failed to verify VM patch settings'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 2: The VM is assigned to the sandbox maintenance configuration.
try {
    if (-not $vm) {
        throw "VM '$VmName' wasn't found"
    }

    $response = Invoke-AzRestMethod -Method GET -Path "$($vm.ResourceId)/providers/Microsoft.Maintenance/configurationAssignments?api-version=2023-04-01" -ErrorAction Stop
    if ($response.StatusCode -ne 200) {
        throw "GET configuration assignments returned HTTP $($response.StatusCode)"
    }

    $assignedConfigurationNames = @(($response.Content | ConvertFrom-Json).value | ForEach-Object { ($_.properties.maintenanceConfigurationId -split '/')[-1] })

    if ($assignedConfigurationNames -contains $MaintenanceConfigurationName) {
        Write-TestResult $moduleName 'PASS' "VM '$VmName' is assigned to maintenance configuration '$MaintenanceConfigurationName'" -SanitizedMessage 'VM is assigned to the sandbox maintenance configuration'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("VM '$VmName' isn't assigned to maintenance configuration '$MaintenanceConfigurationName' (assigned: '" + ($assignedConfigurationNames -join "', '") + "')") -SanitizedMessage 'VM is not assigned to the sandbox maintenance configuration'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify maintenance assignment for VM '$VmName'" -SanitizedMessage 'Failed to verify the VM maintenance assignment'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 3: The VM matches the sandbox VM baseline (mssqlwin1 is the reference): Trusted Launch with Secure Boot
# and vTPM, the NVMe disk controller, encryption at host, and Accelerated Networking on its network interface.
try {
    if (-not $vm) {
        throw "VM '$VmName' wasn't found"
    }

    $response = Invoke-AzRestMethod -Method GET -Path "$($vm.ResourceId)?api-version=2024-07-01" -ErrorAction Stop
    if ($response.StatusCode -ne 200) {
        throw "GET virtual machine returned HTTP $($response.StatusCode)"
    }

    $vmProperties = ($response.Content | ConvertFrom-Json).properties
    $securityProfile = $vmProperties.securityProfile

    $baselineIssues = @()
    if ($securityProfile.securityType -ne 'TrustedLaunch') {
        $baselineIssues += "securityType is '$($securityProfile.securityType)', expected 'TrustedLaunch'"
    }
    if ($securityProfile.uefiSettings.secureBootEnabled -ne $true) {
        $baselineIssues += "secureBootEnabled is '$($securityProfile.uefiSettings.secureBootEnabled)', expected 'True'"
    }
    if ($securityProfile.uefiSettings.vTpmEnabled -ne $true) {
        $baselineIssues += "vTpmEnabled is '$($securityProfile.uefiSettings.vTpmEnabled)', expected 'True'"
    }
    if ($securityProfile.encryptionAtHost -ne $true) {
        $baselineIssues += "encryptionAtHost is '$($securityProfile.encryptionAtHost)', expected 'True'"
    }
    if ($vmProperties.storageProfile.diskControllerType -ne 'NVMe') {
        $baselineIssues += "diskControllerType is '$($vmProperties.storageProfile.diskControllerType)', expected 'NVMe'"
    }

    $nicIds = @($vmProperties.networkProfile.networkInterfaces | ForEach-Object { $_.id })
    if ($nicIds.Count -eq 0) {
        $baselineIssues += 'no network interfaces found'
    }
    foreach ($nicId in $nicIds) {
        $nicResponse = Invoke-AzRestMethod -Method GET -Path "$($nicId)?api-version=2024-05-01" -ErrorAction Stop
        if ($nicResponse.StatusCode -ne 200) {
            throw "GET network interface returned HTTP $($nicResponse.StatusCode)"
        }

        $nic = $nicResponse.Content | ConvertFrom-Json
        if ($nic.properties.enableAcceleratedNetworking -ne $true) {
            $baselineIssues += "network interface '$($nic.name)' enableAcceleratedNetworking is '$($nic.properties.enableAcceleratedNetworking)', expected 'True'"
        }
    }

    if ($baselineIssues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' "VM '$VmName' baseline: Trusted Launch (Secure Boot, vTPM), NVMe disk controller, encryption at host and Accelerated Networking" -SanitizedMessage 'VM baseline: Trusted Launch (Secure Boot, vTPM), NVMe disk controller, encryption at host and Accelerated Networking'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("VM '$VmName' baseline: " + ($baselineIssues -join '; ')) -SanitizedMessage 'VM baseline: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify baseline settings for VM '$VmName'" -SanitizedMessage 'Failed to verify VM baseline settings'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 4: The VM is registered with the SQL IaaS Agent extension: a SQL virtual machine resource with the VM's name
# exists, is linked to the VM, provisioned successfully and is in Full mode with least privilege mode.
$sqlVmProperties = $null
try {
    if (-not $vm) {
        throw "VM '$VmName' wasn't found"
    }

    $sqlVmId = $vm.ResourceId -replace '/providers/Microsoft\.Compute/virtualMachines/', '/providers/Microsoft.SqlVirtualMachine/sqlVirtualMachines/'
    # serverConfigurationsManagementSettings (checked in Test 5) is only returned with $expand=*.
    $response = Invoke-AzRestMethod -Method GET -Path "$($sqlVmId)?api-version=2023-10-01&`$expand=*" -ErrorAction Stop
    if ($response.StatusCode -ne 200) {
        throw "GET SQL virtual machine returned HTTP $($response.StatusCode)"
    }

    $sqlVmProperties = ($response.Content | ConvertFrom-Json).properties

    $registrationIssues = @()
    if ($sqlVmProperties.provisioningState -ne 'Succeeded') {
        $registrationIssues += "provisioningState is '$($sqlVmProperties.provisioningState)', expected 'Succeeded'"
    }
    if ($sqlVmProperties.virtualMachineResourceId -ne $vm.ResourceId) {
        $registrationIssues += "virtualMachineResourceId is '$($sqlVmProperties.virtualMachineResourceId)', expected '$($vm.ResourceId)'"
    }
    if ($sqlVmProperties.sqlManagement -ne 'Full') {
        $registrationIssues += "sqlManagement is '$($sqlVmProperties.sqlManagement)', expected 'Full'"
    }
    if ($sqlVmProperties.leastPrivilegeMode -ne 'Enabled') {
        $registrationIssues += "leastPrivilegeMode is '$($sqlVmProperties.leastPrivilegeMode)', expected 'Enabled'"
    }

    if ($registrationIssues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' "VM '$VmName' is registered with the SQL IaaS Agent extension (license type '$($sqlVmProperties.sqlServerLicenseType)', Full mode, least privilege mode)" -SanitizedMessage 'VM is registered with the SQL IaaS Agent extension (Full mode, least privilege mode)'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("VM '$VmName' SQL IaaS Agent registration: " + ($registrationIssues -join '; ')) -SanitizedMessage 'SQL IaaS Agent registration: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify SQL IaaS Agent registration for VM '$VmName'" -SanitizedMessage 'Failed to verify the SQL IaaS Agent registration'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 5: Microsoft Entra authentication is enabled on the SQL virtual machine with a user-assigned identity (the graph
# reader identity) that's attached to the VM, alongside the system-assigned identity used for Key Vault and storage.
try {
    if (-not $vm) {
        throw "VM '$VmName' wasn't found"
    }
    if (-not $sqlVmProperties) {
        throw "SQL virtual machine '$VmName' wasn't found"
    }

    $response = Invoke-AzRestMethod -Method GET -Path "$($vm.ResourceId)?api-version=2024-07-01" -ErrorAction Stop
    if ($response.StatusCode -ne 200) {
        throw "GET virtual machine returned HTTP $($response.StatusCode)"
    }

    $vmIdentity = ($response.Content | ConvertFrom-Json).identity
    $userAssignedClientIds = @()
    if ($vmIdentity.userAssignedIdentities) {
        $userAssignedClientIds = @($vmIdentity.userAssignedIdentities.PSObject.Properties | ForEach-Object { $_.Value.clientId })
    }
    $entraClientId = $sqlVmProperties.serverConfigurationsManagementSettings.azureAdAuthenticationSettings.clientId

    $entraIssues = @()
    if ($vmIdentity.type -ne 'SystemAssigned, UserAssigned') {
        $entraIssues += "VM identity type is '$($vmIdentity.type)', expected 'SystemAssigned, UserAssigned'"
    }
    if ([string]::IsNullOrEmpty($entraClientId)) {
        $entraIssues += 'azureAdAuthenticationSettings.clientId is empty, expected the client ID of the graph reader identity'
    }
    elseif ($userAssignedClientIds -notcontains $entraClientId) {
        $entraIssues += "azureAdAuthenticationSettings.clientId '$entraClientId' doesn't match a user-assigned identity attached to the VM"
    }

    if ($entraIssues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' "SQL virtual machine '$VmName' has Microsoft Entra authentication enabled with attached user-assigned identity '$entraClientId'" -SanitizedMessage 'SQL virtual machine has Microsoft Entra authentication enabled with an attached user-assigned identity'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("SQL virtual machine '$VmName' Microsoft Entra authentication: " + ($entraIssues -join '; ')) -SanitizedMessage 'Microsoft Entra authentication: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify Microsoft Entra authentication for SQL virtual machine '$VmName'" -SanitizedMessage 'Failed to verify Microsoft Entra authentication'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Summary
$total = $passed + $failed
Write-TestResult $moduleName 'SUMMARY' ("Passed: $passed Failed: $failed Total: $total")

if ($failed -gt 0) { exit 1 } else { exit 0 }
#endregion
