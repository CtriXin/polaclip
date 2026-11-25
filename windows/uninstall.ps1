# Removes PolaClip (user space). Use -Purge to also delete %APPDATA%\PolaClip settings.
param([switch]$Purge)
& (Join-Path $PSScriptRoot "install.ps1") -Uninstall -Purge:$Purge
