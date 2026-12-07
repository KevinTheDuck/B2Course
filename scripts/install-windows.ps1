$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
# Works from a release folder (b2course.exe next to this script) or from the repo (scripts\).
if (Test-Path (Join-Path $ScriptDir "b2course.exe")) { $RepoRoot = $ScriptDir } else { $RepoRoot = Resolve-Path (Join-Path $ScriptDir "..") }
$InstallDir = Join-Path $env:LOCALAPPDATA "B2Course"

Write-Host "Installing B2Course to $InstallDir ..."
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir "frontend") | Out-Null

$ExeSrc = Join-Path $RepoRoot "b2course.exe"
if (-not (Test-Path $ExeSrc)) {
  $ExeSrc = Join-Path $RepoRoot "backend\zig-out\bin\b2course.exe"
}
if (-not (Test-Path $ExeSrc)) {
  Write-Host "Building b2course.exe..."
  Push-Location (Join-Path $RepoRoot "backend")
  zig build -Doptimize=ReleaseSafe
  Pop-Location
  $ExeSrc = Join-Path $RepoRoot "backend\zig-out\bin\b2course.exe"
}

Copy-Item -Force $ExeSrc (Join-Path $InstallDir "b2course.exe")
# Keep the learner's courses and any plugins that imported courses installed; only refresh the
# built-in plugins this package ships.
foreach ($dir in @("courses", "plugins", "sources")) {
  New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir $dir) | Out-Null
}
Get-ChildItem -Directory (Join-Path $RepoRoot "plugins") | ForEach-Object {
  $dst = Join-Path (Join-Path $InstallDir "plugins") $_.Name
  if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
  Copy-Item -Recurse -Force $_.FullName $dst
}
$distDst = Join-Path $InstallDir "frontend\dist"
if (Test-Path $distDst) { Remove-Item -Recurse -Force $distDst }
Copy-Item -Recurse -Force (Join-Path $RepoRoot "frontend\dist") $distDst
New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir "sources") | Out-Null

$Wsh = New-Object -ComObject WScript.Shell
foreach ($ShortcutPath in @(
  (Join-Path ([Environment]::GetFolderPath("Desktop")) "B2Course.lnk"),
  (Join-Path ([Environment]::GetFolderPath("StartMenu")) "Programs\B2Course.lnk")
)) {
  $Shortcut = $Wsh.CreateShortcut($ShortcutPath)
  $Shortcut.TargetPath = (Join-Path $InstallDir "b2course.exe")
  $Shortcut.Arguments = "serve --open"
  $Shortcut.WorkingDirectory = $InstallDir
  $Shortcut.Save()
}

Write-Host "B2Course installed! Double-click 'B2Course' on your Desktop or Start Menu to open it."
