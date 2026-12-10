[CmdletBinding()] param()

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Deze toepassing werkt alleen onder Windows.' }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$intuneWinTool = Join-Path $scriptRoot 'Tools\IntuneWinAppUtil.exe'

function Get-MsiMetadata {
    param([Parameter(Mandatory)][string]$MsiPath)
    $installer = $null; $database = $null; $view = $null; $record = $null
    $metadata = [ordered]@{ ProductName=$null; ProductVersion=$null; Manufacturer=$null; ProductCode=$null }
    try {
        $resolved = (Resolve-Path -LiteralPath $MsiPath -ErrorAction Stop).ProviderPath
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase($resolved, 0)
        $view = $database.OpenView('SELECT `Property`, `Value` FROM `Property`')
        $view.Execute()
        while ($null -ne ($record = $view.Fetch())) {
            $name = $record.StringData(1)
            if ($metadata.Contains($name)) { $metadata[$name] = $record.StringData(2) }
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record); $record=$null
        }
        [PSCustomObject]$metadata
    }
    catch { throw "MSI-metagegevens konden niet worden gelezen: $($_.Exception.Message)" }
    finally {
        foreach ($object in @($record,$view,$database,$installer)) {
            if ($null -ne $object -and [Runtime.InteropServices.Marshal]::IsComObject($object)) {
                [void][Runtime.InteropServices.Marshal]::ReleaseComObject($object)
            }
        }
    }
}

