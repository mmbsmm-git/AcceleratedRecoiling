#!/usr/bin/env bash
# Build the ARM64 JNI libraries that the Windows/CMake toolchain cannot target.
# Requires zig (c++ driver) and a JDK include directory (jni.h + linux/jni_md.h).
set -euo pipefail

ZIG="${ZIG:-zig}"
JNI_HEADERS="${JNI_HEADERS:-${JAVA_HOME:-}/include}"
OUT="${OUT:-build/arm64-natives/natives}"
SRC="native/realtime"
LIB="libAcceleratedRecoilingRealtime.so"

if [[ ! -f "$JNI_HEADERS/jni.h" || ! -f "$JNI_HEADERS/linux/jni_md.h" ]]; then
    echo "JNI headers not found at $JNI_HEADERS (need jni.h and linux/jni_md.h)" >&2
    exit 1
fi

build() {
    local triple="$1" platform="$2"
    mkdir -p "$OUT/$platform"
    echo "Building $platform ($triple)"
    "$ZIG" c++ -target "$triple" -std=c++20 -O3 -fPIC -shared -fno-fast-math \
        -I"$JNI_HEADERS" -I"$JNI_HEADERS/linux" \
        "$SRC/query.cpp" "$SRC/batch_kernel.cpp" \
        -o "$OUT/$platform/$LIB"
}

build aarch64-linux-gnu linux-arm64
# Android uses bionic, not glibc. A statically linked musl build has no dynamic
# dependencies at all, so bionic's linker can dlopen it safely (the JNI calls go
# through JNIEnv* and never touch libc symbols from the host).
build aarch64-linux-musl android-arm64

prefix="Java_com_wiyuka_acceleratedrecoiling_natives_realtime_RealtimeNative_"
for platform in linux-arm64 android-arm64; do
    so="$OUT/$platform/$LIB"
    # Capture first: "grep -q" on a live pipe can SIGPIPE readelf under pipefail.
    header="$(readelf -h "$so")"
    symbols="$(readelf -WsW "$so")"
    dynamic="$(readelf -d "$so")"

    grep -q 'AArch64' <<< "$header" || { echo "not AArch64: $so" >&2; exit 1; }
    for sym in version selectKernel quantizationMinEntities address queryBatch queryCandidates; do
        grep -q "${prefix}${sym}" <<< "$symbols" || { echo "missing ${sym} in $so" >&2; exit 1; }
    done
    if grep -q NEEDED <<< "$dynamic"; then
        echo "unexpected dynamic dependency in $so (glibc would break Android)" >&2
        exit 1
    fi
    echo "OK: $so ($(stat -c%s "$so") bytes, 6 JNI exports, no NEEDED)"
done
