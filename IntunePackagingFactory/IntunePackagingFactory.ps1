[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') { throw 'Intune Packaging Factory requires Windows.' }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:ToolPath = Join-Path $script:AppRoot 'Tools\IntuneWinAppUtil.exe'

function Get-MsiMetadata {
    param([Parameter(Mandatory)][string]$Path)
    $installer = $null; $database = $null; $view = $null; $record = $null
    $metadata = @{ ProductName = $null; ProductVersion = $null; Manufacturer = $null; ProductCode = $null }
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase((Resolve-Path -LiteralPath $Path).ProviderPath, 0)
        $view = $database.OpenView('SELECT `Property`, `Value` FROM `Property`')
        $view.Execute()
        while ($null -ne ($record = $view.Fetch())) {
            $name = $record.StringData(1)
            if ($metadata.ContainsKey($name)) { $metadata[$name] = $record.StringData(2) }
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record)
            $record = $null
        }
        return [PSCustomObject]$metadata
    } finally {
        foreach ($com in @($record, $view, $database, $installer)) {
            if ($null -ne $com -and [Runtime.InteropServices.Marshal]::IsComObject($com)) {
                [void][Runtime.InteropServices.Marshal]::ReleaseComObject($com)
            }
        }
    }
}

function Get-PackageMetadata {
    param([Parameter(Mandatory)][string]$Folder)
    $files = @(Get-ChildItem -LiteralPath $Folder -File -Recurse -ErrorAction Stop)
    $msis = @($files | Where-Object Extension -IEQ '.msi' | Sort-Object FullName)
    $exes = @($files | Where-Object Extension -IEQ '.exe' | Sort-Object FullName)
    $setup = $null; $kind = 'Unknown'
    if ($msis.Count) {
        $setup = $msis | Where-Object { $_.DirectoryName -eq (Resolve-Path -LiteralPath $Folder).ProviderPath } | Select-Object -First 1
        if (-not $setup) { $setup = $msis[0] }
        $meta = Get-MsiMetadata -Path $setup.FullName
        $kind = 'MSI'
    } elseif ($exes.Count) {
        $setup = $exes | Where-Object Name -NotMatch '^(Deploy-Application|PSAppDeployToolkit)\.exe$' | Select-Object -First 1
        if (-not $setup) { $setup = $exes[0] }
        $vi = $setup.VersionInfo
        $meta = [PSCustomObject]@{ ProductName = $vi.ProductName; ProductVersion = $vi.ProductVersion; Manufacturer = $vi.CompanyName; ProductCode = $null }
        if (-not $meta.ProductName) { $meta.ProductName = [IO.Path]::GetFileNameWithoutExtension($setup.Name) }
        $kind = 'EXE'
    } else { throw "No MSI or EXE installer found in $Folder" }
    [PSCustomObject]@{ Folder=$Folder; Files=$files; Setup=$setup; Type=$kind; Metadata=$meta; MsiCount=$msis.Count; ExeCount=$exes.Count }
}

function Parse-CommandLine {
    param([Parameter(Mandatory)][string]$Text)
    $m = [regex]::Match($Text, '^\s*(?:"(?<file>[^"]+)"|(?<file>\S+))(?:\s+(?<args>.*))?$')
    if (-not $m.Success) { throw "Invalid installer command line: $Text" }
    @{ File=$m.Groups['file'].Value; Arguments=$m.Groups['args'].Value }
}

