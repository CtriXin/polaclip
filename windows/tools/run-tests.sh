#!/usr/bin/env bash
# Runs the platform-independent logic tests (zipper, discreet feedback, SyncTemp LRU, hub outbox,
# Protocol v2.1, E2EE RelayCrypto, MarkdownStripper, PinboardStore, 29 shared pairing vectors,
# and Falbe security audit tests) with a .NET SDK on macOS/Linux.
set -euo pipefail
cd "$(dirname "$0")/.."
DOTNET="${DOTNET_ROOT:+$DOTNET_ROOT/}dotnet"
export PAIRING_VECTORS_TSV="$PWD/../android/tests/pairing_vectors.tsv"
T="$(mktemp -d)"
cleanup() {
  local ts
  ts="$(date +%Y%m%d-%H%M%S)"
  mkdir -p "/tmp/trash-${ts}"
  mv "$T" "/tmp/trash-${ts}/" 2>/dev/null || true
}
trap cleanup EXIT
cat > "$T/t.csproj" <<CS
<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net8.0</TargetFramework>
<LangVersion>5</LangVersion><ImplicitUsings>disable</ImplicitUsings><Nullable>disable</Nullable><EnableDefaultCompileItems>false</EnableDefaultCompileItems></PropertyGroup>
<ItemGroup>
  <Compile Include="$PWD/src/Zipper.cs" />
  <Compile Include="$PWD/src/Feedback.cs" />
  <Compile Include="$PWD/src/TempStore.cs" />
  <Compile Include="$PWD/src/FrameQueue.cs" />
  <Compile Include="$PWD/src/SyncProtocol.cs" />
  <Compile Include="$PWD/src/RelayCrypto.cs" />
  <Compile Include="$PWD/src/MarkdownStripper.cs" />
  <Compile Include="$PWD/src/PinboardStore.cs" />
  <Compile Include="$PWD/tests/ZipperTest.cs" />
  <Compile Include="$PWD/tests/PrivacyTests.cs" />
  <Compile Include="$PWD/tests/SyncProtocolTests.cs" />
  <Compile Include="$PWD/tests/FeatureTests.cs" />
  <Compile Include="$PWD/tests/PairingVectorsTests.cs" />
  <Compile Include="$PWD/tests/SecurityAuditTests.cs" />
</ItemGroup></Project>
CS
"$DOTNET" run --project "$T/t.csproj" -v q
