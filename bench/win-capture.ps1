# Windows evidence capture for the Round 1 bench (test T2: licensed 4K path).
# Read-only: records system, firmware, CPU/SGX, GPU, optical drives, and any
# installed CyberLink or other disc-player software. Touches no disc content.
#
# Usage (PowerShell): .\win-capture.ps1 -Out C:\bench\runs\2026-11-23

param([Parameter(Mandatory = $true)][string]$Out)

$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$f = Join-Path $Out 'win-env.txt'

function Section($title, [scriptblock]$body) {
    "`n=== $title" | Out-File -FilePath $f -Append -Encoding utf8
    try { & $body | Format-List | Out-String -Width 200 | Out-File -FilePath $f -Append -Encoding utf8 }
    catch { "ERROR: $_" | Out-File -FilePath $f -Append -Encoding utf8 }
}

"captured_utc: $((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))" | Out-File -FilePath $f -Encoding utf8

Section 'Windows' { Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' |
    Select-Object ProductName, DisplayVersion, EditionID, CurrentBuild, UBR, InstallationType }
Section 'Computer' { Get-CimInstance Win32_ComputerSystem | Select-Object Manufacturer, Model, SystemType }
Section 'BIOS' { Get-CimInstance Win32_BIOS | Select-Object Manufacturer, SMBIOSBIOSVersion, ReleaseDate }
Section 'Firmware and Secure Boot' {
    [pscustomobject]@{
        FirmwareType = $env:firmware_type
        SecureBoot   = try { Confirm-SecureBootUEFI } catch { "unavailable: $($_.Exception.Message)" }
    }
}
Section 'CPU' { Get-CimInstance Win32_Processor | Select-Object Name, Manufacturer, NumberOfCores, ProcessorId }
Section 'SGX devices (PnP)' {
    $d = Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'Software Guard|SGX' }
    if ($d) { $d | Select-Object FriendlyName, Status, InstanceId } else { [pscustomobject]@{ Result = 'no SGX device present' } }
}
Section 'GPU' { Get-CimInstance Win32_VideoController | Select-Object Name, DriverVersion, CurrentHorizontalResolution, CurrentVerticalResolution }
Section 'Optical drives' { Get-CimInstance Win32_CDROMDrive | Select-Object Name, Drive, MediaLoaded, VolumeName, MediaType, PNPDeviceID }
Section 'Installed disc-player software' {
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $apps = Get-ItemProperty $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match 'PowerDVD|CyberLink|WinDVD|Corel|Leawo|Macgo|DVDFab|AnyDVD|MakeMKV|VLC|Blu-ray' } |
        Select-Object DisplayName, DisplayVersion, Publisher, InstallDate
    if ($apps) { $apps } else { [pscustomobject]@{ Result = 'none found' } }
}

Get-ChildItem -Path $Out -File | Where-Object Name -ne 'SHA256SUMS.txt' |
    Get-FileHash -Algorithm SHA256 | ForEach-Object { "$($_.Hash.ToLower())  $(Split-Path $_.Path -Leaf)" } |
    Out-File -FilePath (Join-Path $Out 'SHA256SUMS.txt') -Encoding ascii
"written $f"
