[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    throw 'This application requires Windows.'
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$toolPath = Join-Path $scriptRoot 'Tools\IntuneWinAppUtil.exe'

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
        $resolved = (Resolve-Path -LiteralPath $MsiPath -ErrorAction Stop).ProviderPath
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase($resolved, 0)
        $view = $database.OpenView('SELECT `Property`, `Value` FROM `Property`')
        $view.Execute()

        while ($null -ne ($record = $view.Fetch())) {
            $name = $record.StringData(1)
            $value = $record.StringData(2)

            if ($result.Contains($name)) {
                $result[$name] = $value
            }

            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record)
            $record = $null
        }

        [PSCustomObject]$result
    }
    catch {
        throw "MSI metadata could not be read: $($_.Exception.Message)"
    }
    finally {
        foreach ($object in @($record, $view, $database, $installer)) {
            if ($null -ne $object -and [Runtime.InteropServices.Marshal]::IsComObject($object)) {
                [void][Runtime.InteropServices.Marshal]::ReleaseComObject($object)
            }
        }
    }
}

function Get-PackageInfo {
    param([Parameter(Mandatory)][string]$PackageFolder)

    $packageFolder = (Resolve-Path -LiteralPath $PackageFolder -ErrorAction Stop).ProviderPath
    $files = @(Get-ChildItem -LiteralPath $packageFolder -File -Recurse -ErrorAction Stop)
    $msiFiles = @($files | Where-Object { $_.Extension -ieq '.msi' } | Sort-Object FullName)
    $exeFiles = @($files | Where-Object { $_.Extension -ieq '.exe' } | Sort-Object FullName)

    if ($msiFiles.Count -gt 0) {
        $setup = $msiFiles |
            Where-Object { $_.DirectoryName -eq $packageFolder } |
            Select-Object -First 1

        if ($null -eq $setup) {
            $setup = $msiFiles[0]
        }

        $metadata = Get-MsiMetadata -MsiPath $setup.FullName

        [PSCustomObject]@{
            PackageFolder = $packageFolder
            InstallerType = 'MSI'
            SetupFile = $setup.FullName
            SetupName = $setup.Name
            SetupRelativePath = $setup.FullName.Substring($packageFolder.TrimEnd('\').Length).TrimStart('\', '/')
            Metadata = $metadata
        }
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
            ProductName = $versionInfo.ProductName
            ProductVersion = $versionInfo.ProductVersion
            Manufacturer = $versionInfo.CompanyName
            ProductCode = $null
        }

        if ([string]::IsNullOrWhiteSpace($metadata.ProductName)) {
            $metadata.ProductName = [IO.Path]::GetFileNameWithoutExtension($setup.Name)
        }

        [PSCustomObject]@{
            PackageFolder = $packageFolder
            InstallerType = 'EXE'
            SetupFile = $setup.FullName
            SetupName = $setup.Name
            SetupRelativePath = $setup.FullName.Substring($packageFolder.TrimEnd('\').Length).TrimStart('\', '/')
            Metadata = $metadata
        }
    }
    else {
        throw "No MSI or EXE installer was found in '$packageFolder'."
    }
}

function Split-CommandLine {
    param([Parameter(Mandatory)][string]$CommandLine)

    $match = [regex]::Match(
        $CommandLine,
        '^\s*(?:"(?<file>[^"]+)"|(?<file>\S+))(?:\s+(?<args>.*))?$'
    )

    if (-not $match.Success) {
        throw "Invalid command line: $CommandLine"
    }

    [PSCustomObject]@{
        File = $match.Groups['file'].Value
        Arguments = $match.Groups['args'].Value
    }
}

function Quote-PowerShellString {
    param([AllowEmptyString()][string]$Value)
    ConvertTo-Json -InputObject $Value -Compress
}

function Write-PackageScripts {
    param(
        [Parameter(Mandatory)]$Package,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$InstallCommand,
        [Parameter(Mandatory)][string]$UninstallCommand,
        [bool]$GenerateInstall,
        [bool]$GenerateUninstall,
        [bool]$GenerateDetect
    )

    if ($Package.InstallerType -eq 'MSI') {
        $installFile = 'msiexec.exe'
        $installArguments = "/i `"$($Package.SetupRelativePath)`" /qn /norestart"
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
`$folder = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file = $(Quote-PowerShellString $installFile)
`$arguments = $(Quote-PowerShellString $installArguments)
if (-not [IO.Path]::IsPathRooted(`$file) -and (Test-Path -LiteralPath (Join-Path `$folder `$file))) {
    `$file = Join-Path `$folder `$file
}
`$process = Start-Process -FilePath `$file -ArgumentList `$arguments -WorkingDirectory `$folder -Wait -PassThru
if (`$process.ExitCode -notin @(0,3010)) { throw "Install failed with exit code `$(`$process.ExitCode)." }
exit 0
"@

    $uninstallScript = @"
`$ErrorActionPreference = 'Stop'
`$folder = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file = $(Quote-PowerShellString $uninstallFile)
`$arguments = $(Quote-PowerShellString $uninstallArguments)
if (-not [IO.Path]::IsPathRooted(`$file) -and (Test-Path -LiteralPath (Join-Path `$folder `$file))) {
    `$file = Join-Path `$folder `$file
}
`$process = Start-Process -FilePath `$file -ArgumentList `$arguments -WorkingDirectory `$folder -Wait -PassThru
if (`$process.ExitCode -notin @(0,3010,1605,1614)) { throw "Uninstall failed with exit code `$(`$process.ExitCode)." }
exit 0
"@

    if ($Package.InstallerType -eq 'MSI' -and $Package.Metadata.ProductCode) {
        $productCode = Quote-PowerShellString $Package.Metadata.ProductCode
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
        $displayName = Quote-PowerShellString ([string]$Package.Metadata.ProductName)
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
        Set-Content -LiteralPath (Join-Path $Folder 'Install.ps1') -Value $installScript -Encoding UTF8
    }
    if ($GenerateUninstall) {
        Set-Content -LiteralPath (Join-Path $Folder 'Uninstall.ps1') -Value $uninstallScript -Encoding UTF8
    }
    if ($GenerateDetect) {
        Set-Content -LiteralPath (Join-Path $Folder 'Detect.ps1') -Value $detectScript -Encoding UTF8
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Intune Packaging Factory - Local UAT Builder'
$form.Size = [System.Drawing.Size]::new(850,700)
$form.StartPosition = 'CenterScreen'

function Add-Label($text,$x,$y,$width=130,$parent=$form) {
    $control = New-Object System.Windows.Forms.Label
    $control.Text = $text
    $control.Location = [System.Drawing.Point]::new($x,$y)
    $control.Size = [System.Drawing.Size]::new($width,24)
    $parent.Controls.Add($control)
    $control
}

function Add-Text($x,$y,$width=550,$parent=$form) {
    $control = New-Object System.Windows.Forms.TextBox
    $control.Location = [System.Drawing.Point]::new($x,$y)
    $control.Size = [System.Drawing.Size]::new($width,24)
    $parent.Controls.Add($control)
    $control
}

function Add-Button($text,$x,$y,$width=85,$parent=$form) {
    $control = New-Object System.Windows.Forms.Button
    $control.Text = $text
    $control.Location = [System.Drawing.Point]::new($x,$y)
    $control.Size = [System.Drawing.Size]::new($width,26)
    $parent.Controls.Add($control)
    $control
}

Add-Label 'Source Folder:' 20 18 | Out-Null
$sourceBox = Add-Text 155 16 585
$sourceBrowse = Add-Button 'Browse...' 755 15

Add-Label 'Output Folder:' 20 54 | Out-Null
$outputBox = Add-Text 155 52 585
$outputBrowse = Add-Button 'Browse...' 755 51

$metadataGroup = New-Object System.Windows.Forms.GroupBox
$metadataGroup.Text = 'Application metadata'
$metadataGroup.Location = [System.Drawing.Point]::new(20,88)
$metadataGroup.Size = [System.Drawing.Size]::new(820,185)
$form.Controls.Add($metadataGroup)

function Add-MetadataField($labelText,$y) {
    Add-Label $labelText 12 $y 125 $metadataGroup | Out-Null
    $field = Add-Text 140 ($y - 3) 590 $metadataGroup
    $field
}

$nameBox = Add-MetadataField 'Display name:' 28
$versionBox = Add-MetadataField 'Version:' 58
$publisherBox = Add-MetadataField 'Publisher:' 88
$installBox = Add-MetadataField 'EXE install command:' 118
$uninstallBox = Add-MetadataField 'EXE uninstall command:' 148

$options = New-Object System.Windows.Forms.GroupBox
$options.Text = 'Output options'
$options.Location = [System.Drawing.Point]::new(20,282)
$options.Size = [System.Drawing.Size]::new(820,66)
$form.Controls.Add($options)

function Add-Checkbox($text,$x,$y,$parent) {
    $control = New-Object System.Windows.Forms.CheckBox
    $control.Text = $text
    $control.Checked = $true
    $control.AutoSize = $true
    $control.Location = [System.Drawing.Point]::new($x,$y)
    $parent.Controls.Add($control)
    $control
}

$detectCheck = Add-Checkbox 'Generate Detect.ps1' 15 27 $options
$installCheck = Add-Checkbox 'Generate Install.ps1' 185 27 $options
$uninstallCheck = Add-Checkbox 'Generate Uninstall.ps1' 365 27 $options
$intuneWinCheck = Add-Checkbox 'Create .intunewin' 570 27 $options

$jsonCheck = New-Object System.Windows.Forms.CheckBox
$jsonCheck.Text = 'Create Intune JSON'
$jsonCheck.Checked = $true
$jsonCheck.AutoSize = $true
$jsonCheck.Location = [System.Drawing.Point]::new(20,358)
$form.Controls.Add($jsonCheck)

Add-Label 'Icon file:' 20 393 | Out-Null
$iconBox = Add-Text 155 391 585
$iconBrowse = Add-Button 'Browse...' 755 390

Add-Label 'Icon HTTPS URL:' 20 429 130 | Out-Null
$iconUrlBox = Add-Text 155 427 585
$iconDownload = Add-Button 'Download' 755 426

$processButton = Add-Button 'Process Package' 20 465 160
$processButton.Font = [System.Drawing.Font]::new('Segoe UI',10,[System.Drawing.FontStyle]::Bold)

$status = New-Object System.Windows.Forms.TextBox
$status.Location = [System.Drawing.Point]::new(20,510)
$status.Size = [System.Drawing.Size]::new(820,135)
$status.Multiline = $true
$status.ScrollBars = 'Vertical'
$status.ReadOnly = $true
$form.Controls.Add($status)

$folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog

function Update-Metadata {
    if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) {
        return
    }

    $source = (Resolve-Path -LiteralPath $sourceBox.Text -ErrorAction Stop).ProviderPath

    $children = @(
        Get-ChildItem -LiteralPath $source -Directory -ErrorAction Stop |
            Where-Object { $_.Name -notin @('Files','Content','SourceFiles') } |
            Where-Object {
                $null -ne (
                    Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue |
                        Where-Object { $_.Extension -in @('.msi','.exe') } |
                        Select-Object -First 1
                )
            }
    )

    if ($children.Count -gt 1) {
        $nameBox.Text = ''
        $versionBox.Text = ''
        $publisherBox.Text = ''
        $status.AppendText("Root folder: $($children.Count) packages found. Each package keeps its own metadata.`r`n")
        return
    }

    $metadataFolder = if ($children.Count -eq 1) { $children[0].FullName } else { $source }

    try {
        $package = Get-PackageInfo -PackageFolder $metadataFolder
        $nameBox.Text = [string]$package.Metadata.ProductName
        $versionBox.Text = [string]$package.Metadata.ProductVersion
        $publisherBox.Text = [string]$package.Metadata.Manufacturer
        $status.AppendText("Metadata loaded: $($nameBox.Text) | $($versionBox.Text) | $($publisherBox.Text)`r`n")
    }
    catch {
        $status.AppendText("Metadata could not be loaded: $($_.Exception.Message)`r`n")
    }
}

$sourceBrowse.Add_Click({
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $sourceBox.Text = $folderDialog.SelectedPath
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) {
            $outputBox.Text = Join-Path (Split-Path $folderDialog.SelectedPath -Parent) 'IntuneOutput'
        }
        Update-Metadata
    }
})

