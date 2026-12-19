#!/usr/bin/env bash
# Tải/chuẩn bị libtdjson cho từng nền tảng. Chạy trước khi build release.
# Binary KHÔNG commit vào git (xem .gitignore).
set -euo pipefail
cd "$(dirname "$0")/.."

PLATFORM="${1:-macos}"
FORCE="${2:-}"
DEFAULT_ANDROID_TDLIB_URL="https://github.com/up9cloud/android-libtdjson/releases/download/v1.8.65/jniLibs.tar.gz"
ANDROID_ARCHIVE_URL="${TDLIB_ANDROID_ARCHIVE_URL:-$DEFAULT_ANDROID_TDLIB_URL}"
ANDROID_ARCHIVE_SHA256="${TDLIB_ANDROID_SHA256:-}"
JNILIBS_DIR="android/app/src/main/jniLibs"

DEFAULT_IOS_TDLIB_URL="https://github.com/up9cloud/ios-libtdjson/releases/download/v1.8.65/libtdjson-static.xcframework.tar.gz"
IOS_ARCHIVE_URL="${TDLIB_IOS_ARCHIVE_URL:-$DEFAULT_IOS_TDLIB_URL}"
IOS_ARCHIVE_SHA256="${TDLIB_IOS_SHA256:-}"
IOS_POD_DIR="ios/LocalPods/TeleVaultTdlib"
IOS_XCFRAMEWORK_DIR="$IOS_POD_DIR/libtdjson-static.xcframework"

# Global scope so the EXIT trap never hits "unbound variable" under `set -u`.
TMP_DIR=""
cleanup_tmp() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup_tmp EXIT

validate_archive_url() {
  local url="$1"
  local var_name="$2"
  case "$url" in
    https://github.com/*|https://objects.githubusercontent.com/*) ;;
    https://*)
      if [[ "${TDLIB_ALLOW_CUSTOM_URL:-0}" != "1" ]]; then
        echo "ERROR: Untrusted $var_name host (set TDLIB_ALLOW_CUSTOM_URL=1 to override)." >&2
        exit 1
      fi
      ;;
    *)
      echo "ERROR: $var_name must use https://" >&2
      exit 1
      ;;
  esac
}

verify_optional_sha256() {
  local archive="$1"
  local expected_sha="$2"
  local var_name="$3"
  if [[ -n "$expected_sha" ]]; then
    local actual_sha
    if command -v sha256sum >/dev/null 2>&1; then
      actual_sha="$(sha256sum "$archive" | awk '{print $1}')"
    else
      actual_sha="$(shasum -a 256 "$archive" | awk '{print $1}')"
    fi
    if [[ "$actual_sha" != "$expected_sha" ]]; then
      echo "ERROR: SHA-256 mismatch for archive (expected $expected_sha, got $actual_sha)." >&2
      exit 1
    fi
    echo "Verified SHA-256: $actual_sha"
  else
    echo "Note: $var_name not set; skipping checksum verification."
  fi
}

