function Build-IntuneWin {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })][string]$SourceFolder,
        [Parameter(Mandatory)][string]$SetupFile,
        [Parameter(Mandatory)][string]$OutputFolder
    )
    $source = (Resolve-Path -LiteralPath $SourceFolder -ErrorAction Stop).ProviderPath
    $setupPath = if ([IO.Path]::IsPathRooted($SetupFile)) { $SetupFile } else { Join-Path $source $SetupFile }
    if (-not (Test-Path -LiteralPath $setupPath -PathType Leaf)) { throw "Setup file not found: $setupPath" }
    if (-not (Test-Path -LiteralPath $OutputFolder -PathType Container)) { [void](New-Item -ItemType Directory -Path $OutputFolder -Force -ErrorAction Stop) }
    $output = (Resolve-Path -LiteralPath $OutputFolder -ErrorAction Stop).ProviderPath
    $tool = Join-Path (Split-Path -Parent $PSScriptRoot) 'Tools\IntuneWinAppUtil.exe'
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) { throw "IntuneWinAppUtil.exe not found: $tool" }
    $setupRelative = (Resolve-Path -LiteralPath $setupPath).ProviderPath.Substring($source.Length).TrimStart('\','/')
    $arguments = @('-c',"`"$source`"",'-s',"`"$setupRelative`"",'-o',"`"$output`"",'-q') -join ' '
    $process = Start-Process -FilePath $tool -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($process.ExitCode -ne 0) { throw "IntuneWinAppUtil.exe failed with exit code $($process.ExitCode)." }
    $expected = [IO.Path]::GetFileNameWithoutExtension($setupPath) + '.intunewin'
    $result = Join-Path $output $expected
    if (-not (Test-Path -LiteralPath $result -PathType Leaf)) {
        $resultFile = Get-ChildItem -LiteralPath $output -Filter '*.intunewin' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($resultFile) { $result = $resultFile.FullName } else { throw 'IntuneWinAppUtil completed but no .intunewin file was found.' }
    }
    [PSCustomObject]@{ IntuneWinFile=$result; SourceFolder=$source; SetupFile=$setupPath; OutputFolder=$output }
}
Export-ModuleMember -Function Build-IntuneWin
