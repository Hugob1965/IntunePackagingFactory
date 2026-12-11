function Get-MsiProperties {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$MsiPath
    )
    $installer = $null; $database = $null; $view = $null; $record = $null
    $properties = @{}
    try {
        $resolvedPath = (Resolve-Path -LiteralPath $MsiPath -ErrorAction Stop).ProviderPath
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase($resolvedPath, 0)
        $view = $database.OpenView('SELECT `Property`, `Value` FROM `Property`')
        $view.Execute()
        while ($null -ne ($record = $view.Fetch())) {
            $key = $record.StringData(1)
            if ($key) { $properties[$key] = $record.StringData(2) }
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record)
            $record = $null
        }
        return ,$properties
    } catch {
        throw "Could not read MSI metadata from '$MsiPath'. $($_.Exception.Message)"
    } finally {
        foreach ($com in @($record,$view,$database,$installer)) {
            if ($null -ne $com -and [Runtime.InteropServices.Marshal]::IsComObject($com)) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($com) }
        }
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    }
}

function Analyze-Package {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })][string]$PackagePath
    )
    $resolved = (Resolve-Path -LiteralPath $PackagePath -ErrorAction Stop).ProviderPath
    $files = @(Get-ChildItem -LiteralPath $resolved -File -Recurse -ErrorAction Stop)
    $msi = @($files | Where-Object Extension -IEQ '.msi' | Sort-Object FullName)
    $exe = @($files | Where-Object Extension -IEQ '.exe' | Sort-Object FullName)
    $mst = @($files | Where-Object Extension -IEQ '.mst')
    $msp = @($files | Where-Object Extension -IEQ '.msp')
    $warnings = [System.Collections.Generic.List[string]]::new()
    $primary = $null; $type = 'Unknown'; $productName = $null; $version = $null; $manufacturer = $null; $productCode = $null; $msiPath = $null
    if ($msi.Count) {
        $primary = $msi | Where-Object DirectoryName -EQ $resolved | Select-Object -First 1
        if (-not $primary) { $primary = $msi[0] }
        $type = 'MSI'; $msiPath = $primary.FullName
        try {
            $props = Get-MsiProperties -MsiPath $msiPath
            $productName = $props['ProductName']; $version = $props['ProductVersion']; $manufacturer = $props['Manufacturer']; $productCode = $props['ProductCode']
            foreach ($pair in @(@('ProductName',$productName),@('ProductVersion',$version),@('Manufacturer',$manufacturer),@('ProductCode',$productCode))) {
                if ([string]::IsNullOrWhiteSpace([string]$pair[1])) { $warnings.Add("MSI property '$($pair[0])' is missing or empty.") }
            }
        } catch { $warnings.Add($_.Exception.Message) }
        if ($msi.Count -gt 1) { $warnings.Add("Found $($msi.Count) MSI files; metadata is from '$($primary.Name)'. Verify it is the main installer.") }
    } elseif ($exe.Count) {
        $primary = $exe | Where-Object Name -NotMatch '^(Deploy-Application|PSAppDeployToolkit)\.exe$' | Select-Object -First 1
        if (-not $primary) { $primary = $exe[0] }
        $type = 'EXE'; $versionInfo = $primary.VersionInfo
        $productName = $versionInfo.ProductName; $version = $versionInfo.ProductVersion; $manufacturer = $versionInfo.CompanyName
        if (-not $productName) { $productName = [IO.Path]::GetFileNameWithoutExtension($primary.Name) }
        if (-not $version) { $warnings.Add('Version information is not embedded in the EXE.') }
        if (-not $manufacturer) { $warnings.Add('Publisher information is not embedded in the EXE.') }
        if ($exe.Count -gt 1) { $warnings.Add("Found $($exe.Count) EXE files; metadata is from '$($primary.Name)'.") }
    } else { $warnings.Add('No MSI or EXE installer was found.') }
    [PSCustomObject]@{
        PackagePath=$resolved; InstallerType=$type; ProductName=$productName; ProductVersion=$version; Manufacturer=$manufacturer; ProductCode=$productCode
        MSI_Count=$msi.Count; EXE_Count=$exe.Count; MST_Count=$mst.Count; MSP_Count=$msp.Count; MSI_Path=$msiPath
        PrimaryFile=if ($primary) { $primary.FullName } else { $null }; Warnings=@($warnings)
    }
}
Export-ModuleMember -Function Analyze-Package
