param(
    [Parameter(Mandatory)]
    [string] $OutputDirectory,

    [string] $Source = 'HEAD'
)

$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
$manifestJson = git -C $repository show "${Source}:package.json"
if ($LASTEXITCODE -ne 0) { throw 'Could not read package.json from the selected Git revision.' }
$manifest = $manifestJson | ConvertFrom-Json
$version = $manifest.version
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'A stable numeric package version is required.' }

$output = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
$package = Join-Path $output "TabletopMap-DM-Windows-$version.zip"
$installer = Join-Path $output 'TabletopMap-Windows-Setup.zip'
$supportFiles = @(
    'styles.css'
  , 'desktop'
  , 'dice'
  , 'vendor'
  , 'package.json'
  , 'README.md'
  , 'CAMPAIGN-REVIEW.md'
  , 'START-HERE.txt'
  , 'Start-TabletopMap.cmd'
)
$runtimeFiles = git -C $repository ls-tree --name-only $Source |
    Where-Object { $_ -like '*.js' -or $_ -like '*.html' }
$payload = $runtimeFiles + $supportFiles
git -C $repository archive --format=zip --prefix=TabletopMap/ -o $package $Source -- @payload
if ($LASTEXITCODE -ne 0) { throw 'Could not package the runtime.' }

$setupFiles = @('windows/Install-TabletopMap.cmd', 'windows/Manage-TabletopMap.ps1')
git -C $repository archive --format=zip -o $installer $Source -- @setupFiles
if ($LASTEXITCODE -ne 0) { throw 'Could not package the installer.' }

$package, $installer | ForEach-Object {
    $hash = (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash
    "$hash  $(Split-Path -Leaf $_)"
} | Set-Content -LiteralPath (Join-Path $output 'SHA256SUMS.txt') -Encoding ASCII