function Write-PackageScripts {
    param($Package, [string]$Stage, [string]$InstallInput, [string]$UninstallInput, [bool]$MakeInstall, [bool]$MakeUninstall, [bool]$MakeDetect)
    $setupLeaf = $Package.Setup.Name
    if ($Package.Type -eq 'MSI') {
        $installFile = 'msiexec.exe'; $installArgs = "/i `"$setupLeaf`" /qn /norestart"
        $uninstallFile = 'msiexec.exe'; $uninstallArgs = "/x $($Package.Metadata.ProductCode) /qn /norestart"
    } else {
        if ([string]::IsNullOrWhiteSpace($InstallInput) -or [string]::IsNullOrWhiteSpace($UninstallInput)) {
            throw "EXE package '$($Package.Folder)' needs install and uninstall command lines. Enter safe/silent vendor switches in the GUI."
        }
        $ic = Parse-CommandLine $InstallInput; $uc = Parse-CommandLine $UninstallInput
        $installFile = $ic.File; $installArgs = $ic.Arguments
        $uninstallFile = $uc.File; $uninstallArgs = $uc.Arguments
    }
    $installScript = @"
`$ErrorActionPreference = 'Stop'
`$Here = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$Installer = '$($installFile.Replace("'", "''"))'
if (-not [IO.Path]::IsPathRooted(`$Installer) -and (Test-Path -LiteralPath (Join-Path `$Here `$Installer))) { `$Installer = Join-Path `$Here `$Installer }
`$p = Start-Process -FilePath `$Installer -ArgumentList '$($installArgs.Replace("'", "''"))' -WorkingDirectory `$Here -Wait -PassThru
if (`$p.ExitCode -notin @(0,3010)) { throw "Install failed with exit code `$(`$p.ExitCode)." }
exit 0
"@
    $uninstallScript = @"
`$ErrorActionPreference = 'Stop'
`$Here = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$Uninstaller = '$($uninstallFile.Replace("'", "''"))'
if (-not [IO.Path]::IsPathRooted(`$Uninstaller) -and (Test-Path -LiteralPath (Join-Path `$Here `$Uninstaller))) { `$Uninstaller = Join-Path `$Here `$Uninstaller }
`$p = Start-Process -FilePath `$Uninstaller -ArgumentList '$($uninstallArgs.Replace("'", "''"))' -WorkingDirectory `$Here -Wait -PassThru
if (`$p.ExitCode -notin @(0,3010,1605,1614)) { throw "Uninstall failed with exit code `$(`$p.ExitCode)." }
exit 0
"@
    if ($Package.Type -eq 'MSI' -and $Package.Metadata.ProductCode) {
        $code = $Package.Metadata.ProductCode.Replace("'", "''")
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$code = '$code'
`$guid = (`$code -replace '[{}]', '').ToUpperInvariant()
`$keys = @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
`$found = Get-ItemProperty -Path `$keys -ErrorAction SilentlyContinue | Where-Object { (`$_.PSChildName -replace '[{}]', '').ToUpperInvariant() -eq `$guid }
if (`$found) { exit 0 }; exit 1
"@
    } else {
        $safeName = ([string]$Package.Metadata.ProductName).Replace("'", "''")
        $detectScript = @"
`$ErrorActionPreference = 'Stop'
`$name = '$safeName'
`$apps = Get-ItemProperty -Path 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue
if (`$apps | Where-Object { `$_.DisplayName -eq `$name }) { exit 0 }; exit 1
"@
    }
    if ($MakeInstall) { Set-Content -LiteralPath (Join-Path $Stage 'Install.ps1') -Value $installScript -Encoding UTF8 }
    if ($MakeUninstall) { Set-Content -LiteralPath (Join-Path $Stage 'Uninstall.ps1') -Value $uninstallScript -Encoding UTF8 }
    if ($MakeDetect) { Set-Content -LiteralPath (Join-Path $Stage 'Detect.ps1') -Value $detectScript -Encoding UTF8 }
    [PSCustomObject]@{ InstallFile=$installFile; InstallArgs=$installArgs; UninstallFile=$uninstallFile; UninstallArgs=$uninstallArgs }
}

$form = New-Object Windows.Forms.Form
$form.Text = 'Intune Packaging Factory v1.0 - UAT package builder'
$form.Size = New-Object Drawing.Size(820,690)
$form.MinimumSize = New-Object Drawing.Size(820,690)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object Drawing.Font('Segoe UI',9)

function Add-Label($text,$x,$y,$w=130) { $c=New-Object Windows.Forms.Label; $c.Text=$text; $c.Location=New-Object Drawing.Point($x,$y); $c.Size=New-Object Drawing.Size($w,24); $form.Controls.Add($c); $c }
function Add-TextBox($x,$y,$w=510) { $c=New-Object Windows.Forms.TextBox; $c.Location=New-Object Drawing.Point($x,$y); $c.Size=New-Object Drawing.Size($w,24); $form.Controls.Add($c); $c }
function Add-Check($text,$x,$y,$checked=$true) { $c=New-Object Windows.Forms.CheckBox; $c.Text=$text; $c.Checked=$checked; $c.AutoSize=$true; $c.Location=New-Object Drawing.Point($x,$y); $form.Controls.Add($c); $c }

Add-Label 'Source Folder:' 20 20
$sourceBox=Add-TextBox 155 18 545
$sourceBrowse=New-Object Windows.Forms.Button; $sourceBrowse.Text='Browse...'; $sourceBrowse.Location=New-Object Drawing.Point(710,17); $sourceBrowse.Size=New-Object Drawing.Size(80,26); $form.Controls.Add($sourceBrowse)
Add-Label 'Output Folder:' 20 58
$outputBox=Add-TextBox 155 56 545
$outputBrowse=New-Object Windows.Forms.Button; $outputBrowse.Text='Browse...'; $outputBrowse.Location=New-Object Drawing.Point(710,55); $outputBrowse.Size=New-Object Drawing.Size(80,26); $form.Controls.Add($outputBrowse)

$metadataGroup=New-Object Windows.Forms.GroupBox; $metadataGroup.Text='Application metadata (review before processing)'; $metadataGroup.Location=New-Object Drawing.Point(20,95); $metadataGroup.Size=New-Object Drawing.Size(770,190); $form.Controls.Add($metadataGroup)
function Add-MetaField($parent,$label,$x,$y,$w=560) { $l=New-Object Windows.Forms.Label; $l.Text=$label; $l.Location=New-Object Drawing.Point($x,$y); $l.Size=New-Object Drawing.Size(125,22); $parent.Controls.Add($l); $t=New-Object Windows.Forms.TextBox; $t.Location=New-Object Drawing.Point($x+130,$y-3); $t.Size=New-Object Drawing.Size($w,23); $parent.Controls.Add($t); $t }
$nameBox=Add-MetaField $metadataGroup 'Display name:' 12 30
$versionBox=Add-MetaField $metadataGroup 'Version:' 12 60
$publisherBox=Add-MetaField $metadataGroup 'Publisher:' 12 90
$installBox=Add-MetaField $metadataGroup 'EXE install command:' 12 120
$uninstallBox=Add-MetaField $metadataGroup 'EXE uninstall command:' 12 150

$optionGroup=New-Object Windows.Forms.GroupBox; $optionGroup.Text='Output options'; $optionGroup.Location=New-Object Drawing.Point(20,295); $optionGroup.Size=New-Object Drawing.Size(770,75); $form.Controls.Add($optionGroup)
$checkDetect=Add-Check 'Generate Detect.ps1' 15 28 $true
$checkInstall=Add-Check 'Generate Install.ps1' 190 28 $true
$checkUninstall=Add-Check 'Generate Uninstall.ps1' 370 28 $true
$checkWin=Add-Check 'Create .intunewin' 570 28 $true

Add-Label 'Icon file:' 20 390
$iconBox=Add-TextBox 155 388 545
$iconBrowse=New-Object Windows.Forms.Button; $iconBrowse.Text='Browse...'; $iconBrowse.Location=New-Object Drawing.Point(710,387); $iconBrowse.Size=New-Object Drawing.Size(80,26); $form.Controls.Add($iconBrowse)
Add-Label 'Icon download URL:' 20 428 130
$iconUrlBox=Add-TextBox 155 426 545
$downloadIcon=New-Object Windows.Forms.Button; $downloadIcon.Text='Download'; $downloadIcon.Location=New-Object Drawing.Point(710,425); $downloadIcon.Size=New-Object Drawing.Size(80,26); $form.Controls.Add($downloadIcon)

$processButton=New-Object Windows.Forms.Button; $processButton.Text='Process Package'; $processButton.Location=New-Object Drawing.Point(20,465); $processButton.Size=New-Object Drawing.Size(150,36); $processButton.Font=New-Object Drawing.Font('Segoe UI',10,[Drawing.FontStyle]::Bold); $form.Controls.Add($processButton)
$status=New-Object Windows.Forms.TextBox; $status.Location=New-Object Drawing.Point(20,510); $status.Size=New-Object Drawing.Size(770,125); $status.Multiline=$true; $status.ScrollBars='Vertical'; $status.ReadOnly=$true; $form.Controls.Add($status)

$folderDialog=New-Object Windows.Forms.FolderBrowserDialog
$sourceBrowse.Add_Click({ if ($folderDialog.ShowDialog() -eq 'OK') { $sourceBox.Text=$folderDialog.SelectedPath; if (-not $outputBox.Text) { $outputBox.Text=Join-Path $folderDialog.SelectedPath 'IntuneOutput' } } })
$outputBrowse.Add_Click({ if ($folderDialog.ShowDialog() -eq 'OK') { $outputBox.Text=$folderDialog.SelectedPath } })
$iconBrowse.Add_Click({ $d=New-Object Windows.Forms.OpenFileDialog; $d.Filter='Image files (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg|All files (*.*)|*.*'; if ($d.ShowDialog() -eq 'OK') { $iconBox.Text=$d.FileName } })
$downloadIcon.Add_Click({
    try {
        $url=$iconUrlBox.Text.Trim()
        if (-not $url.StartsWith('https://',[StringComparison]::OrdinalIgnoreCase)) { throw 'Use an HTTPS URL for the icon download.' }
        if (-not $outputBox.Text) { throw 'Choose an output folder first.' }
        $dir=Join-Path $outputBox.Text 'Icons'; [void](New-Item -ItemType Directory -Path $dir -Force)
        $uri=[Uri]$url; $ext=[IO.Path]::GetExtension($uri.AbsolutePath); if ($ext -notin @('.png','.jpg','.jpeg')) { $ext='.png' }
        $dest=Join-Path $dir ('AppIcon'+$ext)
        Invoke-WebRequest -Uri $uri -OutFile $dest -UseBasicParsing -TimeoutSec 30
        $iconBox.Text=$dest; $status.AppendText("Icon downloaded: $dest`r`n")
    } catch { [Windows.Forms.MessageBox]::Show($_.Exception.Message,'Icon download failed','OK','Warning') | Out-Null }
})

$processButton.Add_Click({
    $processButton.Enabled=$false
    try {
        if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) { throw 'Select a valid source folder.' }
        if (-not $outputBox.Text) { throw 'Select an output folder.' }
        [void](New-Item -ItemType Directory -Path $outputBox.Text -Force)
        $status.Clear()
        $source=(Resolve-Path -LiteralPath $sourceBox.Text).ProviderPath
        $topFiles=@(Get-ChildItem -LiteralPath $source -File -Recurse -ErrorAction Stop | Where-Object Extension -In @('.msi','.exe'))
        if ($topFiles.Count) { $folders=@(Get-Item -LiteralPath $source) }
        else {
            $folders=@(Get-ChildItem -LiteralPath $source -Directory | Where-Object Name -NotIn @('Files','Content','SourceFiles') | Where-Object {
                Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue | Where-Object Extension -In @('.msi','.exe') | Select-Object -First 1
            })
        }
        if (-not $folders.Count) { throw 'No application packages (MSI/EXE) were found in this folder or its immediate child folders.' }
        foreach ($folder in $folders) {
            $pkg=Get-PackageMetadata -Folder $folder.FullName
            $isSingle=($folders.Count -eq 1)
            $displayName=if ($isSingle -and $nameBox.Text) { $nameBox.Text } else { $pkg.Metadata.ProductName }
            $version=if ($isSingle -and $versionBox.Text) { $versionBox.Text } else { $pkg.Metadata.ProductVersion }
            $publisher=if ($isSingle -and $publisherBox.Text) { $publisherBox.Text } else { $pkg.Metadata.Manufacturer }
            if (-not $displayName) { $displayName=$folder.Name }
            $pkgOut=Join-Path $outputBox.Text ([IO.Path]::GetFileName($folder.FullName))
            [void](New-Item -ItemType Directory -Path $pkgOut -Force)
            $stage=Join-Path $pkgOut 'PackageContent'
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
            [void](New-Item -ItemType Directory -Path $stage -Force)
            Get-ChildItem -LiteralPath $folder.FullName -Force | Copy-Item -Destination $stage -Recurse -Force
            $setupInStage=Join-Path $stage $pkg.Setup.Name
            $commands=Write-PackageScripts -Package $pkg -Stage $stage -InstallInput $installBox.Text -UninstallInput $uninstallBox.Text -MakeInstall $checkInstall.Checked -MakeUninstall $checkUninstall.Checked -MakeDetect $checkDetect.Checked
            $intuneFile=$null
            if ($checkWin.Checked) {
                if (-not (Test-Path -LiteralPath $script:ToolPath -PathType Leaf)) { throw "IntuneWinAppUtil.exe missing at $script:ToolPath" }
                $args="-c `"$stage`" -s `"$($pkg.Setup.Name)`" -o `"$pkgOut`" -q"
                $proc=Start-Process -FilePath $script:ToolPath -ArgumentList $args -Wait -PassThru -WindowStyle Hidden
                if ($proc.ExitCode -ne 0) { throw "IntuneWinAppUtil failed ($($proc.ExitCode)) for $displayName" }
                $intuneFile=Get-ChildItem -LiteralPath $pkgOut -Filter '*.intunewin' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            }
            $detectRules=@()
            if ($pkg.Type -eq 'MSI' -and $pkg.Metadata.ProductCode) {
                $detectRules=@(@{ type='msiProductCode'; productCode=$pkg.Metadata.ProductCode; productVersion=$version; check32BitOn64System=$false; detectionType='exists' })
            } else {
                $detectRules=@(@{ type='customScript'; scriptFile='Detect.ps1'; note='Review and validate detection logic during UAT.' })
            }
            $manifest=[ordered]@{
                schemaVersion='1.0'; preparationOnly=$true; assignmentCreated=$false; uploadedToIntune=$false
                '@odata.type'='#microsoft.graph.win32LobApp'; displayName=$displayName; description="$displayName $version"; publisher=$publisher
                displayVersion=$version; installCommandLine='powershell.exe -ExecutionPolicy Bypass -File .\\Install.ps1'
                uninstallCommandLine='powershell.exe -ExecutionPolicy Bypass -File .\\Uninstall.ps1'
                applicableArchitectures='x64'; minimumSupportedOperatingSystem=@{ v10_1607=$true }
                detectionRules=$detectRules; installerType=$pkg.Type; productCode=$pkg.Metadata.ProductCode
                sourceFolder=$folder.FullName; setupFile=$pkg.Setup.Name; intuneWinFile=if ($intuneFile) { $intuneFile.FullName } else { $null }
                installScript=if ($checkInstall.Checked) { 'Install.ps1' } else { $null }
                uninstallScript=if ($checkUninstall.Checked) { 'Uninstall.ps1' } else { $null }
                detectionScript=if ($checkDetect.Checked) { 'Detect.ps1' } else { $null }
                iconFile=$null
            }
            if ($iconBox.Text -and (Test-Path -LiteralPath $iconBox.Text -PathType Leaf)) {
                $iconDest=Join-Path $pkgOut ([IO.Path]::GetFileName($iconBox.Text))
                if ((Resolve-Path $iconBox.Text).Path -ne $iconDest) { Copy-Item -LiteralPath $iconBox.Text -Destination $iconDest -Force }
                $bytes=[IO.File]::ReadAllBytes($iconDest)
                $mime=if ([IO.Path]::GetExtension($iconDest) -ieq '.png') {'image/png'} else {'image/jpeg'}
                $manifest.icon=@{ '@odata.type'='#microsoft.graph.mimeContent'; type=$mime; value=[Convert]::ToBase64String($bytes) }
                $manifest.iconFile=[IO.Path]::GetFileName($iconDest)
            }
            $jsonPath=Join-Path $pkgOut 'IntuneImport.json'
            $manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
            $status.AppendText("Prepared: $displayName ($version)`r`nOutput: $pkgOut`r`n")
            if ($intuneFile) { $status.AppendText("IntuneWin: $($intuneFile.FullName)`r`n") }
            $status.AppendText("JSON: $jsonPath`r`n`r`n")
        }
        [Windows.Forms.MessageBox]::Show('Package preparation finished. Review scripts and test in UAT. Nothing was uploaded or assigned in Intune.','Complete','OK','Information') | Out-Null
    } catch {
        $status.AppendText("ERROR: $($_.Exception.Message)`r`n")
        [Windows.Forms.MessageBox]::Show($_.Exception.Message,'Processing failed','OK','Error') | Out-Null
    } finally { $processButton.Enabled=$true }
})

[void]$form.ShowDialog()
