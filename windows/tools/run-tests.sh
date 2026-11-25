#!/usr/bin/env bash
# Runs the platform-independent logic tests (zipper gesture state machine, discreet-feedback rules, SyncTemp LRU, hub outbox, Protocol v2.1 revoked/kick/leave + pairing parsing) with a .NET SDK on macOS/Linux.
set -euo pipefail
cd "$(dirname "$0")/.."
DOTNET="${DOTNET_ROOT:+$DOTNET_ROOT/}dotnet"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.csproj" <<CS
<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net8.0</TargetFramework>
<LangVersion>5</LangVersion><ImplicitUsings>disable</ImplicitUsings><Nullable>disable</Nullable><EnableDefaultCompileItems>false</EnableDefaultCompileItems></PropertyGroup>
<ItemGroup><Compile Include="$PWD/src/Zipper.cs" /><Compile Include="$PWD/src/Feedback.cs" /><Compile Include="$PWD/src/TempStore.cs" /><Compile Include="$PWD/src/FrameQueue.cs" /><Compile Include="$PWD/src/SyncProtocol.cs" /><Compile Include="$PWD/tests/ZipperTest.cs" /><Compile Include="$PWD/tests/PrivacyTests.cs" /><Compile Include="$PWD/tests/SyncProtocolTests.cs" /></ItemGroup></Project>
CS
"$DOTNET" run --project "$T/t.csproj" -v q
