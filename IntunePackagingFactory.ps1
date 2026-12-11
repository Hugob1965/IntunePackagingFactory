[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    throw 'Intune Packaging Factory vereist Windows.'
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$toolPath = Join-Path $scriptRoot 'Tools\IntuneWinAppUtil.exe'

function Get-MsiMetadata {
    param([Parameter(Mandatory)][string]$Path)

    $installer = $null
    $database = $null
    $view = $null
    $record = $null
    $properties = @{
        ProductName    = $null
        ProductVersion = $null
        Manufacturer   = $null
        ProductCode    = $null
    }

    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase(
            (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath,
            0
        )
        $view = $database.OpenView('SELECT `Property`, `Value` FROM `Property`')
        $view.Execute()

        while ($null -ne ($record = $view.Fetch())) {
            $key = $record.StringData(1)
            if ($properties.ContainsKey($key)) {
                $properties[$key] = $record.StringData(2)
            }

            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record)
            $record = $null
        }

        return [PSCustomObject]$properties
    }
    finally {
        foreach ($comObject in @($record, $view, $database, $installer)) {
            if ($null -ne $comObject -and
                [Runtime.InteropServices.Marshal]::IsComObject($comObject)) {
                [void][Runtime.InteropServices.Marshal]::ReleaseComObject($comObject)
            }
        }
    }
}

function Get-PackageInfo {
    param([Parameter(Mandatory)][string]$Folder)

    $resolvedFolder = (Resolve-Path -LiteralPath $Folder -ErrorAction Stop).ProviderPath
    $files = @(Get-ChildItem -LiteralPath $resolvedFolder -File -Recurse -ErrorAction Stop)
    $msiFiles = @($files | Where-Object { $_.Extension -ieq '.msi' } | Sort-Object FullName)
    $exeFiles = @($files | Where-Object { $_.Extension -ieq '.exe' } | Sort-Object FullName)

    $setup = $null
    $type = 'Unknown'
    $metadata = $null

    if ($msiFiles.Count -gt 0) {
        $setup = $msiFiles |
            Where-Object { $_.DirectoryName -eq $resolvedFolder } |
            Select-Object -First 1

        if ($null -eq $setup) {
            $setup = $msiFiles[0]
        }

        $type = 'MSI'
        $metadata = Get-MsiMetadata -Path $setup.FullName
    }
    elseif ($exeFiles.Count -gt 0) {
        $setup = $exeFiles |
            Where-Object { $_.Name -notmatch '^(Deploy-Application|PSAppDeployToolkit)\.exe$' } |
            Select-Object -First 1

        if ($null -eq $setup) {
            $setup = $exeFiles[0]
        }

        $versionInfo = $setup.VersionInfo
        $metadata = [PSCustomObject]@{
            ProductName    = $versionInfo.ProductName
            ProductVersion = $versionInfo.ProductVersion
            Manufacturer   = $versionInfo.CompanyName
            ProductCode    = $null
        }

        if ([string]::IsNullOrWhiteSpace($metadata.ProductName)) {
            $metadata.ProductName = [IO.Path]::GetFileNameWithoutExtension($setup.Name)
        }

        $type = 'EXE'
    }
    else {
        throw "Geen MSI- of EXE-installatiebestand gevonden in '$resolvedFolder'."
    }

    [PSCustomObject]@{
        Folder       = $resolvedFolder
        Setup        = $setup
        Type         = $type
        Metadata     = $metadata
        MSI_Count    = $msiFiles.Count
        EXE_Count    = $exeFiles.Count
        MST_Count    = @($files | Where-Object { $_.Extension -ieq '.mst' }).Count
        MSP_Count    = @($files | Where-Object { $_.Extension -ieq '.msp' }).Count
    }
}

function Split-InstallerCommand {
    param([Parameter(Mandatory)][string]$CommandLine)

    $match = [regex]::Match(
        $CommandLine,
        '^\s*(?:"(?<exe>[^"]+)"|(?<exe>\S+))(?:\s+(?<args>.*))?$'
    )

    if (-not $match.Success) {
        throw "Ongeldige opdrachtregel: $CommandLine"
    }

    [PSCustomObject]@{
        File      = $match.Groups['exe'].Value
        Arguments = $match.Groups['args'].Value
    }
}

