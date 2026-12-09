# CameraStudio / ImageLab

CameraStudio 提供 Mac、iPad 和 iPhone 的照片浏览与非破坏性编辑工作区。宽屏右侧是固定宽度的调整面板，窄屏可从底部工具栏展开面板，同时查看和操作画布。

## 使用方式

在 Mac 的「帮助 → 使用指南」或 iPhone、iPad 的「… → 使用指南」中，可按章节查阅从照片导入到导出的操作说明，无需联网。

- 通过 Mac 的「文件 → 打开本地图片…」（⌘O）、Finder「打开方式」或左侧文件夹打开一张或多张照片。iPhone 和 iPad 可通过文件夹图标从「照片」或「文件」多选打开。
- 使用标签右侧的「关闭所有照片」图标，或通过 Mac 的「文件 → 关闭所有照片」（⇧⌘W）清空画布。照片和调整可从图库重新打开。
- **画布**。照片上方的减号和加号逐级缩放，中间显示当前比例，适合窗口图标恢复整图显示。同一栏也可裁剪或对比原图。按 R 或通过「视图 → 画布裁剪」也可进入裁剪。裁剪工具提供比例、90° 旋转、水平翻转和 ±20° 拉直。
- **编辑**。影调、颜色、人像、细节和光学按顺序在同一面板向下滚动。「影调」提供曝光、对比、阴影、高光和点曲线。「颜色」提供白平衡、混色器、点颜色取样和色轮。「细节」提供降噪、锐化、清晰度、去雾和晕影。「光学」提供色差校正和镜头校正。
- **人像**。「自然美颜」应用一组可继续调整的参数。可单独使用磨皮、肤色提亮与冷暖、减淡泛红、减弱油光、淡化黑眼圈、眼部提亮与清晰度、牙齿去黄和唇色增强。面部定位只在设备上运行，调整可撤销并随照片导出。
- **HDR 上限与 SDR 设置**。「影调 → HDR 与 SDR」可选择完整范围或参考白以上 +1 至 +4 EV。点曲线的第五项用一条曲线调整参考白点两侧的色调。打开「预览 SDR 显示效果」可调整 SDR 映射，JPEG 导出使用相同的 SDR 参数。
- **预设**。「内置」可预览风格并调整强度。「自定义」可调整影调、颜色与细节，命名后保存成跨照片可用的预设，支持导入和导出 CameraStudio JSON。
- **修复与蒙版**。支持以邻近纹理移除、修复和仿制，也可手选来源。常用蒙版包括主体、天空、背景、画笔和渐变，其他类型可从「更多蒙版」打开。天空按颜色与位置估算。局部工具使用全画幅坐标。
- **照片信息与导出**。右侧可搜索 EXIF、TIFF、GPS、IPTC 等标签。使用底部「导出照片」选择 JPEG、PNG、TIFF 或设备支持的 HEIC。可选择元数据保留方式，也可预览和添加带相机、镜头、曝光参数或日期的横幅。横幅位于照片上方或下方。
- **Nikon 联机**。用支持数据传输的 USB-C 线连接并打开相机，有 USB 模式设置时选择 MTP/PTP。从「图库 → 相机照片」打开存储卡，未连接时会打开设备管理。连接后可查看卡内缩略图，按文件名或 RAW／JPEG 筛选并批量导入。导入保留卡上原片。机身支持单文件删除时，可以确认后永久删除选中的未锁定照片。

在「视图」或左侧「…」中可切换语言和外观。界面提供浅色、深色与跟随系统。像素标尺、胶片条和工具面板也可单独开关。

## 项目数据

原图复制至项目的 `Originals/`，图库索引位于 `Database/project.json`。Mac 默认项目目录为 `~/Library/Application Support/CameraStudio/`，iPad 使用应用容器中的 Application Support。

新版编辑保存在独立的 `Adjustments/` 目录，可重新打开继续编辑；旧项目的 `Recipes/` 文件保持原样。每张照片的撤销/重做栈只保留在当前会话中。

JPEG 导出按 EXIF 方向显示像素并更新输出尺寸和方向标签。厂商私有 MakerNote、原文件缩略图等结构相关标签保留在源文件中。RAW 支持取决于系统解码能力。

## 编译环境

- 安装完整的 Xcode 及所需的 macOS、iOS SDK。Swift Package 的工具版本为 6.0，依赖均来自仓库内的 Swift Package 和 Apple 系统框架。
- 已验证环境为 Apple Silicon Mac、macOS 27.2.1、Xcode 27.2 和 Apple Swift 6.4.2。构建使用 macOS 27.2 与 iOS 27.2 Simulator SDK。
- Mac 使用 `CameraStudioMac` 方案，最低运行版本为 macOS 14。iPhone 和 iPad 共用 `CameraStudioiPad` 方案，最低运行版本为 iOS／iPadOS 17。
- 运行移动端应用时，在 Xcode 中安装所选设备的 Simulator Runtime，或为真机配置签名。发布归档的签名配置见 [App Store 发布说明](CameraStudio/docs/MacAppStore.md)。

## 构建与验证

在仓库根目录执行以下命令。测试与无签名构建可用于本地及持续集成。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -version
xcrun swift --version

swift test --package-path CameraStudio/Packages/CameraStudioCore

xcodebuild -project CameraStudio/CameraStudio.xcodeproj \
  -scheme CameraStudioMac -configuration Debug \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build

xcodebuild -project CameraStudio/CameraStudio.xcodeproj \
  -scheme CameraStudioiPad -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

也可在 Xcode 中打开 `CameraStudio/CameraStudio.xcodeproj`，选择对应方案和目标设备后运行。

仓库包含运行时所需的 macOS、iOS 和 iOS 模拟器 Metal 库。修改 `CameraStudio/Packages/CameraStudioCore/Metal/PhotoKernels.ci.metal` 后，用已安装 Metal 工具链的 Xcode 运行 `sh CameraStudio/scripts/build_photo_kernels.sh` 更新这三份库。

验证 Finder 多选打开时，可用本地签名的 Mac Debug 构建和 Python 3 运行冒烟测试。脚本会使用独立的临时图库。

```sh
xcodebuild -project CameraStudio/CameraStudio.xcodeproj \
  -scheme CameraStudioMac -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath CameraStudio/DerivedData/MacSmoke \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES build

python3 CameraStudio/scripts/test_open_files.py \
  CameraStudio/DerivedData/MacSmoke/Build/Products/Debug/CameraStudioMac.app
```

[macOS 架构文档](CameraStudio_macOS_Architecture_V0.2.md)和[实施记录](CameraStudio/docs/IMPLEMENTATION.md)保留了此前的设计背景。
