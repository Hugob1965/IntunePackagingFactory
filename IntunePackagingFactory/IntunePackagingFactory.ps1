[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Intune Packaging Factory requires Windows.' }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$modules = Join-Path $root 'Modules'
Import-Module (Join-Path $modules 'Analyze-Package.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $modules 'Generate-Scripts.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $modules 'Build-IntuneWin.psm1') -Force -ErrorAction Stop

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Intune Packaging Factory v1.1 - UAT package builder'
$form.Size = New-Object System.Drawing.Size(850, 710)
$form.MinimumSize = New-Object System.Drawing.Size(850, 710)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

function Add-Label {
    param([string]$Text,[int]$X,[int]$Y,[int]$Width=130,[System.Windows.Forms.Control]$Parent=$form)
    $control = New-Object System.Windows.Forms.Label
    $control.Text = $Text
    $control.Location = New-Object System.Drawing.Point($X,$Y)
    $control.Size = New-Object System.Drawing.Size($Width,24)
    $Parent.Controls.Add($control)
    return $control
}
function Add-TextBox {
    param([int]$X,[int]$Y,[int]$Width=550,[System.Windows.Forms.Control]$Parent=$form)
    $control = New-Object System.Windows.Forms.TextBox
    $control.Location = New-Object System.Drawing.Point($X,$Y)
    $control.Size = New-Object System.Drawing.Size($Width,24)
    $Parent.Controls.Add($control)
    return $control
}
function Add-CheckBox {
    param([string]$Text,[int]$X,[int]$Y,[System.Windows.Forms.Control]$Parent)
    $control = New-Object System.Windows.Forms.CheckBox
    $control.Text = $Text
    $control.AutoSize = $true
    $control.Checked = $true
    $control.Location = New-Object System.Drawing.Point($X,$Y)
    $Parent.Controls.Add($control)
    return $control
}
function Add-BrowseButton {
    param([string]$Text,[int]$X,[int]$Y)
    $control = New-Object System.Windows.Forms.Button
    $control.Text = $Text
    $control.Location = New-Object System.Drawing.Point($X,$Y)
    $control.Size = New-Object System.Drawing.Size(85,26)
    $form.Controls.Add($control)
    return $control
}
function Add-MetadataField {
    param([System.Windows.Forms.Control]$Parent,[string]$Label,[int]$Y)
    Add-Label -Text $Label -X 12 -Y $Y -Width 125 -Parent $Parent | Out-Null
    $field = New-Object System.Windows.Forms.TextBox
    $field.Location = New-Object System.Drawing.Point(140,$Y - 3)
    $field.Size = New-Object System.Drawing.Size(590,23)
    $Parent.Controls.Add($field)
    return $field
}

Add-Label 'Source Folder:' 20 18 | Out-Null
$sourceBox = Add-TextBox 155 16 585
$sourceBrowse = Add-BrowseButton 'Browse...' 755 15
Add-Label 'Output Folder:' 20 54 | Out-Null
$outputBox = Add-TextBox 155 52 585
$outputBrowse = Add-BrowseButton 'Browse...' 755 51

$metaGroup = New-Object System.Windows.Forms.GroupBox
$metaGroup.Text = 'Application metadata (review/edit for a single package)'
$metaGroup.Location = New-Object System.Drawing.Point(20,88)
$metaGroup.Size = New-Object System.Drawing.Size(820,185)
$form.Controls.Add($metaGroup)
$nameBox = Add-MetadataField $metaGroup 'Display name:' 28
$versionBox = Add-MetadataField $metaGroup 'Version:' 58
$publisherBox = Add-MetadataField $metaGroup 'Publisher:' 88
$installBox = Add-MetadataField $metaGroup 'EXE install command:' 118
$uninstallBox = Add-MetadataField $metaGroup 'EXE uninstall command:' 148

$options = New-Object System.Windows.Forms.GroupBox
$options.Text = 'Generate outputs'
$options.Location = New-Object System.Drawing.Point(20,282)
$options.Size = New-Object System.Drawing.Size(820,66)
$form.Controls.Add($options)
$detectCheck = Add-CheckBox 'Detect.ps1' 15 27 $options
$installCheck = Add-CheckBox 'Install.ps1' 150 27 $options
$uninstallCheck = Add-CheckBox 'Uninstall.ps1' 280 27 $options
$winCheck = Add-CheckBox 'Create .intunewin' 430 27 $options
$jsonCheck = Add-CheckBox 'Create Intune JSON' 610 27 $options

Add-Label 'Icon file:' 20 367 | Out-Null
$iconBox = Add-TextBox 155 365 585
$iconBrowse = Add-BrowseButton 'Browse...' 755 364
Add-Label 'Icon HTTPS URL:' 20 403 130 | Out-Null
$iconUrlBox = Add-TextBox 155 401 585
$iconDownload = Add-BrowseButton 'Download' 755 400

$process = New-Object System.Windows.Forms.Button
$process.Text = 'Process Package'
$process.Location = New-Object System.Drawing.Point(20,442)
$process.Size = New-Object System.Drawing.Size(160,36)
$process.Font = New-Object System.Drawing.Font('Segoe UI',10,[System.Drawing.FontStyle]::Bold)
$form.Controls.Add($process)
$status = New-Object System.Windows.Forms.TextBox
$status.Location = New-Object System.Drawing.Point(20,490)
$status.Size = New-Object System.Drawing.Size(820,155)
$status.Multiline = $true
$status.ScrollBars = 'Vertical'
$status.ReadOnly = $true
$form.Controls.Add($status)

$folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog
$sourceBrowse.Add_Click({
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $sourceBox.Text = $folderDialog.SelectedPath
        if (-not $outputBox.Text) { $outputBox.Text = Join-Path (Split-Path $folderDialog.SelectedPath -Parent) 'IntuneOutput' }
    }
})
$outputBrowse.Add_Click({ if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $outputBox.Text = $folderDialog.SelectedPath } })
$iconBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Filter = 'Icon images (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg|All files (*.*)|*.*'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $iconBox.Text = $dialog.FileName }
})
$iconDownload.Add_Click({
    try {
        $uri = [Uri]$iconUrlBox.Text.Trim()
        if ($uri.Scheme -ne 'https') { throw 'Please use an HTTPS icon URL.' }
        if (-not $outputBox.Text) { throw 'Select an output folder first.' }
        $iconDir = Join-Path $outputBox.Text 'Icons'
        [void](New-Item -ItemType Directory -Path $iconDir -Force)
        $ext = [IO.Path]::GetExtension($uri.AbsolutePath)
        if ($ext -notin @('.png','.jpg','.jpeg')) { $ext = '.png' }
        $dest = Join-Path $iconDir ('AppIcon' + $ext)
        Invoke-WebRequest -Uri $uri -OutFile $dest -UseBasicParsing -TimeoutSec 30
        $iconBox.Text = $dest
        $status.AppendText("Downloaded icon: $dest`r`n")
    } catch { [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,'Icon download failed') }
})