extract_tar_gz_safely() {
  local archive="$1"
  local stage="$2"

  # Reject absolute paths, parent traversal, symlinks, hardlinks, devices, and FIFOs.
  local unsafe_entry
  unsafe_entry="$(tar -tvzf "$archive" | awk '
    substr($1, 1, 1) ~ /[lhcbsp]/ { print "special/link: " $0; exit }
    {
      name = $NF
      if (name ~ /^\// || name ~ /(^|\/)\.\.(\/|$)/) { print "unsafe path: " $0; exit }
    }
  ')"
  if [[ -n "$unsafe_entry" ]]; then
    echo "ERROR: Unsafe tar entry detected: $unsafe_entry" >&2
    exit 1
  fi

  # Extract safely using Python tarfile data filter when available.
  if command -v python3 >/dev/null 2>&1 && python3 -c "import tarfile; assert hasattr(tarfile, 'data_filter')" >/dev/null 2>&1; then
    python3 - "$archive" "$stage" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as tf:
    tf.extractall(sys.argv[2], filter="data")
PY
  else
    tar -xzf "$archive" -C "$stage"
  fi
}

fetch_android_tdlib() {
  if [[ "$FORCE" != "--force" && -f "$JNILIBS_DIR/arm64-v8a/libtdjson.so" && -s "$JNILIBS_DIR/arm64-v8a/libtdjson.so" ]]; then
    echo "Android TDLib already present at $JNILIBS_DIR/arm64-v8a/libtdjson.so (use --force to re-download)."
    return 0
  fi

  validate_archive_url "$ANDROID_ARCHIVE_URL" "TDLIB_ANDROID_ARCHIVE_URL"

  TMP_DIR="$(mktemp -d)"
  local archive="$TMP_DIR/jniLibs.tar.gz"
  local stage="$TMP_DIR/extracted"
  mkdir -p "$stage"

  echo "Downloading Android TDLib from $ANDROID_ARCHIVE_URL ..."
  curl -fSL --retry 3 --retry-delay 2 --max-time 300 -o "$archive" "$ANDROID_ARCHIVE_URL"
  verify_optional_sha256 "$archive" "$ANDROID_ARCHIVE_SHA256" "TDLIB_ANDROID_SHA256"
  extract_tar_gz_safely "$archive" "$stage"

  local src_root=""
  if [[ -d "$stage/jniLibs" ]]; then
    src_root="$stage/jniLibs"
  elif [[ -d "$stage/arm64-v8a" ]]; then
    src_root="$stage"
  else
    local found_so
    found_so="$(find "$stage" -type f -path '*/arm64-v8a/libtdjson.so' -print -quit)"
    if [[ -n "$found_so" ]]; then
      src_root="$(dirname "$(dirname "$found_so")")"
    fi
  fi

  if [[ -z "$src_root" || ! -f "$src_root/arm64-v8a/libtdjson.so" || -L "$src_root/arm64-v8a/libtdjson.so" || ! -s "$src_root/arm64-v8a/libtdjson.so" ]]; then
    echo "ERROR: Archive did not contain a valid regular arm64-v8a/libtdjson.so" >&2
    exit 1
  fi

  for abi in arm64-v8a armeabi-v7a x86 x86_64; do
    local candidate="$src_root/$abi/libtdjson.so"
    if [[ -f "$candidate" && ! -L "$candidate" && -s "$candidate" ]]; then
      mkdir -p "$JNILIBS_DIR/$abi"
      cp -f "$candidate" "$JNILIBS_DIR/$abi/libtdjson.so"
      echo "  Installed $JNILIBS_DIR/$abi/libtdjson.so"
    fi
  done

  if [[ ! -f "$JNILIBS_DIR/arm64-v8a/libtdjson.so" || ! -s "$JNILIBS_DIR/arm64-v8a/libtdjson.so" ]]; then
    echo "ERROR: Failed to install arm64-v8a/libtdjson.so" >&2
    exit 1
  fi
  echo "OK: Android TDLib native libraries installed."
}

fetch_ios_tdlib() {
  if [[ "$FORCE" != "--force" && -f "$IOS_XCFRAMEWORK_DIR/ios-arm64/libtdjson.a" && -s "$IOS_XCFRAMEWORK_DIR/ios-arm64/libtdjson.a" ]]; then
    echo "iOS TDLib already present at $IOS_XCFRAMEWORK_DIR (use --force to re-download)."
    return 0
  fi

  validate_archive_url "$IOS_ARCHIVE_URL" "TDLIB_IOS_ARCHIVE_URL"

  TMP_DIR="$(mktemp -d)"
  local archive="$TMP_DIR/libtdjson-static.xcframework.tar.gz"
  local stage="$TMP_DIR/extracted"
  mkdir -p "$stage"

  echo "Downloading iOS TDLib from $IOS_ARCHIVE_URL ..."
  curl -fSL --retry 3 --retry-delay 2 --max-time 300 -o "$archive" "$IOS_ARCHIVE_URL"
  verify_optional_sha256 "$archive" "$IOS_ARCHIVE_SHA256" "TDLIB_IOS_SHA256"
  extract_tar_gz_safely "$archive" "$stage"

  local src_xcfw=""
  if [[ -d "$stage/libtdjson-static.xcframework" ]]; then
    src_xcfw="$stage/libtdjson-static.xcframework"
  else
    src_xcfw="$(find "$stage" -type d -name '*.xcframework' -print -quit)"
  fi

  if [[ -z "$src_xcfw" || ! -f "$src_xcfw/Info.plist" || ! -f "$src_xcfw/ios-arm64/libtdjson.a" || -L "$src_xcfw/ios-arm64/libtdjson.a" || ! -s "$src_xcfw/ios-arm64/libtdjson.a" ]]; then
    echo "ERROR: Archive did not contain a valid libtdjson-static.xcframework with ios-arm64/libtdjson.a" >&2
    exit 1
  fi

  mkdir -p "$IOS_POD_DIR"
  rm -rf "$IOS_XCFRAMEWORK_DIR"
  cp -R "$src_xcfw" "$IOS_XCFRAMEWORK_DIR"

  if [[ ! -f "$IOS_XCFRAMEWORK_DIR/ios-arm64/libtdjson.a" || ! -s "$IOS_XCFRAMEWORK_DIR/ios-arm64/libtdjson.a" ]]; then
    echo "ERROR: Failed to install $IOS_XCFRAMEWORK_DIR" >&2
    exit 1
  fi
  echo "OK: iOS TDLib XCFramework installed at $IOS_XCFRAMEWORK_DIR."
}

case "$PLATFORM" in
  macos)
    brew list tdlib >/dev/null 2>&1 || brew install tdlib
    echo "macOS: dùng libtdjson từ Homebrew ($(brew --prefix)/lib/libtdjson.dylib)"
    echo "Khuyến nghị build bản mới nhất: ./tool/build_tdlib_macos.sh"
    ;;
  android)
    fetch_android_tdlib
    ;;
  ios)
    fetch_ios_tdlib
    ;;
  windows)
    echo "Windows: build qua vcpkg (xem https://tdlib.github.io/td/build.html)"
    echo "Copy tdjson.dll + deps vào windows/ và khai báo trong CMakeLists để bundle cạnh exe"
    ;;
  linux)
    echo "Linux: cài qua package manager hoặc build; libtdjson.so cần nằm trong LD_LIBRARY_PATH"
    ;;
  *)
    echo "Usage: $0 <macos|android|ios|windows|linux> [--force]" >&2
    exit 1
    ;;
esac
