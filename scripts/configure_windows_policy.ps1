param(
    [switch]$DisableWindowsUpdate,
    [switch]$DisableCrashReboot,
    [switch]$Restore,
    [switch]$Unattended
)

# Documented Windows policies; no services, scheduled tasks or antivirus settings are disabled.
# https://learn.microsoft.com/windows/deployment/update/waas-wu-settings
# https://learn.microsoft.com/troubleshoot/windows-client/performance/configure-system-failure-and-recovery-options

function Set-RdpWindowsPolicy {
    param(
        [bool]$Updates,
        [bool]$Crash,
        [switch]$Restore,
        [string]$BackupPath,
        [string]$UpdateKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU',
        [string]$CrashKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'
    )
    $known = @(
        [pscustomobject]@{ Path=$UpdateKey; Name='NoAutoUpdate'; Value=1; Selected=$Updates },
        [pscustomobject]@{ Path=$CrashKey; Name='AutoReboot'; Value=0; Selected=$Crash }
    )
    $backup = @()
    if (Test-Path -LiteralPath $BackupPath) {
        $saved = Get-Content -LiteralPath $BackupPath -Raw | ConvertFrom-Json
        if ($saved.Version -ne 1 -or $null -eq $saved.Entries) { throw 'Format backup tidak dikenal.' }
        $backup = @($saved.Entries)
        # Restore only the two known settings, even if the backup was modified.
        foreach ($entry in $backup) {
            if (-not ($known | Where-Object { $_.Path -eq $entry.Path -and $_.Name -eq $entry.Name })) {
                throw 'Backup berisi pengaturan yang tidak dikenal.'
            }
        }
    }
    if ($Restore) {
        if (-not (Test-Path -LiteralPath $BackupPath)) { throw 'Backup pengaturan belum tersedia.' }
        foreach ($entry in $backup) {
            if ($entry.Exists) {
                if (-not (Test-Path -LiteralPath $entry.Path)) { New-Item -Path $entry.Path -Force | Out-Null }
                New-ItemProperty -LiteralPath $entry.Path -Name $entry.Name -PropertyType $entry.Kind -Value $entry.Value -Force | Out-Null
            } elseif (Test-Path -LiteralPath $entry.Path) {
                if ((Get-Item -LiteralPath $entry.Path).GetValueNames() -contains $entry.Name) {
                    Remove-ItemProperty -LiteralPath $entry.Path -Name $entry.Name -ErrorAction Stop
                }
            }
        }
        Write-Host '[OK] Pengaturan Windows sebelum perubahan telah dipulihkan.'
        return
    }
    $selected = @($known | Where-Object Selected)
    if ($selected.Count -eq 0) { throw 'Pilih -DisableWindowsUpdate atau -DisableCrashReboot; gunakan -Restore untuk memulihkan.' }
    # Save the original value once; rerunning must not replace it with our own value.
    foreach ($setting in $selected) {
        if ($backup | Where-Object { $_.Path -eq $setting.Path -and $_.Name -eq $setting.Name }) { continue }
        $key = if (Test-Path -LiteralPath $setting.Path) { Get-Item -LiteralPath $setting.Path } else { $null }
        $exists = $key -and ($key.GetValueNames() -contains $setting.Name)
        $backup += [pscustomobject]@{
            Path=$setting.Path; Name=$setting.Name; Exists=[bool]$exists
            Kind=$(if ($exists) { $key.GetValueKind($setting.Name).ToString() } else { 'DWord' })
            Value=$(if ($exists) { $key.GetValue($setting.Name) } else { $null })
        }
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $BackupPath) -Force | Out-Null
    [pscustomobject]@{ Version=1; Entries=@($backup) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $BackupPath -Encoding UTF8
    foreach ($setting in $selected) {
        if (-not (Test-Path -LiteralPath $setting.Path)) { New-Item -Path $setting.Path -Force | Out-Null }
        New-ItemProperty -LiteralPath $setting.Path -Name $setting.Name -PropertyType DWord -Value $setting.Value -Force | Out-Null
        if ((Get-ItemPropertyValue -LiteralPath $setting.Path -Name $setting.Name) -ne $setting.Value) { throw "Verifikasi $($setting.Name) gagal." }
    }
    if ($Updates) { Write-Host '[OK] Windows Update otomatis dinonaktifkan. Jalankan pembaruan keamanan secara manual.' }
    if ($Crash) { Write-Host '[OK] Restart otomatis setelah crash dinonaktifkan. VPS dapat berhenti di BSOD sampai direstart manual.' }
    Write-Host 'Restart yang sudah tertunda, restart aplikasi, dan restart dari provider tetap mungkin terjadi.'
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
            Set-RdpWindowsPolicy -Updates $DisableWindowsUpdate.IsPresent -Crash $DisableCrashReboot.IsPresent -Restore:$Restore `
                -BackupPath (Join-Path $directory 'windows-policy-backup.json')
        } finally { Stop-Transcript | Out-Null }
    } catch {
        Write-Error "Konfigurasi Windows gagal: $_" -ErrorAction Continue
        exit 1
    }
}
