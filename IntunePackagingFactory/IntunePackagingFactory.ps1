[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$modulesPath = Join-Path $scriptRoot 'Modules'

Import-Module (Join-Path $modulesPath 'Analyze-Package.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $modulesPath 'Generate-Scripts.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $modulesPath 'Build-IntuneWin.psm1') -Force -ErrorAction Stop

if ($Host.Name -match 'ConsoleHost') { Clear-Host }
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host ' Intune Packaging Factory v0.3' -ForegroundColor White
Write-Host "==========================================`n" -ForegroundColor Cyan

if ($env:OS -ne 'Windows_NT') {
    throw 'The folder picker and Windows Installer metadata reader require Windows PowerShell on Windows.'
}
Add-Type -AssemblyName System.Windows.Forms
$owner = New-Object System.Windows.Forms.Form
$owner.TopMost = $true
$owner.StartPosition = 'CenterScreen'
$owner.WindowState = 'Minimized'
$owner.ShowInTaskbar = $false
$owner.Show() | Out-Null

try {
    $folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $folderDialog.Description = 'Select package folder'
    $folderDialog.ShowNewFolderButton = $false
    $result = $folderDialog.ShowDialog($owner)
    if ($result -ne [System.Windows.Forms.DialogResult]::OK) {
        Write-Host "`nNo package selected." -ForegroundColor Yellow
        return
    }

    $packageFolder = $folderDialog.SelectedPath
    Write-Host "`nSelected Package:`n$packageFolder`n" -ForegroundColor Green
    $package = Analyze-Package -PackagePath $packageFolder

    Write-Host '==========================================' -ForegroundColor Cyan
    Write-Host ' Application Information' -ForegroundColor White
    Write-Host '==========================================' -ForegroundColor Cyan
    Write-Host ('Name           : {0}' -f $(if ($package.ProductName) { $package.ProductName } else { 'Not found' }))
    Write-Host ('Version        : {0}' -f $(if ($package.ProductVersion) { $package.ProductVersion } else { 'Not found' }))
    Write-Host ('Publisher      : {0}' -f $(if ($package.Manufacturer) { $package.Manufacturer } else { 'Not found' }))
    Write-Host ('Installer Type : {0}' -f $package.InstallerType)
    Write-Host ('Product Code   : {0}' -f $(if ($package.ProductCode) { $package.ProductCode } else { 'Not available (EXE or missing MSI property)' }))
    Write-Host ('Primary File   : {0}' -f $(if ($package.PrimaryFile) { $package.PrimaryFile } else { 'Not found' }))
    Write-Host "`nFile counts:"
    Write-Host ('  MSI: {0}   EXE: {1}   MST: {2}   MSP: {3}' -f $package.MSI_Count, $package.EXE_Count, $package.MST_Count, $package.MSP_Count)

    if ($package.Warnings.Count -gt 0) {
        Write-Host "`nWarnings:" -ForegroundColor Yellow
        foreach ($warning in $package.Warnings) { Write-Host " - $warning" -ForegroundColor Yellow }
    }
    Write-Host "`nAnalysis complete.`n" -ForegroundColor Green
}
finally {
    $owner.Dispose()
}
