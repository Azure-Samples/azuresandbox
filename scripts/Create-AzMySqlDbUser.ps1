param(
    [Parameter(Mandatory = $true)][string]$MysqlServerFqdn,
    [Parameter(Mandatory = $true)][string]$MysqlDatabaseName,
    [Parameter(Mandatory = $true)][string]$VmName,
    [Parameter(Mandatory = $true)][string]$SqlAdminUamiClientId,
    [Parameter(Mandatory = $true)][string]$SqlAdminLoginName,
    [Parameter(Mandatory = $true)][string]$SqlAdminGroupObjectId,
    [int]$MaxWaitSeconds = 600
)

$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

Write-Output "Creating Entra user '$VmName' with SELECT on '$MysqlDatabaseName'..."

function Test-PrivateIPv4 {
    param([string]$Address)
    $ip = $null
    if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$ip)) { return $false }
    if ($ip.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }
    $b = $ip.GetAddressBytes()
    return ($b[0] -eq 10) -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168)
}

function Get-JwtPayload {
    param([string]$Jwt)
    $payload = $Jwt.Split('.')[1].Replace('-', '+').Replace('_', '/')
    switch ($payload.Length % 4) { 2 { $payload += '==' } 3 { $payload += '=' } }
    return [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
}

# Workbench 8.0.x ships mysql.exe; Workbench 26.x ships MySQL Shell (mysqlsh.exe) instead.
function Find-MysqlClient {
    $searchPaths = @(
        "${env:ProgramFiles}\MySQL\MySQL Workbench*",
        "${env:ProgramFiles}\MySQL\MySQL Server*\bin",
        "${env:ProgramFiles(x86)}\MySQL\MySQL Workbench*",
        "${env:ProgramFiles}\MySQL\MySQL Shell*\bin"
    )
    foreach ($exeName in @('mysql.exe', 'mysqlsh.exe')) {
        foreach ($pattern in $searchPaths) {
            $candidate = Get-ChildItem -Path $pattern -Filter $exeName -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($candidate) { return $candidate.FullName }
        }
    }
    return $null
}

# Entra access tokens are sent as the password, so the client must use the cleartext plugin.
# The token is passed in an environment variable (mysqlsh) or a temporary option file (mysql) to keep
# it off the command line. mysqlsh --passwords-from-stdin can't be used: it corrupts tokens of this
# length and the server rejects them with error 9125.
$mysqlshScript = @'
import os
session = mysql.get_classic_session({'host': os.environ['MYSQL_ENTRA_HOST'], 'port': 3306, 'user': os.environ['MYSQL_ENTRA_USER'], 'password': os.environ['MYSQL_ENTRA_TOKEN'], 'ssl-mode': 'REQUIRED', 'auth-method': 'clear_text_password'})
for statement in [s.strip() for s in os.environ['MYSQL_ENTRA_QUERY'].split(';') if s.strip()]:
    session.run_sql(statement)
session.close()
'@

function Invoke-MysqlQuery {
    param([string]$ClientPath, [string]$UserName, [string]$Token, [string]$Query)
    # Client warnings go to stderr, which would throw under 'Stop' when redirected; rely on the exit code instead.
    $ErrorActionPreference = 'Continue'
    if ((Split-Path $ClientPath -Leaf) -eq 'mysqlsh.exe') {
        $scriptFile = Join-Path ([System.IO.Path]::GetTempPath()) "$([guid]::NewGuid()).py"
        # auth-method alone doesn't enable the cleartext plugin in the client library (error 2059).
        $env:LIBMYSQL_ENABLE_CLEARTEXT_PLUGIN = '1'
        $env:MYSQL_ENTRA_HOST = $MysqlServerFqdn
        $env:MYSQL_ENTRA_USER = $UserName
        $env:MYSQL_ENTRA_TOKEN = $Token
        $env:MYSQL_ENTRA_QUERY = $Query
        try {
            Set-Content -Path $scriptFile -Value $mysqlshScript -Encoding ASCII
            $output = & $ClientPath --py --no-wizard --file $scriptFile 2>&1
        }
        finally {
            Remove-Item -Path $scriptFile -Force -ErrorAction SilentlyContinue
            'LIBMYSQL_ENABLE_CLEARTEXT_PLUGIN', 'MYSQL_ENTRA_HOST', 'MYSQL_ENTRA_USER', 'MYSQL_ENTRA_TOKEN', 'MYSQL_ENTRA_QUERY' |
                ForEach-Object { Remove-Item -Path "Env:$_" -ErrorAction SilentlyContinue }
        }
    }
    else {
        $optionFile = [System.IO.Path]::GetTempFileName()
        try {
            Set-Content -Path $optionFile -Value "[client]`npassword=`"$Token`"" -Encoding ASCII
            $output = & $ClientPath --defaults-extra-file=$optionFile --host=$MysqlServerFqdn --port=3306 --user=$UserName --ssl-mode=REQUIRED --enable-cleartext-plugin --batch --execute=$Query 2>&1
        }
        finally {
            Remove-Item -Path $optionFile -Force -ErrorAction SilentlyContinue
        }
    }
    if ($LASTEXITCODE -ne 0) {
        throw "$(Split-Path $ClientPath -Leaf) exited with code ${LASTEXITCODE}: $($output -join ' ')"
    }
}

$deadline = (Get-Date).AddSeconds($MaxWaitSeconds)
$delaySeconds = 10

$mysqlClient = Find-MysqlClient
if (-not $mysqlClient) {
    throw 'mysql.exe or mysqlsh.exe not found in standard MySQL installation paths. MySQL Workbench must be installed on this VM.'
}
Write-Output "Using MySQL client '$mysqlClient'."

# Discover this VM's system-assigned managed identity client ID via IMDS. With no identity
# selector, IMDS returns the system-assigned identity even when a user-assigned one is attached.
$imdsHeaders = @{ Metadata = 'true' }
$imdsManagementTokenUrl = 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://management.azure.com/'
$imdsResponse = Invoke-RestMethod -Uri $imdsManagementTokenUrl -Headers $imdsHeaders -ErrorAction Stop
$VmClientId = $imdsResponse.client_id
Write-Output "Discovered VM managed identity client_id: $VmClientId"

# The SQL admin user-assigned identity is a member of the MySQL Entra admin group, so it signs in
# with the group name as the user name. A token is requested on every connection attempt so a
# retry never reuses a token whose groups claim predates the group membership.
$imdsMysqlTokenUrl = "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fossrdbms-aad.database.windows.net&client_id=$SqlAdminUamiClientId"
Write-Output "Using SQL admin user-assigned identity client_id: $SqlAdminUamiClientId"

# The private endpoint's DNS record may not resolve from this VM immediately after it is
# created. Wait for a private address before connecting.
Write-Output "Waiting up to $MaxWaitSeconds seconds for '$MysqlServerFqdn' to resolve to a private endpoint address..."
$privateAddress = $null
while ($true) {
    Clear-DnsClientCache
    $resolution = 'unresolved'
    try {
        $records = Resolve-DnsName -Name $MysqlServerFqdn -DnsOnly -ErrorAction Stop
        $chain = @($records | Where-Object { $_.Type -eq 'CNAME' } | ForEach-Object { $_.NameHost })
        $addresses = @($records | Where-Object { $_.Type -eq 'A' } | ForEach-Object { $_.IPAddress })
        $resolution = "CNAME chain: [$($chain -join ' -> ')], A: [$($addresses -join ', ')]"
        $privateAddress = $addresses | Where-Object { Test-PrivateIPv4 $_ } | Select-Object -First 1
    }
    catch {
        $resolution = "lookup failed: $($_.Exception.Message)"
    }
    Write-Output "DNS resolution for '$MysqlServerFqdn': $resolution"
    if ($privateAddress) { break }
    if ((Get-Date) -ge $deadline) {
        throw "Timed out after $MaxWaitSeconds seconds waiting for '$MysqlServerFqdn' to resolve to a private endpoint address. Last result: $resolution"
    }
    Start-Sleep -Seconds $delaySeconds
    $delaySeconds = [Math]::Min($delaySeconds * 2, 60)
}
Write-Output "'$MysqlServerFqdn' resolves to private address $privateAddress."

# IDENTIFIED BY maps the user to the identity's client ID. The server still resolves it in Microsoft
# Graph through the graph reader identity (error 9127 without its permissions). The user is dropped first so
# a recreated VM identity gets a fresh mapping.
$query = "DROP USER IF EXISTS '$VmName'; CREATE AADUSER '$VmName' IDENTIFIED BY '$VmClientId'; GRANT SELECT ON ``$MysqlDatabaseName``.* TO '$VmName';"

$delaySeconds = 10
$attempt = 0
while ($true) {
    $attempt++
    try {
        $token = (Invoke-RestMethod -Uri $imdsMysqlTokenUrl -Headers $imdsHeaders -ErrorAction Stop).access_token
        $claims = Get-JwtPayload $token
        $issuedAt = [DateTimeOffset]::FromUnixTimeSeconds([long]$claims.iat).UtcDateTime.ToString('u')
        $hasGroup = @($claims.groups) -contains $SqlAdminGroupObjectId
        Write-Output "Attempt ${attempt}: SQL admin token issued at $issuedAt, groups claim contains admin group: $hasGroup"

        Invoke-MysqlQuery -ClientPath $mysqlClient -UserName $SqlAdminLoginName -Token $token -Query $query
        Write-Output "Connected to '$MysqlServerFqdn' as '$SqlAdminLoginName' on attempt $attempt."
        break
    }
    catch {
        if ((Get-Date) -ge $deadline) {
            throw "Failed to create Entra user on '$MysqlServerFqdn' after $attempt attempt(s): $($_.Exception.Message)"
        }
        Write-Output "Attempt $attempt failed: $($_.Exception.Message) Retrying in $delaySeconds seconds..."
        Start-Sleep -Seconds $delaySeconds
        $delaySeconds = [Math]::Min($delaySeconds * 2, 60)
    }
}

Write-Output "Created Entra user '$VmName' with SELECT on '$MysqlDatabaseName'."
