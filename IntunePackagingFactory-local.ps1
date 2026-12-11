[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$intuneWinTool = Join-Path $root 'Tools\IntuneWinAppUtil.exe'

function Get-MsiMetadata {
    param([Parameter(Mandatory)][string]$MsiPath)

    $installer = $null
    $database = $null
    $view = $null
    $record = $null
    $result = [ordered]@{
        ProductName = $null
        ProductVersion = $null
        Manufacturer = $null
        ProductCode = $null
    }

    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase(
            (Resolve-Path -LiteralPath $MsiPath -ErrorAction Stop).ProviderPath,
            0
        )
        $view = $database.OpenView('SELECT `Property`, `Value` FROM `Property`')
        $view.Execute()

        while ($null -ne ($record = $view.Fetch())) {
            $name = $record.StringData(1)
            if ($result.Contains($name)) {
                $result[$name] = $record.StringData(2)
            }

            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record)
            $record = $null
        }

        [PSCustomObject]$result
    }
    catch {
        throw "MSI-metagegevens konden niet worden gelezen: $($_.Exception.Message)"
    }
    finally {
        foreach ($object in @($record, $view, $database, $installer)) {
            if ($null -ne $object -and
                [Runtime.InteropServices.Marshal]::IsComObject($object)) {
                [void][Runtime.InteropServices.Marshal]::ReleaseComObject($object)
            }
        }
    }
}

