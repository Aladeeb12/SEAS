[CmdletBinding()]
param(
    [string]$DisplayName = "SEAS OMR"
)

$ErrorActionPreference = "Stop"

$roots = @(
    "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
    "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall",
    "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall"
)

$matches = foreach ($root in $roots) {
    if (Test-Path -LiteralPath $root) {
        foreach ($key in Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue) {
            $item = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
            if ($item.DisplayName -eq $DisplayName) {
                [pscustomobject]@{
                    RegistryHive       = $root
                    RegistryKey        = $key.PSChildName
                    DisplayName        = $item.DisplayName
                    DisplayVersion     = $item.DisplayVersion
                    Publisher          = $item.Publisher
                    InstallLocation    = $item.InstallLocation
                    InnoSetupAppPath   = $item.'Inno Setup: App Path'
                    UninstallString    = $item.UninstallString
                    QuietUninstall     = $item.QuietUninstallString
                }
            }
        }
    }
}

if (@($matches).Count -eq 0) {
    Write-Host "No installed '$DisplayName' entry was found."
    exit 0
}

$matches | Format-List
if (@($matches).Count -gt 1) {
    Write-Warning "More than one Add/Remove Programs entry exists. Preserve this output before installing the new version."
}

Write-Host "The RegistryKey above is the exact uninstall key used by Windows. For Inno Setup entries, its suffix before _is1 identifies the AppId used by that installed build."
