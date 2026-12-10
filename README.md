# Intune Packaging Factory

PowerShell-based helper for preparing Win32 app packages for Microsoft Intune.

## Requirements

- Windows 10/11 or Windows Server
- Windows PowerShell 5.1
- `IntuneWinAppUtil.exe` under `IntunePackagingFactory/Tools`
- Windows Installer COM automation for MSI packages

## Start

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
& '.\IntunePackagingFactory\IntunePackagingFactory.ps1'
```

## GUI workflow

1. Select a source package folder.
2. Select an output folder.
3. Review or change the detected app name, version, publisher, installer commands and product code.
4. Choose detection, install, uninstall and IntuneWin/JSON output options.
5. Optionally enter or browse for an icon.
6. Press **Process Package**.

The tool generates:

- `Install.ps1`
- `Uninstall.ps1`
- `Detect.ps1`
- `App.intunewin` content
- `IntuneImport.json`, containing Graph-style Win32 app metadata and detection rules
- An icon copy when an icon can be found locally or downloaded

The JSON is prepared for a later Microsoft Graph import and is not assigned or uploaded automatically.
