[CmdletBinding()]
param()

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$app = Join-Path $root 'IntunePackagingFactory-Local.ps1'

if (-not (Test-Path -LiteralPath $app -PathType Leaf)) {
    throw "Intune Packaging Factory file not found: $app"
}

& $app