function Get-PackageInfo {
    param([Parameter(Mandatory)][string]$Folder)

    $folder = (Resolve-Path -LiteralPath $Folder -ErrorAction Stop).ProviderPath
    $files = @(Get-ChildItem -LiteralPath $folder -File -Recurse -ErrorAction Stop)
    $msiFiles = @($files | Where-Object { $_.Extension -ieq '.msi' } | Sort-Object FullName)
    $exeFiles = @($files | Where-Object { $_.Extension -ieq '.exe' } | Sort-Object FullName)

    if ($msiFiles.Count) {
        $setup = $msiFiles |
            Where-Object { $_.DirectoryName -eq $folder } |
            Select-Object -First 1

        if (-not $setup) {
            $setup = $msiFiles[0]
        }

        [PSCustomObject]@{
            Folder = $folder
            Type = 'MSI'
            Setup = $setup
            RelativeSetup = $setup.FullName.Substring($folder.TrimEnd('\').Length).TrimStart('\', '/')
            Metadata = Get-MsiMetadata -MsiPath $setup.FullName
        }
        return
    }

    if ($exeFiles.Count) {
        $setup = $exeFiles |
            Where-Object { $_.Name -notmatch '^(Deploy-Application|PSAppDeployToolkit)\.exe$' } |
            Select-Object -First 1

        if (-not $setup) {
            $setup = $exeFiles[0]
        }

        $versionInfo = $setup.VersionInfo
        $metadata = [PSCustomObject]@{
            ProductName = $versionInfo.ProductName
            ProductVersion = $versionInfo.ProductVersion
            Manufacturer = $versionInfo.CompanyName
            ProductCode = $null
        }

        if ([string]::IsNullOrWhiteSpace($metadata.ProductName)) {
            $metadata.ProductName = [IO.Path]::GetFileNameWithoutExtension($setup.Name)
        }

        [PSCustomObject]@{
            Folder = $folder
            Type = 'EXE'
            Setup = $setup
            RelativeSetup = $setup.FullName.Substring($folder.TrimEnd('\').Length).TrimStart('\', '/')
            Metadata = $metadata
        }
        return
    }

    throw "Geen MSI- of EXE-installatiebestand gevonden in '$folder'."
}

function Split-CommandLine {
    param([Parameter(Mandatory)][string]$CommandLine)

    $match = [regex]::Match(
        $CommandLine,
        '^\s*(?:"(?<file>[^"]+)"|(?<file>\S+))(?:\s+(?<args>.*))?$'
    )

    if (-not $match.Success) {
        throw "Ongeldige opdrachtregel: $CommandLine"
    }

    [PSCustomObject]@{
        File = $match.Groups['file'].Value
        Arguments = $match.Groups['args'].Value
    }
}

function New-PowerShellString {
    param([AllowEmptyString()][string]$Value)
    ConvertTo-Json -InputObject $Value -Compress
}

function Write-PackageScripts {
    param(
        [Parameter(Mandatory)]$Package,
        [Parameter(Mandatory)][string]$Stage,
        [Parameter(Mandatory)][string]$InstallCommand,
        [Parameter(Mandatory)][string]$UninstallCommand,
        [bool]$GenerateInstall,
        [bool]$GenerateUninstall,
        [bool]$GenerateDetect
    )

    if ($Package.Type -eq 'MSI') {
        $installFile = 'msiexec.exe'
        $installArguments = "/i `"$($Package.RelativeSetup)`" /qn /norestart"
        $uninstallFile = 'msiexec.exe'
        $uninstallArguments = "/x $($Package.Metadata.ProductCode) /qn /norestart"
    }
    else {
        $install = Split-CommandLine -CommandLine $InstallCommand
        $uninstall = Split-CommandLine -CommandLine $UninstallCommand
        $installFile = $install.File
        $installArguments = $install.Arguments
        $uninstallFile = $uninstall.File
        $uninstallArguments = $uninstall.Arguments
    }

    $installScript = @"
`$ErrorActionPreference = 'Stop'
`$here = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file = $(New-PowerShellString $installFile)
`$arguments = $(New-PowerShellString $installArguments)

if (-not [IO.Path]::IsPathRooted(`$file) -and
    (Test-Path -LiteralPath (Join-Path `$here `$file))) {
    `$file = Join-Path `$here `$file
}

`$process = Start-Process -FilePath `$file `
    -ArgumentList `$arguments `
    -WorkingDirectory `$here `
    -Wait `
    -PassThru

if (`$process.ExitCode -notin @(0, 3010)) {
    throw "Installatie mislukt met exitcode `$(`$process.ExitCode)."
}

exit 0
"@

    $uninstallScript = @"
`$ErrorActionPreference = 'Stop'
`$here = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file = $(New-PowerShellString $uninstallFile)
`$arguments = $(New-PowerShellString $uninstallArguments)

if (-not [IO.Path]::IsPathRooted(`$file) -and
    (Test-Path -LiteralPath (Join-Path `$here `$file))) {
    `$file = Join-Path `$here `$file
}

`$process = Start-Process -FilePath `$file `
    -ArgumentList `$arguments `
    -WorkingDirectory `$here `
    -Wait `
    -PassThru

if (`$process.ExitCode -notin @(0, 3010, 1605, 1614)) {
    throw "Verwijdering mislukt met exitcode `$(`$process.ExitCode)."
}

exit 0
"@

    if ($Package.Type -eq 'MSI' -and
        -not [string]::IsNullOrWhiteSpace($Package.Metadata.ProductCode)) {

        $productCode = New-PowerShellString $Package.Metadata.ProductCode
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$guid = (($productCode -replace '[{}]', '')).ToUpperInvariant()
`$paths = @(
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
`$match = Get-ItemProperty -Path `$paths -ErrorAction SilentlyContinue |
    Where-Object {
        (`$_.PSChildName -replace '[{}]', '').ToUpperInvariant() -eq `$guid
    }
if (`$match) { exit 0 }
exit 1
"@
        $detectScript = $detectScript.Replace(
            '$guid = (($productCode',
            "`$productCode = $productCode`r`n`$guid = (($productCode"
        )
    }
    else {
        $displayName = New-PowerShellString ([string]$Package.Metadata.ProductName)
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$name = $displayName
`$paths = @(
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
`$match = Get-ItemProperty -Path `$paths -ErrorAction SilentlyContinue |
    Where-Object { `$_.DisplayName -eq `$name }
if (`$match) { exit 0 }
exit 1
"@
    }

    if ($GenerateInstall) {
        Set-Content -LiteralPath (Join-Path $Stage 'Install.ps1') `
            -Value $installScript -Encoding UTF8
    }

    if ($GenerateUninstall) {
        Set-Content -LiteralPath (Join-Path $Stage 'Uninstall.ps1') `
            -Value $uninstallScript -Encoding UTF8
    }

    if ($GenerateDetect) {
        Set-Content -LiteralPath (Join-Path $Stage 'Detect.ps1') `
            -Value $detectScript -Encoding UTF8
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Intune Packaging Factory - Local UAT Builder'
$form.Size = [System.Drawing.Size]::new(1400,900)
$form.MinimumSize = [System.Drawing.Size]::new(1200,720)
$form.StartPosition = 'CenterScreen'
$form.WindowState = 'Maximized'
$form.Font = [System.Drawing.Font]::new('Segoe UI', 10)
$form.TopMost = $true
$form.Add_Shown({
    $form.Activate()
    $form.BringToFront()
    $form.TopMost = $false
})

function Add-Label {
    param([string]$Text,[int]$X,[int]$Y,[int]$Width=180,$Parent=$form)
    $control = New-Object System.Windows.Forms.Label
    $control.Text = $Text
    $control.Location = [System.Drawing.Point]::new($X,$Y)
    $control.Size = [System.Drawing.Size]::new($Width,24)
    $Parent.Controls.Add($control)
    $control
}

function Add-TextBox {
    param([int]$X,[int]$Y,[int]$Width,$Parent=$form)
    $control = New-Object System.Windows.Forms.TextBox
    $control.Location = [System.Drawing.Point]::new($X,$Y)
    $control.Size = [System.Drawing.Size]::new($Width,26)
    $Parent.Controls.Add($control)
    $control
}

function Add-Button {
    param([string]$Text,[int]$X,[int]$Y,[int]$Width=100,$Parent=$form)
    $control = New-Object System.Windows.Forms.Button
    $control.Text = $Text
    $control.Location = [System.Drawing.Point]::new($X,$Y)
    $control.Size = [System.Drawing.Size]::new($Width,30)
    $Parent.Controls.Add($control)
    $control
}

function Add-CheckBox {
    param([string]$Text,[int]$X,[int]$Y,$Parent)
    $control = New-Object System.Windows.Forms.CheckBox
    $control.Text = $Text
    $control.Checked = $true
    $control.AutoSize = $true
    $control.Location = [System.Drawing.Point]::new($X,$Y)
    $Parent.Controls.Add($control)
    $control
}

Add-Label 'Source Folder:' 20 20 | Out-Null
$sourceBox = Add-TextBox 180 18 1010
$sourceBrowse = Add-Button 'Browse...' 1200 16 110

Add-Label 'Output Folder:' 20 62 | Out-Null
$outputBox = Add-TextBox 180 60 1010
$outputBrowse = Add-Button 'Browse...' 1200 58 110

$metadata = New-Object System.Windows.Forms.GroupBox
$metadata.Text = 'Application metadata'
$metadata.Location = [System.Drawing.Point]::new(20,105)
$metadata.Size = [System.Drawing.Size]::new(1290,230)
$form.Controls.Add($metadata)

function Add-MetadataField {
    param([string]$Text,[int]$Y)
    Add-Label $Text 20 $Y 160 $metadata | Out-Null
    Add-TextBox 190 ($Y - 3) 1060 $metadata
}

$nameBox = Add-MetadataField 'Display name:' 28
$versionBox = Add-MetadataField 'Version:' 70
$publisherBox = Add-MetadataField 'Publisher:' 112
$installBox = Add-MetadataField 'EXE install command:' 154
$uninstallBox = Add-MetadataField 'EXE uninstall command:' 196

$options = New-Object System.Windows.Forms.GroupBox
$options.Text = 'Output options'
$options.Location = [System.Drawing.Point]::new(20,350)
$options.Size = [System.Drawing.Size]::new(1290,90)
$form.Controls.Add($options)

$detectCheck = Add-CheckBox 'Generate Detect.ps1' 20 32 $options
$installCheck = Add-CheckBox 'Generate Install.ps1' 260 32 $options
$uninstallCheck = Add-CheckBox 'Generate Uninstall.ps1' 500 32 $options
$intuneCheck = Add-CheckBox 'Create .intunewin' 750 32 $options
$jsonCheck = Add-CheckBox 'Create Intune JSON' 990 32 $options

Add-Label 'Icon file:' 20 465 | Out-Null
$iconBox = Add-TextBox 180 463 1010
$iconBrowse = Add-Button 'Browse...' 1200 461 110

Add-Label 'Icon HTTPS URL:' 20 508 180 | Out-Null
$iconUrlBox = Add-TextBox 180 506 1010
$iconDownload = Add-Button 'Download' 1200 504 110

$processButton = Add-Button 'Process Package' 20 555 220
$processButton.Font = [System.Drawing.Font]::new('Segoe UI',11,[System.Drawing.FontStyle]::Bold)

$status = New-Object System.Windows.Forms.TextBox
$status.Location = [System.Drawing.Point]::new(20,610)
$status.Size = [System.Drawing.Size]::new(1290,225)
$status.Multiline = $true
$status.ScrollBars = 'Vertical'
$status.ReadOnly = $true
$form.Controls.Add($status)

$folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog

function Load-Metadata {
    if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) {
        return
    }

    $source = (Resolve-Path -LiteralPath $sourceBox.Text).ProviderPath
    $childPackages = @(
        Get-ChildItem -LiteralPath $source -Directory -ErrorAction SilentlyContinue |
            Where-Object {
                $null -ne (
                    Get-ChildItem -LiteralPath $_.FullName -File -Recurse `
                        -ErrorAction SilentlyContinue |
                        Where-Object { $_.Extension -in @('.msi','.exe') } |
                        Select-Object -First 1
                )
            }
    )

    if ($childPackages.Count -gt 1) {
        $nameBox.Clear()
        $versionBox.Clear()
        $publisherBox.Clear()
        $status.AppendText("Bronmap bevat $($childPackages.Count) pakketten.`r`n")
        return
    }

    $folder = if ($childPackages.Count -eq 1) {
        $childPackages[0].FullName
    }
    else {
        $source
    }

    try {
        $package = Get-PackageInfo -Folder $folder
        $nameBox.Text = [string]$package.Metadata.ProductName
        $versionBox.Text = [string]$package.Metadata.ProductVersion
        $publisherBox.Text = [string]$package.Metadata.Manufacturer
        $status.AppendText(
            "Metadata geladen: $($nameBox.Text) | $($versionBox.Text) | $($publisherBox.Text)`r`n"
        )
    }
    catch {
        $status.AppendText("Metadata kon niet worden geladen: $($_.Exception.Message)`r`n")
    }
}

$sourceBrowse.Add_Click({
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $sourceBox.Text = $folderDialog.SelectedPath
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) {
            $outputBox.Text = Join-Path (
                Split-Path $folderDialog.SelectedPath -Parent
            ) 'IntuneOutput'
        }
        Load-Metadata
    }
})

$outputBrowse.Add_Click({
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $outputBox.Text = $folderDialog.SelectedPath
    }
})

$iconBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Filter = 'Afbeeldingen (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg|Alle bestanden (*.*)|*.*'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $iconBox.Text = $dialog.FileName
    }
})

$iconDownload.Add_Click({
    try {
        $uri = [Uri]$iconUrlBox.Text.Trim()
        if ($uri.Scheme -ne 'https') {
            throw 'Gebruik een HTTPS-URL.'
        }
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) {
            throw 'Kies eerst een uitvoermap.'
        }

        $iconFolder = Join-Path $outputBox.Text 'Icons'
        [void](New-Item -ItemType Directory -Path $iconFolder -Force)

        $extension = [IO.Path]::GetExtension($uri.AbsolutePath)
        if ($extension -notin @('.png','.jpg','.jpeg')) {
            $extension = '.png'
        }

        $destination = Join-Path $iconFolder ('AppIcon' + $extension)
        Invoke-WebRequest -Uri $uri -OutFile $destination -UseBasicParsing -TimeoutSec 30
        $iconBox.Text = $destination
        $status.AppendText("Icoon gedownload: $destination`r`n")
    }
    catch {
        [void][System.Windows.Forms.MessageBox]::Show(
            $_.Exception.Message,
            'Icoon downloaden mislukt'
        )
    }
})

$processButton.Add_Click({
    $processButton.Enabled = $false

    try {
        if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) {
            throw 'Kies een geldige bronmap.'
        }
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) {
            throw 'Kies een uitvoermap.'
        }

        $source = (Resolve-Path -LiteralPath $sourceBox.Text).ProviderPath
        $output = [IO.Path]::GetFullPath($outputBox.Text)

        if ($output.StartsWith(
            $source.TrimEnd('\') + '\',
            [StringComparison]::OrdinalIgnoreCase
        )) {
            throw 'De uitvoermap moet buiten de bronmap staan.'
        }

        [void](New-Item -ItemType Directory -Path $output -Force)
        $status.Clear()

        $children = @(
            Get-ChildItem -LiteralPath $source -Directory -ErrorAction SilentlyContinue |
                Where-Object {
                    $null -ne (
                        Get-ChildItem -LiteralPath $_.FullName -File -Recurse `
                            -ErrorAction SilentlyContinue |
                            Where-Object { $_.Extension -in @('.msi','.exe') } |
                            Select-Object -First 1
                    )
                }
        )

        $folders = if ($children.Count) {
            $children
        }
        else {
            @(Get-Item -LiteralPath $source)
        }

        foreach ($folder in $folders) {
            $package = Get-PackageInfo -Folder $folder.FullName
            $single = $folders.Count -eq 1

            $displayName = if ($single -and $nameBox.Text) {
                $nameBox.Text
            }
            else {
                $package.Metadata.ProductName
            }

            $version = if ($single -and $versionBox.Text) {
                $versionBox.Text
            }
            else {
                $package.Metadata.ProductVersion
            }

            $publisher = if ($single -and $publisherBox.Text) {
                $publisherBox.Text
            }
            else {
                $package.Metadata.Manufacturer
            }

            if ([string]::IsNullOrWhiteSpace($displayName)) {
                $displayName = $folder.Name
            }

            if ($package.Type -eq 'MSI' -and
                [string]::IsNullOrWhiteSpace($package.Metadata.ProductCode)) {
                throw "MSI ProductCode ontbreekt voor '$displayName'."
            }

            if ($package.Type -eq 'EXE' -and
                ([string]::IsNullOrWhiteSpace($installBox.Text) -or
                 [string]::IsNullOrWhiteSpace($uninstallBox.Text))) {
                throw "EXE-pakket '$displayName' vereist expliciete installatie- en verwijderingsopdrachten."
            }

            $packageOutput = Join-Path $output $folder.Name
            [void](New-Item -ItemType Directory -Path $packageOutput -Force)

            $stage = Join-Path ([IO.Path]::GetTempPath()) (
                'IntunePackagingFactory-' + [Guid]::NewGuid().ToString('N')
            )
            [void](New-Item -ItemType Directory -Path $stage -Force)

            try {
                Get-ChildItem -LiteralPath $folder.FullName -Force |
                    Copy-Item -Destination $stage -Recurse -Force

                if ($package.Type -eq 'MSI') {
                    $installCommand = "msiexec.exe /i `"$($package.RelativeSetup)`" /qn /norestart"
                    $uninstallCommand = "msiexec.exe /x $($package.Metadata.ProductCode) /qn /norestart"
                }
                else {
                    $installCommand = $installBox.Text
                    $uninstallCommand = $uninstallBox.Text
                }

                Write-PackageScripts `
                    -Package $package `
                    -Stage $stage `
                    -InstallCommand $installCommand `
                    -UninstallCommand $uninstallCommand `
                    -GenerateInstall $installCheck.Checked `
                    -GenerateUninstall $uninstallCheck.Checked `
                    -GenerateDetect $detectCheck.Checked

                foreach ($scriptName in @(
                    'Install.ps1',
                    'Uninstall.ps1',
                    'Detect.ps1'
                )) {
                    $include = switch ($scriptName) {
                        'Install.ps1' { $installCheck.Checked }
                        'Uninstall.ps1' { $uninstallCheck.Checked }
                        'Detect.ps1' { $detectCheck.Checked }
                    }

                    $sourceScript = Join-Path $stage $scriptName
                    if ($include -and
                        (Test-Path -LiteralPath $sourceScript -PathType Leaf)) {
                        Copy-Item -LiteralPath $sourceScript `
                            -Destination (Join-Path $packageOutput $scriptName) `
                            -Force
                    }
                }

                $intuneWin = $null
                if ($intuneCheck.Checked) {
                    if (-not (Test-Path -LiteralPath $intuneWinTool -PathType Leaf)) {
                        throw "IntuneWinAppUtil.exe niet gevonden: $intuneWinTool"
                    }

                    $setupForPacking = if ($installCheck.Checked) {
                        'Install.ps1'
                    }
                    else {
                        $package.RelativeSetup
                    }

                    $arguments = "-c `"$stage`" -s `"$setupForPacking`" -o `"$packageOutput`" -q"
                    $packer = Start-Process -FilePath $intuneWinTool `
                        -ArgumentList $arguments `
                        -Wait `
                        -PassThru `
                        -WindowStyle Hidden

                    if ($packer.ExitCode -ne 0) {
                        throw "IntuneWinAppUtil mislukt met exitcode $($packer.ExitCode)."
                    }

                    $intuneWin = Join-Path $packageOutput (
                        [IO.Path]::GetFileNameWithoutExtension($setupForPacking) +
                        '.intunewin'
                    )

                    if (-not (Test-Path -LiteralPath $intuneWin -PathType Leaf)) {
                        $latest = Get-ChildItem -LiteralPath $packageOutput `
                            -Filter '*.intunewin' -File |
                            Sort-Object LastWriteTime -Descending |
                            Select-Object -First 1

                        if ($latest) {
                            $intuneWin = $latest.FullName
                        }
                        else {
                            throw 'Geen .intunewin-bestand geproduceerd.'
                        }
                    }
                }

                $icon = $null
                if ($iconBox.Text -and
                    (Test-Path -LiteralPath $iconBox.Text -PathType Leaf)) {
                    $icon = Join-Path $packageOutput (
                        Split-Path $iconBox.Text -Leaf
                    )
                    Copy-Item -LiteralPath $iconBox.Text `
                        -Destination $icon -Force
                }

                if ($jsonCheck.Checked) {
                    $detectionRules = if ($package.Type -eq 'MSI') {
                        @(@{
                            type = 'msiProductCode'
                            productCode = $package.Metadata.ProductCode
                            productVersion = $version
                            detectionType = 'exists'
                        })
                    }
                    else {
                        @(@{
                            type = 'customScript'
                            scriptFile = 'Detect.ps1'
                            requiresUatReview = $true
                        })
                    }

                    $manifest = [ordered]@{
                        schemaVersion = '1.0'
                        preparationOnly = $true
                        uploadedToIntune = $false
                        assigned = $false
                        '@odata.type' = '#microsoft.graph.win32LobApp'
                        displayName = $displayName
                        displayVersion = $version
                        description = "$displayName $version"
                        publisher = $publisher
                        installCommandLine = if ($installCheck.Checked) {
                            'powershell.exe -ExecutionPolicy Bypass -File .\Install.ps1'
                        }
                        else {
                            $installCommand
                        }
                        uninstallCommandLine = if ($uninstallCheck.Checked) {
                            'powershell.exe -ExecutionPolicy Bypass -File .\Uninstall.ps1'
                        }
                        else {
                            $uninstallCommand
                        }
                        installerType = $package.Type
                        productCode = $package.Metadata.ProductCode
                        detectionRules = $detectionRules
                        sourceFolder = $package.Folder
                        setupFile = $package.Setup.Name
                        intuneWinFile = $intuneWin
                        iconFile = $icon
                        minimumSupportedOperatingSystem = @{ v10_1607 = $true }
                    }

                    if ($icon) {
                        $bytes = [IO.File]::ReadAllBytes($icon)
                        $mime = if ([IO.Path]::GetExtension($icon) -ieq '.png') {
                            'image/png'
                        }
                        else {
                            'image/jpeg'
                        }

                        $manifest.icon = @{
                            '@odata.type' = '#microsoft.graph.mimeContent'
                            type = $mime
                            value = [Convert]::ToBase64String($bytes)
                        }
                    }

                    $manifest |
                        ConvertTo-Json -Depth 10 |
                        Set-Content -LiteralPath (
                            Join-Path $packageOutput 'IntuneImport.json'
                        ) -Encoding UTF8
                }

                $status.AppendText("Gereed: $displayName $version`r`n")
                $status.AppendText("Uitvoer: $packageOutput`r`n")

                if ($intuneWin) {
                    $status.AppendText("IntuneWin: $intuneWin`r`n")
                }

                if ($jsonCheck.Checked) {
                    $status.AppendText(
                        "JSON: $(Join-Path $packageOutput 'IntuneImport.json')`r`n"
                    )
                }

                $status.AppendText("`r`n")
            }
            finally {
                if (Test-Path -LiteralPath $stage) {
                    Remove-Item -LiteralPath $stage -Recurse -Force `
                        -ErrorAction SilentlyContinue
                }
            }
        }

        [void][System.Windows.Forms.MessageBox]::Show(
            'Pakketvoorbereiding gereed. Controleer en test in UAT. Er is niets naar Intune geüpload of toegewezen.',
            'Klaar'
        )
    }
    catch {
        $status.AppendText("FOUT: $($_.Exception.Message)`r`n")
        [void][System.Windows.Forms.MessageBox]::Show(
            $_.Exception.Message,
            'Verwerken mislukt'
        )
    }
    finally {
        $processButton.Enabled = $true
    }
})

[void]$form.ShowDialog()