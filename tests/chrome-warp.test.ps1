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
    $webLauncher = Join-Path $fixtureRoot 'Launch-Roblox-WARP.ps1'
    $source = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\scripts\enable_software_gpu.ps1')
    Assert-True ((Get-Content -Raw -LiteralPath $webLauncher) -ceq $source) 'Web Play worker must use the installed payload'
    $shell = New-Object -ComObject WScript.Shell
    foreach ($directory in @($desktop, $programs)) {
        $link = $shell.CreateShortcut((Join-Path $directory 'Google Chrome (ANGLE WARP).lnk'))
        Assert-True ($link.TargetPath -eq $launcher) 'Shortcut points at wrong launcher'
        foreach ($mode in @('Normal','Ringan')) {
            $name = if ($mode -eq 'Ringan') { 'Roblox Web Play (WARP Ringan)' } else { 'Roblox Web Play (WARP)' }
            $webLink = $shell.CreateShortcut((Join-Path $directory "$name.lnk"))
            Assert-True ($webLink.TargetPath -eq "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe") 'Expected Windows PowerShell'
            $expected = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "{0}" -WebPlay {1}' -f $webLauncher,$mode
            Assert-True ($webLink.Arguments -ceq $expected) 'Wrong Web Play options, mode or launch path'
            Assert-True ($webLink.Arguments -notmatch '(?i)Bypass|Unrestricted|Unattended') 'Unsafe or privileged launch mode'
        }
    }
    Write-ChromeWarpLauncher -ChromePath $chrome -InstallDirectory $fixtureRoot -DesktopDirectory $desktop -ProgramsDirectory $programs
    Assert-True ((Get-Content -LiteralPath $launcher -Raw) -eq $content) 'Rerun changed launcher'
    Assert-True ((Get-Content -LiteralPath $webLauncher -Raw) -ceq $source) 'Rerun changed Web Play worker'
    Write-Host 'PASS: real COM shortcuts, WARP flags, profile isolation and idempotence (temporary directories only).'

    # Simulate adapter changes on each launch. No browser or live account required.
    & {
        function New-FakeAdapter($Low, $Flags=0, $Outputs=0, $Vendor=0x1414, $Device=0x008c) {
            [pscustomobject]@{Vendor=$Vendor; Device=$Device; Low=$Low; High=0; Flags=$Flags; Outputs=$Outputs; Luid="0,$Low"}
        }
        $skip = @(
            (New-FakeAdapter 1 2), (New-FakeAdapter 2 1),
            (New-FakeAdapter 3 0 0 0x8086), (New-FakeAdapter 4 0 0 0x1414 0x1234)
        )
        function Get-WebPlayDxgiRows { $rows }
        function Get-ChromeExecutable { $chrome }
        function Get-CimInstance { [pscustomobject]@{CommandLine=$running} }
        function Start-Process { throw 'Unexpected browser launch' }
        $rows = $skip
        $rejected = $false
        try { Get-WebPlayPlan -Mode Normal } catch { $rejected = $_.Exception.Message -like '*Tidak ada adaptor*' }
        Assert-True $rejected 'Wrong, software or remote adapter accepted'
        $rows = $skip + @((New-FakeAdapter 6 0 1), (New-FakeAdapter 1003), (New-FakeAdapter 91))
        $normal = Get-WebPlayPlan -Mode Normal
        $rows = @((New-FakeAdapter 234))
        $light = Get-WebPlayPlan -Mode Ringan
        Assert-True ($normal.Arguments -contains '--use-adapter-luid=0,91') 'Prefer fewer outputs then numeric LUID'
        Assert-True ($light.Arguments -contains '--use-adapter-luid=0,234') 'Recheck LUID after an adapter change'
        Assert-True (-not ($normal.Arguments -match '^--(window-size|window-position|force-device-scale-factor)=')) 'Normal mode has a window size override'
        Assert-True ($light.Arguments -contains '--window-size=868,574' -and $light.Arguments -contains '--force-device-scale-factor=1') 'Ringan settings missing'
        foreach ($plan in @($normal,$light)) {
            Assert-True ($plan.Arguments -contains ('--user-data-dir="{0}\RdpInstaller\Chrome-WARP"' -f $env:LOCALAPPDATA)) 'Wrong Web Play profile'
            Assert-True ($plan.Arguments -contains '--ignore-gpu-blocklist') 'Missing WebGPU blocklist switch'
            Assert-True ($plan.Arguments[-1] -eq 'https://www.roblox.com/home') 'Use the public Roblox home page'
            Assert-True (($plan.Arguments -join ' ') -notmatch 'use-angle|use-gl=|disable-dawn|no-sandbox|unsafe-webgpu|joinAttemptId') 'Unexpected flags or per-join data'
        }
        $running = 'chrome.exe --user-data-dir="C:\With Spaces\Chrome-WARP"'
        Assert-True (Test-WarpProfileRunning 'C:\With Spaces\Chrome-WARP') 'Existing profile not detected'
        Assert-True (-not (Test-WarpProfileRunning 'C:\With Spaces\Chrome')) 'Another profile should not block Web Play'
        $running += ' --type=renderer'
        Assert-True (-not (Test-WarpProfileRunning 'C:\With Spaces\Chrome-WARP')) 'Do not treat a renderer as the browser process'
        if ([Environment]::Is64BitProcess -and [Diagnostics.Process]::GetCurrentProcess().SessionId -ne 0) {
            $running = 'chrome.exe ' + $light.Arguments[0]
            $check = Start-ChromeWebPlay -Mode Ringan -CheckOnly
            Assert-True ($check.Mode -eq 'Ringan' -and $check.Arguments -ceq ($light.Arguments -join ' ')) 'Incomplete launch diagnostics'
            $blocked = $false
            try { Start-ChromeWebPlay -Mode Normal } catch { $blocked = $_.Exception.Message -like '*tutup jendela Chrome WARP*' }
            Assert-True $blocked 'Opening the same WARP profile would silently reuse stale Chrome flags'
        }
    }
    Write-Host 'PASS: Web Play adapter selection, profile reuse and normal/light modes.'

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