$process.Add_Click({
    $process.Enabled = $false
    try {
        if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) { throw 'Select a valid source folder.' }
        if ([string]::IsNullOrWhiteSpace($outputBox.Text)) { throw 'Select an output folder.' }
        $source = (Resolve-Path -LiteralPath $sourceBox.Text).ProviderPath
        $output = [IO.Path]::GetFullPath($outputBox.Text)
        if ($output.StartsWith($source.TrimEnd('\') + '\',[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Choose an output folder outside the source folder so generated files are not included in the package.'
        }
        [void](New-Item -ItemType Directory -Path $output -Force)
        $status.Clear()
        $sourceInstallers = @(Get-ChildItem -LiteralPath $source -File -Recurse -ErrorAction Stop | Where-Object { $_.Extension -in @('.msi','.exe') })
        if ($sourceInstallers.Count) { $packageFolders = @(Get-Item -LiteralPath $source) }
        else {
            $packageFolders = @(Get-ChildItem -LiteralPath $source -Directory | Where-Object { $_.Name -notin @('Files','Content','SourceFiles') } | Where-Object {
                $null -ne (Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in @('.msi','.exe') } | Select-Object -First 1)
            })
        }
        if (-not $packageFolders.Count) { throw 'No MSI or EXE packages found.' }
        foreach ($folder in $packageFolders) {
            $analysis = Analyze-Package -PackagePath $folder.FullName
            if ($analysis.InstallerType -eq 'Unknown' -or -not $analysis.PrimaryFile) { throw "Could not identify installer in $($folder.FullName)" }
            $single = $packageFolders.Count -eq 1
            $displayName = if ($single -and $nameBox.Text) { $nameBox.Text } else { $analysis.ProductName }
            $version = if ($single -and $versionBox.Text) { $versionBox.Text } else { $analysis.ProductVersion }
            $publisher = if ($single -and $publisherBox.Text) { $publisherBox.Text } else { $analysis.Manufacturer }
            if (-not $displayName) { $displayName = Split-Path $folder.FullName -Leaf }
            if ($analysis.InstallerType -eq 'EXE' -and (-not $installBox.Text -or -not $uninstallBox.Text)) {
                throw "EXE package '$displayName' requires explicit EXE install and uninstall command lines. Vendor switches are not guessed."
            }
            $packageOutput = Join-Path $output (Split-Path $folder.FullName -Leaf)
            [void](New-Item -ItemType Directory -Path $packageOutput -Force)
            $stage = Join-Path $packageOutput 'PackageContent'
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
            [void](New-Item -ItemType Directory -Path $stage -Force)
            Get-ChildItem -LiteralPath $folder.FullName -Force | Copy-Item -Destination $stage -Recurse -Force
            $setupLeaf = Split-Path $analysis.PrimaryFile -Leaf
            if ($analysis.InstallerType -eq 'MSI') {
                $installCommand = "msiexec.exe /i `"$setupLeaf`" /qn /norestart"
                if (-not $analysis.ProductCode) { throw "MSI ProductCode is missing for $displayName; cannot create reliable uninstall/detection data." }
                $uninstallCommand = "msiexec.exe /x $($analysis.ProductCode) /qn /norestart"
            } else { $installCommand = $installBox.Text; $uninstallCommand = $uninstallBox.Text }
            $null = New-IntuneInstallScripts -SourceFolder $stage -InstallCommand $installCommand -UninstallCommand $uninstallCommand -OutputFolder $stage
            if (-not $installCheck.Checked) { Remove-Item -LiteralPath (Join-Path $stage 'Install.ps1') -ErrorAction SilentlyContinue }
            if (-not $uninstallCheck.Checked) { Remove-Item -LiteralPath (Join-Path $stage 'Uninstall.ps1') -ErrorAction SilentlyContinue }
            if (-not $detectCheck.Checked) { Remove-Item -LiteralPath (Join-Path $stage 'Detect.ps1') -ErrorAction SilentlyContinue }
            $intuneFile = $null
            if ($winCheck.Checked) {
                $build = Build-IntuneWin -SourceFolder $stage -SetupFile $setupLeaf -OutputFolder $packageOutput
                $intuneFile = $build.IntuneWinFile
            }
            $iconFile = $null
            if ($iconBox.Text -and (Test-Path -LiteralPath $iconBox.Text -PathType Leaf)) {
                $iconFile = Join-Path $packageOutput (Split-Path $iconBox.Text -Leaf)
                if ((Resolve-Path $iconBox.Text).ProviderPath -ne $iconFile) { Copy-Item -LiteralPath $iconBox.Text -Destination $iconFile -Force }
            }
            if ($jsonCheck.Checked) {
                $detection = if ($analysis.InstallerType -eq 'MSI') {
                    @(@{ type='msiProductCode'; productCode=$analysis.ProductCode; productVersion=$version; detectionType='exists' })
                } else { @(@{ type='customScript'; scriptFile='Detect.ps1'; requiresUatReview=$true }) }
                $manifest = [ordered]@{
                    schemaVersion='1.0'; preparationOnly=$true; uploadedToIntune=$false; assigned=$false
                    '@odata.type'='#microsoft.graph.win32LobApp'; displayName=$displayName; displayVersion=$version
                    description="$displayName $version"; publisher=$publisher
                    installCommandLine='powershell.exe -ExecutionPolicy Bypass -File Install.ps1'
                    uninstallCommandLine='powershell.exe -ExecutionPolicy Bypass -File Uninstall.ps1'
                    installerType=$analysis.InstallerType; productCode=$analysis.ProductCode; detectionRules=$detection
                    sourceFolder=$folder.FullName; setupFile=$setupLeaf; intuneWinFile=$intuneFile; iconFile=$iconFile
                    minimumSupportedOperatingSystem=@{ v10_1607=$true }
                }
                if ($iconFile) {
                    $bytes = [IO.File]::ReadAllBytes($iconFile)
                    $mime = if ([IO.Path]::GetExtension($iconFile) -ieq '.png') { 'image/png' } else { 'image/jpeg' }
                    $manifest.icon = @{ '@odata.type'='#microsoft.graph.mimeContent'; type=$mime; value=[Convert]::ToBase64String($bytes) }
                }
                $manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $packageOutput 'IntuneImport.json') -Encoding UTF8
            }
            $status.AppendText("Prepared: $displayName $version`r`nPackage: $($folder.FullName)`r`nOutput: $packageOutput`r`n")
            if ($intuneFile) { $status.AppendText("IntuneWin: $intuneFile`r`n") }
            if ($jsonCheck.Checked) { $status.AppendText("JSON: $(Join-Path $packageOutput 'IntuneImport.json')`r`n") }
            if ($analysis.Warnings) { foreach ($warning in $analysis.Warnings) { $status.AppendText("Warning: $warning`r`n") } }
            $status.AppendText("`r`n")
        }
        [void][System.Windows.Forms.MessageBox]::Show('Package preparation finished. Review and test in UAT. Nothing was uploaded or assigned in Intune.','Complete')
    } catch {
        $status.AppendText("ERROR: $($_.Exception.Message)`r`n")
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,'Processing failed')
    } finally { $process.Enabled = $true }
})

[void]$form.ShowDialog()
