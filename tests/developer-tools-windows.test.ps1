# Run the Windows worker against an isolated filesystem and fake Windows APIs.
# No downloads, machine environment writes, scheduled tasks or real installations.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_developer_tools.ps1') -Mode Library

function Assert-Dev($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Assert-Rejected([scriptblock]$Action, $Message) {
    try { & $Action | Out-Null } catch { return }
    throw $Message
}
$script:scheduled = @()
function New-ScheduledTaskAction { param($Execute,$Argument) @{execute=$Execute;argument=$Argument} }
function New-ScheduledTaskTrigger {
    param([switch]$AtLogOn,$User,[switch]$AtStartup,[switch]$Once,$At)
    @{logon=[bool]$AtLogOn;user=$User;startup=[bool]$AtStartup;once=[bool]$Once}
}
function New-ScheduledTaskSettingsSet {
    param([switch]$StartWhenAvailable,$MultipleInstances,$ExecutionTimeLimit,$RestartCount,$RestartInterval)
    @{instances=$MultipleInstances;retry=$RestartCount;minutes=$RestartInterval.TotalMinutes}
}
function Register-ScheduledTask {
    param($TaskName,$Action,$Trigger,$Settings,[switch]$Force,$User,$RunLevel)
    $script:scheduled += @{name=$TaskName;action=$Action;trigger=$Trigger;user=$User;level=$RunLevel;settings=$Settings}
}
function Start-ScheduledTask { param($TaskName) $script:started=$TaskName }

Register-DevMachineTask @{tools=@()}
Assert-Dev ($scheduled.Count -eq 0) 'Empty selections must not create a task.'
foreach ($id in @('node','rust','vscode','php','go','python','git','chatgpt','antigravity','hermes')) {
    Register-DevMachineTask @{tools=@($id)}
    $task = $scheduled[-1]
    Assert-Dev ($task.user -eq 'SYSTEM' -and $task.level -eq 'Highest' -and $task.action.argument -match ' -Mode Machine$') 'Wrong machine execution context.'
    Assert-Dev ($task.trigger[0].startup -and $task.trigger[1].logon -and -not $task.trigger[1].user -and $task.trigger[2].once) 'Expected startup, any logon and delayed retry.'
    Assert-Dev ($task.settings.instances -eq 'IgnoreNew' -and $task.settings.retry -eq 3 -and $task.settings.minutes -eq 1) 'Machine workers could overlap or miss a retry.'
    Assert-Dev ($started -eq $task.name) 'The worker must start without an RDP account.'
}
Assert-Dev ($scheduled.Count -eq 10) 'Each individual developer tool must work without other selections.'
Write-Output 'PASS machine task registration for every individual choice.'

foreach ($case in @(
    @(1, 16, 12, 1, 1), @(8, 2, 1.7, 1, 1), @(4, 8, 1, 1, 1),
    @(2, 4, 2, 2, 2), @(2, 16, 12, 2, 2), @(8, 4, 2, 2, 2),
    @(8, 16, 3, 2, 2), @(4, 7.8, 4, 4, 3), @(6, 16, 12, 4, 3)
)) {
    $cpu, $ram, $free, $downloads, $installs = $case
    $limits = Get-DevLimits @{TotalVisibleMemorySize=$ram * 1MB;FreePhysicalMemory=$free * 1MB} $cpu
    Assert-Dev ($limits.Downloads -eq $downloads -and $limits.Installs -eq $installs) "Wrong caps for $cpu cores, $ram GiB, $free GiB free."
}
Assert-Dev ((Get-DevLimits $null 8).Installs -eq 1) 'Without CIM metrics installation must be serial.'
Write-Output 'PASS CPU, RAM and free memory limits, including missing measurements.'

$raw = '%SystemRoot%\System32;D:\Tools\'
$updated = Merge-DevPath $raw 'C:\Program Files\Example\bin'
Assert-Dev ($updated -ceq ($raw + ';C:\Program Files\Example\bin')) 'Existing expandable PATH entries changed.'
Assert-Dev ((Merge-DevPath $updated 'c:\program files\EXAMPLE\bin\') -ceq $updated) 'Duplicate PATH entries.'
Assert-Dev ((Merge-DevPath $updated "$env:SystemRoot\System32") -ceq $updated) 'Expanded PATH entry duplicated.'
Assert-Dev ((Merge-DevPath '' 'D:\Tools\') -eq 'D:\Tools') 'Unexpected empty PATH entry.'
foreach ($invalid in @('..\bin','D:\Users\Owner\tools','C:\Windows\System32\config\systemprofile\bin','C:\AppData\test','D:\other;C:\evil','%LOCALAPPDATA%\bin','D:\Tools\..\Temp')) {
    Assert-Rejected { Merge-DevPath $raw $invalid } "Accepted an unsafe machine PATH entry $invalid"
}
$originalPath = $env:Path
try {
    $env:Path = 'Z:\profile\user-only;' + $originalPath
    Update-DevPath
    Assert-Dev ($env:Path -notlike '*Z:\profile\user-only*') 'Installing user PATH leaked into verification.'
} finally { $env:Path = $originalPath }
Write-Output 'PASS PATH preservation, de-duplication and exclusion of profile paths.'

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$work = Join-Path $tempRoot ('rdp-dev-worker-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($work) | Out-Null
$envNames = @('Path','ProgramData','ProgramFiles','LOCALAPPDATA','CARGO_HOME','UV_PYTHON_BIN_DIR','UV_PYTHON_INSTALL_DIR','HERMES_RUNTIME_DIR','HERMES_HOME','NVM_HOME','NVM_SYMLINK','RUSTUP_HOME')
$saved = @{}
foreach ($key in $envNames) { $saved[$key] = [Environment]::GetEnvironmentVariable($key,'Process') }
try {
    $env:ProgramFiles = Join-Path $work 'Program Files'
    $env:ProgramData = Join-Path $work 'ProgramData'
    $env:LOCALAPPDATA = Join-Path $work 'owner'
    $toolRoot = Join-Path $env:ProgramFiles 'RdpInstaller'
    $sharedBin = Join-Path $toolRoot 'bin'
    $env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
    $script:published = @()
    $script:variables = @{}
    function Add-DevPath($Directory) {
        Assert-Dev ($Directory.StartsWith($work + '\')) 'Unexpected real directory in test.'
        if ($Directory -notin $script:published) { $script:published += $Directory }
        $env:Path = ($script:published -join ';') + ";$env:SystemRoot\System32;$env:SystemRoot"
    }
    function Set-DevVariable($Name,$Value) {
        $script:variables[$Name] = $Value
        [Environment]::SetEnvironmentVariable($Name,$Value,'Process')
    }
    function New-TestFile($Path, $Value = '') {
        Assert-Dev ($Path.StartsWith($work + '\')) 'Unexpected test file path.'
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
        [IO.File]::WriteAllText($Path, $Value)
    }
    function Invoke-WebRequest { throw 'Unexpected download.' }
    function Get-DevChocolatey { throw 'Unexpected package manager bootstrap.' }

    # A Store entry for Classic or another publisher must never satisfy the new app.
    $script:provisioned = @(
        @{DisplayName='OpenAI.ChatGPT-Desktop';PackageName='OpenAI.ChatGPT-Desktop_1.0.0.0_x64__2p2nqsd0c76g0'}
        @{DisplayName='OpenAI.Codex';PackageName='OpenAI.Codex_1.0.0.0_x64__wrongpublisher'}
    )
    $script:userApps = @()
    $script:provisions = 0
    $script:registrations = 0
    $script:msixDownloads = 0
    function Get-AppxProvisionedPackage { param([switch]$Online) $script:provisioned }
    function Add-AppxProvisionedPackage {
        param([switch]$Online,$PackagePath,$LicensePath,$Regions)
        Assert-Dev ($Online -and $Regions -eq 'all' -and [IO.File]::Exists($PackagePath) -and [IO.File]::Exists($LicensePath)) 'Expected device provisioning with offline license.'
        $script:provisions++
        $script:provisioned += @{DisplayName='OpenAI.Codex';PackageName='OpenAI.Codex_26.1215.2850.0_x64__2p2nqsd0c76g0'}
    }
    function Get-AppxPackage { param($Name) $script:userApps }
    function Add-AppxPackage {
        param([switch]$RegisterByFamilyName,$MainPackage)
        Assert-Dev ($RegisterByFamilyName -and $MainPackage -eq 'OpenAI.Codex_2p2nqsd0c76g0') 'Wrong registration target.'
        $script:registrations++
        $script:userApps += @{PackageFamilyName=$MainPackage}
    }
    $xml = '<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"><Identity Name="OpenAI.Codex" ProcessorArchitecture="x64" Publisher="CN=50BDFD77-8903-4850-9FFE-6E8522F64D5B"/><Applications><Application Id="App"/><Application Id="CodexChromeNativeHost"/></Applications></Package>'
    Test-DevChatGPTManifest ([xml]$xml)
    foreach ($bad in @($xml.Replace('Codex','ChatGPT'),$xml.Replace('x64','arm64'),$xml.Replace('50BDFD77','11111111'),$xml.Replace('Id="App"','Id="Other"'))) {
        Assert-Rejected { Test-DevChatGPTManifest ([xml]$bad) } 'Unexpected Store package accepted.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    function Get-DevFile($Uri,$Path,$Hash,$Algorithm='SHA256') {
        if ($Uri -eq 'https://persistent.oaistatic.com/codex-app-prod/ChatGPT-x64.msix') {
            $script:msixDownloads++
            $source = Join-Path $work 'fixture'
            New-TestFile (Join-Path $source 'AppxManifest.xml') $xml
            [IO.Compression.ZipFile]::CreateFromDirectory($source,$Path)
        } elseif ($Uri -eq 'https://persistent.oaistatic.com/codex-app-prod/ChatGPT-License.xml') {
            New-TestFile $Path '<License/>'
        } else {
            Assert-Dev ($Hash.Length -eq $(if ($Algorithm -eq 'SHA512') {128} else {64})) 'Invalid binary checksum.'
            New-TestFile $Path
        }
    }
    function Start-Process {
        param($FilePath,$ArgumentList,$WindowStyle,[switch]$PassThru)
        if ($FilePath -like '*antigravity-ide.exe') {
            Assert-Dev ($ArgumentList.Contains('/ALLUSERS') -and $ArgumentList.Contains('/DIR="' + $toolRoot + '\Antigravity IDE"')) 'IDE installation is profile-bound.'
            New-TestFile (Join-Path $toolRoot 'Antigravity IDE\Antigravity IDE.exe')
            $result = [pscustomobject]@{ExitCode=0}
            $result | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { $true }
            return $result
        }
        Assert-Dev ($FilePath -like '*\explorer.exe' -and $ArgumentList -eq 'shell:AppsFolder\OpenAI.Codex_2p2nqsd0c76g0!App') 'Wrong ChatGPT app activation.'
    }
    Assert-Dev (-not (Get-DevChatGPTProvisioning)) 'Classic mistaken for the new app.'
    foreach ($attempt in 1..2) {
        Save-DevDownloads 'chatgpt' $work
        Install-DevChatGPT $work
    }
    Assert-Dev ($provisions -eq 1 -and $msixDownloads -eq 1) 'Already provisioned app reinstalled.'
    foreach ($user in @('existing','new')) {
        $script:userApps = @(@{PackageFamilyName='OpenAI.ChatGPT-Desktop_2p2nqsd0c76g0'})
        Start-DevChatGPT
        Start-DevChatGPT
    }
    Assert-Dev ($registrations -eq 2) 'App registration must be per account and idempotent.'
    Write-Output 'PASS licensed ChatGPT MSIX, rejection of Classic and separate user registrations.'

    $script:packages = @()
    $script:commands = @()
    function Install-DevPackage($Package) {
        $script:packages += $Package
        switch ($Package) {
            'git.install' { New-TestFile (Join-Path $env:ProgramFiles 'Git\cmd\git.exe') }
            'vscode.install' { New-TestFile (Join-Path $env:ProgramFiles 'Microsoft VS Code\bin\code.cmd') }
            'golang' { New-TestFile (Join-Path $env:ProgramFiles 'Go\bin\go.exe') }
            'uv' { New-TestFile (Join-Path $env:ProgramData 'chocolatey\bin\uv.exe') }
            'php' {
                New-TestFile (Join-Path $env:ProgramFiles 'PHP\php.exe')
                $env:Path += ';' + (Join-Path $env:ProgramFiles 'PHP')
            }
            'rustup.install' {
                Assert-Dev ($env:CARGO_HOME -eq (Join-Path $toolRoot 'cargo')) 'Unexpected Cargo install directory.'
                foreach ($name in @('rustup','rustc','cargo')) { New-TestFile (Join-Path $env:CARGO_HOME "bin\$name.exe") }
                foreach ($name in @('rustc','cargo')) { New-TestFile (Join-Path $env:RUSTUP_HOME "toolchains\stable-x86_64-pc-windows-msvc\bin\$name.exe") }
            }
        }
    }
    function Expand-Archive {
        param($LiteralPath,$DestinationPath,[switch]$Force)
        Assert-Dev ($DestinationPath -eq (Join-Path $toolRoot 'nvm')) 'NVM is not shared.'
        New-TestFile (Join-Path $DestinationPath 'nvm.exe')
    }
    function Invoke-RestMethod {
        param($Uri,$TimeoutSec)
        Assert-Dev ($Uri -eq 'https://nodejs.org/dist/index.json') 'Unknown Node download.'
        @(@{version='v25.0.0';lts=$false},@{version='v24.1.2';lts='Test'})
    }
    function node.exe { $global:LASTEXITCODE = 0; 'v24.1.2' }
    function New-DevMenuShortcut($Name,$Target) {
        Assert-Dev ($Name -eq 'Antigravity IDE.lnk' -and $Target -eq (Join-Path $toolRoot 'Antigravity IDE\Antigravity IDE.exe')) 'Missing common IDE shortcut.'
    }
    function Invoke-DevCommand($Command, [string[]]$Arguments) {
        $script:commands += "$Command $($Arguments -join ' ')"
        if ($Command -eq 'uv.exe') {
            Assert-Dev ($env:UV_PYTHON_INSTALL_DIR -eq (Join-Path $toolRoot 'python')) 'Python placed in a profile.'
            New-TestFile (Join-Path $env:UV_PYTHON_BIN_DIR 'python.exe')
        } elseif ($Command -eq 'nvm.exe' -and $Arguments[0] -eq 'use') {
            New-TestFile (Join-Path $env:NVM_SYMLINK 'npm.cmd')
            New-TestFile (Join-Path $env:NVM_SYMLINK 'node.exe')
        } elseif ($Command -like '*\powershell.exe') {
            Assert-Dev ($Arguments -contains (Join-Path $toolRoot 'Hermes') -and $Arguments -contains (Join-Path $toolRoot 'Hermes\hermes-agent')) 'Hermes runtime is not shared.'
            New-TestFile (Join-Path $toolRoot 'Hermes\bin\hermes.exe')
        }
    }
    foreach ($id in $machineTools) {
        Save-DevDownloads $id $work
        Install-DevTool $id $work
    }
    Assert-Dev (($packages -join ',') -eq 'git.install,vscode.install,golang,vcredist140,php,uv,visualstudio2022-workload-vctools,rustup.install') 'Wrong package selection.'
    Assert-Dev ($commands -contains 'nvm.exe use 24.1.2 64' -and ($commands -like '*\rustup.exe default stable')) 'Stable versions not selected.'
    Assert-Dev ($variables.NVM_HOME -eq (Join-Path $toolRoot 'nvm') -and $variables.NVM_SYMLINK -eq (Join-Path $toolRoot 'nodejs')) 'Missing machine NVM values.'
    Assert-Dev ($variables.RUSTUP_HOME -eq (Join-Path $toolRoot 'rustup') -and $variables.Count -eq 3) 'Unexpected shared variables.'
    Assert-Dev (-not ($env:CARGO_HOME -or $env:UV_PYTHON_INSTALL_DIR -or $env:UV_PYTHON_BIN_DIR -or $env:HERMES_HOME -or $env:HERMES_RUNTIME_DIR)) 'Install overrides leaked.'
    Assert-Dev ([IO.File]::Exists((Join-Path $toolRoot 'Hermes\ready.flag'))) 'Missing Hermes readiness marker.'
    $launcher = [IO.File]::ReadAllText((Join-Path $sharedBin 'hermes.cmd'))
    Assert-Dev ($launcher.Contains('%LOCALAPPDATA%\hermes') -and -not $launcher.Contains($env:LOCALAPPDATA)) 'Hermes launcher points at the installing user.'
    foreach ($user in @('existing','new')) {
        $env:LOCALAPPDATA = Join-Path $work $user
        $env:Path = $script:published -join ';'
        Assert-Dev ((Assert-DevCommand 'cargo.exe') -like '*\toolchains\stable-*\bin\cargo.exe') 'Cargo resolved to a profile-dependent proxy.'
        foreach ($exe in @('git.exe','code.cmd','go.exe','php.exe','nvm.exe','node.exe','npm.cmd','uv.exe','python.exe','rustup.exe','rustc.exe','cargo.exe','hermes.cmd','agy.exe','antigravity.cmd','chatgpt.cmd')) {
            $resolved = Assert-DevCommand $exe
            Assert-Dev ($resolved.StartsWith($env:ProgramFiles + '\') -or $resolved.StartsWith($env:ProgramData + '\')) "$exe requires a user PATH."
        }
    }
    Assert-Rejected { Publish-DevCommand $sharedBin 'missing.cmd' } 'Missing tool reported ready.'
    Assert-Rejected { Assert-DevCommand 'git.exe' $sharedBin } 'Wrong executable path accepted.'
    $env:Path = $originalPath
    Write-Output 'PASS simulated global install and CLI resolution using only machine paths for existing and new accounts.'

    $script:attempts = @()
    $script:os = @{ProductType=3;BuildNumber='20348'}
    function Get-CimInstance { $script:os }
    function Install-DevTool($Id) {
        $script:attempts += $Id
        if ($Id -eq 'git') { Write-Output 'Test package progress' }
        if ($Id -eq 'node' -and @($script:attempts | Where-Object { $_ -eq 'node' }).Count -eq 1) { throw 'simulated temporary failure' }
    }
    $config = @{tools=@('node','git','chatgpt','hermes')}
    New-TestFile (Join-Path $work 'git.done')
    $first = Install-DevSelection $config $work $work
    Assert-Dev ($first -is [bool] -and -not $first) 'A failed package was reported complete.'
    Assert-Dev (($attempts -join ',') -eq 'git,node,hermes') 'Skipped a newly global tool, stopped too early or ran ChatGPT on Server.'
    Assert-Dev ((Test-Path (Join-Path $work 'git.machine.done')) -and -not (Test-Path (Join-Path $work 'node.machine.done'))) 'Failure isolation did not work.'
    $script:os = @{ProductType=1;BuildNumber='18363'}
    Assert-Dev (Install-DevSelection $config $work $work) 'Retry failed.'
    Assert-Dev (($attempts -join ',') -eq 'git,node,hermes,node') 'Retry touched completed tools or an unsupported build.'
    $script:os = @{ProductType=1;BuildNumber='19041'}
    Assert-Dev (Install-DevSelection $config $work $work) 'Supported edition failed to provision ChatGPT.'
    Assert-Dev (($attempts -join ',') -eq 'git,node,hermes,node,chatgpt') 'Unexpected tools installed.'
    Write-Output 'PASS selection, per-machine completion markers, Windows compatibility and isolated retry.'

    # Real child processes, but their library contains only offline test doubles.
    # Barriers check actual overlap without relying on installer or machine speed.
    $parallel = Join-Path $work 'parallel run'
    $devWorkerPath = Join-Path $parallel 'fake-worker.ps1'
    New-TestFile $devWorkerPath @'
param($Mode)
function Update-DevPath {}
function Wait-TestStage($Folder, $Names) {
    $timeout = [DateTime]::UtcNow.AddSeconds(20)
    foreach ($name in $Names) {
        while (-not [IO.File]::Exists((Join-Path $Folder $name))) {
            if ([DateTime]::UtcNow -ge $timeout) { throw "No overlap with $name" }
            Start-Sleep -Milliseconds 25
        }
    }
}
function Save-DevDownloads($Id, $Work) {
    [IO.File]::WriteAllText((Join-Path $Work "$Id.download"), "$PID")
    if ([IO.File]::Exists((Join-Path $Work 'small'))) { return }
    if ($Id -in @('node','chatgpt','antigravity') -and -not [IO.File]::Exists((Join-Path $Work 'retry'))) {
        Wait-TestStage $Work @('git.install','node.download','chatgpt.download','antigravity.download')
        if ($Id -eq 'antigravity') { throw 'simulated download failure' }
    }
}
function Install-DevTool($Id, $Work) {
    if ($Id -in @('node','chatgpt','hermes','antigravity') -and -not [IO.File]::Exists((Join-Path $Work "$Id.download"))) {
        throw 'Missing download'
    }
    if ($Id -in @('git','vscode','antigravity')) {
        $lock = [IO.File]::Open((Join-Path $Work 'writer.lock'),'OpenOrCreate','ReadWrite','None')
    }
    try {
        [IO.File]::AppendAllText((Join-Path $Work "$Id.install"), "$PID,")
        if ([IO.File]::Exists((Join-Path $Work 'small'))) {
            if ($Id -eq 'git') {
                Wait-TestStage $Work 'node.install'
                if ([IO.File]::Exists((Join-Path $Work 'chatgpt.download'))) { throw 'Exceeded two slots' }
                [IO.File]::WriteAllText((Join-Path $Work 'git.checked'), '')
            }
            if ($Id -eq 'node') { Wait-TestStage $Work 'git.checked' }
        } elseif ($Id -in @('git','node','chatgpt')) {
            Wait-TestStage $Work @('git.install','node.install','chatgpt.install')
        }
        if ($Id -eq 'hermes' -and -not [IO.File]::Exists((Join-Path $Work 'git.machine.done'))) { throw 'Git not ready' }
        if ($Id -eq 'vscode' -and -not [IO.File]::Exists((Join-Path $Work 'retry'))) { throw 'simulated install failure' }
        Write-Output "Mock package progress $Id"
        $script:devJobPaths.Add((Join-Path $Work "$Id-bin"))
    } finally { if ($lock) { $lock.Dispose() } }
}
'@
    function Get-DevLimits { @{Downloads=4;Installs=3} }
    function Install-DevTool($Id, $Work) {
        Assert-Dev ($Id -eq 'rust') 'Only Rust should run in the parent.'
        foreach ($other in @('git','node','chatgpt','hermes')) {
            Assert-Dev ([IO.File]::Exists((Join-Path $Work "$other.machine.done"))) 'Rust must run last.'
        }
    }
    $config = @{tools=@('git','node','vscode','chatgpt','antigravity','hermes','rust')}
    $first = Install-DevSelection $config $parallel $parallel
    Assert-Dev ($first -is [bool] -and -not $first) 'Worker failures or progress leaked through the result.'
    Assert-Dev (-not [IO.File]::Exists((Join-Path $parallel 'antigravity.install'))) 'A failed download ran.'
    foreach ($id in $config.tools) {
        $success = $id -notin @('vscode','antigravity')
        Assert-Dev ([IO.File]::Exists((Join-Path $parallel "$id.machine.done")) -eq $success) "Wrong parallel result for $id."
        if ($id -ne 'rust') {
            Assert-Dev (($script:published -contains (Join-Path $parallel "$id-bin")) -eq $success) "Wrong PATH publication for $id."
        }
    }
    New-TestFile (Join-Path $parallel 'retry')
    Assert-Dev (Install-DevSelection $config $parallel $parallel) 'Parallel retry failed.'
    foreach ($id in $config.tools) {
        Assert-Dev ([IO.File]::Exists((Join-Path $parallel "$id.machine.done"))) "Retry did not finish $id."
        if ($id -ne 'rust') {
            $runs = [IO.File]::ReadAllText((Join-Path $parallel "$id.install")).TrimEnd(',') -split ','
            Assert-Dev ($runs.Count -eq $(if ($id -eq 'vscode') {2} else {1})) "Unexpected attempts for $id."
        }
    }
    Assert-Dev (-not (Get-Job -Name $config.tools -ErrorAction SilentlyContinue -WarningAction SilentlyContinue)) 'Child job leaked.'
    Write-Output 'PASS concurrent downloads and installs, exclusive installers, final Rust, PATH publication and retries.'

    $small = Join-Path $work 'two slots'
    New-TestFile (Join-Path $small 'small')
    function Get-DevLimits { @{Downloads=2;Installs=2} }
    Assert-Dev (Install-DevSelection @{tools=@('git','node','chatgpt')} $small $small) 'Small VPS exceeded two slots or ran serially.'
    foreach ($file in @('git.checked','git.machine.done','node.machine.done','chatgpt.machine.done')) {
        Assert-Dev ([IO.File]::Exists((Join-Path $small $file))) "Missing $file in two-slot run."
    }
    Write-Output 'PASS two active slots on a smaller VPS.'

    # A policy can reject Start-Job immediately or stop its host before it runs.
    $blocked = Join-Path $work 'blocked'
    $devWorkerPath = Join-Path $blocked 'blocked-worker.ps1'
    New-TestFile $devWorkerPath "throw 'simulated worker launch failure'"
    $config = @{tools=@('git','node','rust')}
    function Save-DevDownloads($Id, $Work) { $script:attempts += "download-$Id" }
    function Install-DevTool($Id, $Work) { $script:attempts += $Id }
    foreach ($failure in @('host','command')) {
        if ($failure -eq 'command') { function Start-DevJob { throw 'simulated blocked Start-Job' } }
        $script:attempts = @()
        $dir = Join-Path $blocked $failure
        [IO.Directory]::CreateDirectory($dir) | Out-Null
        Assert-Dev (Install-DevSelection $config $dir $dir) 'Could not continue when jobs are unavailable.'
        Assert-Dev (($attempts -join ',') -eq 'git,download-node,node,rust') 'Fallback skipped or repeated work.'
    }
    Write-Output 'PASS serial fallback when process launch is blocked.'
} finally {
    foreach ($key in $envNames) { [Environment]::SetEnvironmentVariable($key,$saved[$key],'Process') }
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ($resolved -eq [IO.Path]::GetFullPath($work) -and (Split-Path $resolved -Parent) -eq $tempRoot -and (Split-Path $resolved -Leaf) -match '^rdp-dev-worker-test-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
