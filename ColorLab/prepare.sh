#!/bin/bash
# Build the iccDEV and libtiff components used by ColorLab. No signing here.
set -euo pipefail

cd "$(dirname "$0")"
icc=$(cd "${ICCDEV_ROOT:-../../iccDEV}" && pwd)
out=${COLORLAB_BUILD_DIR:-"$PWD/build"}
jobs=${JOBS:-$(sysctl -n hw.ncpu)}
case "${1:-both}" in
    simulator|device) targets=("$1") ;;
    both) targets=(simulator device) ;;
    *) echo "Usage: $0 [simulator|device|both]" >&2; exit 2 ;;
esac
if [[ ! -f "$icc/Tools/CmdLine/IccApplyProfiles/PackedGpuProfile.cpp" ]]; then
    echo "Set ICCDEV_ROOT to an iccDEV checkout with ci-cpu-gpu-support." >&2
    exit 1
fi

# Build the native XML converter separately from the iOS static library.
cmake -S "$icc/Build/Cmake" -B "$out/host" -G "Unix Makefiles" \
    -DCMAKE_COMPILE_WARNING_AS_ERROR=ON -DCMAKE_EXE_LINKER_FLAGS=-Wl,-fatal_warnings \
    -DCMAKE_BUILD_TYPE=Release -DENABLE_SHARED_LIBS=OFF -DENABLE_ICCJSON=OFF \
    -DENABLE_IMAGE_TOOLS=OFF -DENABLE_WXWIDGETS=OFF -DENABLE_TESTS=OFF
cmake --build "$out/host" --target iccFromXml --parallel "$jobs"
mkdir -p Dependencies/Resources
"$out/host/Tools/IccFromXml/iccFromXml" "$icc/Testing/CLUT/avx2-3d-8-output.xml" \
    Dependencies/Resources/RGB8.icc
cp "$icc/Testing/sRGB_v4_ICC_preference.icc" \
    "$icc/Testing/ApplyDataFiles/test-profiles/sRGB_D65_MAT.icc" Dependencies/Resources/
cp "$icc/LICENSE.md" Dependencies/Resources/ICC-License.txt
cp "$icc/Tools/CmdLine/IccApplyProfiles/PackedGpuProfile.cpp" Dependencies/

# Verify the release archive on every build, including restored CI caches.
tiff="tiff-4.7.2"
sha=672bd7d10aee4606171afb864f3570b83340f6a33e2c186dc0512f7145ffdf6a
archive="$out/$tiff.tar.gz"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --proto '=https' --retry 3 --silent --show-error \
        "https://download.osgeo.org/libtiff/$tiff.tar.gz" --output "$archive.part"
    mv "$archive.part" "$archive"
fi
printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 --check
tar -xzf "$archive" -C "$out"
# Include both the libtiff and LZW notices, with ASCII copyright marks.
LC_ALL=C sed $'s/\302\251/(c)/g' "$out/$tiff/LICENSE.md" > Dependencies/Resources/TIFF-License.txt

for target in "${targets[@]}"; do
    sdk=iphoneos
    if [[ "$target" == simulator ]]; then sdk=iphonesimulator; fi
    core="$out/$target/core"
    cmake --preset "apple-ios-$target-core" -S "$icc/Build/Cmake" -B "$core" \
        -DCMAKE_COMPILE_WARNING_AS_ERROR=ON \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DICCDEV_ENABLE_APPLE_NEON=ON
    cmake --build "$core" --target IccProfLib2-static --config Release --parallel "$jobs"
    dest="Dependencies/$sdk"
    mkdir -p "$dest/include" "$dest/lib"
    cp "$icc"/IccProfLib/*.h "$icc/Tools/CmdLine/IccBenchApply/BenchTimer.h" \
        "$icc/Tools/CmdLine/IccApplyProfiles/PackedGpuProfile.h" "$dest/include/"
    cp "$core/IccProfLib/IccProfLibVer.h" "$dest/include/"
    cp "$core/IccProfLib/libIccProfLib2-static.a" "$dest/lib/"

    # Use the matching iOS SDK's zlib. No host codec libraries or TIFF tools.
    sdkroot=$(xcrun --sdk "$sdk" --show-sdk-path)
    lib="$out/$target/$tiff"
    cmake -S "$out/$tiff" -B "$lib" -G Ninja \
        -DCMAKE_COMPILE_WARNING_AS_ERROR=ON \
        -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdkroot" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
        -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -Dtiff-framework=OFF \
        -Dtiff-tools=OFF -Dtiff-tests=OFF -Dtiff-contrib=OFF -Dtiff-docs=OFF \
        -Dtiff-install=OFF -Dtiff-cxx=OFF -Dtiff-opengl=OFF \
        -DZLIB_INCLUDE_DIR="$sdkroot/usr/include" -DZLIB_LIBRARY="$sdkroot/usr/lib/libz.tbd" \
        -DCMAKE_REQUIRE_FIND_PACKAGE_ZLIB=ON -Dzlib=ON -Dlzw=ON -Dlibdeflate=OFF \
        -Djpeg=OFF -Dold-jpeg=OFF -Djbig=OFF -Dlerc=OFF -Dlzma=OFF -Dzstd=OFF -Dwebp=OFF \
        -Dthunder=OFF -Dnext=OFF -Dlogluv=OFF -Dmdi=OFF -Dpixarlog=OFF
    cmake --build "$lib" --target tiff --parallel "$jobs"
    cp "$out/$tiff/libtiff/"{tiff,tiffio}.h "$lib/libtiff/"{tiffconf,tiffvers}.h "$dest/include/"
    cp "$lib/libtiff/libtiff.a" "$dest/lib/"
done
