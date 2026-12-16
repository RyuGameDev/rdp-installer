# Exercise the Windows worker without downloading software, changing PATH, or creating tasks.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_developer_tools.ps1') -Mode Library

function Assert-Dev($Condition, $Message) { if (-not $Condition) { throw $Message } }
$realInstall = (Get-Item Function:\Install-DevTool).ScriptBlock
$script:packages = @()
$script:commands = @()
$script:scheduled = @()
$script:hasAccount = $false
function Install-DevPackage($Package) { $script:packages += $Package }
function Invoke-DevCommand($Command, [string[]]$Arguments) { $script:commands += "$Command $($Arguments -join ' ')" }
function Get-LocalUser { if ($script:hasAccount) { [pscustomobject]@{Name='dev';Enabled=$true;SID=@{Value='test-sid'}} } }
function New-ScheduledTaskAction { param($Execute,$Argument) @{execute=$Execute;argument=$Argument} }
function New-ScheduledTaskTrigger { param([switch]$AtLogOn,$User,[switch]$AtStartup,[switch]$Once,$At) @{logon=[bool]$AtLogOn;user=$User;startup=[bool]$AtStartup;once=[bool]$Once} }
function New-ScheduledTaskPrincipal { param($UserId,$LogonType,$RunLevel) @{user=$UserId;logon=$LogonType;level=$RunLevel} }
function New-ScheduledTaskSettingsSet {
    param([switch]$StartWhenAvailable,$MultipleInstances,$ExecutionTimeLimit,$RestartCount,$RestartInterval)
    @{instances=$MultipleInstances;retry=$RestartCount;minutes=$RestartInterval.TotalMinutes}
}
function Register-ScheduledTask {
    param($TaskName,$Action,$Trigger,$Principal,$Settings,[switch]$Force,$User,$RunLevel)
    $script:scheduled += @{name=$TaskName;action=$Action;trigger=$Trigger;principal=$Principal;user=$User;settings=$Settings}
}
function Start-ScheduledTask { param($TaskName) $script:started=$TaskName }

$registered = Register-DevUserTask @{user='dev'}
Assert-Dev (-not $registered -and $scheduled.Count -eq 0) 'Bootstrap must wait for the RDP user.'
$script:hasAccount=$true
$registered = Register-DevUserTask @{user='dev'}
$task = $scheduled[0]
Assert-Dev ($registered -and $task.principal.user -eq 'test-sid' -and $task.principal.logon -eq 'Interactive') 'Task must run as the selected interactive user.'
Assert-Dev ($task.trigger[0].logon -and $task.trigger[1].once -and $task.action.argument -match 'configure_developer_tools\.ps1" -Mode Install') 'Wrong worker or trigger.'
Assert-Dev ($started -eq $task.name) 'An existing logon must get the same setup.'
Assert-Dev ($task.settings.retry -eq 3 -and $task.settings.minutes -eq 1) 'Failed installs must retry before the next sign-in.'
$script:hasAccount=$false
Register-DevMachineTask @{tools=@('chatgpt','python','node','rust','antigravity')}
Assert-Dev ($scheduled.Count -eq 1) 'User-only selections must not create a machine install.'
Register-DevMachineTask @{tools=@('git','node')}
$machineTask = $scheduled[1]
Assert-Dev ($machineTask.user -eq 'SYSTEM' -and $machineTask.action.argument -match ' -Mode Machine$') 'Wrong machine execution context.'
Assert-Dev ($machineTask.trigger[0].startup -and $machineTask.trigger[1].once -and $machineTask.settings.instances -eq 'IgnoreNew') 'Machine task needs a fallback and one worker at a time.'
Assert-Dev ($started -eq $machineTask.name) 'Git should start before the user is available.'

foreach ($id in @('vscode','antigravity','rust','go','php','git')) { & $realInstall $id }
Assert-Dev (($packages -join ',') -eq 'vscode.install,antigravity-ide,visualstudio2022-workload-vctools,rustup.install,golang,vcredist140,php,git.install') 'Incorrect package selection.'
Assert-Dev ($commands -contains 'rustup.exe default stable' -and $commands -contains 'php.exe --version') 'Language setup not verified.'
$script:client = $false
function Get-CimInstance { @{ProductType=if ($script:client) {1} else {3}} }
$work = Join-Path ([IO.Path]::GetTempPath()) ('rdp-dev-worker-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($work) | Out-Null
try {
    $script:attempts = @()
    $lock = Open-DevInstallLock $work
    try {
        $blocked = $false
        try { [IO.File]::Open((Join-Path $work 'install.lock'),'OpenOrCreate','ReadWrite','None').Dispose() }
        catch [IO.IOException] { $blocked = $true }
        Assert-Dev $blocked 'Two tasks could race when boot overlaps first logon.'
    } finally { $lock.Dispose() }
    (Open-DevInstallLock $work).Dispose()
    function Install-DevTool($Id) {
        $script:attempts += $Id
        if ($Id -eq 'git') { Write-Output 'Test package progress' }
        if ($Id -eq 'node' -and @($script:attempts | Where-Object { $_ -eq 'node' }).Count -eq 1) { throw 'simulated temporary failure' }
    }
    $config = @{tools=@('node','git','chatgpt')}
    $machineResult = Install-DevSelection $config $work -Machine
    Assert-Dev ($machineResult -is [bool] -and $machineResult) 'Package output affected the installation result.'
    Assert-Dev (($attempts -join ',') -eq 'git') 'Preinstall must only run selected machine-wide tools.'
    Assert-Dev (-not (Install-DevSelection $config $work)) 'A failed tool was reported complete.'
    Assert-Dev ((Test-Path (Join-Path $work 'git.done')) -and -not (Test-Path (Join-Path $work 'node.done'))) 'Failure isolation did not work.'
    Assert-Dev (Install-DevSelection $config $work) 'A failed tool could not resume.'
    Assert-Dev (($attempts -join ',') -eq 'git,node,node') 'A completed tool was installed again or desktop-only app ran on Server.'
    $script:client = $true
    Assert-Dev (Install-DevSelection $config $work) 'Desktop app failed to run in a client OS.'
    Assert-Dev (($attempts -join ',') -eq 'git,node,node,chatgpt') 'Unexpected tools installed.'
    $all = @{tools=@('rust','antigravity','go','node','vscode','php','chatgpt','python','git')}
    $fresh = Join-Path $work 'fresh'
    [IO.Directory]::CreateDirectory($fresh) | Out-Null
    $script:attempts = @()
    Assert-Dev (Install-DevSelection $all $fresh -Machine) 'Failed to install all system packages.'
    Assert-Dev (($attempts -join ',') -eq 'git,vscode,go,php') 'Unexpected early installation order or scope.'
    Assert-Dev (-not (Install-DevSelection $all $fresh)) 'A temporary install failure must trigger a retry.'
    Assert-Dev (($attempts -join ',') -eq 'git,vscode,go,php,node,python,antigravity,chatgpt,rust') 'Large builds should not block Git or other languages.'
    Assert-Dev (Install-DevSelection $all $fresh) 'Retry failed.'
    Assert-Dev ($attempts.Count -eq 10 -and $attempts[-1] -eq 'node') 'Retry touched successful tools.'
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ($resolved -eq [IO.Path]::GetFullPath($work) -and (Split-Path $resolved -Leaf) -match '^rdp-dev-worker-test-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Output 'PASS user scheduling, package mapping, edition support and isolated retries.'
