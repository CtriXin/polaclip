#!/usr/bin/env bash
# Cross-compile *check* of the PolaClip Windows sources from macOS/Linux (no Windows needed).
# Uses the Roslyn csc from a .NET SDK against the .NET Framework 4.8 reference assemblies, pinned to
# C# 5 — the dialect of the csc.exe that ships with Windows, which is what build.ps1 uses.
# This proves the code compiles; it does not produce a runnable binary (run build.ps1 on Windows for that).
#
#   DOTNET_ROOT=/path/to/dotnet   (a .NET 6+ SDK; default: `dotnet` on PATH)
#   NET48_REFS=/path/to/build/.NETFramework/v4.8   (from the NuGet package
#       Microsoft.NETFramework.ReferenceAssemblies.net48)
set -euo pipefail
cd "$(dirname "$0")/.."
: "${NET48_REFS:?set NET48_REFS to the v4.8 reference-assembly folder}"
DOTNET="${DOTNET_ROOT:+$DOTNET_ROOT/}dotnet"
CSC="$(ls -d "${DOTNET_ROOT:-$(dirname "$(command -v dotnet)")}"/sdk/*/Roslyn/bincore/csc.dll | sort -V | tail -1)"
OUT="${OUT:-build/check}"; mkdir -p "$OUT"
R=(mscorlib System System.Core System.Drawing System.Windows.Forms System.Security System.Web.Extensions \
   PresentationCore PresentationFramework WindowsBase System.Xaml)
REFS=(); for r in "${R[@]}"; do REFS+=("-r:$NET48_REFS/$r.dll"); done
"$DOTNET" exec "$CSC" -nologo -noconfig -nostdlib+ -langversion:5 -warn:"${WARN:-3}" -target:winexe -optimize+ \
  -out:"$OUT/PolaClip.check.exe" -win32manifest:src/app.manifest "${REFS[@]}" src/*.cs
echo "OK: $(ls src/*.cs | wc -l | tr -d ' ') files compile as C# 5 against .NET Framework 4.8 -> $OUT/PolaClip.check.exe"
