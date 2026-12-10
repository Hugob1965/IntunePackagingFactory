# IntunePackagingFactory

PowerShell-based helper for analyzing application source folders as part of SCCM-to-Intune migration.

## Requirements

- Windows 10/11 or Windows Server with Windows Installer available.
- Windows PowerShell 5.1 (recommended for the Windows Forms picker and Windows Installer COM automation).
- `IntuneWinAppUtil.exe` is included under `IntunePackagingFactory/Tools` for future packaging integration.

## Run the package scan

Start PowerShell, change into the repository directory if desired, then run:

```powershell
.\IntunePackagingFactory\IntunePackagingFactory.ps1
```

The script loads modules relative to its own location, so it can also be started from a different current directory. Select the application source folder in the dialog. For an MSI package the scanner reads ProductName, ProductVersion, Manufacturer, and ProductCode from the MSI Property table. For EXE installers it displays embedded Windows version-resource metadata when available. It reports when metadata is missing or could not be read, rather than silently hiding the problem.

When a folder contains multiple MSI files, the scan prefers an MSI located directly in the selected folder; otherwise it selects the alphabetically first MSI path and warns which one was used. Review this selection for multi-product source folders.

## Modules

- `Modules/Analyze-Package.psm1` scans MSI/EXE/MST/MSP files and extracts metadata.
- `Modules/Generate-Scripts.psm1` exports `New-IntuneInstallScripts`. Supply explicit install and uninstall command lines; vendor-specific EXE switches are not guessed. Example:

```powershell
Import-Module .\IntunePackagingFactory\Modules\Generate-Scripts.psm1 -Force
New-IntuneInstallScripts `
  -SourceFolder 'C:\Packages\App' `
  -InstallCommand 'msiexec.exe /i "Example.msi" /qn /norestart' `
  -UninstallCommand 'msiexec.exe /x {PRODUCT-CODE} /qn /norestart' `
  -OutputFolder 'C:\Packages\App\IntuneScripts'
```

The generated scripts check installer exit codes and use the package source as the install working directory. Review and test generated install/uninstall commands in a test environment before deployment.

- `Modules/Build-IntuneWin.psm1` is currently a placeholder; `.intunewin` creation is not implemented yet.

## Troubleshooting missing MSI metadata

The MSI reader uses the Windows Installer COM API in read-only mode. If metadata is still missing, check the warnings printed by the scan, confirm that the selected MSI is the actual application installer, and try running the scan from 64-bit Windows PowerShell 5.1. Some MSI files intentionally omit one or more standard properties.
