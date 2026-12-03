param(
    [Parameter(Mandatory = $true)]
    [string]$MysqlServerFqdn,

    [Parameter(Mandatory = $true)]
    [string]$MysqlDatabaseName,

    [Parameter(Mandatory = $true)]
    [string]$MysqlUserName,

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
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$moduleName = 'integration'
$logDir = 'C:\unit-tests\integration'
$script:logPath = Join-Path $logDir 'Test-Integration-AzMySqlConnectivity.ps1.log'

if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

if (Test-Path $script:logPath) {
    Remove-Item $script:logPath -Force
}

Write-Log "Starting integration test: MySQL connectivity from '$env:COMPUTERNAME' to '$MysqlServerFqdn'..."

$passed = 0
$failed = 0

# Test 1: DNS resolves to private IP
try {
    $dnsResult = Resolve-DnsName -Name $MysqlServerFqdn -Type A -ErrorAction Stop
    $ipAddress = ($dnsResult | Where-Object { $_.QueryType -eq 'A' } | Select-Object -First 1).IPAddress
    if ($ipAddress -match '^10\.') {
        Write-TestResult $moduleName 'PASS' "MySQL: DNS resolved to private IP $ipAddress" -SanitizedMessage 'MySQL: DNS resolved to private IP <value>'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "MySQL: DNS resolved to non-private IP $ipAddress (expected 10.x.x.x)" -SanitizedMessage 'MySQL: DNS resolved to non-private IP <value> (expected 10.x.x.x)'
        $failed++
    }
}
catch {
    Write-TestResult $moduleName 'FAIL' "MySQL: DNS resolution failed for '$MysqlServerFqdn': $_" -SanitizedMessage 'MySQL: DNS resolution failed for ''<value>'': <value>'
    $failed++
}

# Test 2: TCP connectivity on port 3306
try {
    $tcp = New-Object System.Net.Sockets.TcpClient
    $tcp.Connect($MysqlServerFqdn, 3306)
    if ($tcp.Connected) {
        Write-TestResult $moduleName 'PASS' "MySQL: TCP connection to port 3306 succeeded" -SanitizedMessage 'MySQL: TCP connection to port 3306 succeeded'
        $passed++
    }
    else {
        Write-TestResult $moduleName 'FAIL' "MySQL: TCP connection to port 3306 failed" -SanitizedMessage 'MySQL: TCP connection to port 3306 failed'
        $failed++
    }
    $tcp.Close()
}
catch {
    Write-TestResult $moduleName 'FAIL' "MySQL: TCP connection to port 3306 failed: $_" -SanitizedMessage 'MySQL: TCP connection to port 3306 failed: <value>'
    $failed++
}

# Test 3: Entra ID token acquisition via managed identity
$token = $null
try {
    Connect-AzAccount -Identity -ErrorAction Stop | Out-Null
    $rawToken = (Get-AzAccessToken -ResourceUrl 'https://ossrdbms-aad.database.windows.net' -ErrorAction Stop).Token
    if ($rawToken -is [System.Security.SecureString]) {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($rawToken)
        $token = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    } else {
        $token = $rawToken
    }
    Write-TestResult $moduleName 'PASS' "MySQL: Acquired Entra ID token for managed identity" -SanitizedMessage 'MySQL: Acquired Entra ID token for managed identity'
    $passed++
}
catch {
    Write-TestResult $moduleName 'FAIL' "MySQL: Failed to acquire Entra ID token: $_" -SanitizedMessage 'MySQL: Failed to acquire Entra ID token: <value>'
    $failed++
}

# Test 4: MySQL query with Entra authentication via the CLI shipped with MySQL Workbench
# Workbench 8.0.x ships mysql.exe; Workbench 26.x ships MySQL Shell (mysqlsh.exe) instead.
# The token is sent as a cleartext password, so the cleartext plugin must be enabled.
if ($token) {
    $mysqlExe = $null
    $searchPaths = @(
        "${env:ProgramFiles}\MySQL\MySQL Workbench*",
        "${env:ProgramFiles}\MySQL\MySQL Server*\bin",
        "${env:ProgramFiles(x86)}\MySQL\MySQL Workbench*",
        "${env:ProgramFiles}\MySQL\MySQL Shell*\bin"
    )
    foreach ($exeName in @('mysql.exe', 'mysqlsh.exe')) {
        foreach ($pattern in $searchPaths) {
            $candidate = Get-ChildItem -Path $pattern -Filter $exeName -Recurse -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($candidate) {
                $mysqlExe = $candidate.FullName
                break
            }
        }
        if ($mysqlExe) { break }
    }

    if ($mysqlExe) {
        $mysqlExeName = Split-Path $mysqlExe -Leaf
        Write-Log "MySQL: Found $mysqlExeName at '$mysqlExe'"
        $optionFile = $null
        $scriptFile = $null
        try {
            $query = "SELECT DATABASE() AS DatabaseName;"
            if ($mysqlExeName -eq 'mysqlsh.exe') {
                # The token goes in an environment variable: --passwords-from-stdin corrupts tokens of this
                # length (error 9125). auth-method alone doesn't enable the cleartext plugin (error 2059).
                $scriptFile = Join-Path ([System.IO.Path]::GetTempPath()) "$([guid]::NewGuid()).py"
                Set-Content -Path $scriptFile -Encoding ASCII -Value @'
import os
session = mysql.get_classic_session({'host': os.environ['MYSQL_ENTRA_HOST'], 'port': 3306, 'user': os.environ['MYSQL_ENTRA_USER'], 'password': os.environ['MYSQL_ENTRA_TOKEN'], 'schema': os.environ['MYSQL_ENTRA_SCHEMA'], 'ssl-mode': 'REQUIRED', 'auth-method': 'clear_text_password'})
for row in session.run_sql(os.environ['MYSQL_ENTRA_QUERY']).fetch_all():
    print(row[0])
session.close()
'@
                $env:LIBMYSQL_ENABLE_CLEARTEXT_PLUGIN = '1'
                $env:MYSQL_ENTRA_HOST = $MysqlServerFqdn
                $env:MYSQL_ENTRA_USER = $MysqlUserName
                $env:MYSQL_ENTRA_TOKEN = $token
                $env:MYSQL_ENTRA_SCHEMA = $MysqlDatabaseName
                $env:MYSQL_ENTRA_QUERY = $query
                $output = & $mysqlExe --py --no-wizard --file $scriptFile 2>&1
            }
            else {
                $optionFile = [System.IO.Path]::GetTempFileName()
                Set-Content -Path $optionFile -Value "[client]`npassword=`"$token`"" -Encoding ASCII
                $output = & $mysqlExe --defaults-extra-file=$optionFile --host=$MysqlServerFqdn --port=3306 --user=$MysqlUserName --database=$MysqlDatabaseName --ssl-mode=REQUIRED --enable-cleartext-plugin --batch --skip-column-names --execute=$query 2>&1
            }
            $exitCode = $LASTEXITCODE
            $result = @($output | ForEach-Object { "$_".Trim() } | Where-Object { $_ -eq $MysqlDatabaseName }) | Select-Object -First 1

            if ($exitCode -eq 0 -and $result -eq $MysqlDatabaseName) {
                Write-TestResult $moduleName 'PASS' "MySQL: Connected to '$result' as Entra user '$MysqlUserName' via private endpoint using $mysqlExeName" -SanitizedMessage 'MySQL: Connected to ''<value>'' as Entra user ''<value>'' via private endpoint using <value>'
                $passed++
            }
            elseif ($exitCode -ne 0) {
                Write-TestResult $moduleName 'FAIL' "MySQL: $mysqlExeName exited with code $exitCode`: $($output -join ' ')" -SanitizedMessage 'MySQL: <value> exited with code <value>: <value>'
                $failed++
            }
            else {
                Write-TestResult $moduleName 'FAIL' "MySQL: Expected database name '$MysqlDatabaseName' not found in $mysqlExeName output: $($output -join ' ')" -SanitizedMessage 'MySQL: Expected database name ''<value>'' not found in <value> output: <value>'
                $failed++
            }
        }
        catch {
            Write-TestResult $moduleName 'FAIL' "MySQL: SQL query failed: $_" -SanitizedMessage 'MySQL: SQL query failed: <value>'
            $failed++
        }
        finally {
            'LIBMYSQL_ENABLE_CLEARTEXT_PLUGIN', 'MYSQL_ENTRA_HOST', 'MYSQL_ENTRA_USER', 'MYSQL_ENTRA_TOKEN', 'MYSQL_ENTRA_SCHEMA', 'MYSQL_ENTRA_QUERY' |
                ForEach-Object { Remove-Item -Path "Env:$_" -ErrorAction SilentlyContinue }
            if ($scriptFile) { Remove-Item -Path $scriptFile -Force -ErrorAction SilentlyContinue }
            if ($optionFile) { Remove-Item -Path $optionFile -Force -ErrorAction SilentlyContinue }
        }
    }
    else {
        Write-TestResult $moduleName 'FAIL' "MySQL: mysql.exe or mysqlsh.exe not found in standard MySQL installation paths" -SanitizedMessage 'MySQL: mysql.exe or mysqlsh.exe not found in standard MySQL installation paths'
        $failed++
    }
}
else {
    Write-TestResult $moduleName 'FAIL' "MySQL: Skipped SQL query - no token available" -SanitizedMessage 'MySQL: Skipped SQL query - no token available'
    $failed++
}

Disconnect-AzAccount -ErrorAction SilentlyContinue | Out-Null

# Summary
$total = $passed + $failed
Write-TestResult $moduleName 'SUMMARY' "Passed: $passed Failed: $failed Total: $total"
#endregion
