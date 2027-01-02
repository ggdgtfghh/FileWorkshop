#!/usr/bin/env bash
# 在 Ubuntu 24.04 上编译未签名 IPA。用法: ./build.sh [deps|app|all]
# 依赖: apt install clang lld llvm libc++-18-dev cmake make curl git zip
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"; B="$ROOT/build"; mkdir -p "$B"
SDK="${SDK:-$B/sdks/iPhoneOS14.5.sdk}"
F="-target arm64-apple-ios14.0 -isysroot $SDK"
AR="$(command -v llvm-ar-18 || command -v llvm-ar)"; RANLIB="$(command -v llvm-ranlib-18 || command -v llvm-ranlib)"
CXXH="${CXXH:-/usr/lib/llvm-18/include/c++/v1}"
J="$(nproc)"

get() { [ -d "$B/$2" ] || curl -fL "https://codeload.github.com/$1" | tar xz -C "$B"; }

deps() {
  [ -d "$SDK" ] || { git clone --depth 1 --filter=blob:none --sparse https://github.com/theos/sdks.git "$B/sdks"; git -C "$B/sdks" sparse-checkout set iPhoneOS14.5.sdk; }
  get libarchive/libarchive/tar.gz/refs/tags/v3.7.4 libarchive-3.7.4
  get tukaani-project/xz/tar.gz/refs/tags/v5.4.6 xz-5.4.6
  get libarchive/bzip2/tar.gz/refs/tags/bzip2-1.0.8 bzip2-bzip2-1.0.8
  grep -q '固定按 UTF-8' "$B/libarchive-3.7.4/libarchive/archive_string.c" || patch -d "$B/libarchive-3.7.4" -p1 < "$ROOT/patches/libarchive-utf8.patch"

  cat > "$B/ios.cmake" <<T
set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR arm64)
set(CMAKE_C_COMPILER clang)
set(CMAKE_C_COMPILER_TARGET arm64-apple-ios14.0)
set(CMAKE_OSX_SYSROOT $SDK)
set(CMAKE_C_FLAGS_INIT "-isysroot $SDK")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld")
set(CMAKE_AR $AR)
set(CMAKE_RANLIB $RANLIB)
set(CMAKE_INSTALL_NAME_TOOL $(command -v llvm-install-name-tool-18 || command -v llvm-install-name-tool))
T
  # liblzma
  cmake -S "$B/xz-5.4.6" -B "$B/xz" -DCMAKE_TOOLCHAIN_FILE="$B/ios.cmake" -DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release
  cmake --build "$B/xz" --target liblzma -j"$J"
  # bzip2
  mkdir -p "$B/bz"; for f in blocksort huffman crctable randtable compress decompress bzlib; do clang $F -O2 -c "$B/bzip2-bzip2-1.0.8/$f.c" -o "$B/bz/$f.o"; done
  "$AR" rcs "$B/bz/libbz2.a" "$B"/bz/*.o
  [ -f "$B/bzip2-bzip2-1.0.8/bz_version.h" ] || echo '#define BZ_VERSION "1.0.8"' > "$B/bzip2-bzip2-1.0.8/bz_version.h"
  # libarchive
  cmake -S "$B/libarchive-3.7.4" -B "$B/la" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_TOOLCHAIN_FILE="$B/ios.cmake" -DCMAKE_BUILD_TYPE=Release \
    -DENABLE_TEST=OFF -DENABLE_TAR=OFF -DENABLE_CPIO=OFF -DENABLE_CAT=OFF -DENABLE_ICONV=OFF -DENABLE_OPENSSL=OFF -DENABLE_LIBXML2=OFF -DENABLE_EXPAT=OFF \
    -DENABLE_LZ4=OFF -DENABLE_ZSTD=OFF -DENABLE_LIBB2=OFF -DENABLE_NETTLE=OFF -DENABLE_PCREPOSIX=OFF -DENABLE_ACL=OFF -DENABLE_XATTR=OFF \
    -DENABLE_BZip2=ON -DBZIP2_INCLUDE_DIR="$B/bzip2-bzip2-1.0.8" -DBZIP2_LIBRARIES="$B/bz/libbz2.a" -DBZIP2_LIBRARY_RELEASE="$B/bz/libbz2.a" \
    -DLIBLZMA_INCLUDE_DIR="$B/xz-5.4.6/src/liblzma/api" -DLIBLZMA_LIBRARY="$B/xz/liblzma.a" -DZLIB_INCLUDE_DIR="$SDK/usr/include" -DZLIB_LIBRARY="$SDK/usr/lib/libz.tbd"
  cmake --build "$B/la" --target archive_static -j"$J"
  # 7-Zip (7zr 核心)。最后的链接步骤预期失败，只需要目标文件
  [ -d "$B/7zip-24.09" ] || tar xzf "$ROOT/third_party/7zip-24.09.tar.gz" -C "$B"
  ( cd "$B/7zip-24.09/CPP/7zip/Bundles/Alone7z"
    make -j"$J" -k -f makefile.gcc O=o CC="clang $F -Dmain=fw_7zr_main" CXX="clang++ $F -nostdinc++ -isystem $CXXH -D_LIBCPP_DISABLE_AVAILABILITY -Dmain=fw_7zr_main" CFLAGS_WARN_WALL= CFLAGS_WARN= > 7z.log 2>&1 || true
    [ -f o/MainAr.o ] || { tail -20 7z.log; exit 1; } )
}

app() {
  local O="$B/obj" A="$B/Payload/Files.app"
  rm -rf "$O" "$B/Payload"; mkdir -p "$O" "$A"
  for f in "$ROOT"/src/*.c "$ROOT"/src/main.m; do clang $F -fobjc-arc -O2 -w -I "$B/libarchive-3.7.4/libarchive" -c "$f" -o "$O/$(basename "$f").o"; done
  clang++ $F -nostdinc++ -isystem "$CXXH" -D_LIBCPP_DISABLE_AVAILABILITY -O2 -c "$ROOT/src/fw_7zr.cpp" -o "$O/fw_7zr.o"
  local fw=""; for n in QuickLook UIKit Foundation CoreFoundation QuartzCore CoreGraphics MobileCoreServices UniformTypeIdentifiers Security AVFoundation AVFAudio CoreMedia AudioToolbox ImageIO PhotosUI Photos; do fw="$fw -framework $n"; done
  clang++ $F -fuse-ld=lld -nostdlib++ -fobjc-arc "$O"/*.o "$B"/7zip-24.09/CPP/7zip/Bundles/Alone7z/o/*.o "$B/la/libarchive/libarchive.a" "$B/xz/liblzma.a" "$B/bz/libbz2.a" -lz -lc++ $fw -o "$A/Files"
  # 自检：缺少 7z 解码/解密模块或中文名补丁时直接失败（2.0.35 就是这样坏掉的）
  local NM="$(command -v llvm-nm-18 || command -v llvm-nm)"; "$NM" "$A/Files" > "$B/symbols.txt"
  for k in __GLOBAL__sub_I_7zRegister __GLOBAL__sub_I_7zAesRegister __GLOBAL__sub_I_Lzma2Register __GLOBAL__sub_I_MyAesReg __GLOBAL__sub_I_Sha256Reg; do
    grep -q "$k" "$B/symbols.txt" || { echo "自检失败: 缺少 $k（7-Zip 目标文件要直接链接，不要打成静态库）"; exit 1; }
  done
  if grep -q ' U _nl_langinfo' "$B/symbols.txt"; then echo "自检失败: libarchive 没打 UTF-8 补丁"; exit 1; fi
  cp "$ROOT"/res/* "$A/"
  ( cd "$B" && rm -f FileWorkshop.ipa && zip -qr FileWorkshop.ipa Payload )
  echo "完成: $B/FileWorkshop.ipa （未签名）"
}

case "${1:-all}" in deps) deps;; app) app;; all) deps; app;; *) echo "用法: $0 [deps|app|all]"; exit 1;; esac
