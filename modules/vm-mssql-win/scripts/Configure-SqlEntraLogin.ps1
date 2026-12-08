#region parameters
param (
    [Parameter(Mandatory = $true)]
    [String]$EntraLoginName,

    [Parameter(Mandatory = $true)]
    [String]$EntraLoginObjectId
)
#endregion

#region functions
function Write-ScriptLog {
    param( [string] $msg)
    "$(Get-Date -Format FileDateTimeUniversal) : $msg" | Write-Host
}

function Exit-WithError {
    param( [string]$msg )
    Write-ScriptLog "There was an exception during the process, please review..."
    Write-ScriptLog $msg
    Exit 2
}

# Application name the single-user-mode instance is restricted to (via the -m"<app>" startup option) and that this
# script's connections identify themselves with, so no other process (the SQL IaaS Agent query service, the Azure
# Monitor Agent, etc.) can take the single connection. Case-sensitive; must match the -m"<app>" argument. See
# Configure-SqlLogin.ps1 for details.
$SingleUserAppName = 'ConfigureSqlEntraLogin'

function Invoke-Sql {
    param (
        [Parameter(Mandatory = $true)]
        [string]$SqlCommand
    )

    $cxnstring = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $cxnstring."Server" = 'localhost'
    $cxnstring."Database" = 'master'
    $cxnstring."Integrated Security" = $true
    $cxnstring."Encrypt" = $true
    $cxnstring."TrustServerCertificate" = $true
    $cxnstring."Application Name" = $SingleUserAppName

    # Bounded (about 5 minutes), because SQL Server stays in single-user mode until this returns. Besides the
    # single-user-mode race, the retry covers Microsoft Graph permission propagation for a newly created graph
    # reader identity, which can make CREATE LOGIN ... FROM EXTERNAL PROVIDER fail at first.
    $maxRetries = 10
    $retryCount = 0
    $retryDelay = 30

    # Retry the whole connect + execute cycle with a fresh connection each attempt (see Configure-SqlLogin.ps1).
    while ($true) {
        $retryCount++
        $cxn = New-Object System.Data.SqlClient.SqlConnection($cxnstring.ConnectionString)

        try {
            $cxn.Open()
            $cmd = $cxn.CreateCommand()
            $cmd.CommandText = $SqlCommand
            $cmd.ExecuteNonQuery() | Out-Null
            return
        }
        catch {
            if ($retryCount -ge $maxRetries) {
                Exit-WithError "Invoke-Sql: Failed to execute SQL command after $maxRetries attempts. Last error: $($_.Exception.Message)"
            }

            Write-ScriptLog "Invoke-Sql: Attempt $retryCount failed ($($_.Exception.Message)). Retrying in $retryDelay seconds..."
            Start-Sleep -Seconds $retryDelay
        }
        finally {
            if ($cxn.State -ne [System.Data.ConnectionState]::Closed) {
                $cxn.Close()
            }

            $cxn.Dispose()
        }
    }
}
#endregion

#region main
Write-ScriptLog "Running '$PSCommandPath'..."

$sqlServiceName = 'MSSQLSERVER'

# This runs after SQL Server is fully configured, so dependent services (e.g. SQLSERVERAGENT) that Stop-Service -Force
# stops are restarted afterward.
$runningDependents = @(Get-Service -Name $sqlServiceName).DependentServices | Where-Object { $_.Status -eq 'Running' }
# Managed run commands execute as 'NT AUTHORITY\SYSTEM', which isn't a SQL Server sysadmin. Starting SQL Server in
# single-user mode makes this script's connection a sysadmin, without credentials or a domain controller dependency.
Write-ScriptLog "Stopping SQL Server service..."
Stop-Service -Name $sqlServiceName -Force

if ((Get-Service -Name $sqlServiceName).Status -ne 'Stopped') {
    Exit-WithError "Failed to stop SQL Server service."
}

Write-ScriptLog "Starting SQL Server in single-user mode (restricted to application '$SingleUserAppName')..."
net start $sqlServiceName "/m$SingleUserAppName" | Out-Null

if ((Get-Service -Name $sqlServiceName).Status -ne 'Running') {
    Exit-WithError "Failed to start SQL Server in single-user mode."
}

Write-ScriptLog "SQL Server started in single-user mode."

try {
    # WITH OBJECT_ID binds the login to the group's object ID, so a renamed or recreated group with the same name
    # doesn't match. A group login appears in sys.server_principals with type 'X'.
    Write-ScriptLog "Creating Microsoft Entra login for '$EntraLoginName' ($EntraLoginObjectId)..."
    Invoke-Sql "IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$EntraLoginName') CREATE LOGIN [$EntraLoginName] FROM EXTERNAL PROVIDER WITH OBJECT_ID = '$EntraLoginObjectId';"

    Write-ScriptLog "Adding '$EntraLoginName' to sysadmin role..."
    Invoke-Sql "ALTER SERVER ROLE [sysadmin] ADD MEMBER [$EntraLoginName];"
}
finally {
    Write-ScriptLog "Stopping SQL Server to exit single-user mode..."
    Stop-Service -Name $sqlServiceName -Force

    Write-ScriptLog "Starting SQL Server in multi-user mode..."
    Start-Service -Name $sqlServiceName

    if ((Get-Service -Name $sqlServiceName).Status -ne 'Running') {
        Exit-WithError "Failed to restart SQL Server in multi-user mode."
    }

    Write-ScriptLog "SQL Server restarted in multi-user mode."

    foreach ($dependent in $runningDependents) {
        Write-ScriptLog "Starting dependent service '$($dependent.Name)'..."
        Start-Service -Name $dependent.Name
    }
}

Write-ScriptLog "'$PSCommandPath' completed successfully."
Exit 0
#endregion