$outputBrowse.Add_Click({
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $outputBox.Text = $folderDialog.SelectedPath
    }
})

$iconBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Filter = 'Icon images (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg|All files (*.*)|*.*'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $iconBox.Text = $dialog.FileName
    }
})

$iconDownload.Add_Click({
    try {
        $uri = [Uri]$iconUrlBox.Text.Trim()
        if ($uri.Scheme -ne 'https') { throw 'Use an HTTPS URL.' }
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) { throw 'Select an output folder first.' }

        $iconFolder = Join-Path $outputBox.Text 'Icons'
        [void](New-Item -ItemType Directory -Path $iconFolder -Force)
        $extension = [IO.Path]::GetExtension($uri.AbsolutePath)
        if ($extension -notin @('.png','.jpg','.jpeg')) { $extension = '.png' }
        $iconPath = Join-Path $iconFolder ('AppIcon' + $extension)
        Invoke-WebRequest -Uri $uri -OutFile $iconPath -UseBasicParsing -TimeoutSec 30
        $iconBox.Text = $iconPath
        $status.AppendText("Icon downloaded: $iconPath`r`n")
    }
    catch {
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,'Icon download failed')
    }
})

$processButton.Add_Click({
    $processButton.Enabled = $false

    try {
        if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) {
            throw 'Select a valid source folder.'
        }
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) {
            throw 'Select an output folder.'
        }

        $source = (Resolve-Path -LiteralPath $sourceBox.Text).ProviderPath
        $output = [IO.Path]::GetFullPath($outputBox.Text)

        if ($output.StartsWith($source.TrimEnd('\') + '\',[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Output folder must be outside the source folder.'
        }

        [void](New-Item -ItemType Directory -Path $output -Force)
        $status.Clear()

        $children = @(
            Get-ChildItem -LiteralPath $source -Directory -ErrorAction Stop |
                Where-Object { $_.Name -notin @('Files','Content','SourceFiles') } |
                Where-Object {
                    $null -ne (
                        Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue |
                            Where-Object { $_.Extension -in @('.msi','.exe') } |
                            Select-Object -First 1
                    )
                }
        )

        if ($children.Count -gt 0) {
            $packageFolders = $children
        }
        else {
            $sourceInstallers = @(
                Get-ChildItem -LiteralPath $source -File -Recurse -ErrorAction Stop |
                    Where-Object { $_.Extension -in @('.msi','.exe') }
            )
            if ($sourceInstallers.Count -eq 0) { throw 'No MSI or EXE installer found.' }
            $packageFolders = @(Get-Item -LiteralPath $source)
        }

        foreach ($folder in $packageFolders) {
            $package = Get-PackageInfo -PackageFolder $folder.FullName
            $single = $packageFolders.Count -eq 1

            $displayName = if ($single -and $nameBox.Text) { $nameBox.Text } else { $package.Metadata.ProductName }
            $version = if ($single -and $versionBox.Text) { $versionBox.Text } else { $package.Metadata.ProductVersion }
            $publisher = if ($single -and $publisherBox.Text) { $publisherBox.Text } else { $package.Metadata.Manufacturer }

            if ([string]::IsNullOrWhiteSpace($displayName)) {
                $displayName = Split-Path $folder.FullName -Leaf
            }

            $packageOutput = Join-Path $output (Split-Path $folder.FullName -Leaf)
            [void](New-Item -ItemType Directory -Path $packageOutput -Force)

            $stage = Join-Path ([IO.Path]::GetTempPath()) ('IntunePackagingFactory-' + [Guid]::NewGuid().ToString('N'))
            [void](New-Item -ItemType Directory -Path $stage -Force)

            $intuneWinPath = $null

            try {
                Get-ChildItem -LiteralPath $folder.FullName -Force |
                    Copy-Item -Destination $stage -Recurse -Force

                if ($package.InstallerType -eq 'MSI') {
                    if ([string]::IsNullOrWhiteSpace($package.Metadata.ProductCode)) {
                        throw "MSI ProductCode is missing for '$displayName'."
                    }
                    $installCommand = "msiexec.exe /i `"$($package.SetupRelativePath)`" /qn /norestart"
                    $uninstallCommand = "msiexec.exe /x $($package.Metadata.ProductCode) /qn /norestart"
                }
                else {
                    if ([string]::IsNullOrWhiteSpace($installBox.Text) -or [string]::IsNullOrWhiteSpace($uninstallBox.Text)) {
                        throw "EXE package '$displayName' requires explicit install and uninstall command lines."
                    }
                    $installCommand = $installBox.Text
                    $uninstallCommand = $uninstallBox.Text
                }

                Write-PackageScripts `
                    -Package $package `
                    -Folder $stage `
                    -InstallCommand $installCommand `
                    -UninstallCommand $uninstallCommand `
                    -GenerateInstall $installCheck.Checked `
                    -GenerateUninstall $uninstallCheck.Checked `
                    -GenerateDetect $detectCheck.Checked

                foreach ($scriptName in @('Install.ps1','Uninstall.ps1','Detect.ps1')) {
                    $include = switch ($scriptName) {
                        'Install.ps1' { $installCheck.Checked }
                        'Uninstall.ps1' { $uninstallCheck.Checked }
                        'Detect.ps1' { $detectCheck.Checked }
                    }
                    $sourceScript = Join-Path $stage $scriptName
                    if ($include -and (Test-Path -LiteralPath $sourceScript -PathType Leaf)) {
                        Copy-Item -LiteralPath $sourceScript -Destination (Join-Path $packageOutput $scriptName) -Force
                    }
                }

                if ($intuneWinCheck.Checked) {
                    if (-not (Test-Path -LiteralPath $toolPath -PathType Leaf)) {
                        throw "IntuneWinAppUtil.exe was not found at '$toolPath'."
                    }

                    $setupForPackaging = if ($installCheck.Checked) { 'Install.ps1' } else { $package.SetupRelativePath }
                    $arguments = "-c `"$stage`" -s `"$setupForPackaging`" -o `"$packageOutput`" -q"
                    $packager = Start-Process -FilePath $toolPath -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden

                    if ($packager.ExitCode -ne 0) {
                        throw "IntuneWinAppUtil failed for '$displayName' with exit code $($packager.ExitCode)."
                    }

                    $intuneWinPath = Join-Path $packageOutput ([IO.Path]::GetFileNameWithoutExtension($setupForPackaging) + '.intunewin')
                    if (-not (Test-Path -LiteralPath $intuneWinPath -PathType Leaf)) {
                        $latest = Get-ChildItem -LiteralPath $packageOutput -Filter '*.intunewin' -File |
                            Sort-Object LastWriteTime -Descending |
                            Select-Object -First 1
                        if ($latest) { $intuneWinPath = $latest.FullName }
                        else { throw 'IntuneWinAppUtil completed but no .intunewin file was found.' }
                    }
                }

                $iconPath = $null
                if ($iconBox.Text -and (Test-Path -LiteralPath $iconBox.Text -PathType Leaf)) {
                    $iconPath = Join-Path $packageOutput (Split-Path $iconBox.Text -Leaf)
                    Copy-Item -LiteralPath $iconBox.Text -Destination $iconPath -Force
                }

                if ($jsonCheck.Checked) {
                    $detectionRules = if ($package.InstallerType -eq 'MSI') {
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
                        } else {
                            $installCommand
                        }
                        uninstallCommandLine = if ($uninstallCheck.Checked) {
                            'powershell.exe -ExecutionPolicy Bypass -File .\Uninstall.ps1'
                        } else {
                            $uninstallCommand
                        }
                        installerType = $package.InstallerType
                        productCode = $package.Metadata.ProductCode
                        detectionRules = $detectionRules
                        sourceFolder = $package.PackageFolder
                        setupFile = $package.SetupName
                        intuneWinFile = $intuneWinPath
                        iconFile = $iconPath
                        minimumSupportedOperatingSystem = @{ v10_1607 = $true }
                    }

                    if ($iconPath) {
                        $iconBytes = [IO.File]::ReadAllBytes($iconPath)
                        $mime = if ([IO.Path]::GetExtension($iconPath) -ieq '.png') { 'image/png' } else { 'image/jpeg' }
                        $manifest.icon = @{
                            '@odata.type' = '#microsoft.graph.mimeContent'
                            type = $mime
                            value = [Convert]::ToBase64String($iconBytes)
                        }
                    }

                    $manifest | ConvertTo-Json -Depth 10 |
                        Set-Content -LiteralPath (Join-Path $packageOutput 'IntuneImport.json') -Encoding UTF8
                }

                $status.AppendText("Prepared: $displayName $version`r`nOutput: $packageOutput`r`n")
                if ($intuneWinPath) { $status.AppendText("IntuneWin: $intuneWinPath`r`n") }
                if ($jsonCheck.Checked) { $status.AppendText("JSON: $(Join-Path $packageOutput 'IntuneImport.json')`r`n") }
                $status.AppendText("`r`n")
            }
            finally {
                if (Test-Path -LiteralPath $stage) {
                    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        [void][System.Windows.Forms.MessageBox]::Show(
            'Package preparation completed. Review and test in UAT. Nothing was uploaded or assigned to Intune.',
            'Complete'
        )
    }
    catch {
        $status.AppendText("ERROR: $($_.Exception.Message)`r`n")
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,'Processing failed')
    }
    finally {
        $processButton.Enabled = $true
    }
})

[void]$form.ShowDialog()
