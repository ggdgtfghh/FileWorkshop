# 文件工坊（FileLab）

一款纯原生 Objective-C / UIKit 编写的 iOS 本地文件管理器。无账号、无广告、无联网请求，所有文件操作都在本机完成。

支持本地文件管理、压缩解压、APK / IPA 直接浏览与编辑、APK 重新签名、图片/音乐/视频预览、文本与十六进制编辑，以及默认 UI / OUI / JSON UI 三套界面风格。

> 当前版本：v2.0.36  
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

## 界面截图

<table>
<tr>
<td align="center"><img src="docs/screenshots/default-ui.jpg" width="250" alt="默认 UI"><br><b>默认 UI</b> · 蓝色渐变顶栏</td>
<td align="center"><img src="docs/screenshots/oui-ui.jpg" width="250" alt="OUI"><br><b>OUI</b> · 浅色简约卡片</td>
<td align="center"><img src="docs/screenshots/json-ui.jpg" width="250" alt="JSON UI"><br><b>JSON UI</b> · 深色代码终端风</td>
</tr>
</table>

<p align="center"><img src="docs/screenshots/settings.jpg" width="250" alt="设置页"><br><sub>设置页：三套界面风格随时切换</sub></p>

## 安装说明

本项目不通过 App Store 分发，Releases 中提供的 IPA 为本地构建版本，**未使用 Apple 开发者证书签名**。

- 普通 iPhone 需要使用 AltStore、Sideloadly、爱思助手、全能签等侧载/签名工具，登录自己的 Apple ID 重新签名后安装。
- 免费 Apple ID 签名有效期通常为 7 天，到期需要重新签名；最多同时安装 3 个自签应用。
- 部分 iOS 版本需要开启“开发者模式”。
- 当前 IPA 为未签名/ad-hoc 包，直接双击或用普通安装器安装可能失败，这是正常现象。
- 修改 APK/IPA 内容后原有签名会失效，需要重新签名；请先备份原文件。

## 构建说明

源码位于 `src/`，为纯 Objective-C + C，无 Storyboard、无第三方 UI 框架；[Releases](https://github.com/ggdgtfghh/FileWorkshop/releases) 中也提供源码压缩包。

主要文件：

```text
src/FWCommon.h                   共享声明：主题、文件类型、辅助函数与各界面类接口
src/FWSupport.m                  主题、文件类型识别、图标提取、ZIP/签名辅助函数
src/FWUIComponents.m             HUD、操作面板、图片预览、音视频播放器、文件单元格
src/FWRootViewController.m       主文件浏览器
src/FWARSCViewController.m       resources.arsc 资源编辑器
src/FWDexViewController.m        classes.dex 编辑器
src/FWAxmlViewController.m       二进制 AndroidManifest.xml 编辑器
src/FWHexViewController.m        十六进制编辑器
src/FWTextViewController.m       文本编辑器
src/FWSearchSupport.m            搜索高亮与搜索结果条
src/FWSignViewController.m       APK V1–V4 签名界面与本机签名密钥
src/FWAPKBrowserViewController.m  APK 内部目录浏览与包内编辑
src/FWToolsViewController.m      工具页
src/FWSettingsViewController.m   设置页
src/AppDelegate.m                应用入口与主题切换
src/main.m                       main() 入口
src/fw_apksign.*                 APK V1/V2/V3/V4 签名、本机自签 X.509 证书生成
src/fw_crypto.*                  SHA1/SHA256/HMAC/PBKDF2/AES/ZIP 加密
src/fw_zip.*                     ZIP 读写、重建、按名替换条目
src/fw_archive.*                 libarchive 封装（7z/rar/tar/gz/bz2/xz），加密 7z 转交 fw_7zr
src/fw_7zr.cpp                   7-Zip 24.09 提取核心桥接（带密码的 .7z）
src/fw_arsc.*                    resources.arsc 解析与重写
src/fw_dex.*                     classes.dex 解析与编辑
src/fw_axml.*                    二进制 XML 解析、注释化与重建
scripts/build_thirdparty.sh      一键交叉编译第三方静态库（libarchive / XZ / 7-Zip）
```

依赖：

- iOS 14.0+ SDK，arm64
- 系统框架：UIKit、Foundation、QuartzCore、CoreGraphics、MobileCoreServices、UniformTypeIdentifiers、Security、AVFoundation、CoreMedia、AudioToolbox、ImageIO
- 静态库：libarchive 3.7.4（BSD-2-Clause）、liblzma / XZ Utils 5.4.6（public domain）、7-Zip 24.09 提取核心（LGPL-2.1+，含 unRAR 限制，用于加密 7z）、zlib、bzip2、libc++
- 工程配置：[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`project.yml`）

在 macOS 上构建：

1. 在 macOS 仓库根目录执行 `./scripts/build_thirdparty.sh`，脚本会自动下载并编译 `libarchive.a`、`liblzma.a`、`lib7zr.a` 及对应头文件到 `ThirdParty/lib`、`ThirdParty/include`。
2. 安装 XcodeGen：`brew install xcodegen`。
3. 在仓库根目录执行 `xcodegen generate`，打开生成的 `FileWorkshop.xcodeproj`，选择 arm64 真机编译。
4. Release 包需要按自己的签名方式重新签名。

## 已知限制

- 压缩包中的软链接在解压再重打包后可能丢失或变成普通文件，少数包含软链接的 IPA 会受影响。
- APK / IPA 修改并重新打包后原签名失效，需要重新签名。
- APK 签名密钥按设备独立生成；重置密钥或更换设备后签名身份会变化，用旧密钥签过的 APK 无法直接用新密钥覆盖安装。
- APK 签名功能只负责生成签名，不保证修改后的 APK 一定能在所有 Android 版本/机型上运行。
- 本项目仅处理本地文件，升级或重装前建议自行备份重要数据。

## 开源许可证

本项目源码基于 MIT License 开源，详见 [LICENSE.txt](LICENSE.txt)。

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
