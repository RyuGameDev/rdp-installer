param(
    [switch]$DisableWindowsUpdate,
    [switch]$DisableCrashReboot,
    [switch]$DisableAccountLockout,
    [switch]$AutoApproveAdminPrompts,
    [switch]$RestoreAdminPrompts,
    [switch]$Restore,
    [switch]$Unattended
)

# Documented Windows policies; no services, scheduled tasks or antivirus settings are disabled.
# https://learn.microsoft.com/windows/deployment/update/waas-wu-settings
# https://learn.microsoft.com/troubleshoot/windows-client/performance/configure-system-failure-and-recovery-options
# https://learn.microsoft.com/windows/security/threat-protection/security-policy-settings/account-lockout-threshold
# https://learn.microsoft.com/windows/security/application-security/application-control/user-account-control/settings-and-configuration

function Invoke-RdpPolicyCommand([ValidateSet('secedit.exe','net.exe')]$Name, [string[]]$Arguments) {
    & "$env:SystemRoot\System32\$Name" @Arguments | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "$Name gagal dengan kode $LASTEXITCODE." }
}

function Get-RdpLockoutThreshold {
    # LockoutBadCount is language-independent, unlike the text printed by net accounts.
    $file = Join-Path ([IO.Path]::GetTempPath()) ('rdp-policy-' + [guid]::NewGuid().ToString('N') + '.inf')
    try {
        Invoke-RdpPolicyCommand 'secedit.exe' @('/export','/cfg',$file,'/areas','SECURITYPOLICY','/quiet')
        $policy = [IO.File]::ReadAllText($file)
        if ($policy -notmatch '(?m)^[ \t]*LockoutBadCount[ \t]*=[ \t]*([0-9]{1,3})[ \t]*\r?$') {
            throw 'Ambang penguncian akun lokal tidak terbaca.'
        }
        return [int]$Matches[1]
    } finally {
        [IO.File]::Delete($file)
    }
}

function Set-RdpLockoutThreshold([ValidateRange(0,999)][int]$Threshold) {
    if ((Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).ProductType -notin @(1,3)) {
        throw 'Pengaturan ini hanya berlaku pada mesin dengan akun lokal.'
    }
    Invoke-RdpPolicyCommand 'net.exe' @('accounts', "/lockoutthreshold:$Threshold")
    if ((Get-RdpLockoutThreshold) -ne $Threshold) { throw 'Verifikasi ambang penguncian akun gagal.' }
}

function Assert-RdpAdminPromptBackup($Entry) {
    if ($Entry.Exists -isnot [bool] -or $Entry.Kind -isnot [string] -or $Entry.Kind -ne 'DWord' -or
        ($Entry.Exists -and (($Entry.Value -isnot [int] -and $Entry.Value -isnot [long]) -or
        $Entry.Value -lt 0 -or $Entry.Value -gt 5)) -or
        (-not $Entry.Exists -and $null -ne $Entry.Value)) {
        throw 'Nilai cadangan persetujuan UAC tidak valid.'
    }
}

