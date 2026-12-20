# All licensing APIs are test doubles. Never activate the test machine.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\activate_windows_pro.ps1')
$path = Join-Path ([IO.Path]::GetTempPath()) ('rdp-pro-test-' + [guid]::NewGuid().ToString('N') + '.key')
$sample = 'AAAAA-BBBBB-CCCCC-DDDDD-EEEEE'
function Get-CimInstance($ClassName, $Filter, $OperationTimeoutSec) {
    switch ($ClassName) {
        'Win32_OperatingSystem' { return $script:os }
        'SoftwareLicensingService' { return @{ID='service'} }
        'SoftwareLicensingProduct' {
            if ($Filter -notmatch "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f'") { throw 'Wrong application' }
            @{ID='addon';LicenseIsAddon=$true;LicenseStatus=1;PartialProductKey='EEEEE'}
            @{ID='base';LicenseStatus=$script:status;PartialProductKey=$script:suffix}
        }
        default { throw 'Unexpected class' }
    }
}
function Invoke-CimMethod($InputObject, $MethodName, $Arguments, $OperationTimeoutSec) {
    $script:calls += $MethodName
    if ([IO.File]::Exists($path)) { throw 'Key file was not deleted first' }
    if ($MethodName -eq 'InstallProductKey') {
        if ($InputObject.ID -ne 'service' -or $Arguments.ProductKey -ne $sample) { throw 'Wrong arguments' }
        if ($script:scenario -eq 'error') { throw "Private details $sample" }
        if ($script:scenario -eq 'rejected') { return @{ReturnValue=5} }
        if ($script:scenario -ne 'mismatch') { $script:suffix='EEEEE' }
    } elseif ($MethodName -eq 'Activate' -and $InputObject.ID -eq 'base') {
        if ($script:scenario -eq 'success') { $script:status=1 }
    } else { throw 'Wrong license target' }
    return @{ReturnValue=0}
}
function Test-Activation($ScenarioName, $Expected, $Methods, $Key=$sample) {
    $script:scenario = $ScenarioName
    $script:calls = @()
    $script:status = [int]($ScenarioName -eq 'licensed')
    $script:suffix = 'XXXXX'
    [IO.File]::WriteAllText($path,$Key)
    $message = Invoke-WindowsProActivation $path
    if ([IO.File]::Exists($path)) { throw 'Private file retained' }
    if ($message -isnot [string] -or $message -notmatch $Expected -or $message.Contains($sample) -or $message.Contains('EEEEE')) {
        throw "Wrong or unsafe activation message for $ScenarioName"
    }
    if (($script:calls -join ',') -ne $Methods) { throw "Unexpected operations for $ScenarioName" }
}
try {
    foreach ($build in @(19045,26100)) {
        $script:os = @{ProductType=1;OperatingSystemSKU=48;BuildNumber=$build;Version="10.0.$build"}
        Test-Activation 'success' '^Windows Pro aktif\.$' 'InstallProductKey,Activate'
        Test-Activation 'licensed' 'sudah aktif' ''
        Test-Activation 'pending' 'belum terkonfirmasi' 'InstallProductKey,Activate'
        Test-Activation 'rejected' 'tidak menerima' 'InstallProductKey'
        Test-Activation 'mismatch' 'belum terkonfirmasi' 'InstallProductKey'
        Test-Activation 'error' 'belum berhasil' 'InstallProductKey'
        Test-Activation 'invalid' 'Format' '' 'invalid'
    }
    foreach ($sku in @(101,49,4)) {
        $script:os.OperatingSystemSKU = $sku
        Test-Activation 'unsupported' 'dilewati' ''
    }
    $script:os.OperatingSystemSKU = 48
    $script:os.ProductType = 3
    Test-Activation 'server' 'dilewati' ''
    $script:os.ProductType = 1
    $script:os.Version = '6.3.9600'
    Test-Activation 'legacy' 'dilewati' ''
    Write-Output 'PASS Windows 10/11 Pro, existing licenses, edition checks, activation results, key cleanup and redaction.'
} finally {
    if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
}
