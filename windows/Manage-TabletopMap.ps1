param(
    [Parameter(Mandatory)]
    [ValidateSet('Install', 'Update', 'Launch', 'InstallDisplay')]
    [string] $Action
)

$ErrorActionPreference = 'Stop'
$repository = 'bkins/TabletopMap'
$installRoot = Join-Path $env:LOCALAPPDATA 'TabletopMap'
$versions = Join-Path $installRoot 'versions'
$campaignData = Join-Path $installRoot 'data'
$playPort = 5180

function Get-InstalledVersion {
    Get-ChildItem -LiteralPath $versions -Directory |
        Where-Object Name -Match '^\d+\.\d+\.\d+$' |
        Sort-Object { [version] $_.Name } -Descending |
        Select-Object -First 1
}

function Assert-PlayPortAvailable {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $playPort)
    try {
        $listener.Start()
    } catch {
        throw 'Close the Tabletop Map server window before installing or updating.'
    } finally {
        $listener.Stop()
    }
}

function Get-ReleasePackage {
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$repository/releases/latest" -TimeoutSec 30
    if ($release.draft -or $release.prerelease -or $release.tag_name -notmatch '^v(\d+\.\d+\.\d+)$') {
        throw 'GitHub did not return a stable Tabletop Map release.'
    }

    $version = $Matches[1]
    $packageName = "TabletopMap-DM-Windows-$version.zip"
    $packageUrl = "https://github.com/$repository/releases/download/v$version/$packageName"
    $asset = $release.assets | Where-Object name -EQ $packageName
    if ($asset.browser_download_url -cne $packageUrl -or $asset.digest -notmatch '^sha256:[0-9a-f]{64}$') {
        throw 'GitHub did not provide the expected Windows package and SHA-256 digest.'
    }

    [pscustomobject] @{
        Version = [version] $version
        Url     = $packageUrl
        Hash    = $asset.digest.Substring(7)
    }
}

