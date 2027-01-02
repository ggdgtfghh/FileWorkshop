# 文件工坊（FileLab）

一款纯原生 Objective-C / UIKit **手搓的 iPhone / iPad 本地文件管理器**（个人自制的开源项目）：无需越狱，直接在手机上浏览和修改 APK / IPA、改 `AndroidManifest.xml` / `resources.arsc` / `classes.dex`、给 APK 重新签名、解压加密 ZIP / 7z。

无账号、无广告、无联网请求，所有文件操作都在本机完成。支持本地文件管理、压缩解压、APK / IPA 直接浏览与编辑、APK V1–V4 重签、PDF / 图片 / 音乐 / 视频预览、文本与十六进制编辑，以及默认 UI / OUI / JSON UI 三套界面风格。

> 当前版本：v2.0.51  
> 最近更新：修复 iPad 上导入文件选择器只显示右侧内容区、左侧不显示“最近项目 / iCloud 云盘”位置边栏的问题——文档选择器统一强制全屏呈现（`UIModalPresentationFullScreen`），不再以被折叠的 page sheet 卡片弹出；通用编辑：通用编辑修复与增强——保存时直接写回原 APK / IPA，不再另生成 `*_改` 新包；最低 / 目标 API 版本带安卓版本注释（如 `21（Android 5.0）`）；应用显示名称自动解析资源引用（兼容旧版 284 字节包头的 resources.arsc）得到真实名称；“保存 App 图标”显式申请相册权限并保存到系统相册；“更换图标”选图后立即写回原包生效。  
> 支持系统：iOS 14.0 及以上，arm64  
> Bundle ID：`com.example.filelab`

## 下载

