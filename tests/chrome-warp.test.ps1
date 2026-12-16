$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\enable_software_gpu.ps1')

function Assert-True($Condition, $Message) {
    if (-not $Condition) { throw $Message }
}

$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('rdp-warp-ps-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixtureRoot | Out-Null
try {
    $desktop = Join-Path $fixtureRoot 'test desktop'
    $programs = Join-Path $fixtureRoot 'test programs'
    $chrome = Join-Path $fixtureRoot 'fake Chrome\chrome.exe'
    Write-ChromeWarpLauncher -ChromePath $chrome -InstallDirectory $fixtureRoot -DesktopDirectory $desktop -ProgramsDirectory $programs
    $launcher = Join-Path $fixtureRoot 'Launch-Chrome-WARP.cmd'
    $content = Get-Content -LiteralPath $launcher -Raw
    Assert-True ($content.Contains('--use-gl=angle --use-angle=d3d11-warp')) 'WARP switches missing'
    Assert-True ($content.Contains('--user-data-dir="%LOCALAPPDATA%\RdpInstaller\Chrome-WARP"')) 'Isolated user profile missing'
    $shell = New-Object -ComObject WScript.Shell
    foreach ($directory in @($desktop, $programs)) {
        $link = $shell.CreateShortcut((Join-Path $directory 'Google Chrome (ANGLE WARP).lnk'))
        Assert-True ($link.TargetPath -eq $launcher) 'Shortcut points at wrong launcher'
    }
    Write-ChromeWarpLauncher -ChromePath $chrome -InstallDirectory $fixtureRoot -DesktopDirectory $desktop -ProgramsDirectory $programs
    Assert-True ((Get-Content -LiteralPath $launcher -Raw) -eq $content) 'Rerun changed launcher'
    Write-Host 'PASS: real COM shortcuts, WARP flags, profile isolation and idempotence (temporary directories only).'

    # Exercise download/signature/MSI failures without network or installing software.
    $script:startedInstaller = 0
    $script:signatureValid = $false
    $script:msiExit = 0
    function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec, $ErrorAction) Set-Content -LiteralPath $OutFile -Value 'test fixture only' }
    function Get-AuthenticodeSignature { param($LiteralPath) [pscustomobject]@{ Status=$(if ($script:signatureValid) {'Valid'} else {'NotSigned'}); SignerCertificate=[pscustomobject]@{Subject='CN=Google LLC, O=Google LLC, C=US'} } }
    function Start-Process { param($FilePath, $ArgumentList, $WindowStyle, [switch]$Wait, [switch]$PassThru) $script:startedInstaller++; [pscustomobject]@{ExitCode=$script:msiExit} }
    function Start-Sleep { param($Seconds) $script:msiExit=0 }
    $rejected = $false
    try { Install-ChromeBrowser -InstallDirectory $fixtureRoot } catch { $rejected = $true }
    Assert-True $rejected 'Unsigned installer accepted'
    Assert-True ($script:startedInstaller -eq 0) 'Unsigned MSI was executed'
    $script:signatureValid = $true
    $script:msiExit = 1603
    $rejected = $false
    try { Install-ChromeBrowser -InstallDirectory $fixtureRoot } catch { $rejected = $true }
    Assert-True $rejected 'Failed MSI reported as successful'
    $script:msiExit = 1618
    $before = $script:startedInstaller
    Install-ChromeBrowser -InstallDirectory $fixtureRoot
    Assert-True ($script:startedInstaller -eq $before + 2) 'Chrome did not retry when Windows Installer was busy.'
    $script:msiExit = 3010
    Install-ChromeBrowser -InstallDirectory $fixtureRoot
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixtureRoot 'googlechromestandaloneenterprise64.msi'))) 'Temporary MSI not cleaned up'
    Write-Host 'PASS: unsigned MSI rejected, MSI errors propagated, reboot-required exit accepted without reboot.'
} finally {
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    $tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (-not $resolvedFixture.StartsWith($tempParent, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected test directory' }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
