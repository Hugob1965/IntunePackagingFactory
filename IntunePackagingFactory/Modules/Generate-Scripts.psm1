function Get-MsiProperty {

    param(
        [string]$MsiPath,
        [string]$Property
    )

    try {

        $WindowsInstaller = New-Object -ComObject WindowsInstaller.Installer

        $Database = $WindowsInstaller.GetType().InvokeMember(
            "OpenDatabase",
            "InvokeMethod",
            $null,
            $WindowsInstaller,
            @($MsiPath, 0)
        )

        $Query = "SELECT Value FROM Property WHERE Property='$Property'"

        $View = $Database.GetType().InvokeMember(
            "OpenView",
            "InvokeMethod",
            $null,
            $Database,
            ($Query)
        )

        $View.GetType().InvokeMember(
            "Execute",
            "InvokeMethod",
            $null,
            $View,
            $null
        )

        $Record = $View.GetType().InvokeMember(
            "Fetch",
            "InvokeMethod",
            $null,
            $View,
            $null
        )

        if ($Record) {
            return $Record.StringData(1)
        }

    }
    catch {
        return $null
    }
}

function Analyze-Package {

    param(
        [string]$PackagePath
    )

    Write-Host ""
    Write-Host "Analyzing Package..." -ForegroundColor Cyan
    Write-Host ""

    $MSI = Get-ChildItem $PackagePath -Filter "*.msi" -Recurse -ErrorAction SilentlyContinue
    $EXE = Get-ChildItem $PackagePath -Filter "*.exe" -Recurse -ErrorAction SilentlyContinue
    $MST = Get-ChildItem $PackagePath -Filter "*.mst" -Recurse -ErrorAction SilentlyContinue
    $MSP = Get-ChildItem $PackagePath -Filter "*.msp" -Recurse -ErrorAction SilentlyContinue

    $InstallerType = "Unknown"

    if ($MSI) {
        $InstallerType = "MSI"
    }
    elseif ($EXE) {
        $InstallerType = "EXE"
    }

    $ProductName = $null
    $ProductVersion = $null
    $Manufacturer = $null
    $ProductCode = $null

    if ($MSI) {

        $ProductName = Get-MsiProperty `
            -MsiPath $MSI[0].FullName `
            -Property "ProductName"

        $ProductVersion = Get-MsiProperty `
            -MsiPath $MSI[0].FullName `
            -Property "ProductVersion"

        $Manufacturer = Get-MsiProperty `
            -MsiPath $MSI[0].FullName `
            -Property "Manufacturer"

        $ProductCode = Get-MsiProperty `
            -MsiPath $MSI[0].FullName `
            -Property "ProductCode"
    }

    [PSCustomObject]@{

        PackagePath = $PackagePath

        InstallerType = $InstallerType

        ProductName = $ProductName

        ProductVersion = $ProductVersion

        Manufacturer = $Manufacturer

        ProductCode = $ProductCode

        MSI_Count = $MSI.Count

        EXE_Count = $EXE.Count

        MST_Count = $MST.Count

        MSP_Count = $MSP.Count

        MSI_Path = if($MSI){$MSI[0].FullName}else{$null}
    }
}

Export-ModuleMember -Function Analyze-Package