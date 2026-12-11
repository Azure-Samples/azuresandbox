param(
    # Mirror the root main.tf install_ssms / install_mysql_workbench wiring.
    [ValidateSet('true', 'false')]
    [string]$ExpectSsms = 'false',

    [ValidateSet('true', 'false')]
    [string]$ExpectMysqlWorkbench = 'false',

    [ValidateSet('true', 'false')]
    [string]$VerboseResults = 'false'
)

#region functions
function Write-Log {
    param([string]$msg)
    $entry = "$(Get-Date -Format FileDateTimeUniversal) : $msg"
    $entry | Out-File -FilePath $script:logPath -Append -Force
    Write-Output $entry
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
$moduleName = 'vnet-onprem'
$logDir = "C:\unit-tests\$moduleName"
$script:logPath = Join-Path $logDir 'Test-VnetOnpremJumpbox.ps1.log'

if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

if (Test-Path $script:logPath) {
    Remove-Item $script:logPath -Force
}

Write-Log "Starting unit tests for module '$moduleName' (jumpbox) on '$env:COMPUTERNAME'..."
Write-Log ("Parameters: ExpectSsms='$ExpectSsms' ExpectMysqlWorkbench='$ExpectMysqlWorkbench'")

$passed = 0
$failed = 0

# Test 1: Domain joined
try {
    $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop

    if ($cs.PartOfDomain) {
        Write-TestResult $moduleName 'PASS' "Domain: '$env:COMPUTERNAME' is domain-joined" -SanitizedMessage 'Domain: ''<value>'' is domain-joined'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Domain: '$env:COMPUTERNAME' is not domain-joined" -SanitizedMessage 'Domain: ''<value>'' is not domain-joined'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Domain: Failed to query computer system" -SanitizedMessage 'Domain: Failed to query computer system'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 2: Domain name correct
try {
    $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    $domainName = $cs.Domain

    if ($domainName -match '\.local$') {
        Write-TestResult $moduleName 'PASS' "Domain: Domain name is '$domainName'" -SanitizedMessage 'Domain: Domain name is ''<value>'''
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Domain: Domain name '$domainName' does not match expected pattern (*.local)" -SanitizedMessage 'Domain: Domain name ''<value>'' does not match expected pattern (*.local)'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Domain: Failed to query domain name" -SanitizedMessage 'Domain: Failed to query domain name'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 3: RSAT-ADDS feature installed
try {
    $feature = Get-WindowsFeature -Name 'RSAT-ADDS' -ErrorAction Stop

    if ($feature.InstallState -eq 'Installed') {
        Write-TestResult $moduleName 'PASS' "Windows Features: RSAT-ADDS is installed" -SanitizedMessage 'Windows Features: RSAT-ADDS is installed'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Windows Features: RSAT-ADDS install state is '$($feature.InstallState)' (expected 'Installed')" -SanitizedMessage 'Windows Features: RSAT-ADDS install state is ''<value>'' (expected ''Installed'')'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Windows Features: Failed to query RSAT-ADDS" -SanitizedMessage 'Windows Features: Failed to query RSAT-ADDS'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 4: RSAT-DNS-Server feature installed
try {
    $feature = Get-WindowsFeature -Name 'RSAT-DNS-Server' -ErrorAction Stop

    if ($feature.InstallState -eq 'Installed') {
        Write-TestResult $moduleName 'PASS' "Windows Features: RSAT-DNS-Server is installed" -SanitizedMessage 'Windows Features: RSAT-DNS-Server is installed'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Windows Features: RSAT-DNS-Server install state is '$($feature.InstallState)' (expected 'Installed')" -SanitizedMessage 'Windows Features: RSAT-DNS-Server install state is ''<value>'' (expected ''Installed'')'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Windows Features: Failed to query RSAT-DNS-Server" -SanitizedMessage 'Windows Features: Failed to query RSAT-DNS-Server'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 5: Software - SQL Server Management Studio installed (only when mssql or vm_mssql_win is enabled)
# Absence is not asserted when not expected: tools are intentionally not uninstalled when a module is disabled.
if ([System.Convert]::ToBoolean($ExpectSsms)) {
    $ssmsPath = Get-ChildItem 'C:\Program Files\Microsoft SQL Server Management Studio*\Release\Common7\IDE\Ssms.exe' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($ssmsPath) {
        $ssmsVersion = $ssmsPath.VersionInfo.ProductVersion
        Write-TestResult $moduleName 'PASS' ("Software: SSMS installed at '" + $ssmsPath.FullName + "' (version: $ssmsVersion)") -SanitizedMessage 'Software: SSMS installed at ''<value>'' (version: <value>)'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Software: SQL Server Management Studio not found" -SanitizedMessage 'Software: SQL Server Management Studio not found'
        $failed++
    }
}
else {
    Write-TestResult $moduleName 'SKIP' "Software: SSMS check skipped (mssql and vm_mssql_win modules not enabled)" -SanitizedMessage 'Software: SSMS check skipped (mssql and vm_mssql_win modules not enabled)'
}

# Test 6: Software - MySQL Workbench installed (only when mysql is enabled)
if ([System.Convert]::ToBoolean($ExpectMysqlWorkbench)) {
    $mysqlWbPath = Get-ChildItem 'C:\Program Files\MySQL\MySQL Workbench*\MySQL*Workbench.exe' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($mysqlWbPath) {
        $mysqlWbVersion = $mysqlWbPath.VersionInfo.ProductVersion
        Write-TestResult $moduleName 'PASS' ("Software: MySQL Workbench installed at '" + $mysqlWbPath.FullName + "' (version: $mysqlWbVersion)") -SanitizedMessage 'Software: MySQL Workbench installed at ''<value>'' (version: <value>)'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Software: MySQL Workbench not found" -SanitizedMessage 'Software: MySQL Workbench not found'
        $failed++
    }
}
else {
    Write-TestResult $moduleName 'SKIP' "Software: MySQL Workbench check skipped (mysql module not enabled)" -SanitizedMessage 'Software: MySQL Workbench check skipped (mysql module not enabled)'
}

# Test 7: Software - Visual Studio Code installed
$vscodePath = 'C:\Program Files\Microsoft VS Code\Code.exe'
if (Test-Path $vscodePath) {
    $vscodeVersion = (Get-Item $vscodePath).VersionInfo.ProductVersion
    Write-TestResult $moduleName 'PASS' "Software: Visual Studio Code installed (version: $vscodeVersion)" -SanitizedMessage 'Software: Visual Studio Code installed (version: <value>)'
    $passed++
}
else {
    Write-TestResult $moduleName 'FAIL' "Software: Visual Studio Code not found at '$vscodePath'" -SanitizedMessage 'Software: Visual Studio Code not found at ''<value>'''
    $failed++
}

# Test 8: DNS - resolve on-prem DC (adds2.myonprem.local)
try {
    $onpremFqdn = 'adds2.myonprem.local'
    $dnsResult = Resolve-DnsName $onpremFqdn -ErrorAction Stop
    $ip = ($dnsResult | Where-Object { $_.QueryType -eq 'A' } | Select-Object -First 1).IPAddress

    if ($ip -match '^192\.168\.1\.') {
        Write-TestResult $moduleName 'PASS' "DNS: '$onpremFqdn' resolves to '$ip' (in snet-adds-02 subnet)" -SanitizedMessage 'DNS: ''<value>'' resolves to ''<value>'' (in snet-adds-02 subnet)'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "DNS: '$onpremFqdn' resolved to '$ip' (expected IP in 192.168.1.0/24)" -SanitizedMessage 'DNS: ''<value>'' resolved to ''<value>'' (expected IP in <address>/24)'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "DNS: '$onpremFqdn' does not resolve" -SanitizedMessage 'DNS: ''<value>'' does not resolve'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 9: Windows Update - Microsoft Update is registered, so Windows Update and Azure Update Manager also offer
# updates for other Microsoft products. Set by the EnableMicrosoftUpdate run command.
try {
    $serviceManager = New-Object -ComObject 'Microsoft.Update.ServiceManager'
    $microsoftUpdate = $serviceManager.Services | Where-Object { $_.ServiceID -eq '7971f918-a847-4430-9279-4a52d1efe18d' }

    if ($microsoftUpdate) {
        Write-TestResult $moduleName 'PASS' "Windows Update: Microsoft Update is registered (IsDefaultAUService: $($microsoftUpdate.IsDefaultAUService))" -SanitizedMessage 'Windows Update: Microsoft Update is registered'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "Windows Update: Microsoft Update is not registered" -SanitizedMessage 'Windows Update: Microsoft Update is not registered'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "Windows Update: Failed to query the Windows Update service manager" -SanitizedMessage 'Windows Update: Failed to query the Windows Update service manager'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Summary
$total = $passed + $failed
Write-Log ("[MODULE:$moduleName] [SUMMARY] Passed: $passed Failed: $failed Total: $total")

if ($failed -gt 0) { exit 1 } else { exit 0 }
#endregion
