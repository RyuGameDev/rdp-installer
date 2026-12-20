# Runs once on the target after network and RDP setup. Never pass a key on the command line.
param([switch]$Unattended)

function Get-WindowsBaseLicense {
    $filter = "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL"
    Get-CimInstance -ClassName SoftwareLicensingProduct -Filter $filter -OperationTimeoutSec 15 -ErrorAction Stop |
        Where-Object { -not $_.LicenseIsAddon }
}

function Invoke-WindowsProActivation([string]$KeyPath) {
    $ErrorActionPreference = 'Stop'
    try {
        try { $productKey = [IO.File]::ReadAllText($KeyPath).Trim() }
        finally { [IO.File]::Delete($KeyPath) }
        if ($productKey -cnotmatch '^(?:[A-Z0-9]{5}-){4}[A-Z0-9]{5}$') {
            return 'Format product key tidak sesuai.'
        }
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -OperationTimeoutSec 15
        # Client SKU 48 is Professional. Exclude Server, Home, Pro N and other SKUs.
        if ($os.ProductType -ne 1 -or $os.OperatingSystemSKU -ne 48 -or
            $os.Version -notlike '10.0.*' -or [int]$os.BuildNumber -lt 10240) {
            return 'Aktivasi dilewati. Edisi Windows bukan Windows 10/11 Pro.'
        }
        if (Get-WindowsBaseLicense | Where-Object { $_.LicenseStatus -eq 1 }) {
            return 'Windows sudah aktif. Lisensi yang ada dipertahankan.'
        }

        $service = Get-CimInstance -ClassName SoftwareLicensingService -OperationTimeoutSec 15
        $suffix = $productKey.Substring(24)
        $result = Invoke-CimMethod -InputObject $service -MethodName InstallProductKey -Arguments @{ProductKey=$productKey} -OperationTimeoutSec 30
        $productKey = $null
        if ($result.ReturnValue -ne 0) { return 'Windows tidak menerima product key. Periksa lisensi dan edisi Windows.' }
        $products = @(Get-WindowsBaseLicense | Where-Object { $_.PartialProductKey -eq $suffix })
        if ($products.Count -eq 1) {
            if ($products[0].LicenseStatus -eq 1) { return 'Windows Pro aktif.' }
            $result = Invoke-CimMethod -InputObject $products[0] -MethodName Activate -OperationTimeoutSec 45
            if ($result.ReturnValue -eq 0 -and (Get-WindowsBaseLicense | Where-Object {
                $_.ID -eq $products[0].ID -and $_.LicenseStatus -eq 1
            })) { return 'Windows Pro aktif.' }
        }
        return 'Product key terpasang. Aktivasi belum terkonfirmasi. Periksa Settings > Activation.'
    } catch {
        # Provider errors may contain arguments. Emit no raw exception or product details.
        return 'Aktivasi belum berhasil. Periksa koneksi dan lisensi di Settings > Activation.'
    } finally {
        $productKey = $null
    }
}

if ($Unattended) {
    # A failed activation must not interrupt RDP or other Windows startup scripts.
    Invoke-WindowsProActivation (Join-Path $PSScriptRoot 'rdp-windows-pro.key')
    exit 0
}
