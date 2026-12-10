function Discover-Packages {

    param(
        [string]$RepositoryPath
    )

    $Packages = Get-ChildItem `
        -Path $RepositoryPath `
        -Directory

    $Results = foreach($Package in $Packages)
    {
        [PSCustomObject]@{
            Name = $Package.Name
            Path = $Package.FullName
        }
    }

    return $Results
}

Export-ModuleMember -Function Discover-Packages