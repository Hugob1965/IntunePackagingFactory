function Get-MsiProperties {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$MsiPath
    )

    $installer = $null
    $database = $null
    $view = $null
    $properties = @{}

    try {
        # Windows Installer COM works with an absolute path most reliably.
        $resolvedPath = (Resolve-Path -LiteralPath $MsiPath -ErrorAction Stop).ProviderPath
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase($resolvedPath, 0) # 0 = read-only
        $view = $database.OpenView('SELECT * FROM `Property`')
        $view.Execute()

        while ($record = $view.Fetch()) {
            $key = $record.StringData(1)
            $value = $record.StringData(2)
            if ($key) {
                $properties[$key] = $value
            }
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record)
        }

        return $properties
    }
    catch {
        throw "Could not read MSI metadata from '$MsiPath'. $($_.Exception.Message)"
    }
    finally {
        if ($view) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($view) }
        if ($database) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($database) }
        if ($installer) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($installer) }
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
    }
}

function Analyze-Package {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
        [string]$PackagePath
    )

    $resolvedPackagePath = (Resolve-Path -LiteralPath $PackagePath -ErrorAction Stop).ProviderPath
    Write-Host "`nAnalyzing Package...`n" -ForegroundColor Cyan

    $files = @(Get-ChildItem -LiteralPath $resolvedPackagePath -File -Recurse -ErrorAction Stop)
    $msiFiles = @($files | Where-Object { $_.Extension -ieq '.msi' } | Sort-Object FullName)
    $exeFiles = @($files | Where-Object { $_.Extension -ieq '.exe' } | Sort-Object FullName)
    $mstFiles = @($files | Where-Object { $_.Extension -ieq '.mst' })
    $mspFiles = @($files | Where-Object { $_.Extension -ieq '.msp' })
    $warnings = [System.Collections.Generic.List[string]]::new()

    $primaryInstaller = $null
    $installerType = 'Unknown'
    if ($msiFiles.Count -gt 0) {
        # Prefer an MSI in the package root; otherwise use the first stable, sorted match.
        $primaryInstaller = $msiFiles | Where-Object { $_.DirectoryName -eq $resolvedPackagePath } | Select-Object -First 1
        if (-not $primaryInstaller) { $primaryInstaller = $msiFiles[0] }
        $installerType = 'MSI'
        if ($msiFiles.Count -gt 1) {
            $warnings.Add("Found $($msiFiles.Count) MSI files. Metadata is read from '$($primaryInstaller.Name)'; verify this is the main installer.")
        }
    }
    elseif ($exeFiles.Count -gt 0) {
        $primaryInstaller = $exeFiles[0]
        $installerType = 'EXE'
        if ($exeFiles.Count -gt 1) {
            $warnings.Add("Found $($exeFiles.Count) EXE files. Version metadata is read from '$($primaryInstaller.Name)'.")
        }
    }
    else {
        $warnings.Add('No MSI or EXE installer was found in the selected folder.')
    }

    $productName = $null
    $productVersion = $null
    $manufacturer = $null
    $productCode = $null
    $msiPath = $null

    if ($installerType -eq 'MSI') {
        $msiPath = $primaryInstaller.FullName
        try {
            $msiProperties = Get-MsiProperties -MsiPath $msiPath
            $productName = $msiProperties['ProductName']
            $productVersion = $msiProperties['ProductVersion']
            $manufacturer = $msiProperties['Manufacturer']
            $productCode = $msiProperties['ProductCode']

            foreach ($item in @(
                @{ Label = 'ProductName'; Value = $productName },
                @{ Label = 'ProductVersion'; Value = $productVersion },
                @{ Label = 'Manufacturer'; Value = $manufacturer },
                @{ Label = 'ProductCode'; Value = $productCode }
            )) {
                if ([string]::IsNullOrWhiteSpace([string]$item.Value)) {
                    $warnings.Add("MSI property '$($item.Label)' is missing or empty.")
                }
            }
        }
        catch {
            $warnings.Add($_.Exception.Message)
        }
    }
    elseif ($primaryInstaller) {
        $versionInfo = $primaryInstaller.VersionInfo
        $productName = $versionInfo.ProductName
        $productVersion = $versionInfo.ProductVersion
        $manufacturer = $versionInfo.CompanyName
        if (-not $productName) { $productName = [IO.Path]::GetFileNameWithoutExtension($primaryInstaller.Name) }
        if (-not $productVersion) { $warnings.Add('Version information is not embedded in the EXE file.') }
        if (-not $manufacturer) { $warnings.Add('Publisher information is not embedded in the EXE file.') }
    }

    [PSCustomObject]@{
        PackagePath     = $resolvedPackagePath
        InstallerType   = $installerType
        ProductName     = $productName
        ProductVersion  = $productVersion
        Manufacturer    = $manufacturer
        ProductCode     = $productCode
        MSI_Count       = $msiFiles.Count
        EXE_Count       = $exeFiles.Count
        MST_Count       = $mstFiles.Count
        MSP_Count       = $mspFiles.Count
        MSI_Path        = $msiPath
        PrimaryFile     = if ($primaryInstaller) { $primaryInstaller.FullName } else { $null }
        Warnings        = @($warnings)
    }
}

Export-ModuleMember -Function Analyze-Package