前往 [Releases](https://github.com/ggdgtfghh/FileWorkshop/releases/latest) 下载最新版：

- `FileLab_*_IPA.zip`：未签名 IPA 安装包，解压后得到 `文件工坊_*.ipa`，需使用自己的 Apple ID 或其他签名工具重新签名后安装。
- `FileWorkshop_*_Source.zip`：完整源码压缩包（含源码、构建脚本、资源、界面截图与第三方依赖说明）。

## 功能特性

- **本地文件管理**：浏览 Documents 目录、搜索、导入文件、新建文件/文件夹、重命名、删除、分享、查看文件详情。
- **压缩与解压**：ZIP 压缩（可选 AES-256 加密）、解压 ZIP / 7Z / RAR / TAR / GZ / BZ2 / XZ（`jar`、`apks`、`xapk` 按压缩包处理）；支持加密 ZIP 与加密 7Z（AES-256，含加密文件名 `-mhe=on`）。
- **APK 直接浏览与修改**：无需先解压即可进入 APK 内部目录，支持：
  - `AndroidManifest.xml` 等二进制 XML 自动注释与编辑；
  - `resources.arsc` 资源值查看与编辑；
  - `classes.dex` 字符串/类/方法修改并写回；
  - 文本、十六进制编辑后自动写回原 APK；
  - 包内新建文件/文件夹、导入、文件夹压缩导出、重命名、删除；
  - 包内单个文件可直接压缩为 ZIP，包内压缩包可直接按原路径解压到当前目录并覆盖同名文件。
- **APK 签名**：支持 V1 / V2 / V3 / V4 任意组合签名，V4 会同时生成 `.idsig` 文件；签名完成后可直接分享。
- **IPA 浏览**：主界面点击 IPA 可直接进入内部目录查看和修改，支持显示应用图标。
- **图标识别**：APK 解析 Manifest 图标资源，IPA 解析 `Payload/*.app/Info.plist` 图标；没有图标的 APK 显示默认安卓机器人图标。
- **预览与编辑**：图片、PDF、音频、视频预览，文本编辑器（带搜索），十六进制编辑器，二进制 XML 编辑器。
- **按后缀判定文件类型**：优先按文件后缀决定操作菜单，后缀被去掉时读取重命名时记录在扩展属性里的原后缀，两者都没有才按文件头特征判断。
- **本机签名密钥**：APK 签名密钥在每台设备首次签名时本机随机生成（RSA 2048），不再内置任何固定私钥；可在签名页查看证书 SHA-256 指纹/重置密钥。
- **三套界面风格**：默认 UI（蓝色渐变顶栏）、OUI（浅色简约卡片）、JSON UI（深色代码终端风）。
- **完全离线**：不申请网络权限，不包含统计、广告、账号或云端上传逻辑。

## 界面截图

<table>
<tr>
<td align="center"><img src="docs/screenshots/default-ui.jpg" width="250" alt="默认 UI"><br><b>默认 UI</b> · 蓝色渐变顶栏</td>
<td align="center"><img src="docs/screenshots/oui-ui.jpg" width="250" alt="OUI"><br><b>OUI</b> · 浅色简约卡片</td>
<td align="center"><img src="docs/screenshots/json-ui.jpg" width="250" alt="JSON UI"><br><b>JSON UI</b> · 深色代码终端风</td>
</tr>
</table>

<p align="center"><img src="docs/screenshots/settings.jpg" width="250" alt="设置页"><br><sub>设置页：三套界面风格随时切换</sub></p>

## 功能截图

<table>
<tr>
<td align="center"><img src="docs/screenshots/apk-browser.jpg" width="230" alt="APK 未解压直接浏览"><br><b>APK 未解压直接浏览</b><br><sub>点开安装包直接看内部目录</sub></td>
<td align="center"><img src="docs/screenshots/apk-file-actions.jpg" width="230" alt="APK 内文件操作菜单"><br><b>APK 内文件操作</b><br><sub>二进制 XML 编辑、压缩为 ZIP、文本 / 十六进制编辑、重命名、删除、导出、分享</sub></td>
<td align="center"><img src="docs/screenshots/apk-lib-dir.jpg" width="230" alt="APK 内 lib 目录"><br><b>APK 内目录浏览</b><br><sub>arm64-v8a / armeabi-v7a</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/apk-so-actions.jpg" width="230" alt=".so 文件操作菜单"><br><b>包内 .so 文件操作</b><br><sub>十六进制修改后直接写回原 APK，改完可重新签名</sub></td>
<td align="center"><img src="docs/screenshots/hex-editor.jpg" width="230" alt="十六进制编辑器"><br><b>十六进制编辑器</b><br><sub>文本 / 十六进制搜索、回车跳转下一处、点行修改</sub></td>
</tr>
</table>

## 已知问题

- **“导入文件夹”功能自 v2.0.43 起暂时移除**：该入口在部分系统上点按后会直接闪退，原因尚未完全定位，为避免影响其他功能先将其下线；预计在后续版本修复后恢复回归，届时会重新提供文件夹导入能力。

## 安装说明

本项目不通过 App Store 分发，Releases 中提供的 IPA 为本地构建版本，**未使用 Apple 开发者证书签名**。

- 普通 iPhone 需要使用 AltStore、Sideloadly、爱思助手、全能签等侧载/签名工具，登录自己的 Apple ID 重新签名后安装。
- 免费 Apple ID 签名有效期通常为 7 天，到期需要重新签名；最多同时安装 3 个自签应用。
- 部分 iOS 版本需要开启“开发者模式”。
- 当前 IPA 为未签名/ad-hoc 包，直接双击或用普通安装器安装可能失败，这是正常现象。
- 修改 APK/IPA 内容后原有签名会失效，需要重新签名；请先备份原文件。

## 构建说明

源码位于 `src/`，为纯 Objective-C + C，无 Storyboard、无第三方 UI 框架。

主要文件：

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
```

依赖：

- iOS 14.0+ SDK，arm64
- 系统框架：UIKit、Foundation、QuartzCore、CoreGraphics、MobileCoreServices、UniformTypeIdentifiers、Security、QuickLook、AVFoundation、CoreMedia、AudioToolbox、ImageIO
- 静态库：libarchive 3.7.4（BSD-2-Clause）、liblzma / XZ Utils 5.4.6（public domain）、bzip2 1.0.8（BSD-like）、7-Zip 24.09 提取核心（LGPL-2.1+，含 unRAR 限制，用于加密 7z）、zlib、libc++

也可以将 `src/` 下的文件加入 Xcode 工程，链接上述静态库和系统框架后编译；或按文末步骤在 Ubuntu 24.04 上运行 `./build.sh` 一键构建。Release 包需要按自己的签名方式重新签名。

## 已知限制

- 单独的 `.gz` 文件暂时无法直接打开。
- 压缩包中的软链接在解压再重打包后可能丢失或变成普通文件，少数包含软链接的 IPA 会受影响。
- APK / IPA 修改并重新打包后原签名失效，需要重新签名。
- APK 签名密钥按设备独立生成；重置密钥或更换设备后签名身份会变化，用旧密钥签过的 APK 无法直接用新密钥覆盖安装。
- APK 签名功能只负责生成签名，不保证修改后的 APK 一定能在所有 Android 版本/机型上运行。
- 本项目仅处理本地文件，升级或重装前建议自行备份重要数据。

## 适合谁 / 搜索关键词

- 想在 **不越狱的 iPhone / iPad** 上直接改 APK、改签名、拆包 / 回编译 APK 的人；
- 需要处理 APK 二进制 XML、`resources.arsc`、DEX 字符串，或修改 IPA 内文件（plist、资源、可执行文件）的人；
- 需要解压带密码的 ZIP / 7z（含加密文件名 `-mhe=on`）的人；
- 想找一个离线、无广告、纯原生 UIKit 的 iOS 文件管理器 / 解压工具 / 十六进制编辑器的人。

关键词：iOS 文件管理器、iPhone 解压软件、APK 编辑器、APK 签名工具、IPA 编辑器、IPA 修改、自制裁剪 / 手搓文件管理器、开源 iOS 应用、免越狱、侧载 / 自签、ZIP / 7z / RAR 解压、二进制 XML / ARSC / DEX 编辑、Objective-C UIKit。

## 开源许可证

本项目源码基于 MIT License 开源，详见 [LICENSE](LICENSE)。

第三方组件：

- libarchive 3.7.4 — BSD-2-Clause
- liblzma / XZ Utils — public domain
- 7-Zip 24.09 — LGPL-2.1+（部分文件带 unRAR 限制），用于加密 7z 解压

完整声明见 [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt)。

## 反馈与联系

开发者邮箱：`2388890868@qq.com`（设置页可点击复制）

欢迎通过 Issues 反馈 bug、提出建议或提交 Pull Request。

## 免责声明

- 本软件按“现状”提供，作者不对数据丢失、文件损坏、设备异常或签名失败承担责任，请自行备份重要文件。
- 请仅对自己拥有版权或已获得授权的 APK 进行签名、修改和分发；不要使用本工具制作、传播侵权、破解或恶意软件。
- “Android”“Apple”“iPhone”“App Store”等商标归各自权利人所有，本项目与 Apple、Google 无关联。

## 从源码编译（Ubuntu 24.04）

```bash
sudo apt install clang lld llvm libc++-18-dev cmake make curl git zip patch
./build.sh
```

首次运行会联网下载 iOS SDK 和依赖源码。产物是 `build/FileWorkshop.ipa`，未签名，安装前需自行签名。
