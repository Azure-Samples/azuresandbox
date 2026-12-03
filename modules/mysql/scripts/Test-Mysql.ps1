param(
    [Parameter(Mandatory = $true)]
    [string]$ResourceGroupName,

    [Parameter(Mandatory = $true)]
    [string]$MysqlServerName,

    [Parameter(Mandatory = $true)]
    [string]$MysqlDatabaseName,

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
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$moduleName = 'mysql'

Write-Log "Starting unit tests for module '$moduleName'..."
Write-Log ("Parameters: ResourceGroupName='$ResourceGroupName' MysqlServerName='$MysqlServerName' MysqlDatabaseName='$MysqlDatabaseName'")

$passed = 0
$failed = 0

# Test 1: MySQL Flexible Server exists with expected configuration
# Note: Using Get-AzResource instead of Get-AzMySqlFlexibleServer due to bug
# https://github.com/Azure/azure-powershell/issues/29365
# Get-AzMySqlFlexibleServer reports incorrect results for NetworkPublicNetworkAccess property
try {
    # $server = Get-AzMySqlFlexibleServer -ResourceGroupName $ResourceGroupName -Name $MysqlServerName -ErrorAction Stop
    $server = Get-AzResource -ResourceGroupName $ResourceGroupName -ResourceType 'Microsoft.DBforMySQL/flexibleServers' -Name $MysqlServerName -ExpandProperties -ErrorAction Stop

    $issues = @()

    if ($server.Properties.network.publicNetworkAccess -ne 'Disabled') {
        $issues += "PublicNetworkAccess='$($server.Properties.network.publicNetworkAccess)' (expected 'Disabled')"
    }

    if ($issues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' ("MySQL Flexible Server '$MysqlServerName' exists with expected configuration (public access disabled)") -SanitizedMessage 'MySQL Flexible Server ''<value>'' exists with expected configuration (public access disabled)'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("MySQL Flexible Server '$MysqlServerName' configuration issues: " + ($issues -join '; ')) -SanitizedMessage 'MySQL Flexible Server ''<value>'' configuration issues: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "MySQL Flexible Server '$MysqlServerName' not found or not accessible" -SanitizedMessage 'MySQL Flexible Server ''<value>'' not found or not accessible'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 2: Database exists
try {
    $null = Get-AzMySqlFlexibleServerDatabase -ResourceGroupName $ResourceGroupName -ServerName $MysqlServerName -Name $MysqlDatabaseName -ErrorAction Stop
    Write-TestResult $moduleName 'PASS' ("Database '$MysqlDatabaseName' exists on server '$MysqlServerName'") -SanitizedMessage 'Database ''<value>'' exists on server ''<value>'''
    $passed++
}
catch {
    Write-TestResult $moduleName 'FAIL' "Database '$MysqlDatabaseName' not found on server '$MysqlServerName'" -SanitizedMessage 'Database ''<value>'' not found on server ''<value>'''
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 3: Private endpoint is connected and approved
try {
    $endpoints = Get-AzPrivateEndpoint -ResourceGroupName $ResourceGroupName -ErrorAction Stop |
        Where-Object {
            $_.PrivateLinkServiceConnections | Where-Object { $_.PrivateLinkServiceId -match "Microsoft.DBforMySQL/flexibleServers/$MysqlServerName" }
        }

    if ($endpoints) {
        $connection = $endpoints[0].PrivateLinkServiceConnections[0]
        $status = $connection.PrivateLinkServiceConnectionState.Status

        if ($status -eq 'Approved') {
            Write-TestResult $moduleName 'PASS' ("Private endpoint '$($endpoints[0].Name)' is connected with status 'Approved'") -SanitizedMessage 'Private endpoint ''<value>'' is connected with status ''Approved'''
            $passed++
        }
        else {
            Write-TestResult $moduleName 'FAIL' ("Private endpoint '$($endpoints[0].Name)' connection status is '$status' (expected 'Approved')") -SanitizedMessage 'Private endpoint ''<value>'' connection status is ''<value>'' (expected ''Approved'')'
            $failed++
        }
    }
    else {
        Write-TestResult $moduleName 'FAIL' "No private endpoint found for MySQL Flexible Server '$MysqlServerName'" -SanitizedMessage 'No private endpoint found for MySQL Flexible Server ''<value>'''
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to query private endpoints for MySQL Flexible Server '$MysqlServerName'" -SanitizedMessage 'Failed to query private endpoints for MySQL Flexible Server ''<value>'''
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 4: Private DNS A record exists
try {
    $zoneName = 'privatelink.mysql.database.azure.com'
    $recordSets = Get-AzPrivateDnsRecordSet -ResourceGroupName $ResourceGroupName -ZoneName $zoneName -RecordType A -ErrorAction Stop |
        Where-Object { $_.Name -eq $MysqlServerName }

    if ($recordSets) {
        $ip = $recordSets[0].Records[0].Ipv4Address
        Write-TestResult $moduleName 'PASS' ("Private DNS A record '$MysqlServerName.$zoneName' exists (IP: $ip)") -SanitizedMessage 'Private DNS A record ''<value>.<value>'' exists (IP: <value>)'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Private DNS A record '$MysqlServerName' not found in zone '$zoneName'" -SanitizedMessage 'Private DNS A record ''<value>'' not found in zone ''<value>'''
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to query private DNS zone '$zoneName'" -SanitizedMessage 'Failed to query private DNS zone ''<value>'''
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 5: Entra authentication is configured (user-assigned identity, Entra admin, Entra-only mode)
try {
    $server = Get-AzResource -ResourceGroupName $ResourceGroupName -ResourceType 'Microsoft.DBforMySQL/flexibleServers' -Name $MysqlServerName -ErrorAction Stop

    $entraIssues = @()

    $serverResponse = Invoke-AzRestMethod -Method GET -Path "$($server.ResourceId)?api-version=2023-12-30" -ErrorAction Stop
    $identity = ($serverResponse.Content | ConvertFrom-Json).identity
    if ($identity.type -ne 'UserAssigned' -or -not $identity.userAssignedIdentities) {
        $entraIssues += "identity type is '$($identity.type)' (expected 'UserAssigned')"
    }

    $adminResponse = Invoke-AzRestMethod -Method GET -Path "$($server.ResourceId)/administrators?api-version=2023-12-30" -ErrorAction Stop
    $admin = @(($adminResponse.Content | ConvertFrom-Json).value | Where-Object { $_.properties.administratorType -eq 'ActiveDirectory' }) | Select-Object -First 1
    if (-not $admin) {
        $entraIssues += 'no Entra administrator configured'
    }

    $aadAuthOnly = (Get-AzMySqlFlexibleServerConfiguration -ResourceGroupName $ResourceGroupName -ServerName $MysqlServerName -Name 'aad_auth_only' -ErrorAction Stop).Value
    if ($aadAuthOnly -ne 'ON') {
        $entraIssues += "aad_auth_only='$aadAuthOnly' (expected 'ON')"
    }

    if ($entraIssues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' ("Entra-only authentication is configured with Entra administrator '$($admin.properties.login)'") -SanitizedMessage 'Entra-only authentication is configured with Entra administrator ''<value>'''
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("Entra authentication issues: " + ($entraIssues -join '; ')) -SanitizedMessage 'Entra authentication issues: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify Entra authentication for MySQL Flexible Server '$MysqlServerName'" -SanitizedMessage 'Failed to verify Entra authentication for MySQL Flexible Server ''<value>'''
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 6: Diagnostic setting streams MySQL logs and metrics to Log Analytics
try {
    $server = Get-AzResource -ResourceGroupName $ResourceGroupName -ResourceType 'Microsoft.DBforMySQL/flexibleServers' -Name $MysqlServerName -ErrorAction Stop

    # Get-AzDiagnosticSetting Log/Metric output properties are changing to List types in
    # Az.Monitor 7.0.0; query the diagnostic settings via the REST API to stay version-agnostic.
    $uri = "$($server.ResourceId)/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview"
    $response = Invoke-AzRestMethod -Method GET -Path $uri -ErrorAction Stop
    $settings = ($response.Content | ConvertFrom-Json).value

    $diagIssues = @()

    $laSetting = $settings | Where-Object { $_.properties.workspaceId } | Select-Object -First 1

    if (-not $laSetting) {
        $diagIssues += 'no diagnostic setting targeting a Log Analytics workspace found'
    }
    else {
        $enabledLogs = @($laSetting.properties.logs | Where-Object { $_.enabled } | ForEach-Object { $_.category })
        foreach ($category in @('MySqlSlowLogs', 'MySqlAuditLogs')) {
            if ($enabledLogs -notcontains $category) {
                $diagIssues += "log category '$category' is not enabled"
            }
        }

        $metricsEnabled = @($laSetting.properties.metrics | Where-Object { $_.enabled -and $_.category -eq 'AllMetrics' })
        if ($metricsEnabled.Count -eq 0) {
            $diagIssues += "metric category 'AllMetrics' is not enabled"
        }
    }

    if ($diagIssues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' ("Diagnostic setting '$($laSetting.name)' streams 'MySqlSlowLogs', 'MySqlAuditLogs', and 'AllMetrics' to Log Analytics") -SanitizedMessage 'Diagnostic setting ''<value>'' streams ''MySqlSlowLogs'', ''MySqlAuditLogs'', and ''AllMetrics'' to Log Analytics'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("Diagnostic setting issues: " + ($diagIssues -join '; ')) -SanitizedMessage 'Diagnostic setting issues: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify diagnostic setting for MySQL Flexible Server '$MysqlServerName'" -SanitizedMessage 'Failed to verify diagnostic setting for MySQL Flexible Server ''<value>'''
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 7: The server's user-assigned identity has the Microsoft Graph read permissions it needs to resolve Entra principals
try {
    $server = Get-AzResource -ResourceGroupName $ResourceGroupName -ResourceType 'Microsoft.DBforMySQL/flexibleServers' -Name $MysqlServerName -ErrorAction Stop
    $serverResponse = Invoke-AzRestMethod -Method GET -Path "$($server.ResourceId)?api-version=2023-12-30" -ErrorAction Stop
    $userAssignedIdentities = ($serverResponse.Content | ConvertFrom-Json).identity.userAssignedIdentities
    $principalIds = @($userAssignedIdentities.PSObject.Properties.Value.principalId | Where-Object { $_ })

    $graphResponse = Invoke-AzRestMethod -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals(appId='00000003-0000-0000-c000-000000000000')?`$select=id,appRoles" -ErrorAction Stop
    $graph = $graphResponse.Content | ConvertFrom-Json
    $requiredPermissions = @('Application.Read.All', 'GroupMember.Read.All', 'User.Read.All')

    $graphIssues = @()
    if ($principalIds.Count -eq 0) {
        $graphIssues += 'no user-assigned identity is attached'
    }
    else {
        $grantedRoleIds = @()
        foreach ($principalId in $principalIds) {
            $assignmentsResponse = Invoke-AzRestMethod -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$principalId/appRoleAssignments" -ErrorAction Stop
            $grantedRoleIds += @(($assignmentsResponse.Content | ConvertFrom-Json).value | Where-Object { $_.resourceId -eq $graph.id } | ForEach-Object { $_.appRoleId })
        }
        foreach ($permission in $requiredPermissions) {
            $roleId = ($graph.appRoles | Where-Object { $_.value -eq $permission -and $_.allowedMemberTypes -contains 'Application' }).id
            if ($grantedRoleIds -notcontains $roleId) {
                $graphIssues += "missing $permission"
            }
        }
    }

    if ($graphIssues.Count -eq 0) {
        Write-TestResult $moduleName 'PASS' ("Server identity has Microsoft Graph permissions: " + ($requiredPermissions -join ', ')) -SanitizedMessage 'Server identity has the required Microsoft Graph permissions'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' ("Server identity Microsoft Graph issues: " + ($graphIssues -join '; ')) -SanitizedMessage 'Server identity Microsoft Graph issues: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Failed to verify Microsoft Graph permissions for server '$MysqlServerName'" -SanitizedMessage 'Failed to verify Microsoft Graph permissions for server ''<value>'''
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Summary
$total = $passed + $failed
Write-TestResult $moduleName 'SUMMARY' ("Passed: $passed Failed: $failed Total: $total")

if ($failed -gt 0) { exit 1 } else { exit 0 }
#endregion
