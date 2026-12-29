#!/usr/bin/env bash
# 编译 iOS arm64 第三方静态库：libarchive 3.7.4、XZ 5.4.6、7-Zip 24.09 提取核心。
# 用法：在仓库根目录执行 ./scripts/build_thirdparty.sh
# 默认在 macOS + Xcode 下运行；Linux 交叉编译环境可通过 IOS_SDK / IOS_CLANG 等变量指定工具链。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_LIB="$ROOT/ThirdParty/lib"
OUT_INC="$ROOT/ThirdParty/include"
WORK="${FW_BUILD_DIR:-$ROOT/ThirdParty/.build}"

if [[ "$(uname -s)" == "Darwin" ]]; then
  SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
  CLANG="$(xcrun --find clang)"
  CLANGXX="$(xcrun --find clang++)"
  AR="$(xcrun --find ar)"
  RANLIB="$(xcrun --find ranlib)"
else
  : "${IOS_SDK:?Linux 下请设置 IOS_SDK 为 iPhoneOS SDK 路径}"
  : "${IOS_CLANG:?Linux 下请设置 IOS_CLANG 为 clang 路径}"
  SDKROOT="$IOS_SDK"
  CLANG="$IOS_CLANG"
  CLANGXX="${IOS_CLANGXX:-$CLANG}"
  AR="${IOS_AR:-llvm-ar}"
  RANLIB="${IOS_RANLIB:-llvm-ranlib}"
fi

if [[ ! -d "$SDKROOT" ]]; then
  echo "找不到 iOS SDK：$SDKROOT" >&2
  exit 1
fi

JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
ARCH_FLAGS="-target arm64-apple-ios14.0 -isysroot $SDKROOT -fPIC"
mkdir -p "$WORK" "$OUT_LIB" "$OUT_INC"

fetch() {
  local url="$1" out="$2"
  if [[ ! -f "$WORK/$out" ]]; then
    echo "下载 $out"
    curl -fL --retry 3 -o "$WORK/$out" "$url"
  fi
}

mkdir -p "$WORK"
fetch "https://github.com/tukaani-project/xz/releases/download/v5.4.6/xz-5.4.6.tar.gz" "xz-5.4.6.tar.gz"
fetch "https://github.com/libarchive/libarchive/releases/download/v3.7.4/libarchive-3.7.4.tar.xz" "libarchive-3.7.4.tar.xz"
fetch "https://github.com/ip7z/7zip/archive/refs/tags/24.09.tar.gz" "7zip-24.09.tar.gz"

cd "$WORK"
[[ -d xz-5.4.6 ]] || tar xzf xz-5.4.6.tar.gz
[[ -d libarchive-3.7.4 ]] || tar xJf libarchive-3.7.4.tar.xz
[[ -d 7zip-24.09 ]] || tar xzf 7zip-24.09.tar.gz

# 1. liblzma / XZ Utils 5.4.6
echo "编译 liblzma 5.4.6 ..."
cd "$WORK/xz-5.4.6"
if [[ ! -f src/liblzma/.libs/liblzma.a ]]; then
  CC="$CLANG $ARCH_FLAGS" \
  AR="$AR" RANLIB="$RANLIB" \
  ./configure --host=aarch64-apple-darwin \
    --disable-shared --enable-static \
    --disable-xz --disable-xzdec --disable-lzmadec --disable-lzmainfo \
    --disable-scripts --disable-doc --disable-nls >/dev/null
  make -j"$JOBS"
fi
cp src/liblzma/.libs/liblzma.a "$OUT_LIB/liblzma.a"
cp src/liblzma/api/lzma.h "$OUT_INC/lzma.h"
rm -rf "$OUT_INC/lzma"
cp -R src/liblzma/api/lzma "$OUT_INC/lzma"

# 2. libarchive 3.7.4
echo "编译 libarchive 3.7.4 ..."
cd "$WORK/libarchive-3.7.4"
if [[ ! -f .libs/libarchive.a ]]; then
  CC="$CLANG $ARCH_FLAGS" \
  AR="$AR" RANLIB="$RANLIB" \
  CPPFLAGS="-I$WORK/xz-5.4.6/src/liblzma/api" \
  LDFLAGS="-L$WORK/xz-5.4.6/src/liblzma/.libs" \
  ./configure --host=aarch64-apple-darwin \
    --disable-shared --enable-static \
    --disable-bsdtar --disable-bsdcpio --disable-bsdcat --disable-bsdunzip \
    --without-xml2 --without-expat --without-openssl --without-nettle \
    --with-zlib --with-lzma --with-bz2lib \
    --without-lz4 --without-zstd --without-iconv >/dev/null
  make -j"$JOBS"
fi
cp .libs/libarchive.a "$OUT_LIB/libarchive.a"
cp libarchive/archive.h libarchive/archive_entry.h "$OUT_INC/"

# 3. 7-Zip 24.09 Alone7z 提取核心（MainAr.cpp 的 main 重命名为 fw_7zr_main）
echo "编译 7-Zip 24.09（7zr 核心）..."
cd "$WORK/7zip-24.09/CPP/7zip/Bundles/Alone7z"
rm -rf "$WORK/7zobj"
if ! make -f makefile.gcc -j"$JOBS" \
    O="$WORK/7zobj" \
    CFLAGS_WARN_WALL= CFLAGS_WARN= CXX_STD_FLAGS= \
    CC="$CLANG $ARCH_FLAGS" CXX="$CLANGXX $ARCH_FLAGS" \
    CFLAGS_BASE2="-Dmain=fw_7zr_main -I../../../../CPP -I../../../../C" \
    CXXFLAGS_EXTRA="-Dmain=fw_7zr_main -std=c++17 -I../../../../CPP -I../../../../C" \
    >"$WORK/7z-build.log" 2>&1; then
  # 预期：链接阶段因 main 被重命名而失败，只要目标文件齐全即可
  if [[ ! -f "$WORK/7zobj/MainAr.o" ]]; then
    echo "7-Zip 编译失败，日志末尾：" >&2
    tail -30 "$WORK/7z-build.log" >&2
    exit 1
  fi
fi
if [[ ! -f "$WORK/7zobj/MainAr.o" ]]; then
  echo "7-Zip 目标文件缺失，日志末尾：" >&2
  tail -30 "$WORK/7z-build.log" >&2
  exit 1
fi
rm -f "$OUT_LIB/lib7zr.a"
"$AR" rcs "$OUT_LIB/lib7zr.a" "$WORK"/7zobj/*.o

echo
echo "完成，已生成："
ls -lh "$OUT_LIB/libarchive.a" "$OUT_LIB/liblzma.a" "$OUT_LIB/lib7zr.a"
echo "头文件位于：$OUT_INC"
