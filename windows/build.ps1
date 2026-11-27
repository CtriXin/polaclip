# Builds PolaClip.exe into .\build with the C# compiler that ships with Windows
# (.NET Framework 4.x). No SDK, Visual Studio or download needed.
# The icon is the shared PolaClip brand icon (assets\PolaClip.ico).
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

$fw  = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319"
$csc = Join-Path $fw "csc.exe"
$wpf = Join-Path $fw "WPF"
if (-not (Test-Path $csc)) { throw ".NET Framework 4.x not found at $fw" }

New-Item -ItemType Directory -Force build | Out-Null
$refs = @(
  "/r:$wpf\PresentationCore.dll", "/r:$wpf\PresentationFramework.dll", "/r:$wpf\WindowsBase.dll",
  "/r:$fw\System.Xaml.dll", "/r:System.Windows.Forms.dll", "/r:System.Drawing.dll",
  "/r:System.dll", "/r:System.Core.dll", "/r:System.Security.dll", "/r:System.Web.Extensions.dll"
)

$sources = @(Get-ChildItem src\*.cs)
foreach ($required in @('SecretLineParser.cs', 'FloatingStickyNotes.cs', 'CardActions.cs', 'HoverPreview.cs', 'PrivacySettingsRules.cs', 'WindowsOcr.cs', 'TempSession.cs')) {
  if (-not ($sources.Name -contains $required)) { throw "Required source missing: $required" }
}
& $csc /nologo /warn:4 /target:winexe /optimize+ /codepage:65001 /out:build\PolaClip.exe /win32icon:assets\PolaClip.ico /win32manifest:src\app.manifest $refs $sources.FullName
if ($LASTEXITCODE) { throw "Build failed" }
Copy-Item assets\PolaClip.ico build\PolaClip.ico -Force
Write-Host "Built $(Resolve-Path build\PolaClip.exe)"
