[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

$packageRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$candidates = @(
    (Join-Path $packageRoot 'IntunePackagingFactory.ps1'),
    (Join-Path $packageRoot 'IntunePackagingFactory\IntunePackagingFactory.ps1')
)
$app = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if (-not $app) { throw "Could not locate IntunePackagingFactory.ps1 under '$packageRoot'." }

# Fix the invalid Point constructor from the earlier GUI build. Back up the
# original once so this launcher is safe to run again.
$source = Get-Content -LiteralPath $app -Raw -ErrorAction Stop
$broken = 'New-Object System.Drawing.Point($x,$Y - 3)'
$fixed = '[System.Drawing.Point]::new([int]$x, ([int]$Y - 3))'
if ($source.Contains($broken)) {
    $backup = "$app.pre-opSubtraction.bak"
    if (-not (Test-Path -LiteralPath $backup)) {
        Copy-Item -LiteralPath $app -Destination $backup -ErrorAction Stop
    }
    $source = $source.Replace($broken, $fixed)
    Set-Content -LiteralPath $app -Value $source -Encoding UTF8 -ErrorAction Stop
}

Write-Host "Starting Intune Packaging Factory: $app" -ForegroundColor Cyan
& $app
