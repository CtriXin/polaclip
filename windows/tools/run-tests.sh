#!/usr/bin/env bash
# Runs the platform-independent Windows tests with a .NET 8 SDK on macOS/Linux:
#   zipper, discreet feedback, SyncTemp LRU, cache health, hub outbox, MarkdownStripper, PinboardStore,
#   Falbe security audit tests, and Protocol v3:
#   - Gate 1: all 87 spec/v3/vectors.json vectors + 20 negative tamper cases (V3VectorsTests),
#   - v3 LAN hub / inbox / pairing-window / LAN-only group tests (V3EngineTests),
#   - Gate 2: C# engine <-> real Go relay/cmd/polaclip-relay interop (V3RelayInteropTests).
# The .NET 8 runner compiles V3Crypto.cs's managed fallback (AesGcm / ECDiffieHellman); the
# native CNG bcrypt.dll + ECDiffieHellmanCng path is verified on Windows with the standalone
# console tests/V3VectorCheckMain.cs (see README).
set -euo pipefail
cd "$(dirname "$0")/.."
DOTNET="${DOTNET_ROOT:+$DOTNET_ROOT/}dotnet"
GO="${GO:-go}"
# Keep the selected Go toolchain consistent with cached build artifacts.
export GOTOOLCHAIN=local
mkdir -p build/test-work
T="$(mktemp -d "$PWD/build/test-work/run.XXXXXX")"
cleanup() {
  :
}
trap cleanup EXIT

# Gate 2 needs the real relay binary (zero third-party deps, Go 1.22+).
(cd ../relay && "$GO" build -o "$T/polaclip-relay" ./cmd/polaclip-relay)
export POLACLIP_RELAY_BIN="$T/polaclip-relay"
export POLACLIP_V3_VECTORS="$PWD/../spec/v3/vectors.json"

cat > "$T/t.csproj" <<CS
<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net8.0</TargetFramework>
<LangVersion>5</LangVersion><ImplicitUsings>disable</ImplicitUsings><Nullable>disable</Nullable><EnableDefaultCompileItems>false</EnableDefaultCompileItems>
<NoWarn>SYSLIB0014</NoWarn><StartupObject>ZipperTest</StartupObject></PropertyGroup>
<ItemGroup>
  <Compile Include="$PWD/src/Zipper.cs" />
  <Compile Include="$PWD/src/CustomTriggers.cs" />
  <Compile Include="$PWD/src/Feedback.cs" />
  <Compile Include="$PWD/src/TempStore.cs" />
  <Compile Include="$PWD/src/CacheHealthManager.cs" />
  <Compile Include="$PWD/src/FrameQueue.cs" />
  <Compile Include="$PWD/src/SyncProtocol.cs" />
  <Compile Include="$PWD/src/RelayConfig.cs" />
  <Compile Include="$PWD/src/V3Crypto.cs" />
  <Compile Include="$PWD/src/V3Pairing.cs" />
  <Compile Include="$PWD/src/V3Net.cs" />
  <Compile Include="$PWD/src/TempSession.cs" />
  <Compile Include="$PWD/src/CrossSync.cs" />
  <Compile Include="$PWD/src/MarkdownStripper.cs" />
  <Compile Include="$PWD/src/Secrets.cs" />
  <Compile Include="$PWD/src/PinboardStore.cs" />
  <Compile Include="$PWD/src/PinSyncCore.cs" />
  <Compile Include="$PWD/src/CardActions.cs" />
  <Compile Include="$PWD/src/HistoryDedup.cs" />
  <Compile Include="$PWD/src/HoverPreview.cs" />
  <Compile Include="$PWD/tests/ZipperTest.cs" />
  <Compile Include="$PWD/tests/PrivacyTests.cs" />
  <Compile Include="$PWD/tests/FeatureTests.cs" />
  <Compile Include="$PWD/tests/SecurityAuditTests.cs" />
  <Compile Include="$PWD/tests/V3VectorsTests.cs" />
  <Compile Include="$PWD/tests/V3EngineTests.cs" />
  <Compile Include="$PWD/tests/V3RelayInteropTests.cs" />
  <Compile Include="$PWD/tests/TempSessionTests.cs" />
  <Compile Include="$PWD/tests/PinboardVaultTests.cs" />
  <Compile Include="$PWD/tests/PinSyncVectorsTests.cs" />
  <Compile Include="$PWD/tests/FableRound2Tests.cs" />
  <Compile Include="$PWD/src/WindowsOcr.cs" />
  <Compile Include="$PWD/src/TextTokenizer.cs" />
  <Compile Include="$PWD/src/GuideState.cs" />
  <Compile Include="$PWD/src/PrivacySettingsRules.cs" />
  <Compile Include="$PWD/src/SecretLineParser.cs" />
  <Compile Include="$PWD/src/SettingsCatalog.cs" />
  <Compile Include="$PWD/src/AppUpdaterCore.cs" />
  <Compile Include="$PWD/tests/WindowsUxAlignmentTests.cs" />
  <Compile Include="$PWD/tests/CardActionsTestModel.cs" />
  <Compile Include="$PWD/tests/WindowsBigBangTests.cs" />
  <Compile Include="$PWD/tests/CustomTriggersTests.cs" />
  <Compile Include="$PWD/tests/GuideStateTests.cs" />
  <Compile Include="$PWD/tests/CacheHealthTests.cs" />
  <Compile Include="$PWD/tests/AppUpdaterTests.cs" />
  <Compile Include="$PWD/tests/CrossSyncTestShim.cs" />
</ItemGroup></Project>
CS
"$DOTNET" run --project "$T/t.csproj" -v q 2>&1 | tee "$T/out.txt"
status=${PIPESTATUS[0]}
pass=$(grep -c '^PASS ' "$T/out.txt" || true)
fail=$(grep -c '^FAIL ' "$T/out.txt" || true)
echo "SUMMARY: ${pass} passed, ${fail} failed"
exit "$status"
