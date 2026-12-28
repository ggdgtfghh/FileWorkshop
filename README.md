# 文件工坊（FileLab）

一款纯原生 Objective-C / UIKit 编写的 iOS 本地文件管理器。无账号、无广告、无联网请求，所有文件操作都在本机完成。

支持本地文件管理、压缩解压、APK / IPA 直接浏览与编辑、APK 重新签名、图片/音乐/视频预览、文本与十六进制编辑，以及默认 UI / OUI / JSON UI 三套界面风格。

> 当前版本：v2.0.34  
> 支持系统：iOS 14.0 及以上，arm64  
> Bundle ID：`com.example.filelab`

## 功能特性

- **本地文件管理**：浏览 Documents 目录、搜索、导入文件/文件夹、新建文件/文件夹、重命名、删除、分享、查看文件详情。
- **压缩与解压**：ZIP 压缩（可选 AES-256 加密）、解压 ZIP / 7Z / RAR / TAR / GZ / BZ2 / XZ；支持加密 ZIP 与加密 7Z（AES-256，含加密文件名 `-mhe=on`）。
- **APK 直接浏览与修改**：无需先解压即可进入 APK 内部目录，支持：
  - `AndroidManifest.xml` 等二进制 XML 自动注释与编辑；
  - `resources.arsc` 资源值查看与编辑；
  - `classes.dex` 字符串/类/方法修改并写回；
  - 文本、十六进制编辑后自动写回原 APK；
  - 包内新建文件/文件夹、导入、文件夹压缩导出、重命名、删除。
- **APK 签名**：支持 V1 / V2 / V3 / V4 任意组合签名，V4 会同时生成 `.idsig` 文件；签名完成后可直接分享。
- **IPA 浏览**：主界面点击 IPA 可直接进入内部目录查看和修改，支持显示应用图标。
- **图标识别**：APK 解析 Manifest 图标资源，IPA 解析 `Payload/*.app/Info.plist` 图标；没有图标的 APK 显示默认安卓机器人图标。
- **预览与编辑**：图片、音频、视频预览，文本编辑器（带搜索），十六进制编辑器，二进制 XML 编辑器。
- **本机签名密钥**：APK 签名密钥在每台设备首次签名时本机随机生成（RSA 2048），不再内置任何固定私钥；可在签名页查看证书 SHA-256 指纹/重置密钥。
- **三套界面风格**：默认 UI（蓝色渐变顶栏）、OUI（浅色简约卡片）、JSON UI（深色代码终端风）。
- **完全离线**：不申请网络权限，不包含统计、广告、账号或云端上传逻辑。

## 安装说明

本项目不通过 App Store 分发，Releases 中提供的 IPA 为本地构建版本，**未使用 Apple 开发者证书签名**。

- 普通 iPhone 需要使用 AltStore、Sideloadly、爱思助手、全能签等侧载/签名工具，登录自己的 Apple ID 重新签名后安装。
- 免费 Apple ID 签名有效期通常为 7 天，到期需要重新签名；最多同时安装 3 个自签应用。
- 部分 iOS 版本需要开启“开发者模式”。
- 当前 IPA 为未签名/ad-hoc 包，直接双击或用普通安装器安装可能失败，这是正常现象。
- 修改 APK/IPA 内容后原有签名会失效，需要重新签名；请先备份原文件。

## 构建说明

完整源码见 [Releases](https://github.com/ggdgtfghh/FileWorkshop/releases) 中的源码压缩包，解压后为 `src/` 目录，纯 Objective-C + C，无 Storyboard、无第三方 UI 框架。

源码包内 `src/` 主要文件：

```text
src/main.m          UIKit 界面与全部功能逻辑
src/fw_apksign.*    APK V1/V2/V3/V4 签名、本机自签 X.509 证书生成
src/fw_crypto.*     SHA1/SHA256/HMAC/PBKDF2/AES/ZIP 加密
src/fw_zip.*        ZIP 读写、重建、按名替换条目
src/fw_archive.*    libarchive 封装（7z/rar/tar/gz/bz2/xz），加密 7z 转交 fw_7zr
src/fw_7zr.cpp      7-Zip 24.09 提取核心桥接（带密码的 .7z）
src/fw_arsc.*       resources.arsc 解析与重写
src/fw_dex.*        classes.dex 解析与编辑
src/fw_axml.*       二进制 XML 解析、注释化与重建