function Set-RdpWindowsPolicy {
    param(
        [bool]$Updates,
        [bool]$Crash,
        [switch]$DisableAccountLockout,
        [switch]$AutoApproveAdminPrompts,
        [switch]$RestoreAdminPrompts,
        [switch]$Restore,
        [string]$BackupPath,
        [string]$UpdateKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU',
        [string]$CrashKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'
    )
    # Only change the administrator prompt policy. Keep UAC and standard user policies intact.
    $adminKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    $adminName = 'ConsentPromptBehaviorAdmin'
    $known = @(
        [pscustomobject]@{ Path=$UpdateKey; Name='NoAutoUpdate'; Value=1; Selected=$Updates },
        [pscustomobject]@{ Path=$CrashKey; Name='AutoReboot'; Value=0; Selected=$Crash },
        [pscustomobject]@{ Path=$adminKey; Name=$adminName; Value=0; Selected=$AutoApproveAdminPrompts.IsPresent }
    )
    $backup = @()
    $originalThreshold = $null
    if (Test-Path -LiteralPath $BackupPath) {
        $saved = Get-Content -LiteralPath $BackupPath -Raw | ConvertFrom-Json
        if ($saved.Version -ne 1 -or $null -eq $saved.Entries) { throw 'Format backup tidak dikenal.' }
        $backup = @($saved.Entries)
        # Old backups contain only registry entries. Restore can only re-enable lockout.
        $originalThreshold = $saved.LockoutThreshold
        if ($null -ne $originalThreshold -and (
            ($originalThreshold -isnot [int] -and $originalThreshold -isnot [long]) -or
            $originalThreshold -lt 1 -or $originalThreshold -gt 999)) {
            throw 'Backup ambang penguncian akun tidak valid.'
        }
        foreach ($entry in $backup) {
            if ($entry.Path -isnot [string] -or $entry.Name -isnot [string] -or
                -not ($known | Where-Object { $_.Path -eq $entry.Path -and $_.Name -eq $entry.Name })) {
                throw 'Backup berisi pengaturan yang tidak dikenal.'
            }
            if ($entry.Name -eq $adminName) { Assert-RdpAdminPromptBackup $entry }
        }
    }
    if ($RestoreAdminPrompts) {
        if ($Restore -or $AutoApproveAdminPrompts -or $DisableAccountLockout -or $Updates -or $Crash) {
            throw 'Gunakan -RestoreAdminPrompts sendiri untuk memulihkan persetujuan UAC.'
        }
        $backup = @($backup | Where-Object { $_.Name -eq $adminName })
        if ($backup.Count -ne 1) { throw 'Cadangan persetujuan UAC belum tersedia atau tidak valid.' }
        $originalThreshold = $null
    }
    if ($Restore -or $RestoreAdminPrompts) {
        if (-not (Test-Path -LiteralPath $BackupPath)) { throw 'Backup pengaturan belum tersedia.' }
        foreach ($entry in $backup) {
            # Restoring a backup must never newly enable automatic approval.
            if ($entry.Name -eq $adminName -and $entry.Exists -and $entry.Value -eq 0) {
                Write-Host 'Persetujuan otomatis sudah aktif sebelum instalasi. Kebijakan UAC saat ini dipertahankan.'
                continue
            }
            if ($entry.Exists) {
                if (-not (Test-Path -LiteralPath $entry.Path)) { New-Item -Path $entry.Path -Force | Out-Null }
                New-ItemProperty -LiteralPath $entry.Path -Name $entry.Name -PropertyType $entry.Kind -Value $entry.Value -Force | Out-Null
            } elseif (Test-Path -LiteralPath $entry.Path) {
                if ((Get-Item -LiteralPath $entry.Path).GetValueNames() -contains $entry.Name) {
                    Remove-ItemProperty -LiteralPath $entry.Path -Name $entry.Name -ErrorAction Stop
                }
            }
        }
        if ($null -ne $originalThreshold) { Set-RdpLockoutThreshold $originalThreshold }
        if ($RestoreAdminPrompts) { Write-Host '[OK] Pemulihan persetujuan UAC selesai.' }
        else { Write-Host '[OK] Pengaturan Windows sebelum perubahan telah dipulihkan.' }
        return
    }
    $selected = @($known | Where-Object Selected)
    if ($selected.Count -eq 0 -and -not $DisableAccountLockout) { throw 'Pilih kebijakan yang ingin diubah atau gunakan -Restore.' }
    # Save the original value once; rerunning must not replace it with our own value.
    foreach ($setting in $selected) {
        if ($backup | Where-Object { $_.Path -eq $setting.Path -and $_.Name -eq $setting.Name }) { continue }
        $key = if (Test-Path -LiteralPath $setting.Path) { Get-Item -LiteralPath $setting.Path } else { $null }
        $exists = $key -and ($key.GetValueNames() -contains $setting.Name)
        $entry = [pscustomobject]@{
            Path=$setting.Path; Name=$setting.Name; Exists=[bool]$exists
            Kind=$(if ($exists) { $key.GetValueKind($setting.Name).ToString() } else { 'DWord' })
            Value=$(if ($exists) { $key.GetValue($setting.Name) } else { $null })
        }
        if ($entry.Name -eq $adminName) { Assert-RdpAdminPromptBackup $entry }
        $backup += $entry
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $BackupPath) -Force | Out-Null
    if ($DisableAccountLockout) {
        $currentThreshold = Get-RdpLockoutThreshold
        if ($currentThreshold -gt 0 -and $null -eq $originalThreshold) { $originalThreshold = $currentThreshold }
    }
    $record = [ordered]@{ Version=1; Entries=@($backup) }
    if ($null -ne $originalThreshold) { $record.LockoutThreshold = $originalThreshold }
    $record | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $BackupPath -Encoding UTF8 -ErrorAction Stop
    foreach ($setting in $selected) {
        if (-not (Test-Path -LiteralPath $setting.Path)) { New-Item -Path $setting.Path -Force | Out-Null }
        New-ItemProperty -LiteralPath $setting.Path -Name $setting.Name -PropertyType DWord -Value $setting.Value -Force | Out-Null
        if ((Get-ItemPropertyValue -LiteralPath $setting.Path -Name $setting.Name) -ne $setting.Value) { throw "Verifikasi $($setting.Name) gagal." }
    }
    if ($Updates) { Write-Host '[OK] Windows Update otomatis dinonaktifkan. Jalankan pembaruan keamanan secara manual.' }
    if ($Crash) { Write-Host '[OK] Restart otomatis setelah crash dinonaktifkan. VPS dapat berhenti di BSOD sampai direstart manual.' }
    if ($AutoApproveAdminPrompts) { Write-Host '[OK] Persetujuan UAC otomatis berlaku untuk semua administrator di VPS ini.' }
    if ($Updates -or $Crash) { Write-Host 'Restart yang sudah tertunda, restart aplikasi, dan restart dari provider tetap mungkin terjadi.' }
    if ($DisableAccountLockout) {
        if ($currentThreshold -gt 0) { Set-RdpLockoutThreshold 0 }
        Write-Host '[OK] Penguncian otomatis setelah gagal login nonaktif untuk semua akun lokal.'
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Jalankan PowerShell sebagai Administrator.' }
        $directory = Join-Path $env:ProgramData 'RdpInstaller'
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        Start-Transcript -Path (Join-Path $directory 'windows-policy.log') -Append | Out-Null
        try {
            Set-RdpWindowsPolicy -Updates $DisableWindowsUpdate.IsPresent -Crash $DisableCrashReboot.IsPresent -DisableAccountLockout:$DisableAccountLockout -Restore:$Restore `
                -AutoApproveAdminPrompts:$AutoApproveAdminPrompts -RestoreAdminPrompts:$RestoreAdminPrompts `
                -BackupPath (Join-Path $directory 'windows-policy-backup.json')
        } finally { Stop-Transcript | Out-Null }
    } catch {
        Write-Error "Konfigurasi Windows gagal: $_" -ErrorAction Continue
        exit 1
    }
}
