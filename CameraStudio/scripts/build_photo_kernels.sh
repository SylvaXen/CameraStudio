#!/bin/sh
set -eu

package_dir=$(cd "$(dirname "$0")/../Packages/CameraStudioCore" && pwd)
source="$package_dir/Metal/PhotoKernels.ci.metal"
resources="$package_dir/Sources/RenderEngine/MetalLibraries"
work=$(mktemp -d "${TMPDIR:-/tmp}/camerastudio-kernels.XXXXXX")
trap 'rm -rf "$work"' EXIT

build_library() {
    sdk=$1
    target=$2
    # 固定语言与最低系统版本。标准输入避免把开发机的源码路径打包进库。
    xcrun --sdk "$sdk" metal -std=metal3.0 -target "$target" -fcikernel -c -x metal - -o "$work/$sdk.air" < "$source"
    xcrun --sdk "$sdk" metallib -cikernel "$work/$sdk.air" -o "$work/PhotoKernels-$sdk.metallib"
}

build_library macosx air64-apple-macos14.0
build_library iphoneos air64-apple-ios17.0
build_library iphonesimulator air64-apple-ios17.0-simulator
mkdir -p "$resources"
cp "$work"/PhotoKernels-*.metallib "$resources/"
