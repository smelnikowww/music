#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -z "${ANDROID_HOME:-}" && -z "${ANDROID_SDK_ROOT:-}" && -f "${ROOT}/android/local.properties" ]]; then
  SDK_FROM_PROPS="$(grep '^sdk.dir=' "${ROOT}/android/local.properties" | head -1 | cut -d= -f2-)"
  if [[ -n "${SDK_FROM_PROPS}" ]]; then
    ANDROID_HOME="${SDK_FROM_PROPS}"
  fi
fi
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  if [[ -n "${ANDROID_HOME:-}" && -d "${ANDROID_HOME}/ndk/28.2.13676358" ]]; then
    ANDROID_NDK_HOME="${ANDROID_HOME}/ndk/28.2.13676358"
  elif [[ -n "${ANDROID_SDK_ROOT:-}" && -d "${ANDROID_SDK_ROOT}/ndk/28.2.13676358" ]]; then
    ANDROID_NDK_HOME="${ANDROID_SDK_ROOT}/ndk/28.2.13676358"
  else
    ANDROID_NDK_HOME="${HOME}/Android/Sdk/ndk/28.2.13676358"
  fi
fi
BIN="${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/linux-x86_64/bin"
SRC="${ROOT}/android/app/src/main/cpp/7zip"
OUT_ROOT="${ROOT}/android/app/src/main/jniLibs"

build_abi() {
  local abi="$1"
  local target="$2"
  local objdir="obj-${abi}"
  mkdir -p "${SRC}/CPP/7zip/Bundles/Alone2/${objdir}"
  (
    cd "${SRC}/CPP/7zip/Bundles/Alone2"
    make -f makefile.gcc \
      CC="${BIN}/${target}24-clang" \
      CXX="${BIN}/${target}24-clang++" \
      DEF_FILE=1 \
      NO_DEFAULT_RES=1 \
      CFLAGS_WARN_WALL=-Wall \
      O="${objdir}"
  )
  mkdir -p "${OUT_ROOT}/${abi}"
  cp "${SRC}/CPP/7zip/Bundles/Alone2/${objdir}/7zz.so" "${OUT_ROOT}/${abi}/lib7zzjni.so"
  local cxx_shared
  cxx_shared="$(find "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib" -path "*${target}*/libc++_shared.so" | head -1)"
  if [[ -n "${cxx_shared}" && -f "${cxx_shared}" ]]; then
    cp "${cxx_shared}" "${OUT_ROOT}/${abi}/libc++_shared.so"
    "${BIN}/llvm-strip" --strip-unneeded "${OUT_ROOT}/${abi}/libc++_shared.so" 2>/dev/null || true
  fi
  echo "Built ${OUT_ROOT}/${abi}/lib7zzjni.so"
}

build_abi "arm64-v8a" "aarch64-linux-android"
build_abi "x86_64" "x86_64-linux-android"
if [[ "${BUILD_7Z_ALL_ABIS:-0}" == "1" ]]; then
  build_abi "armeabi-v7a" "armv7a-linux-androideabi"
fi
