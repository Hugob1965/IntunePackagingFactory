function Build-IntuneWin {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })][string]$SourceFolder,
        [Parameter(Mandatory)][string]$SetupFile,
        [Parameter(Mandatory)][string]$OutputFolder
    )

    $source = (Resolve-Path -LiteralPath $SourceFolder -ErrorAction Stop).ProviderPath
    $setupFullPath = if ([IO.Path]::IsPathRooted($SetupFile)) { $SetupFile } else { Join-Path $source $SetupFile }
    if (-not (Test-Path -LiteralPath $setupFullPath -PathType Leaf)) {
        throw "Setup file not found: $setupFullPath"
    }
    $setupFullPath = (Resolve-Path -LiteralPath $setupFullPath -ErrorAction Stop).ProviderPath

    if (-not (Test-Path -LiteralPath $OutputFolder -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $OutputFolder -Force -ErrorAction Stop)
    }
    $output = (Resolve-Path -LiteralPath $OutputFolder -ErrorAction Stop).ProviderPath

    $tool = Join-Path (Split-Path -Parent $PSScriptRoot) '..\Tools\IntuneWinAppUtil.exe'
    $tool = [IO.Path]::GetFullPath($tool)
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) {
        throw "IntuneWinAppUtil.exe not found: $tool"
    }

    $setupRelative = $setupFullPath.Substring($source.Length).TrimStart('\', '/')

    $arguments = @(
        '-c', "`"$source`"",
        '-s', "`"$setupRelative`"",
        '-o', "`"$output`"",
        '-q'
    )

    $process = Start-Process -FilePath $tool -ArgumentList ($arguments -join ' ') -Wait -PassThru -WindowStyle Hidden
    if ($process.ExitCode -ne 0) {
        throw "IntuneWinAppUtil.exe failed with exit code $($process.ExitCode)."
    }

    $setupName = [IO.Path]::GetFileNameWithoutExtension($setupFullPath)
    $intuneWin = Get-ChildItem -LiteralPath $output -Filter '*.intunewin' -File |
        Where-Object { $_.Name -like "*$setupName*.intunewin" } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if ($null -eq $intuneWin) {
        $intuneWin = Get-ChildItem -LiteralPath $output -Filter '*.intunewin' -File |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
    }

    [PSCustomObject]@{
        IntuneWinFile = if ($intuneWin) { $intuneWin.FullName } else { $null }
        SourceFolder  = $source
        SetupFile     = $setupFullPath
        OutputFolder  = $output
    }
}

Export-ModuleMember -Function Build-IntuneWin