function ConvertTo-PowerShellString {
    param([AllowEmptyString()][string]$Value)
    ConvertTo-Json -InputObject $Value -Compress
}

function New-PackageScripts {
    param(
        [Parameter(Mandatory)]$Package,
        [Parameter(Mandatory)][string]$StageFolder,
        [Parameter(Mandatory)][string]$SetupRelativePath,
        [Parameter(Mandatory)][string]$InstallInput,
        [Parameter(Mandatory)][string]$UninstallInput,
        [Parameter(Mandatory)][bool]$MakeInstall,
        [Parameter(Mandatory)][bool]$MakeUninstall,
        [Parameter(Mandatory)][bool]$MakeDetect
    )

    if ($Package.Type -eq 'MSI') {
        $installFile = 'msiexec.exe'
        $installArguments = "/i `"$SetupRelativePath`" /qn /norestart"

        $uninstallFile = 'msiexec.exe'
        $uninstallArguments = "/x $($Package.Metadata.ProductCode) /qn /norestart"
    }
    else {
        if ([string]::IsNullOrWhiteSpace($InstallInput) -or
            [string]::IsNullOrWhiteSpace($UninstallInput)) {
            throw "Voor EXE-pakket '$($Package.Metadata.ProductName)' moeten de installatie- en verwijderopdracht worden ingevuld."
        }

        $installParts = Split-InstallerCommand -CommandLine $InstallInput
        $uninstallParts = Split-InstallerCommand -CommandLine $UninstallInput

        $installFile = $installParts.File
        $installArguments = $installParts.Arguments
        $uninstallFile = $uninstallParts.File
        $uninstallArguments = $uninstallParts.Arguments
    }

    $installScript = @"
`$ErrorActionPreference = 'Stop'
`$workingFolder = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file = $(ConvertTo-PowerShellString $installFile)
`$arguments = $(ConvertTo-PowerShellString $installArguments)
if (-not [IO.Path]::IsPathRooted(`$file) -and (Test-Path -LiteralPath (Join-Path `$workingFolder `$file))) {
    `$file = Join-Path `$workingFolder `$file
}
`$process = Start-Process -FilePath `$file -ArgumentList `$arguments -WorkingDirectory `$workingFolder -Wait -PassThru
if (`$process.ExitCode -notin @(0, 3010)) {
    throw "Installation failed with exit code `$(`$process.ExitCode)."
}
exit 0
"@

    $uninstallScript = @"
`$ErrorActionPreference = 'Stop'
`$workingFolder = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file = $(ConvertTo-PowerShellString $uninstallFile)
`$arguments = $(ConvertTo-PowerShellString $uninstallArguments)
if (-not [IO.Path]::IsPathRooted(`$file) -and (Test-Path -LiteralPath (Join-Path `$workingFolder `$file))) {
    `$file = Join-Path `$workingFolder `$file
}
`$process = Start-Process -FilePath `$file -ArgumentList `$arguments -WorkingDirectory `$workingFolder -Wait -PassThru
if (`$process.ExitCode -notin @(0, 3010, 1605, 1614)) {
    throw "Uninstallation failed with exit code `$(`$process.ExitCode)."
}
exit 0
"@

    if ($Package.Type -eq 'MSI' -and
        -not [string]::IsNullOrWhiteSpace($Package.Metadata.ProductCode)) {
        $productCode = ConvertTo-PowerShellString $Package.Metadata.ProductCode
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$productCode = $productCode
`$guid = (`$productCode -replace '[{}]', '').ToUpperInvariant()
`$paths = @(
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
`$match = Get-ItemProperty -Path `$paths -ErrorAction SilentlyContinue |
    Where-Object { (`$_.PSChildName -replace '[{}]', '').ToUpperInvariant() -eq `$guid }
if (`$match) { exit 0 }
exit 1
"@
    }
    else {
        $productName = ConvertTo-PowerShellString ([string]$Package.Metadata.ProductName)
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$name = $productName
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

    if ($MakeInstall) {
        Set-Content -LiteralPath (Join-Path $StageFolder 'Install.ps1') -Value $installScript -Encoding UTF8
    }
    if ($MakeUninstall) {
        Set-Content -LiteralPath (Join-Path $StageFolder 'Uninstall.ps1') -Value $uninstallScript -Encoding UTF8
    }
    if ($MakeDetect) {
        Set-Content -LiteralPath (Join-Path $StageFolder 'Detect.ps1') -Value $detectScript -Encoding UTF8
    }

    [PSCustomObject]@{
        InstallFile      = $installFile
        InstallArguments = $installArguments
        UninstallFile    = $uninstallFile
        UninstallArguments = $uninstallArguments
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Intune Packaging Factory - Local UAT Builder'
$form.Size = [System.Drawing.Size]::new(850, 700)
$form.MinimumSize = [System.Drawing.Size]::new(850, 700)
$form.StartPosition = 'CenterScreen'
$form.Font = [System.Drawing.Font]::new('Segoe UI', 9)

function Add-Label {
    param([string]$Text, [int]$X, [int]$Y, [int]$Width = 130, $Parent = $form)

    $control = New-Object System.Windows.Forms.Label
    $control.Text = $Text
    $control.Location = [System.Drawing.Point]::new($X, $Y)
    $control.Size = [System.Drawing.Size]::new($Width, 24)
    $Parent.Controls.Add($control)
    return $control
}

function Add-TextBox {
    param([int]$X, [int]$Y, [int]$Width = 550, $Parent = $form)

    $control = New-Object System.Windows.Forms.TextBox
    $control.Location = [System.Drawing.Point]::new($X, $Y)
    $control.Size = [System.Drawing.Size]::new($Width, 24)
    $Parent.Controls.Add($control)
    return $control
}

function Add-BrowseButton {
    param([string]$Text, [int]$X, [int]$Y)

    $control = New-Object System.Windows.Forms.Button
    $control.Text = $Text
    $control.Location = [System.Drawing.Point]::new($X, $Y)
    $control.Size = [System.Drawing.Size]::new(85, 26)
    $form.Controls.Add($control)
    return $control
}

function Add-Option {
    param([string]$Text, [int]$X, [int]$Y, $Parent)

    $control = New-Object System.Windows.Forms.CheckBox
    $control.Text = $Text
    $control.AutoSize = $true
    $control.Checked = $true
    $control.Location = [System.Drawing.Point]::new($X, $Y)
    $Parent.Controls.Add($control)
    return $control
}

function Add-MetadataField {
    param($Parent, [string]$LabelText, [int]$Y)

    Add-Label -Text $LabelText -X 12 -Y $Y -Width 125 -Parent $Parent | Out-Null
    $field = New-Object System.Windows.Forms.TextBox
    $field.Location = [System.Drawing.Point]::new(140, ($Y - 3))
    $field.Size = [System.Drawing.Size]::new(590, 23)
    $Parent.Controls.Add($field)
    return $field
}

Add-Label 'Source Folder:' 20 18 | Out-Null
$sourceBox = Add-TextBox 155 16 585
$sourceBrowse = Add-BrowseButton 'Browse...' 755 15

Add-Label 'Output Folder:' 20 54 | Out-Null
$outputBox = Add-TextBox 155 52 585
$outputBrowse = Add-BrowseButton 'Browse...' 755 51

$metadataGroup = New-Object System.Windows.Forms.GroupBox
$metadataGroup.Text = 'Application metadata'
$metadataGroup.Location = [System.Drawing.Point]::new(20, 88)
$metadataGroup.Size = [System.Drawing.Size]::new(820, 185)
$form.Controls.Add($metadataGroup)

$nameBox = Add-MetadataField $metadataGroup 'Display name:' 28
$versionBox = Add-MetadataField $metadataGroup 'Version:' 58
$publisherBox = Add-MetadataField $metadataGroup 'Publisher:' 88
$installBox = Add-MetadataField $metadataGroup 'EXE install command:' 118
$uninstallBox = Add-MetadataField $metadataGroup 'EXE uninstall command:' 148

$optionsGroup = New-Object System.Windows.Forms.GroupBox
$optionsGroup.Text = 'Output options'
$optionsGroup.Location = [System.Drawing.Point]::new(20, 282)
$optionsGroup.Size = [System.Drawing.Size]::new(820, 66)
$form.Controls.Add($optionsGroup)

$detectCheck = Add-Option 'Generate Detect.ps1' 15 27 $optionsGroup
$installCheck = Add-Option 'Generate Install.ps1' 185 27 $optionsGroup
$uninstallCheck = Add-Option 'Generate Uninstall.ps1' 365 27 $optionsGroup
$intuneWinCheck = Add-Option 'Create .intunewin' 570 27 $optionsGroup

$jsonCheck = New-Object System.Windows.Forms.CheckBox
$jsonCheck.Text = 'Create Intune JSON'
$jsonCheck.AutoSize = $true
$jsonCheck.Checked = $true
$jsonCheck.Location = [System.Drawing.Point]::new(20, 358)
$form.Controls.Add($jsonCheck)

Add-Label 'Icon file:' 20 393 | Out-Null
$iconBox = Add-TextBox 155 391 585
$iconBrowse = Add-BrowseButton 'Browse...' 755 390

Add-Label 'Icon HTTPS URL:' 20 429 130 | Out-Null
$iconUrlBox = Add-TextBox 155 427 585
$iconDownload = Add-BrowseButton 'Download' 755 426

$processButton = New-Object System.Windows.Forms.Button
$processButton.Text = 'Process Package'
$processButton.Location = [System.Drawing.Point]::new(20, 465)
$processButton.Size = [System.Drawing.Size]::new(160, 36)
$form.Controls.Add($processButton)

$status = New-Object System.Windows.Forms.TextBox
$status.Location = [System.Drawing.Point]::new(20, 510)
$status.Size = [System.Drawing.Size]::new(820, 135)
$status.Multiline = $true
$status.ScrollBars = 'Vertical'
$status.ReadOnly = $true
$form.Controls.Add($status)

$folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog

$sourceBrowse.Add_Click({
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $sourceBox.Text = $folderDialog.SelectedPath
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) {
            $outputBox.Text = Join-Path (Split-Path $folderDialog.SelectedPath -Parent) 'IntuneOutput'
        }
    }
})

$outputBrowse.Add_Click({
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $outputBox.Text = $folderDialog.SelectedPath
    }
})

$iconBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Filter = 'Icon files (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg|All files (*.*)|*.*'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $iconBox.Text = $dialog.FileName
    }
})

$iconDownload.Add_Click({
    try {
        $uri = [Uri]$iconUrlBox.Text.Trim()
        if ($uri.Scheme -ne 'https') {
            throw 'Gebruik een HTTPS-URL voor het icoon.'
        }
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) {
            throw 'Kies eerst een uitvoermap.'
        }

        $iconFolder = Join-Path $outputBox.Text 'Icons'
        [void](New-Item -ItemType Directory -Path $iconFolder -Force)

        $extension = [IO.Path]::GetExtension($uri.AbsolutePath)
        if ($extension -notin @('.png', '.jpg', '.jpeg')) {
            $extension = '.png'
        }

        $iconPath = Join-Path $iconFolder ('AppIcon' + $extension)
        Invoke-WebRequest -Uri $uri -OutFile $iconPath -UseBasicParsing -TimeoutSec 30
        $iconBox.Text = $iconPath
        $status.AppendText("Icoon opgeslagen: $iconPath`r`n")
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
            throw 'Kies een uitvoermap buiten de bronmap.'
        }

        [void](New-Item -ItemType Directory -Path $output -Force)
        $status.Clear()

        $childPackages = @(
            Get-ChildItem -LiteralPath $source -Directory -ErrorAction Stop |
                Where-Object { $_.Name -notin @('Files', 'Content', 'SourceFiles') } |
                Where-Object {
                    $null -ne (
                        Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue |
                            Where-Object { $_.Extension -in @('.msi', '.exe') } |
                            Select-Object -First 1
                    )
                }
        )

        if ($childPackages.Count -gt 0) {
            $packageFolders = $childPackages
        }
        else {
            $sourceInstallers = @(
                Get-ChildItem -LiteralPath $source -File -Recurse -ErrorAction Stop |
                    Where-Object { $_.Extension -in @('.msi', '.exe') }
            )

            if ($sourceInstallers.Count -eq 0) {
                throw 'Geen MSI- of EXE-bestanden gevonden.'
            }

            $packageFolders = @(Get-Item -LiteralPath $source)
        }

        foreach ($folder in $packageFolders) {
            $package = Get-PackageInfo -Folder $folder.FullName
            $isSingle = $packageFolders.Count -eq 1

            $displayName = if ($isSingle -and $nameBox.Text) {
                $nameBox.Text
            } else {
                $package.Metadata.ProductName
            }
            $version = if ($isSingle -and $versionBox.Text) {
                $versionBox.Text
            } else {
                $package.Metadata.ProductVersion
            }
            $publisher = if ($isSingle -and $publisherBox.Text) {
                $publisherBox.Text
            } else {
                $package.Metadata.Manufacturer
            }

            if ([string]::IsNullOrWhiteSpace($displayName)) {
                $displayName = Split-Path $folder.FullName -Leaf
            }

            $packageOutput = Join-Path $output (Split-Path $folder.FullName -Leaf)
            [void](New-Item -ItemType Directory -Path $packageOutput -Force)

            $stage = Join-Path $packageOutput 'PackageContent'
            if (Test-Path -LiteralPath $stage) {
                Remove-Item -LiteralPath $stage -Recurse -Force
            }
            [void](New-Item -ItemType Directory -Path $stage -Force)

            Get-ChildItem -LiteralPath $folder.FullName -Force |
                Copy-Item -Destination $stage -Recurse -Force

            $setupRelativePath = $package.Setup.FullName.Substring(
                $package.Folder.TrimEnd('\').Length
            ).TrimStart('\')

            if ($package.Type -eq 'MSI') {
                if ([string]::IsNullOrWhiteSpace($package.Metadata.ProductCode)) {
                    throw "MSI ProductCode ontbreekt voor '$displayName'."
                }
                $installCommand = "msiexec.exe /i `"$setupRelativePath`" /qn /norestart"
                $uninstallCommand = "msiexec.exe /x $($package.Metadata.ProductCode) /qn /norestart"
            }
            else {
                $installCommand = $installBox.Text
                $uninstallCommand = $uninstallBox.Text
            }

            New-PackageScripts `
                -Package $package `
                -StageFolder $stage `
                -SetupRelativePath $setupRelativePath `
                -InstallInput $installCommand `
                -UninstallInput $uninstallCommand `
                -MakeInstall $installCheck.Checked `
                -MakeUninstall $uninstallCheck.Checked `
                -MakeDetect $detectCheck.Checked | Out-Null

            $setupForPackaging = if ($installCheck.Checked) {
                'Install.ps1'
            } else {
                $setupRelativePath
            }

            $intuneWinPath = $null
            if ($intuneWinCheck.Checked) {
                if (-not (Test-Path -LiteralPath $toolPath -PathType Leaf)) {
                    throw "IntuneWinAppUtil.exe niet gevonden: $toolPath"
                }

                $arguments = "-c `"$stage`" -s `"$setupForPackaging`" -o `"$packageOutput`" -q"
                $process = Start-Process -FilePath $toolPath `
                    -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden

                if ($process.ExitCode -ne 0) {
                    throw "IntuneWinAppUtil is mislukt voor '$displayName' (exitcode $($process.ExitCode))."
                }

                $intuneWinPath = Join-Path $packageOutput (
                    [IO.Path]::GetFileNameWithoutExtension($setupForPackaging) + '.intunewin'
                )
                if (-not (Test-Path -LiteralPath $intuneWinPath -PathType Leaf)) {
                    $latest = Get-ChildItem -LiteralPath $packageOutput -Filter '*.intunewin' -File |
                        Sort-Object LastWriteTime -Descending |
                        Select-Object -First 1
                    if ($latest) {
                        $intuneWinPath = $latest.FullName
                    }
                    else {
                        throw 'IntuneWinAppUtil gaf geen .intunewin-bestand terug.'
                    }
                }
            }

            $iconPath = $null
            if ($iconBox.Text -and (Test-Path -LiteralPath $iconBox.Text -PathType Leaf)) {
                $iconPath = Join-Path $packageOutput (Split-Path $iconBox.Text -Leaf)
                if ((Resolve-Path -LiteralPath $iconBox.Text).ProviderPath -ne $iconPath) {
                    Copy-Item -LiteralPath $iconBox.Text -Destination $iconPath -Force
                }
            }

            if ($jsonCheck.Checked) {
                if ($package.Type -eq 'MSI') {
                    $detectionRules = @(@{
                        type               = 'msiProductCode'
                        productCode        = $package.Metadata.ProductCode
                        productVersion     = $version
                        detectionType      = 'exists'
                    })
                }
                else {
                    $detectionRules = @(@{
                        type                = 'customScript'
                        scriptFile          = 'Detect.ps1'
                        requiresUatReview   = $true
                    })
                }

                $manifest = [ordered]@{
                    schemaVersion       = '1.0'
                    preparationOnly     = $true
                    uploadedToIntune    = $false
                    assigned            = $false
                    '@odata.type'       = '#microsoft.graph.win32LobApp'
                    displayName         = $displayName
                    displayVersion      = $version
                    description         = "$displayName $version"
                    publisher           = $publisher
                    installCommandLine  = if ($installCheck.Checked) {
                        'powershell.exe -ExecutionPolicy Bypass -File Install.ps1'
                    } else {
                        $installCommand
                    }
                    uninstallCommandLine = if ($uninstallCheck.Checked) {
                        'powershell.exe -ExecutionPolicy Bypass -File Uninstall.ps1'
                    } else {
                        $uninstallCommand
                    }
                    installerType       = $package.Type
                    productCode         = $package.Metadata.ProductCode
                    detectionRules      = $detectionRules
                    sourceFolder        = $package.Folder
                    setupFile           = $package.Setup.Name
                    intuneWinFile       = $intuneWinPath
                    iconFile            = $iconPath
                    minimumSupportedOperatingSystem = @{ v10_1607 = $true }
                }

                if ($iconPath) {
                    $iconBytes = [IO.File]::ReadAllBytes($iconPath)
                    $mimeType = if ([IO.Path]::GetExtension($iconPath) -ieq '.png') {
                        'image/png'
                    } else {
                        'image/jpeg'
                    }
                    $manifest.icon = @{
                        '@odata.type' = '#microsoft.graph.mimeContent'
                        type          = $mimeType
                        value         = [Convert]::ToBase64String($iconBytes)
                    }
                }

                $jsonPath = Join-Path $packageOutput 'IntuneImport.json'
                $manifest | ConvertTo-Json -Depth 10 |
                    Set-Content -LiteralPath $jsonPath -Encoding UTF8
            }

            $status.AppendText("Gereed: $displayName $version`r`n")
            $status.AppendText("Uitvoer: $packageOutput`r`n")
            if ($intuneWinPath) {
                $status.AppendText("IntuneWin: $intuneWinPath`r`n")
            }
            if ($jsonCheck.Checked) {
                $status.AppendText("JSON: $(Join-Path $packageOutput 'IntuneImport.json')`r`n")
            }
            $status.AppendText(
                "Bestanden: MSI $($package.MSI_Count), EXE $($package.EXE_Count), MST $($package.MST_Count), MSP $($package.MSP_Count)`r`n`r`n"
            )
        }

        [void][System.Windows.Forms.MessageBox]::Show(
            'Pakketvoorbereiding afgerond. Controleer en test de uitvoer in UAT. Er is niets naar Intune geüpload of toegewezen.',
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