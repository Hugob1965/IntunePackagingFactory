Clear-Host

Import-Module .\Modules\Analyze-Package.psm1 -Force
Import-Module .\Modules\Generate-Scripts.psm1 -Force
Import-Module .\Modules\Build-IntuneWin.psm1 -Force

Write-Host ""
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host " Intune Packaging Factory v0.2"
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

Add-Type -AssemblyName System.Windows.Forms

$Owner = New-Object System.Windows.Forms.Form
$Owner.TopMost = $true
$Owner.StartPosition = "CenterScreen"
$Owner.WindowState = "Minimized"
$Owner.ShowInTaskbar = $false

$Owner.Show()

$FolderDialog = New-Object System.Windows.Forms.FolderBrowserDialog
$FolderDialog.Description = "Select Package Folder"

$Result = $FolderDialog.ShowDialog($Owner)

if ($Result -ne [System.Windows.Forms.DialogResult]::OK)
{
    Write-Host ""
    Write-Host "No package selected." -ForegroundColor Red
    exit
}

$PackageFolder = $FolderDialog.SelectedPath

Write-Host ""
Write-Host "Selected Package:" -ForegroundColor Green
Write-Host $PackageFolder
Write-Host ""

$Package = Analyze-Package `
    -PackagePath $PackageFolder

Write-Host ""
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host " Application Information"
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host ("Name           : {0}" -f $Package.ProductName)
Write-Host ("Version        : {0}" -f $Package.ProductVersion)
Write-Host ("Publisher      : {0}" -f $Package.Manufacturer)
Write-Host ("Installer Type : {0}" -f $Package.InstallerType)

Write-Host ""

Write-Host ("MSI Count      : {0}" -f $Package.MSI_Count)
Write-Host ("EXE Count      : {0}" -f $Package.EXE_Count)
Write-Host ("MST Count      : {0}" -f $Package.MST_Count)
Write-Host ("MSP Count      : {0}" -f $Package.MSP_Count)

Write-Host ""

if ($Package.ProductCode)
{
    Write-Host ("Product Code   : {0}" -f $Package.ProductCode)
}

Write-Host ""
Write-Host "Analysis complete." -ForegroundColor Green
Write-Host ""