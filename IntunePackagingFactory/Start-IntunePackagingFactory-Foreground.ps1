[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ForegroundWindow {
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    public static extern bool BringWindowToTop(IntPtr hWnd);
}
'@

$appRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$appScript = Join-Path $appRoot 'IntunePackagingFactory-Local.ps1'

if (-not (Test-Path -LiteralPath $appScript -PathType Leaf)) {
    throw "Local application not found: $appScript"
}

$arguments = '-NoProfile -ExecutionPolicy Bypass -STA -File "{0}"' -f $appScript
$process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -PassThru

$targetWindow = $null
for ($attempt = 0; $attempt -lt 100; $attempt++) {
    Start-Sleep -Milliseconds 100

    $window = Get-Process -Id $process.Id -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if ($null -ne $window -and $window.MainWindowHandle -ne [IntPtr]::Zero) {
        $targetWindow = $window.MainWindowHandle
        [void][ForegroundWindow]::ShowWindow($targetWindow, 3)
        [void][ForegroundWindow]::BringWindowToTop($targetWindow)
        [void][ForegroundWindow]::SetForegroundWindow($targetWindow)
        break
    }
}

if ($null -eq $targetWindow) {
    throw 'The Intune Packaging Factory window could not be brought to the foreground.'
}

Wait-Process -Id $process.Id -ErrorAction SilentlyContinue
