# 第三方静态库

编译 FileWorkshop 前，将 iOS arm64 静态库放到 `ThirdParty/lib/`，头文件放到 `ThirdParty/include/`：

- `libarchive.a` — libarchive 3.7.4（BSD-2-Clause），头文件 `archive.h` 及 `archive_entry.h`
- `liblzma.a` — XZ Utils 5.4.6（public domain），头文件 `lzma.h`
- `lib7zr.a` — 7-Zip 24.09 提取核心（LGPL-2.1+），其中 `MainAr.cpp` 需以 `-Dmain=fw_7zr_main` 编译，保留 `fw_7zr_main` 符号

签名所需的系统库（zlib、bzip2、libc++）由工程直接链接，不需要另行提供。