function Install-ReleasePackage($package, $installed, [string] $previousData) {
    $staging = Join-Path $installRoot ([guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $staging
    try {
        $archive = Join-Path $staging 'package.zip'
        Invoke-WebRequest -Uri $package.Url -UseBasicParsing -OutFile $archive -TimeoutSec 180
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $package.Hash) {
            throw 'The download did not match the SHA-256 digest from GitHub.'
        }

        Expand-Archive -LiteralPath $archive -DestinationPath $staging
        $payload = Join-Path $staging 'TabletopMap'
        $manifest = Get-Content -LiteralPath (Join-Path $payload 'package.json') -Raw | ConvertFrom-Json
        if ($manifest.name -cne 'tabletop-map' -or $manifest.version -cne $package.Version.ToString() -or
            !(Test-Path -LiteralPath (Join-Path $payload 'server.js') -PathType Leaf) -or
            (Test-Path -LiteralPath (Join-Path $payload 'data'))) {
            throw 'The package contents did not match the expected Tabletop Map release.'
        }

        Assert-PlayPortAvailable
        if ($previousData) {
            $imported = Join-Path $staging 'imported-data'
            Copy-Item -LiteralPath $previousData -Destination $imported -Recurse
            [IO.Directory]::Move($imported, $campaignData)
        } elseif ($installed -and (Test-Path -LiteralPath $campaignData)) {
            $backupRoot = Join-Path $installRoot 'backups'
            $null = New-Item -ItemType Directory -Force -Path $backupRoot
            $backup = Join-Path $backupRoot "before-$($package.Version)-$([guid]::NewGuid().ToString('N'))"
            $stagedBackup = Join-Path $staging 'backup'
            Copy-Item -LiteralPath $campaignData -Destination $stagedBackup -Recurse
            [IO.Directory]::Move($stagedBackup, $backup)
            Write-Host "Campaign backup saved to $backup"
        }

        [IO.Directory]::Move($payload, (Join-Path $versions $package.Version.ToString()))
    } finally {
        Remove-Item -LiteralPath $staging -Recurse -Force
    }
}

function Install-Shortcuts {
    $manager = Join-Path $installRoot 'Manage-TabletopMap.ps1'
    if ($PSCommandPath -ne $manager) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $manager -Force
    }

    $menu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Tabletop Map'
    $null = New-Item -ItemType Directory -Force -Path $menu
    $shell = New-Object -ComObject WScript.Shell
    $shortcuts = @{
        'Play Tabletop Map'                    = 'Launch'
        'Check for Tabletop Map updates'       = 'Update'
        'Install Tabletop Map Windows display' = 'InstallDisplay'
    }
    foreach ($label in $shortcuts.Keys) {
        $shortcut = $shell.CreateShortcut((Join-Path $menu "$label.lnk"))
        $shortcut.TargetPath = Join-Path $PSHOME 'powershell.exe'
        $shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$manager`" $($shortcuts[$label])"
        $shortcut.WorkingDirectory = $installRoot
        if ($shortcuts[$label] -eq 'Update') {
            $shortcut.Arguments = "-NoExit $($shortcut.Arguments)"
        }
        $shortcut.Save()
    }
}

$lock = $null
$exitCode = 0
try {
    $null = New-Item -ItemType Directory -Force -Path $versions
    try {
        $lock = [IO.File]::Open((Join-Path $installRoot 'manager.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    } catch [IO.IOException] {
        throw 'Close the Tabletop Map server or other installer window and try again.'
    }

    $installed = Get-InstalledVersion
    if ($Action -in 'Install', 'Launch') {
        $node = Get-Command node.exe -ErrorAction SilentlyContinue
        if (!$node -or [version] ((& $node.Source --version).TrimStart('v')) -lt [version] '22.12.0') {
            throw 'Install Node.js 22.12.0 or newer, then open a new window and try again.'
        }
    }

    if ($Action -eq 'Launch') {
        if (!$installed) { throw 'Install Tabletop Map first.' }
        $env:TABLETOP_DATA = $campaignData
        $env:PORT = $playPort
        & $node.Source (Join-Path $installed.FullName 'server.js') --open
        $exitCode = $LASTEXITCODE
    } elseif ($Action -eq 'InstallDisplay') {
        if (!$installed) { throw 'Install Tabletop Map first.' }
        & (Join-Path $installed.FullName 'desktop\Install-Windows-Display.cmd')
        $exitCode = $LASTEXITCODE
    } else {
        Assert-PlayPortAvailable
        $package = Get-ReleasePackage
        if ($installed -and [version] $installed.Name -ge $package.Version) {
            Write-Host "Tabletop Map $($installed.Name) is up to date."
        } else {
            $previousData = $null
            if (!$installed -and !(Test-Path -LiteralPath $campaignData)) {
                $enteredPath = Read-Host 'Paste your existing TabletopMap data folder path, or press Enter for a fresh campaign'
                if ($enteredPath) {
                    $previousData = (Resolve-Path -LiteralPath $enteredPath.Trim().Trim('"')).ProviderPath
                    if (!(Test-Path -LiteralPath (Join-Path $previousData 'session.json') -PathType Leaf)) {
                        throw 'Choose the folder containing the existing session.json file.'
                    }
                }
            }

            $answer = Read-Host "Install Tabletop Map $($package.Version) from GitHub? [y/N]"
            if ($answer -match '^(y|yes)$') {
                Install-ReleasePackage $package $installed $previousData
                Write-Host "Installed Tabletop Map $($package.Version)."
            }
        }

        if ($Action -eq 'Install' -and (Get-InstalledVersion)) {
            Install-Shortcuts
            Write-Host 'Open Play Tabletop Map from the Windows Start menu.'
        }
    }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    $exitCode = 1
} finally {
    if ($lock) { $lock.Dispose() }
}
if ($Action -eq 'Launch' -and $exitCode -ne 0) {
    $null = Read-Host 'Press Enter to close'
}

if ($Action -ne 'Update') {
    exit $exitCode
}