function Get-PackageInfo {
    param([Parameter(Mandatory)][string]$Folder)
    $folder = (Resolve-Path -LiteralPath $Folder -ErrorAction Stop).ProviderPath
    $files = @(Get-ChildItem -LiteralPath $folder -File -Recurse -ErrorAction Stop)
    $msi = @($files | Where-Object Extension -IEQ '.msi' | Sort-Object FullName)
    $exe = @($files | Where-Object Extension -IEQ '.exe' | Sort-Object FullName)

    if ($msi.Count -gt 0) {
        $setup = $msi | Where-Object { $_.DirectoryName -eq $folder } | Select-Object -First 1
        if (-not $setup) { $setup=$msi[0] }
        $metadata=Get-MsiMetadata -MsiPath $setup.FullName
        [PSCustomObject]@{ Folder=$folder; Type='MSI'; Setup=$setup; RelativeSetup=$setup.FullName.Substring($folder.TrimEnd('\').Length).TrimStart('\','/'); Metadata=$metadata }
    }
    elseif ($exe.Count -gt 0) {
        $setup=$exe | Where-Object { $_.Name -notmatch '^(Deploy-Application|PSAppDeployToolkit)\.exe$' } | Select-Object -First 1
        if (-not $setup) { $setup=$exe[0] }
        $vi=$setup.VersionInfo
        $metadata=[PSCustomObject]@{ ProductName=$vi.ProductName; ProductVersion=$vi.ProductVersion; Manufacturer=$vi.CompanyName; ProductCode=$null }
        if (-not $metadata.ProductName) { $metadata.ProductName=[IO.Path]::GetFileNameWithoutExtension($setup.Name) }
        [PSCustomObject]@{ Folder=$folder; Type='EXE'; Setup=$setup; RelativeSetup=$setup.FullName.Substring($folder.TrimEnd('\').Length).TrimStart('\','/'); Metadata=$metadata }
    }
    else { throw "Geen MSI- of EXE-installatiebestand gevonden in '$folder'." }
}

function Split-CommandLine {
    param([Parameter(Mandatory)][string]$CommandLine)
    $match=[regex]::Match($CommandLine,'^\s*(?:"(?<file>[^"]+)"|(?<file>\S+))(?:\s+(?<args>.*))?$')
    if (-not $match.Success) { throw "Ongeldige opdrachtregel: $CommandLine" }
    [PSCustomObject]@{ File=$match.Groups['file'].Value; Arguments=$match.Groups['args'].Value }
}

function Write-Scripts {
    param($Package,[string]$Stage,[string]$InstallCommand,[string]$UninstallCommand,[bool]$Install,[bool]$Uninstall,[bool]$Detect)

    if ($Package.Type -eq 'MSI') {
        $installFile='msiexec.exe'; $installArgs="/i `"$($Package.RelativeSetup)`" /qn /norestart"
        $uninstallFile='msiexec.exe'; $uninstallArgs="/x $($Package.Metadata.ProductCode) /qn /norestart"
    }
    else {
        $i=Split-CommandLine $InstallCommand; $u=Split-CommandLine $UninstallCommand
        $installFile=$i.File; $installArgs=$i.Arguments
        $uninstallFile=$u.File; $uninstallArgs=$u.Arguments
    }

    $installJson=(ConvertTo-Json -InputObject $installFile -Compress)
    $installArgsJson=(ConvertTo-Json -InputObject $installArgs -Compress)
    $uninstallJson=(ConvertTo-Json -InputObject $uninstallFile -Compress)
    $uninstallArgsJson=(ConvertTo-Json -InputObject $uninstallArgs -Compress)

    $installScript=@"
`$ErrorActionPreference='Stop'
`$folder=Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file=$installJson
`$arguments=$installArgsJson
if (-not [IO.Path]::IsPathRooted(`$file) -and (Test-Path -LiteralPath (Join-Path `$folder `$file))) { `$file=Join-Path `$folder `$file }
`$p=Start-Process -FilePath `$file -ArgumentList `$arguments -WorkingDirectory `$folder -Wait -PassThru
if (`$p.ExitCode -notin @(0,3010)) { throw "Installatie mislukt met exitcode `$(`$p.ExitCode)." }
exit 0
"@

    $uninstallScript=@"
`$ErrorActionPreference='Stop'
`$folder=Split-Path -Parent `$MyInvocation.MyCommand.Path
`$file=$uninstallJson
`$arguments=$uninstallArgsJson
if (-not [IO.Path]::IsPathRooted(`$file) -and (Test-Path -LiteralPath (Join-Path `$folder `$file))) { `$file=Join-Path `$folder `$file }
`$p=Start-Process -FilePath `$file -ArgumentList `$arguments -WorkingDirectory `$folder -Wait -PassThru
if (`$p.ExitCode -notin @(0,3010,1605,1614)) { throw "Verwijdering mislukt met exitcode `$(`$p.ExitCode)." }
exit 0
"@

    if ($Package.Type -eq 'MSI' -and $Package.Metadata.ProductCode) {
        $code=(ConvertTo-Json -InputObject $Package.Metadata.ProductCode -Compress)
        $detectScript=@"
`$ErrorActionPreference='Stop'
`$code=$code
`$guid=( `$code -replace '[{}]','').ToUpperInvariant()
`$paths=@('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
`$match=Get-ItemProperty -Path `$paths -ErrorAction SilentlyContinue | Where-Object { (`$_.PSChildName -replace '[{}]','').ToUpperInvariant() -eq `$guid }
if (`$match) { exit 0 }; exit 1
"@
    }
    else {
        $name=(ConvertTo-Json -InputObject ([string]$Package.Metadata.ProductName) -Compress)
        $detectScript=@"
`$ErrorActionPreference='Stop'
`$name=$name
`$paths=@('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
`$match=Get-ItemProperty -Path `$paths -ErrorAction SilentlyContinue | Where-Object { `$_.DisplayName -eq `$name }
if (`$match) { exit 0 }; exit 1
"@
    }

    if ($Install) { Set-Content -LiteralPath (Join-Path $Stage 'Install.ps1') -Value $installScript -Encoding UTF8 }
    if ($Uninstall) { Set-Content -LiteralPath (Join-Path $Stage 'Uninstall.ps1') -Value $uninstallScript -Encoding UTF8 }
    if ($Detect) { Set-Content -LiteralPath (Join-Path $Stage 'Detect.ps1') -Value $detectScript -Encoding UTF8 }
}

# Ouder, bredere Windows Forms uiterlijk
$form=New-Object System.Windows.Forms.Form
$form.Text='Intune Packaging Factory - Local UAT Builder'
$form.Size=[System.Drawing.Size]::new(820,690)
$form.MinimumSize=[System.Drawing.Size]::new(820,690)
$form.StartPosition='CenterScreen'
$form.Font=[System.Drawing.Font]::new('Segoe UI',9)

function Label-Control($text,$x,$y,$w=130,$parent=$form) { $c=New-Object System.Windows.Forms.Label; $c.Text=$text; $c.Location=[System.Drawing.Point]::new($x,$y); $c.Size=[System.Drawing.Size]::new($w,24); $parent.Controls.Add($c); $c }
function Text-Control($x,$y,$w=510,$parent=$form) { $c=New-Object System.Windows.Forms.TextBox; $c.Location=[System.Drawing.Point]::new($x,$y); $c.Size=[System.Drawing.Size]::new($w,24); $parent.Controls.Add($c); $c }
function Button-Control($text,$x,$y,$w=80,$parent=$form) { $c=New-Object System.Windows.Forms.Button; $c.Text=$text; $c.Location=[System.Drawing.Point]::new($x,$y); $c.Size=[System.Drawing.Size]::new($w,26); $parent.Controls.Add($c); $c }
function Checkbox-Control($text,$x,$y,$parent) { $c=New-Object System.Windows.Forms.CheckBox; $c.Text=$text; $c.AutoSize=$true; $c.Checked=$true; $c.Location=[System.Drawing.Point]::new($x,$y); $parent.Controls.Add($c); $c }

Label-Control 'Source Folder:' 20 20 | Out-Null
$sourceBox=Text-Control 155 18 545
$sourceBrowse=Button-Control 'Browse...' 710 17

Label-Control 'Output Folder:' 20 58 | Out-Null
$outputBox=Text-Control 155 56 545
$outputBrowse=Button-Control 'Browse...' 710 55

$metadataGroup=New-Object System.Windows.Forms.GroupBox
$metadataGroup.Text='Application metadata'
$metadataGroup.Location=[System.Drawing.Point]::new(20,95)
$metadataGroup.Size=[System.Drawing.Size]::new(770,190)
$form.Controls.Add($metadataGroup)

function Metadata-Field($label,$y) { Label-Control $label 12 $y 125 $metadataGroup | Out-Null; Text-Control 140 ($y-3) 600 $metadataGroup }
$nameBox=Metadata-Field 'Display name:' 30
$versionBox=Metadata-Field 'Version:' 60
$publisherBox=Metadata-Field 'Publisher:' 90
$installBox=Metadata-Field 'EXE install command:' 120
$uninstallBox=Metadata-Field 'EXE uninstall command:' 150

$options=New-Object System.Windows.Forms.GroupBox
$options.Text='Output options'
$options.Location=[System.Drawing.Point]::new(20,295)
$options.Size=[System.Drawing.Size]::new(770,75)
$form.Controls.Add($options)
$detectCheck=Checkbox-Control 'Generate Detect.ps1' 15 28 $options
$installCheck=Checkbox-Control 'Generate Install.ps1' 190 28 $options
$uninstallCheck=Checkbox-Control 'Generate Uninstall.ps1' 370 28 $options
$intuneCheck=Checkbox-Control 'Create .intunewin' 570 28 $options

$jsonCheck=New-Object System.Windows.Forms.CheckBox
$jsonCheck.Text='Create Intune JSON'; $jsonCheck.Checked=$true; $jsonCheck.AutoSize=$true
$jsonCheck.Location=[System.Drawing.Point]::new(20,370); $form.Controls.Add($jsonCheck)

Label-Control 'Icon file:' 20 400 | Out-Null
$iconBox=Text-Control 155 398 545
$iconBrowse=Button-Control 'Browse...' 710 397

Label-Control 'Icon HTTPS URL:' 20 438 130 | Out-Null
$iconUrlBox=Text-Control 155 436 545
$iconDownload=Button-Control 'Download' 710 435

$process=Button-Control 'Process Package' 20 470 150
$process.Font=[System.Drawing.Font]::new('Segoe UI',10,[System.Drawing.FontStyle]::Bold)

$status=New-Object System.Windows.Forms.TextBox
$status.Location=[System.Drawing.Point]::new(20,510); $status.Size=[System.Drawing.Size]::new(770,125)
$status.Multiline=$true; $status.ScrollBars='Vertical'; $status.ReadOnly=$true
$form.Controls.Add($status)

$folderDialog=New-Object System.Windows.Forms.FolderBrowserDialog

function Update-Metadata {
    if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) { return }
    $source=(Resolve-Path -LiteralPath $sourceBox.Text).ProviderPath
    $children=@(Get-ChildItem -LiteralPath $source -Directory -ErrorAction SilentlyContinue | Where-Object {
        $null -ne (Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue | Where-Object Extension -In @('.msi','.exe') | Select-Object -First 1)
    })
    if ($children.Count -gt 1) {
        $nameBox.Text=''; $versionBox.Text=''; $publisherBox.Text=''
        $status.AppendText("Bronmap bevat $($children.Count) pakketten. Metadata wordt per pakket verwerkt.`r`n")
        return
    }
    $metadataFolder=if ($children.Count -eq 1) { $children[0].FullName } else { $source }
    try {
        $package=Get-PackageInfo -Folder $metadataFolder
        $nameBox.Text=[string]$package.Metadata.ProductName
        $versionBox.Text=[string]$package.Metadata.ProductVersion
        $publisherBox.Text=[string]$package.Metadata.Manufacturer
        $status.AppendText("Metadata geladen: $($nameBox.Text) | $($versionBox.Text) | $($publisherBox.Text)`r`n")
    } catch { $status.AppendText("Metadata kon niet worden geladen: $($_.Exception.Message)`r`n") }
}

$sourceBrowse.Add_Click({ if ($folderDialog.ShowDialog() -eq 'OK') { $sourceBox.Text=$folderDialog.SelectedPath; if (-not $outputBox.Text) { $outputBox.Text=Join-Path (Split-Path $folderDialog.SelectedPath -Parent) 'IntuneOutput' }; Update-Metadata } })
$outputBrowse.Add_Click({ if ($folderDialog.ShowDialog() -eq 'OK') { $outputBox.Text=$folderDialog.SelectedPath } })
$iconBrowse.Add_Click({ $d=New-Object System.Windows.Forms.OpenFileDialog; $d.Filter='Afbeeldingen (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg|Alle bestanden (*.*)|*.*'; if ($d.ShowDialog() -eq 'OK') { $iconBox.Text=$d.FileName } })

$iconDownload.Add_Click({
    try {
        $uri=[Uri]$iconUrlBox.Text.Trim(); if ($uri.Scheme-ne 'https') { throw 'Gebruik een HTTPS-URL.' }
        if (-not $outputBox.Text) { throw 'Kies eerst een uitvoermap.' }
        $dir=Join-Path $outputBox.Text 'Icons'; [void](New-Item -ItemType Directory -Path $dir -Force)
        $ext=[IO.Path]::GetExtension($uri.AbsolutePath); if ($ext-notin @('.png','.jpg','.jpeg')) { $ext='.png' }
        $dest=Join-Path $dir ('AppIcon'+$ext)
        Invoke-WebRequest -Uri $uri -OutFile $dest -UseBasicParsing -TimeoutSec 30
        $iconBox.Text=$dest; $status.AppendText("Icoon gedownload: $dest`r`n")
    } catch { [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,'Icoon downloaden mislukt') }
})

$process.Add_Click({
    $process.Enabled=$false
    try {
        if (-not (Test-Path -LiteralPath $sourceBox.Text -PathType Container)) { throw 'Kies een geldige bronmap.' }
        if (-not $outputBox.Text) { throw 'Kies een uitvoermap.' }
        $source=(Resolve-Path -LiteralPath $sourceBox.Text).ProviderPath
        $output=[IO.Path]::GetFullPath($outputBox.Text)
        if ($output.StartsWith($source.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'De uitvoermap moet buiten de bronmap staan.' }
        [void](New-Item -ItemType Directory -Path $output -Force)
        $status.Clear()

        $children=@(Get-ChildItem -LiteralPath $source -Directory -ErrorAction SilentlyContinue | Where-Object {
            $null-ne (Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue | Where-Object Extension -In @('.msi','.exe') | Select-Object -First 1)
        })
        $folders=if ($children.Count) { $children } else { @(Get-Item -LiteralPath $source) }

        foreach ($folder in $folders) {
            $package=Get-PackageInfo -Folder $folder.FullName
            $single=$folders.Count-eq 1
            $displayName=if ($single-and $nameBox.Text) { $nameBox.Text } else { $package.Metadata.ProductName }
            $version=if ($single-and $versionBox.Text) { $versionBox.Text } else { $package.Metadata.ProductVersion }
            $publisher=if ($single-and $publisherBox.Text) { $publisherBox.Text } else { $package.Metadata.Manufacturer }
            if (-not $displayName) { $displayName=$folder.Name }

            if ($package.Type-eq 'MSI'-and -not $package.Metadata.ProductCode) { throw "MSI ProductCode ontbreekt voor '$displayName'." }
            if ($package.Type-eq 'EXE'-and (-not $installBox.Text-or -not $uninstallBox.Text)) { throw "EXE-pakket '$displayName' vereist expliciete installatie- en verwijderingscommandos." }

            $packageOutput=Join-Path $output $folder.Name
            [void](New-Item -ItemType Directory -Path $packageOutput -Force)
            $stage=Join-Path ([IO.Path]::GetTempPath()) ('IPF-'+[Guid]::NewGuid().ToString('N'))
            [void](New-Item -ItemType Directory -Path $stage -Force)

            try {
                Get-ChildItem -LiteralPath $folder.FullName -Force | Copy-Item -Destination $stage -Recurse -Force

                $installCommand=if ($package.Type-eq 'MSI') { "msiexec.exe /i `"$($package.RelativeSetup)`" /qn /norestart" } else { $installBox.Text }
                $uninstallCommand=if ($package.Type-eq 'MSI') { "msiexec.exe /x $($package.Metadata.ProductCode) /qn /norestart" } else { $uninstallBox.Text }

                Write-Scripts -Package $package -Stage $stage -InstallCommand $installCommand -UninstallCommand $uninstallCommand -Install $installCheck.Checked -Uninstall $uninstallCheck.Checked -Detect $detectCheck.Checked

                foreach ($name in @('Install.ps1','Uninstall.ps1','Detect.ps1')) {
                    $include=switch ($name) { 'Install.ps1' { $installCheck.Checked }; 'Uninstall.ps1' { $uninstallCheck.Checked }; 'Detect.ps1' { $detectCheck.Checked } }
                    $script=Join-Path $stage $name
                    if ($include-and (Test-Path -LiteralPath $script -PathType Leaf)) { Copy-Item -LiteralPath $script -Destination (Join-Path $packageOutput $name) -Force }
                }

                $intuneWin=$null
                if ($intuneCheck.Checked) {
                    if (-not (Test-Path -LiteralPath $intuneWinTool -PathType Leaf)) { throw "IntuneWinAppUtil.exe niet gevonden: $intuneWinTool" }
                    $setupForPacking=if ($installCheck.Checked) { 'Install.ps1' } else { $package.RelativeSetup }
                    $args="-c `"$stage`" -s `"$setupForPacking`" -o `"$packageOutput`" -q"
                    $packer=Start-Process -FilePath $intuneWinTool -ArgumentList $args -Wait -PassThru -WindowStyle Hidden
                    if ($packer.ExitCode-ne 0) { throw "IntuneWinAppUtil is mislukt: exitcode $($packer.ExitCode)." }
                    $intuneWin=Join-Path $packageOutput ([IO.Path]::GetFileNameWithoutExtension($setupForPacking)+'.intunewin')
                    if (-not (Test-Path -LiteralPath $intuneWin -PathType Leaf)) {
                        $found=Get-ChildItem -LiteralPath $packageOutput -Filter '*.intunewin' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
                        if ($found) { $intuneWin=$found.FullName } else { throw 'Geen .intunewin-bestand geproduceerd.' }
                    }
                }

                $icon=$null
                if ($iconBox.Text-and (Test-Path -LiteralPath $iconBox.Text -PathType Leaf)) { $icon=Join-Path $packageOutput (Split-Path $iconBox.Text -Leaf); Copy-Item -LiteralPath $iconBox.Text -Destination $icon -Force }

                if ($jsonCheck.Checked) {
                    $rules=if ($package.Type-eq 'MSI') { @(@{ type='msiProductCode'; productCode=$package.Metadata.ProductCode; productVersion=$version; detectionType='exists' }) } else { @(@{ type='customScript'; scriptFile='Detect.ps1'; requiresUatReview=$true }) }
                    $manifest=[ordered]@{
                        schemaVersion='1.0'; preparationOnly=$true; uploadedToIntune=$false; assigned=$false
                        '@odata.type'='#microsoft.graph.win32LobApp'; displayName=$displayName; displayVersion=$version
                        description="$displayName $version"; publisher=$publisher
                        installCommandLine=if ($installCheck.Checked) { 'powershell.exe -ExecutionPolicy Bypass -File .\Install.ps1' } else { $installCommand }
                        uninstallCommandLine=if ($uninstallCheck.Checked) { 'powershell.exe -ExecutionPolicy Bypass -File .\Uninstall.ps1' } else { $uninstallCommand }
                        installerType=$package.Type; productCode=$package.Metadata.ProductCode; detectionRules=$rules
                        sourceFolder=$package.Folder; setupFile=$package.Setup.Name; intuneWinFile=$intuneWin; iconFile=$icon
                        minimumSupportedOperatingSystem=@{ v10_1607=$true }
                    }
                    if ($icon) {
                        $bytes=[IO.File]::ReadAllBytes($icon); $mime=if ([IO.Path]::GetExtension($icon)-ieq '.png') { 'image/png' } else { 'image/jpeg' }
                        $manifest.icon=@{ '@odata.type'='#microsoft.graph.mimeContent'; type=$mime; value=[Convert]::ToBase64String($bytes) }
                    }
                    $manifest|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $packageOutput 'IntuneImport.json') -Encoding UTF8
                }

                $status.AppendText("Gereed: $displayName $version`r`nUitvoer: $packageOutput`r`n")
                if ($intuneWin) { $status.AppendText("IntuneWin: $intuneWin`r`n") }
                if ($jsonCheck.Checked) { $status.AppendText("JSON: $(Join-Path $packageOutput 'IntuneImport.json')`r`n") }
                $status.AppendText("`r`n")
            }
            finally { if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue } }
        }
        [void][System.Windows.Forms.MessageBox]::Show('Pakketvoorbereiding gereed. Controleer en test in UAT. Er is niets naar Intune geupload of toegewezen.','Klaar')
    }
    catch { $status.AppendText("FOUT: $($_.Exception.Message)`r`n"); [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,'Verwerken mislukt') }
    finally { $process.Enabled=$true }
})

[void]$form.ShowDialog()
