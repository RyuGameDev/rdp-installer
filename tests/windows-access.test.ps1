$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_windows_access.ps1')
function Assert-True($Condition, $Message) { if (-not $Condition) { throw $Message } }
$directory = Join-Path ([IO.Path]::GetTempPath()) ('rdp-access-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $directory | Out-Null
try {
    $config = New-RdpSshConfig -Username 'RyuTest' -Port 2222 -BinaryDirectory 'C:\Program Files\OpenSSH'
    Assert-True ($config.Contains("Port 2222")) 'Custom SSH port missing'
    Assert-True ($config.Contains("AllowUsers ryutest")) 'Existing RDP user was not selected'
    Assert-True ($config.Contains("PasswordAuthentication yes")) 'Password access missing'
    Assert-True ($config.Contains('Subsystem sftp "C:/Program Files/OpenSSH/sftp-server.exe"')) 'SFTP path quoting broken'
    $failed = $false
    try { New-RdpSshConfig -Username "user`nAllowUsers *" -Port 22 -BinaryDirectory 'C:\OpenSSH' | Out-Null } catch { $failed = $true }
    Assert-True $failed 'SSH config injection accepted'
    Write-Output 'PASS: SSH uses the RDP account, custom port, and rejects directive injection.'

    # No real features, services, network requests, or MSI installation.
    $script:installed = $false
    $script:installCalls = 0
    $script:signatureStatus = 'NotSigned'
    $script:msiExit = 0
    function Get-Service { param($Name) if ($script:installed) { [pscustomobject]@{Status='Running'} } }
    function Add-WindowsCapability { throw 'Simulated unavailable feature' }
    function Invoke-WebRequest { param($Uri,$OutFile,[switch]$UseBasicParsing,$TimeoutSec) [IO.File]::WriteAllText($OutFile,'test fixture only') }
    function Get-AuthenticodeSignature { [pscustomobject]@{Status=$script:signatureStatus;SignerCertificate=[pscustomobject]@{Subject='CN=Microsoft Corporation, O=Microsoft Corporation, C=US'}} }
    function Start-Process {
        param($FilePath,$ArgumentList,$WindowStyle,[switch]$Wait,[switch]$PassThru)
        Assert-True ($ArgumentList -contains '/norestart') 'MSI could force restart'
        Assert-True ($WindowStyle -eq 'Hidden') 'Visible helper window requested'
        $script:installCalls++
        if ($script:msiExit -in @(0,3010)) { $script:installed=$true }
        [pscustomobject]@{ExitCode=$script:msiExit}
    }
    $failed=$false
    try { Install-RdpOpenSsh -Directory $directory } catch { $failed=$true }
    Assert-True $failed 'Unsigned installer accepted'
    Assert-True ($script:installCalls -eq 0) 'Unsigned MSI executed'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $directory 'OpenSSH-Win64.msi'))) 'Temporary installer not removed'
    $script:signatureStatus='Valid'
    $script:msiExit=1603
    $failed=$false
    try { Install-RdpOpenSsh -Directory $directory } catch { $failed=$true }
    Assert-True $failed 'Failed MSI treated as success'
    $script:msiExit=3010
    Install-RdpOpenSsh -Directory $directory
    Assert-True $script:installed 'Successful signed MSI rejected'
    Write-Output 'PASS: unsigned MSI rejected; failure propagated; reboot-required result never forces restart.'

    $script:setupReady=$false
    $script:sendCalls=0
    $script:sentResult=$false
    function Test-RdpWindowsSetupReady { return $script:setupReady }
    function Invoke-RestMethod {
        param($Method,$Uri,$ContentType,$Body,$TimeoutSec)
        $script:sendCalls++
        $request=$Body | ConvertFrom-Json
        Assert-True ($request.ticket -eq 'opaque-fixture') 'Wrong notification ticket'
        Assert-True (-not ($Body -match 'Password|botToken')) 'Credentials exposed in callback'
        [pscustomobject]@{sent=$script:sentResult}
    }
    $configuration=[pscustomobject]@{notifyTicket='opaque-fixture';notifyUrl='https://example.test/api/notify-ready';enableSsh=$true;rdpUser='RyuTest';rdpPort=3389}
    $receipt=Join-Path $directory 'receipt.flag'
    Assert-True (-not (Invoke-RdpReadyCallback -Configuration $configuration -Receipt $receipt)) 'Sent before Windows ready'
    Assert-True ($script:sendCalls -eq 0) 'Callback called during OOBE'
    $script:setupReady=$true
    Assert-True (-not (Invoke-RdpReadyCallback -Configuration $configuration -Receipt $receipt)) 'Failed delivery marked as sent'
    Assert-True (-not (Test-Path -LiteralPath $receipt)) 'Failure wrote delivery receipt'
    $script:sentResult=$true
    Assert-True (Invoke-RdpReadyCallback -Configuration $configuration -Receipt $receipt) 'Confirmed delivery failed'
    $previousCalls=$script:sendCalls
    Assert-True (Invoke-RdpReadyCallback -Configuration $configuration -Receipt $receipt) 'Receipt did not survive next run'
    Assert-True ($previousCalls -eq $script:sendCalls) 'Repeated invocation sent duplicate notification'
    Write-Output 'PASS: notification waits for setup, retries failure, and skips confirmed delivery across worker runs.'

    $script:configureCalls=0
    $script:removedTask=0
    $script:configureFails=$true
    function Enable-RdpSshAccess {
        $script:configureCalls++
        if ($script:configureFails) { throw 'Simulated setup failure' }
    }
    function Unregister-ScheduledTask { param($TaskName,[switch]$Confirm) $script:removedTask++ }
    Invoke-RdpAccessWorker -Configuration $configuration -Directory $directory
    Assert-True ($script:removedTask -eq 0) 'Failed SSH setup removed retry task'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $directory 'ssh-configured.flag'))) 'Failed SSH setup marked configured'
    $script:configureFails=$false
    Invoke-RdpAccessWorker -Configuration $configuration -Directory $directory
    Assert-True ($script:removedTask -eq 1) 'Completed setup did not retire its task'
    Invoke-RdpAccessWorker -Configuration $configuration -Directory $directory
    Assert-True ($script:configureCalls -eq 2) 'Configured SSH was unnecessarily reinstalled'
    Write-Output 'PASS: failed SSH setup retries; successful setup persists its state.'
} finally {
    $resolved=[IO.Path]::GetFullPath($directory)
    $parent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (-not $resolved.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected test directory' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
