#Requires -Version 5.1
<#
.SYNOPSIS
  Builds the unsigned Windows x64 installer for bailan, and optionally a
  portable ZIP.

.DESCRIPTION
  Runs tool/build_windows.dart, which builds the Flutter Release bundle,
  puts in the remote-server manifest and OpenSSH, and compiles the Inno
  Setup installer into build\installers. With -PortableZip the same bundle
  is also packed as a ZIP to run in place.

  -CheckOnly only reports what was found. It compiles nothing and
  downloads nothing, so it is safe to run before a long build.

  The installer is not signed. Nothing is published or installed.

.PARAMETER CheckOnly
  Report the tools and inputs the build needs, then stop.

.PARAMETER SkipBuild
  Reuse the Release bundle already in build\windows\x64\runner\Release
  instead of building it again (passed to build_windows.dart).

.PARAMETER PortableZip
  Also write bailan-<version>-windows-x64-portable.zip beside the installer.
  Extract it anywhere and run bailan.exe; it installs nothing.

.PARAMETER OutputDir
  Copy the finished installer and ZIP here. Defaults to build\installers.

.PARAMETER RemoteBuilt
  Use the remote-server build already in build\remote (passed through).

.PARAMETER RemoteRelease
  Take the published remote-server manifest of this version, or "latest"
  (passed through as --remote-release).

.EXAMPLE
  .\tool\package_bailan.ps1 -CheckOnly

.EXAMPLE
  .\tool\package_bailan.ps1 -PortableZip -OutputDir E:\bailan\out
#>
[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [switch]$SkipBuild,
    [switch]$PortableZip,
    [string]$OutputDir,
    [switch]$RemoteBuilt,
    [string]$RemoteRelease
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path -LiteralPath (Join-Path $root 'pubspec.yaml'))) {
    throw "No pubspec.yaml above $PSScriptRoot; run this from the bailan checkout."
}

$bundle = Join-Path $root 'build\windows\x64\runner\Release'
$installers = Join-Path $root 'build\installers'

