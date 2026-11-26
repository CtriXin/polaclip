# Run from an interactive Windows test user with no running PolaClip instance.
# Supply two Windows builds made from the same sources, one with /define:DEBUG.
param(
    [Parameter(Mandatory = $true)][string] $ReleaseExe,
    [Parameter(Mandatory = $true)][string] $DebugExe
)

$ErrorActionPreference = 'Stop'
$ReleaseExe = (Resolve-Path -LiteralPath $ReleaseExe).Path
$DebugExe = (Resolve-Path -LiteralPath $DebugExe).Path
if ($ReleaseExe -eq $DebugExe) { throw 'Supply distinct Release and Debug builds.' }

$temp = Join-Path ([IO.Path]::GetTempPath()) ('polaclip-ui-' + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $temp | Out-Null
$result = Join-Path $temp 'polaclip-uiselftest.txt'
$previousTemp = $env:TEMP
$previousTmp = $env:TMP
$release = $null
$debug = $null
try {
    $env:TEMP = $temp
    $env:TMP = $temp
    $release = Start-Process -FilePath $ReleaseExe -ArgumentList '--selftest-ui' -PassThru
    if ($release.WaitForExit(15000) -or (Test-Path -LiteralPath $result)) {
        throw 'Release did not stay in its normal app loop with --selftest-ui.'
    }
    Stop-Process -Id $release.Id
    if (-not $release.WaitForExit(5000)) { throw 'The test Release process did not stop.' }

    $debug = Start-Process -FilePath $DebugExe -ArgumentList '--selftest-ui' -PassThru
    if (-not $debug.WaitForExit(30000) -or $debug.ExitCode -ne 0 -or
        -not (Test-Path -LiteralPath $result) -or
        -not ((Get-Content -LiteralPath $result -Raw).StartsWith('UI_OK:'))) {
        throw 'Debug did not execute the WPF UI self-test successfully.'
    }
    Write-Output 'PASS  TestWindowsUiSelfTestIsDebugOnly'
}
finally {
    foreach ($process in @($release, $debug)) {
        if ($null -ne $process -and -not $process.HasExited) {
            Stop-Process -Id $process.Id -ErrorAction SilentlyContinue
        }
    }
    $env:TEMP = $previousTemp
    $env:TMP = $previousTmp
    if (Test-Path -LiteralPath $result) { Remove-Item -LiteralPath $result }
    Remove-Item -LiteralPath $temp
}
