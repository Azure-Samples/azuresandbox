param(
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
$script:logPath = Join-Path $logDir 'Test-VnetOnpremAdds.ps1.log'

if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

if (Test-Path $script:logPath) {
    Remove-Item $script:logPath -Force
}

Write-Log "Starting unit tests for module '$moduleName' (adds) on '$env:COMPUTERNAME'..."

$passed = 0
$failed = 0
$domainName = $null

# Test 1: AD DS Domain exists
try {
    $adDomain = Get-ADDomain -ErrorAction Stop
    $domainName = $adDomain.DNSRoot
    Write-TestResult $moduleName 'PASS' "AD DS: Domain '$domainName' exists" -SanitizedMessage 'AD DS: Domain ''<value>'' exists'
    $passed++
}
catch {
    Write-TestResult $moduleName 'FAIL' "AD DS: Domain does not exist or is not reachable" -SanitizedMessage 'AD DS: Domain does not exist or is not reachable'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 2: This machine is a domain controller
try {
    $null = Get-ADDomainController -Identity $env:COMPUTERNAME -ErrorAction Stop
    Write-TestResult $moduleName 'PASS' "AD DS: '$env:COMPUTERNAME' is a domain controller" -SanitizedMessage 'AD DS: ''<value>'' is a domain controller'
    $passed++
}
catch {
    Write-TestResult $moduleName 'FAIL' "AD DS: '$env:COMPUTERNAME' is not a domain controller" -SanitizedMessage 'AD DS: ''<value>'' is not a domain controller'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 3: DNS server responding (resolve this machine's FQDN)
if ($domainName) {
    try {
        $fqdn = "$env:COMPUTERNAME.$domainName"
        $dnsResult = Resolve-DnsName $fqdn -ErrorAction Stop
        $ip = ($dnsResult | Where-Object { $_.QueryType -eq 'A' } | Select-Object -First 1).IPAddress

        if ($ip -match '^192\.168\.1\.') {
            Write-TestResult $moduleName 'PASS' "DNS: '$fqdn' resolves to '$ip' (in snet-adds-02 subnet)" -SanitizedMessage 'DNS: ''<value>'' resolves to ''<value>'' (in snet-adds-02 subnet)'
            $passed++
        }
        else {
            Write-TestResult $moduleName 'FAIL' "DNS: '$fqdn' resolved to '$ip' (expected IP in 192.168.1.0/24)" -SanitizedMessage 'DNS: ''<value>'' resolved to ''<value>'' (expected IP in <address>/24)'
            $failed++
        }
    }
    catch {
        Write-TestResult $moduleName 'FAIL' "DNS: '$fqdn' does not resolve" -SanitizedMessage 'DNS: ''<value>'' does not resolve'
        Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
        $failed++
    }
}
else {
    Write-TestResult $moduleName 'FAIL' "DNS: Skipped - domain name not available (Test 1 failed)" -SanitizedMessage 'DNS: Skipped - domain name not available (Test 1 failed)'
    $failed++
}

# Test 4: Azure DNS forwarder configured
try {
    $forwarders = Get-DnsServerForwarder -ErrorAction Stop
    $azureDns = '168.63.129.16'
    $forwarderIPs = @($forwarders.IPAddress | ForEach-Object { "$_" })

    if ($forwarderIPs -contains $azureDns) {
        Write-TestResult $moduleName 'PASS' "DNS: Azure DNS forwarder '$azureDns' is configured" -SanitizedMessage 'DNS: Azure DNS forwarder ''<value>'' is configured'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "DNS: Azure DNS forwarder '$azureDns' not found. Current forwarders: $($forwarderIPs -join ', ')" -SanitizedMessage 'DNS: Azure DNS forwarder ''<value>'' not found. Current forwarders: <value>'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "DNS: Unable to query DNS server forwarders" -SanitizedMessage 'DNS: Unable to query DNS server forwarders'
    Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
    $failed++
}

# Test 5: DNS A record exists for this machine in the zone
if ($domainName) {
    try {
        $record = Get-DnsServerResourceRecord -ZoneName $domainName -Name $env:COMPUTERNAME -RRType A -ErrorAction Stop
        $recordIp = "$($record.RecordData.IPv4Address)"
        Write-TestResult $moduleName 'PASS' "DNS: A record for '$env:COMPUTERNAME' in zone '$domainName' has IP '$recordIp'" -SanitizedMessage 'DNS: A record for ''<value>'' in zone ''<value>'' has IP ''<value>'''
        $passed++
    }
    catch {
        Write-TestResult $moduleName 'FAIL' "DNS: A record for '$env:COMPUTERNAME' in zone '$domainName' not found" -SanitizedMessage 'DNS: A record for ''<value>'' in zone ''<value>'' not found'
        Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
        $failed++
    }
}
else {
    Write-TestResult $moduleName 'FAIL' "DNS: Skipped - domain name not available (Test 1 failed)" -SanitizedMessage 'DNS: Skipped - domain name not available (Test 1 failed)'
    $failed++
}

# Test 6: Conditional forwarder for cloud domain
# Keep this list in sync with Configure-AddsDns.ps1, which derives it from the authoritative
# private DNS zone list in modules/vnet-shared/locals.tf.
$conditionalForwarders = @(
    @{ Name = 'mysandbox.local'; Description = 'Cloud sandbox domain' }
    @{ Name = 'azurecr.io'; Description = 'Azure Container Registry' }
    @{ Name = 'blob.core.windows.net'; Description = 'Azure Blob Storage' }
    @{ Name = 'file.core.windows.net'; Description = 'Azure Files' }
    @{ Name = 'database.windows.net'; Description = 'Azure SQL Database' }
    @{ Name = 'mysql.database.azure.com'; Description = 'Azure MySQL Flexible Server' }
)

foreach ($cf in $conditionalForwarders) {
    try {
        $zone = Get-DnsServerZone -Name $cf.Name -ErrorAction Stop

        if ($zone.ZoneType -eq 'Forwarder') {
            $masterServers = @($zone.MasterServers | ForEach-Object { "$_" })
            Write-TestResult $moduleName 'PASS' "DNS: Conditional forwarder for '$($cf.Name)' exists ($($cf.Description)), master servers: $($masterServers -join ', ')" -SanitizedMessage 'DNS: Conditional forwarder for ''<value>'' exists (<value>), master servers: <value>'
            $passed++
        }
        else {
            Write-TestResult $moduleName 'FAIL' "DNS: Zone '$($cf.Name)' exists but type is '$($zone.ZoneType)' (expected 'Forwarder')" -SanitizedMessage 'DNS: Zone ''<value>'' exists but type is ''<value>'' (expected ''Forwarder'')'
            $failed++
        }
    }
    catch {
        Write-TestResult $moduleName 'FAIL' "DNS: Conditional forwarder for '$($cf.Name)' ($($cf.Description)) not found" -SanitizedMessage 'DNS: Conditional forwarder for ''<value>'' (<value>) not found'
        Write-TestResult $moduleName 'FAIL' "Exception: $_" -SanitizedMessage 'Exception: <value>'
        $failed++
    }
}

# Test 7: Windows Update - Microsoft Update is registered, so Windows Update and Azure Update Manager also offer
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