function Write-Step([string]$Message) {
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Find-Tool([string]$Name, [string[]]$Candidates) {
    $onPath = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue
    if ($onPath) { return @($onPath)[0].Source }
    foreach ($candidate in $Candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return $null
}

# This machine keeps an isolated Flutter/Rust toolchain beside the checkout
# (E:\bailan\.verify-flutter). Use it when the PATH has none, so the same
# script works in a plain shell and in that isolated one.
$localRoots = @(
    (Join-Path $root '.verify-flutter'),
    (Join-Path (Split-Path -Parent (Split-Path -Parent $root)) '.verify-flutter')
)
$localRoot = $null
foreach ($candidate in $localRoots) {
    if (Test-Path -LiteralPath (Join-Path $candidate 'flutter\bin\flutter.bat')) {
        $localRoot = $candidate
        break
    }
}

$flutterCandidates = @()
$dartCandidates = @()
$cargoCandidates = @()
$rustupCandidates = @()
if ($localRoot) {
    $flutterCandidates += Join-Path $localRoot 'flutter\bin\flutter.bat'
    $dartCandidates += Join-Path $localRoot 'flutter\bin\dart.bat'
    $cargoCandidates += Join-Path $localRoot 'cargo\bin\cargo.exe'
    $rustupCandidates += Join-Path $localRoot 'cargo\bin\rustup.exe'
    $rustupCandidates += Join-Path $localRoot 'rustbin\rustup.exe'
    # rustup keeps cargo in the toolchain's bin, not in a bin of its own.
    $toolchains = Join-Path $localRoot 'rust\toolchains'
    if (Test-Path -LiteralPath $toolchains) {
        foreach ($toolchain in Get-ChildItem -LiteralPath $toolchains -Directory) {
            $cargoCandidates += Join-Path $toolchain.FullName 'bin\cargo.exe'
            $rustupCandidates += Join-Path $toolchain.FullName 'bin\rustup.exe'
        }
    }
}

$flutter = Find-Tool 'flutter' $flutterCandidates
$dart = Find-Tool 'dart' $dartCandidates
$cargo = Find-Tool 'cargo' $cargoCandidates
$rustup = Find-Tool 'rustup' $rustupCandidates

$gitCandidates = @()
foreach ($key in @('HKCU:\SOFTWARE\GitForWindows', 'HKLM:\SOFTWARE\GitForWindows')) {
    $install = Get-ItemPropertyValue -LiteralPath $key -Name InstallPath -ErrorAction SilentlyContinue
    if ($install) { $gitCandidates += Join-Path $install 'cmd\git.exe' }
}
if ($env:ProgramFiles) { $gitCandidates += Join-Path $env:ProgramFiles 'Git\cmd\git.exe' }
if ($env:LOCALAPPDATA) { $gitCandidates += Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe' }
if ($flutter) { $gitCandidates += Join-Path (Split-Path -Parent $flutter) 'mingit\cmd\git.exe' }
$git = Find-Tool 'git.exe' $gitCandidates

$isccCandidates = @()
if ($env:LOCALAPPDATA) {
    $isccCandidates += Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'
}
foreach ($variable in @('ProgramFiles(x86)', 'ProgramFiles')) {
    $base = [Environment]::GetEnvironmentVariable($variable)
    if ($base) { $isccCandidates += Join-Path $base 'Inno Setup 6\ISCC.exe' }
}
$iscc = Find-Tool 'ISCC' $isccCandidates

$vswhere = $null
$programFilesX86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
if ($programFilesX86) {
    $candidate = Join-Path $programFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $candidate) { $vswhere = $candidate }
}
$vcTools = $null
if ($vswhere) {
    $found = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
    if ($LASTEXITCODE -eq 0 -and $found) { $vcTools = @($found)[0] }
}

# Flutter needs directory symlinks for Windows plugins. Check this before
# dart run starts native build hooks; do not change the machine's security settings.
$developerMode = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -Name 'AllowDevelopmentWithoutDevLicense' -ErrorAction SilentlyContinue
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$isAdministrator = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$identity.Dispose()
$symlinksAllowed = $isAdministrator -or ($null -ne $developerMode -and $developerMode.AllowDevelopmentWithoutDevLicense -eq 1)

$pubspec = Get-Content -LiteralPath (Join-Path $root 'pubspec.yaml') -Raw
$match = [regex]::Match($pubspec, '(?m)^version:\s*(\S+)')
if (-not $match.Success) { throw 'No version: line in pubspec.yaml.' }
$fullVersion = $match.Groups[1].Value
$marketing = ($fullVersion -split '\+')[0]

function Show-Check {
    param([string]$Label, [string]$Path, [string]$Missing)
    if ($Path) {
        Write-Host ('  {0,-22} {1}' -f $Label, $Path)
    } else {
        Write-Host ('  {0,-22} {1}' -f $Label, $Missing) -ForegroundColor Yellow
    }
}

Write-Host "bailan $fullVersion - Windows x64 packaging" -ForegroundColor Green
Show-Check 'Flutter' $flutter 'not found (add it to PATH, or put .verify-flutter beside the checkout)'
Show-Check 'Dart' $dart 'not found'
Show-Check 'Git' $git 'not found (install Git for Windows or add its cmd directory to PATH)'
Show-Check 'Rust (cargo)' $cargo 'not found (rustup installs it; needed for bao_iroh)'
Show-Check 'Visual C++ tools' $vcTools 'not found (install Desktop development with C++)'
Show-Check 'Inno Setup 6' $iscc 'not found (winget install --id JRSoftware.InnoSetup)'
if ($SkipBuild) {
    Show-Check 'Plugin symlinks' 'not required (-SkipBuild)' ''
} elseif ($symlinksAllowed) {
    Show-Check 'Plugin symlinks' 'allowed (Developer Mode or administrator)' ''
} else {
    Show-Check 'Plugin symlinks' $null 'not permitted'
    Write-Host 'Enable Developer Mode in Windows Settings before building:' -ForegroundColor Yellow
    Write-Host "  Start-Process 'ms-settings:developers'"
    Write-Host 'Alternatively, reopen PowerShell as administrator and run this script again.'
}
if (Test-Path -LiteralPath $bundle) {
    Write-Host ('  {0,-22} {1}' -f 'Existing bundle', $bundle)
} else {
    Write-Host ('  {0,-22} {1}' -f 'Existing bundle', 'none yet')
}

$missing = @()
if (-not $flutter) { $missing += 'Flutter' }
if (-not $dart) { $missing += 'Dart' }
if (-not $git) { $missing += 'Git for Windows' }
if (-not $cargo) { $missing += 'Rust (cargo)' }
if (-not $vcTools) { $missing += 'Visual C++ tools' }
if (-not $iscc) { $missing += 'Inno Setup 6' }
if (-not $SkipBuild -and -not $symlinksAllowed) { $missing += 'Windows symlink permission' }

if ($CheckOnly) {
    Write-Host ''
    if ($missing.Count -gt 0) {
        Write-Host ('Missing: ' + ($missing -join ', ')) -ForegroundColor Red
        Write-Host 'Install what is listed above, then run -CheckOnly again.'
        exit 1
    }
    Write-Host 'All build tools were found. Nothing was built or downloaded.' -ForegroundColor Green
    exit 0
}

if ($missing.Count -gt 0) {
    throw ('Missing: ' + ($missing -join ', ') + '. Run -CheckOnly for the paths checked.')
}

$paths = @((Split-Path -Parent $git), [Environment]::SystemDirectory)
if ($localRoot) {
    $paths += @(
        (Join-Path $localRoot 'flutter\bin'),
        (Join-Path $localRoot 'rustbin'),
        (Join-Path $localRoot 'cargo\bin')
    )
    $toolchains = Join-Path $localRoot 'rust\toolchains'
    if (Test-Path -LiteralPath $toolchains) {
        foreach ($directory in Get-ChildItem -LiteralPath $toolchains -Directory) {
            $bin = Join-Path $directory.FullName 'bin'
            if (Test-Path -LiteralPath $bin) { $paths += $bin }
        }
    }
    if (-not $env:PUB_CACHE) { $env:PUB_CACHE = Join-Path $localRoot 'pub' }
    if (-not $env:RUSTUP_HOME) { $env:RUSTUP_HOME = Join-Path $localRoot 'rust' }
    if (-not $env:CARGO_HOME) { $env:CARGO_HOME = Join-Path $localRoot 'cargo' }
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
}

# Checked here rather than after a long build: the bundle is what -SkipBuild
# is told to reuse, and the ZIP is packed from it.
if ($SkipBuild -and -not (Test-Path -LiteralPath (Join-Path $bundle 'bailan.exe'))) {
    throw "No Release bundle at $bundle. Build it once without -SkipBuild."
}

Write-Step 'Packaging with tool/build_windows.dart'
$arguments = @('run', (Join-Path $root 'tool\build_windows.dart'))
if ($SkipBuild) { $arguments += '--skip-build' }
if ($RemoteBuilt) { $arguments += '--remote-built' }
if ($RemoteRelease) { $arguments += @('--remote-release', $RemoteRelease) }

# MSBuild adds its own tool directories before invoking flutter.bat via cmd.
# Keep Git and where.exe near the front and avoid repeated PATH entries.
$originalPath = $env:Path
$seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$buildPath = foreach ($entry in ($paths + ($originalPath -split ';'))) {
    $dir = $entry.Trim().Trim('"')
    if ($dir -and $seen.Add($dir)) { $dir }
}
try {
    $env:Path = $buildPath -join ';'
    & $dart @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "tool/build_windows.dart failed with exit code $LASTEXITCODE."
    }
} finally {
    $env:Path = $originalPath
}

$installer = Join-Path $installers ("BaoCode-$marketing-setup.exe")
if (-not (Test-Path -LiteralPath $installer)) {
    $latest = Get-ChildItem -LiteralPath $installers -Filter '*-setup*.exe' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if ($latest) {
        $installer = $latest.FullName
    } else {
        throw "No installer was written to $installers."
    }
}

$artifacts = @($installer)

if ($PortableZip) {
    $exe = Join-Path $bundle 'bailan.exe'
    if (-not (Test-Path -LiteralPath $exe)) {
        throw "No Release bundle at $bundle to pack."
    }
    $zip = Join-Path $installers ("bailan-$marketing-windows-x64-portable.zip")
    Write-Step 'Packing the portable ZIP'
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
    & tar.exe -a -c -f $zip -C $bundle .
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $zip)) {
        throw "Could not write $zip."
    }
    $artifacts += $zip
}

if ($OutputDir) {
    $destination = [IO.Path]::GetFullPath($OutputDir)
    if ($destination -ne [IO.Path]::GetFullPath($installers)) {
        Write-Step "Copying the results to $destination"
        New-Item -ItemType Directory -Path $destination -Force | Out-Null
        foreach ($artifact in $artifacts) {
            Copy-Item -LiteralPath $artifact -Destination $destination -Force
        }
        $artifacts = @($artifacts | ForEach-Object { Join-Path $destination (Split-Path -Leaf $_) })
    }
}

Write-Step 'Done'
foreach ($artifact in $artifacts) {
    $item = Get-Item -LiteralPath $artifact
    Write-Host ('  {0}  ({1:N1} MB)' -f $item.FullName, ($item.Length / 1MB))
}
Write-Host ''
Write-Host 'The installer is unsigned: Windows SmartScreen may warn about it.' -ForegroundColor Yellow
Write-Host 'Nothing was installed, published or signed.'
