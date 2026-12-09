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
function New-ScheduledTaskTrigger { param([switch]$AtLogOn,$User) @{logon=[bool]$AtLogOn;user=$User} }
function New-ScheduledTaskPrincipal { param($UserId,$LogonType,$RunLevel) @{user=$UserId;logon=$LogonType;level=$RunLevel} }
function New-ScheduledTaskSettingsSet { param([switch]$StartWhenAvailable,$MultipleInstances,$ExecutionTimeLimit) @{} }
function Register-ScheduledTask { param($TaskName,$Action,$Trigger,$Principal,$Settings,[switch]$Force) $script:scheduled += @{name=$TaskName;action=$Action;trigger=$Trigger;principal=$Principal} }
function Start-ScheduledTask { param($TaskName) $script:started=$TaskName }

$registered = Register-DevUserTask @{user='dev'}
Assert-Dev (-not $registered -and $scheduled.Count -eq 0) 'Bootstrap must wait for the RDP user.'
$script:hasAccount=$true
$registered = Register-DevUserTask @{user='dev'}
$task = $scheduled[0]
Assert-Dev ($registered -and $task.principal.user -eq 'test-sid' -and $task.principal.logon -eq 'Interactive') 'Task must run as the selected interactive user.'
Assert-Dev ($task.trigger.logon -and $task.action.argument -match 'configure_developer_tools\.ps1" -Mode Install') 'Wrong worker or trigger.'
Assert-Dev ($started -eq $task.name) 'An existing logon must get the same setup.'

foreach ($id in @('vscode','antigravity','rust','go','php','git')) { & $realInstall $id }
Assert-Dev (($packages -join ',') -eq 'vscode.install,antigravity-ide,visualstudio2022-workload-vctools,rustup.install,golang,vcredist140,php,git.install') 'Incorrect package selection.'
Assert-Dev ($commands -contains 'rustup.exe default stable' -and $commands -contains 'php.exe --version') 'Language setup not verified.'
$script:client = $false
function Get-CimInstance { @{ProductType=if ($script:client) {1} else {3}} }
$work = Join-Path ([IO.Path]::GetTempPath()) ('rdp-dev-worker-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($work) | Out-Null
try {
    $script:attempts = @()
    function Install-DevTool($Id) {
        $script:attempts += $Id
        if ($Id -eq 'node' -and @($script:attempts | Where-Object { $_ -eq 'node' }).Count -eq 1) { throw 'simulated temporary failure' }
    }
    $config = @{tools=@('node','git','chatgpt')}
    Assert-Dev (-not (Install-DevSelection $config $work)) 'A failed tool was reported complete.'
    Assert-Dev ((Test-Path (Join-Path $work 'git.done')) -and -not (Test-Path (Join-Path $work 'node.done'))) 'Failure isolation did not work.'
    Assert-Dev (Install-DevSelection $config $work) 'A failed tool could not resume.'
    Assert-Dev (($attempts -join ',') -eq 'node,git,node') 'A completed tool was installed again or desktop-only app ran on Server.'
    $script:client = $true
    Assert-Dev (Install-DevSelection $config $work) 'Desktop app failed to run in a client OS.'
    Assert-Dev (($attempts -join ',') -eq 'node,git,node,chatgpt') 'Unexpected tools installed.'
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ($resolved -eq [IO.Path]::GetFullPath($work) -and (Split-Path $resolved -Leaf) -match '^rdp-dev-worker-test-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Output 'PASS user scheduling, package mapping, edition support and isolated retries.'
