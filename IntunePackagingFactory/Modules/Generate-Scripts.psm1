function New-IntuneInstallScripts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })][string]$SourceFolder,
        [Parameter(Mandatory)][string]$InstallCommand,
        [Parameter(Mandatory)][string]$UninstallCommand,
        [Parameter(Mandatory)][string]$OutputFolder,
        [ValidateSet('MSI','EXE')][string]$InstallerType = 'MSI',
        [string]$ProductCode,
        [string]$ProductVersion,
        [string]$DetectionPath,
        [string]$DetectionFile
    )

    $source = (Resolve-Path -LiteralPath $SourceFolder -ErrorAction Stop).ProviderPath
    if (-not (Test-Path -LiteralPath $OutputFolder -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $OutputFolder -Force -ErrorAction Stop)
    }
    $output = (Resolve-Path -LiteralPath $OutputFolder -ErrorAction Stop).ProviderPath

    $parseCommand = {
        param([string]$CommandLine)
        $match = [regex]::Match($CommandLine, '^\s*(?:"(?<exe>[^"]+)"|(?<exe>\S+))(?:\s+(?<args>.*))?$')
        if (-not $match.Success) { throw "Invalid command line: $CommandLine" }
        @($match.Groups['exe'].Value, $match.Groups['args'].Value)
    }

    $installParts = & $parseCommand $InstallCommand
    $uninstallParts = & $parseCommand $UninstallCommand

    $installScript = @"
`$ErrorActionPreference = 'Stop'
`$SourcePath = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$process = Start-Process -FilePath '$($installParts[0].Replace("'", "''"))' -ArgumentList '$($installParts[1].Replace("'", "''"))' -WorkingDirectory `$SourcePath -Wait -PassThru
if (`$process.ExitCode -notin @(0, 3010)) {
    throw "Installer failed with exit code `$(`$process.ExitCode)."
}
exit 0
"@

    $uninstallScript = @"
`$ErrorActionPreference = 'Stop'
`$process = Start-Process -FilePath '$($uninstallParts[0].Replace("'", "''"))' -ArgumentList '$($uninstallParts[1].Replace("'", "''"))' -Wait -PassThru
if (`$process.ExitCode -notin @(0, 3010, 1605, 1614)) {
    throw "Uninstaller failed with exit code `$(`$process.ExitCode)."
}
exit 0
"@

    if ($InstallerType -eq 'MSI' -and -not [string]::IsNullOrWhiteSpace($ProductCode)) {
        $escapedCode = $ProductCode.Replace("'", "''")
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$productCode = '$escapedCode'
`$installed = `$false
foreach (`$root in @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
    if (Test-Path -LiteralPath `$root) {
        foreach (`$key in Get-ChildItem -LiteralPath `$root -ErrorAction SilentlyContinue) {
            if ((`$key.PSChildName -replace '[{}]', '') -ieq (`$productCode -replace '[{}]', '')) {
                `$installed = `$true
                break
            }
        }
    }
    if (`$installed) { break }
}
if (`$installed) { exit 0 }
exit 1
"@
    }
    elseif (-not [string]::IsNullOrWhiteSpace($DetectionPath) -and -not [string]::IsNullOrWhiteSpace($DetectionFile)) {
        $escapedPath = $DetectionPath.Replace("'", "''")
        $escapedFile = $DetectionFile.Replace("'", "''")
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$path = '$escapedPath'
`$file = Join-Path `$path '$escapedFile'
if (Test-Path -LiteralPath `$file -PathType Leaf) { exit 0 }
exit 1
"@
    }
    else {
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
# Add a package-specific detection test before deployment.
exit 1
"@
    }

    $installPath = Join-Path $output 'Install.ps1'
    $uninstallPath = Join-Path $output 'Uninstall.ps1'
    $detectPath = Join-Path $output 'Detect.ps1'

    Set-Content -LiteralPath $installPath -Value $installScript -Encoding UTF8 -ErrorAction Stop
    Set-Content -LiteralPath $uninstallPath -Value $uninstallScript -Encoding UTF8 -ErrorAction Stop
    Set-Content -LiteralPath $detectPath -Value $detectScript -Encoding UTF8 -ErrorAction Stop

    [PSCustomObject]@{
        InstallScript   = $installPath
        UninstallScript = $uninstallPath
        DetectScript    = $detectPath
        SourceFolder    = $source
    }
}

Export-ModuleMember -Function New-IntuneInstallScripts
