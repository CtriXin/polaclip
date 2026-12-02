#!/usr/bin/env bash
# Zero-prompt remote Android builder & signer on home-mini.
# Packs android/ + relay/ + spec/ to home-mini, loads ~/android-sdk-niuma/env.sh,
# runs android tests (unless --skip-tests), builds & signs with the stable keystore
# (~/.config/polaclip/polaclip-local.keystore), enforces exact cert SHA-256 and
# zero bundled .onnx weights, and pulls the signed APK back to android/build/PolaClip.apk.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOST="${POLACLIP_ANDROID_HOST:-home-mini}"
EXPECTED_SHA256="088b8473466fbf71795d93f375fa6baec36fc632a50ae1a3a4b834309230e5be"
SKIP_TESTS=0

for arg in "$@"; do
  case "$arg" in
    --skip-tests) SKIP_TESTS=1 ;;
    --host=*) HOST="${arg#--host=}" ;;
    -h|--help)
      echo "Usage: $0 [--skip-tests] [--host=home-mini]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

TS="$(date +%Y%m%d-%H%M%S)"
REMOTE_DIR="/tmp/polaclip-android-build-${TS}"

echo "==> Checking passwordless SSH to ${HOST}..."
ssh -o BatchMode=yes -o ConnectTimeout=5 "${HOST}" "test -f \$HOME/android-sdk-niuma/env.sh && test -f \$HOME/.config/polaclip/polaclip-local.keystore"

echo "==> Streaming android/ + relay/ + spec/ to ${HOST}:${REMOTE_DIR}..."
tar -C "${REPO_ROOT}" \
  --exclude='android/build' \
  --exclude='android/evidence' \
  --exclude='.DS_Store' \
  -czf - android relay spec \
  | ssh -o BatchMode=yes "${HOST}" "mkdir -p '${REMOTE_DIR}' && tar -xzf - -C '${REMOTE_DIR}'"

echo "==> Building & verifying signed APK on ${HOST}..."
ssh -o BatchMode=yes "${HOST}" bash -s -- "${REMOTE_DIR}" "${SKIP_TESTS}" "${EXPECTED_SHA256}" <<'REMOTE_EOF'
set -euo pipefail
REMOTE_DIR="$1"
SKIP_TESTS="$2"
EXPECTED_SHA256="$3"

# shellcheck disable=SC1091
source "$HOME/android-sdk-niuma/env.sh"
cd "${REMOTE_DIR}"

if [[ "${SKIP_TESTS}" -eq 0 ]]; then
  echo "--> Running Android test suite..."
  bash android/tests/run-tests.sh
fi

echo "--> Running zero-Gradle Android build & sign..."
bash android/build.sh

APK="${REMOTE_DIR}/android/build/PolaClip.apk"
BUILD_TOOLS="$(ls -d "$ANDROID_HOME"/build-tools/* 2>/dev/null | sort -V | tail -1)"
ACTUAL_SHA256="$("${BUILD_TOOLS}/apksigner" verify --print-certs "${APK}" | sed -n 's/.*SHA-256 digest: //p' | head -1)"
if [[ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]]; then
  echo "FATAL: APK cert SHA-256 mismatch! got=${ACTUAL_SHA256} expected=${EXPECTED_SHA256}" >&2
  exit 1
fi

ONNX_COUNT="$(unzip -l "${APK}" | grep -c '\.onnx$' || true)"
if [[ "${ONNX_COUNT}" -ne 0 ]]; then
  echo "FATAL: APK must contain 0 bundled .onnx models, found ${ONNX_COUNT}" >&2
  exit 1
fi

echo "--> Verified cert SHA-256: ${ACTUAL_SHA256}"
echo "--> Verified bundled .onnx count: 0"
shasum -a 256 "${APK}"
REMOTE_EOF

mkdir -p "${REPO_ROOT}/android/build"
echo "==> Pulling signed APK to ${REPO_ROOT}/android/build/PolaClip.apk..."
scp -o BatchMode=yes "${HOST}:${REMOTE_DIR}/android/build/PolaClip.apk" "${REPO_ROOT}/android/build/PolaClip.apk"

echo "==> Cleaning up staging dir ${REMOTE_DIR} on ${HOST}..."
ssh -o BatchMode=yes "${HOST}" "mv '${REMOTE_DIR}' '/tmp/polaclip-android-done-${TS}' 2>/dev/null || true"

ls -lh "${REPO_ROOT}/android/build/PolaClip.apk"
shasum -a 256 "${REPO_ROOT}/android/build/PolaClip.apk"
echo "==> Done: android/build/PolaClip.apk is signed and ready."
