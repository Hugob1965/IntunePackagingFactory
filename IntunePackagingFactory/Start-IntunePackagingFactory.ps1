[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$app = Join-Path $root 'IntunePackagingFactory.ps1'

if (-not (Test-Path -LiteralPath $app -PathType Leaf)) {
    [Console]::Error.WriteLine("Application script not found: $app")
    exit 1
}

if ($PSVersionTable.PSVersion.Major -lt 5 -or $PSVersionTable.PSEdition -eq 'Core') {
    Write-Warning 'Windows PowerShell 5.1 is recommended. This app uses Windows Forms and Windows Installer COM.'
}

& $app
