# Registers the session host with its Azure Virtual Desktop host pool by installing the Azure Virtual Desktop Agent
# and Agent Boot Loader, as documented in "Add session hosts to a host pool" (command line):
# https://learn.microsoft.com/azure/virtual-desktop/add-session-hosts-host-pool#register-session-hosts-to-a-host-pool
# It replaces the PowerShell DSC extension, which retires on March 31, 2028. The VM must already be joined to
# Microsoft Entra ID (AADLoginForWindows). If the session host is already registered, the script exits without changes.

param (
    [Parameter(Mandatory = $true)]
    [string]$RegistrationToken
)

#region constants
$agentInstallers = [ordered]@{
    'Azure Virtual Desktop Agent'             = 'https://go.microsoft.com/fwlink/?linkid=2310011'
    'Azure Virtual Desktop Agent Boot Loader' = 'https://go.microsoft.com/fwlink/?linkid=2311028'
}
$rdInfraAgentRegistryPath = 'HKLM:\SOFTWARE\Microsoft\RDInfraAgent'
$downloadFolder = Join-Path $env:TEMP 'avd-agent'
$maxAttempts = 5
$registrationTimeoutSeconds = 600
$pollSeconds = 15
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

function Test-SessionHostRegistered {
    $agent = Get-ItemProperty -Path $rdInfraAgentRegistryPath -ErrorAction SilentlyContinue
    return ($null -ne $agent) -and ($agent.IsRegistered -eq 1) -and ([string]::IsNullOrEmpty($agent.RegistrationToken))
}

function Get-Installer {
    param(
        [string]$DisplayName,
        [string]$Uri
    )

    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        try {
            # Resolve the fwlink redirect first so the downloaded file keeps its versioned MSI file name.
            $redirect = Invoke-WebRequest -Uri $Uri -MaximumRedirection 0 -UseBasicParsing -ErrorAction SilentlyContinue
            $expandedUri = [string]$redirect.Headers.Location
            if ([string]::IsNullOrEmpty($expandedUri)) {
                throw "No redirect location returned for '$Uri'"
            }

            $filePath = Join-Path $downloadFolder (([uri]$expandedUri).Segments[-1])
            Invoke-WebRequest -Uri $expandedUri -UseBasicParsing -OutFile $filePath -ErrorAction Stop
            Unblock-File -Path $filePath
            Write-ScriptLog "Downloaded $DisplayName to '$filePath'."
            return $filePath
        }
        catch {
            Write-ScriptLog "Attempt $attempt of $maxAttempts to download $DisplayName failed: $($_.Exception.Message)"
            if ($attempt -eq $maxAttempts) {
                Exit-WithError "Unable to download $DisplayName from '$Uri'."
            }
            Start-Sleep -Seconds (15 * $attempt)
        }
    }
}

function Install-Msi {
    param(
        [string]$DisplayName,
        [string]$FilePath,
        [string[]]$Properties = @()
    )

    $logPath = "$FilePath.log"
    $argumentList = @('/i', "`"$FilePath`"", '/quiet', '/norestart', '/l*v', "`"$logPath`"") + $Properties

    # 1618 is ERROR_INSTALL_ALREADY_RUNNING: another installation (e.g. Windows Update) holds the MSI mutex.
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        $exitCode = (Start-Process -FilePath 'msiexec.exe' -ArgumentList $argumentList -Wait -PassThru).ExitCode
        if ($exitCode -ne 1618) {
            break
        }
        Write-ScriptLog "Another installation is in progress (exit code 1618), retrying $DisplayName in 30 seconds..."
        Start-Sleep -Seconds 30
    }

    # 3010 is ERROR_SUCCESS_REBOOT_REQUIRED.
    if ($exitCode -notin @(0, 3010)) {
        Exit-WithError "Installing $DisplayName failed with exit code $exitCode. See '$logPath'."
    }

    Write-ScriptLog "Installed $DisplayName (exit code $exitCode)."
}
#endregion

#region main
Write-ScriptLog "Running '$PSCommandPath'..."

if (Test-SessionHostRegistered) {
    Write-ScriptLog "Session host is already registered with its host pool. No changes made."
    Exit 0
}

if ([string]::IsNullOrEmpty($RegistrationToken)) {
    Exit-WithError "RegistrationToken is empty."
}

New-Item -Path $downloadFolder -ItemType Directory -Force | Out-Null

$agentPath = Get-Installer -DisplayName 'Azure Virtual Desktop Agent' -Uri $agentInstallers['Azure Virtual Desktop Agent']
$bootLoaderPath = Get-Installer -DisplayName 'Azure Virtual Desktop Agent Boot Loader' -Uri $agentInstallers['Azure Virtual Desktop Agent Boot Loader']

Install-Msi -DisplayName 'Azure Virtual Desktop Agent' -FilePath $agentPath -Properties @("REGISTRATIONTOKEN=$RegistrationToken")
Install-Msi -DisplayName 'Azure Virtual Desktop Agent Boot Loader' -FilePath $bootLoaderPath

$deadline = (Get-Date).AddSeconds($registrationTimeoutSeconds)
while (-not (Test-SessionHostRegistered)) {
    if ((Get-Date) -ge $deadline) {
        Exit-WithError "Session host didn't register with its host pool within $registrationTimeoutSeconds seconds."
    }
    Write-ScriptLog "Waiting for the session host to register with its host pool..."
    Start-Sleep -Seconds $pollSeconds
}

Write-ScriptLog "Session host is registered with its host pool."
Exit 0
#endregion
