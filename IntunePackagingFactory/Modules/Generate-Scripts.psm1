function New-IntuneInstallScripts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
        [string]$SourceFolder,

        [Parameter(Mandatory)]
        [string]$InstallCommand,

        [Parameter(Mandatory)]
        [string]$UninstallCommand,

        [Parameter(Mandatory)]
        [string]$OutputFolder
    )

    $source = (Resolve-Path -LiteralPath $SourceFolder -ErrorAction Stop).ProviderPath
    if (-not (Test-Path -LiteralPath $OutputFolder -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $OutputFolder -Force -ErrorAction Stop)
    }
    $output = (Resolve-Path -LiteralPath $OutputFolder -ErrorAction Stop).ProviderPath

    # Commands are supplied explicitly: the tool must not guess vendor-specific EXE switches.
    $installScript = @'
$ErrorActionPreference = 'Stop'
$SourcePath = Split-Path -Parent $MyInvocation.MyCommand.Path
$InstallCommand = __INSTALL_COMMAND__
$InstallArguments = __INSTALL_ARGUMENTS__
$process = Start-Process -FilePath $InstallCommand -ArgumentList $InstallArguments -WorkingDirectory $SourcePath -Wait -PassThru
if ($process.ExitCode -notin @(0, 3010)) { throw "Installer failed with exit code $($process.ExitCode)." }
exit $process.ExitCode
'@
    $uninstallScript = @'
$ErrorActionPreference = 'Stop'
$UninstallCommand = __UNINSTALL_COMMAND__
$UninstallArguments = __UNINSTALL_ARGUMENTS__
$process = Start-Process -FilePath $UninstallCommand -ArgumentList $UninstallArguments -Wait -PassThru
if ($process.ExitCode -notin @(0, 3010, 1605, 1614)) { throw "Uninstaller failed with exit code $($process.ExitCode)." }
exit $process.ExitCode
'@

    # Accept a command line and split its executable from arguments without evaluating it.
    $parseCommand = {
        param([string]$CommandLine)
        $match = [regex]::Match($CommandLine, '^\s*(?:"(?<exe>[^"]+)"|(?<exe>\S+))(?:\s+(?<args>.*))?$')
        if (-not $match.Success) { throw "Invalid command line: $CommandLine" }
        return @($match.Groups['exe'].Value, $match.Groups['args'].Value)
    }
    $installParts = & $parseCommand $InstallCommand
    $uninstallParts = & $parseCommand $UninstallCommand
    $installScript = $installScript.Replace('__INSTALL_COMMAND__', (ConvertTo-Json -InputObject $installParts[0] -Compress))
    $installScript = $installScript.Replace('__INSTALL_ARGUMENTS__', (ConvertTo-Json -InputObject $installParts[1] -Compress))
    $uninstallScript = $uninstallScript.Replace('__UNINSTALL_COMMAND__', (ConvertTo-Json -InputObject $uninstallParts[0] -Compress))
    $uninstallScript = $uninstallScript.Replace('__UNINSTALL_ARGUMENTS__', (ConvertTo-Json -InputObject $uninstallParts[1] -Compress))

    $installPath = Join-Path $output 'Install.ps1'
    $uninstallPath = Join-Path $output 'Uninstall.ps1'
    Set-Content -LiteralPath $installPath -Value $installScript -Encoding UTF8 -ErrorAction Stop
    Set-Content -LiteralPath $uninstallPath -Value $uninstallScript -Encoding UTF8 -ErrorAction Stop

    [PSCustomObject]@{ InstallScript = $installPath; UninstallScript = $uninstallPath; SourceFolder = $source }
}

Export-ModuleMember -Function New-IntuneInstallScripts
