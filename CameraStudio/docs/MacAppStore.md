# CameraStudio Mac App Store 首发资料

## 构建信息

| 项目 | 当前值 |
| --- | --- |
| App 名称草案 | CameraStudio |
| 平台 | macOS |
| 产品分类 | 摄影 |
| Bundle ID | `com.imagelab.CameraStudioMac` |
| SKU 草案 | `CAMERASTUDIO-MAC` |
| 版本与构建号 | `0.1.0 (1)` |
| 系统与架构 | macOS 14.0 或以上，Apple Silicon 与 Intel |

在 App Store Connect 创建 macOS App 记录时，使用开发者团队下注册的 Bundle ID。先确认商店名称和 Bundle ID 可用，再上传首个构建。 [Apple 的 App 记录说明](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app)

## 商店上架文案

### 副标题

本地照片编辑与相机联机

### 关键词

照片编辑,调色,RAW,EXIF,曲线,裁剪,批量导入,相机联机

### 描述

CameraStudio 是一款面向 Mac 的照片编辑和整理工具。打开本地图像，即可在画布中放大查看细节、对比调整前后的照片，并使用曲线、色轮、降噪、锐化、裁剪和蒙版完成编辑。原片和调整记录分开保存。

查看 EXIF 等拍摄信息，按所需格式导出照片，并选择是否保留元数据或添加拍摄信息横幅。横幅可在导出前预览。

通过 USB 连接兼容的 Nikon 相机后，可在图库中浏览存储卡缩略图，按文件名或格式筛选并批量导入照片。本地编辑功能可独立使用，无需账号。

## 审核备注草案

CameraStudio edits and organizes photos locally. No account is required. To review the editor, choose **File → Open Local Photos** and select a JPEG, PNG or supported RAW file. The toolbar offers cropping and original-image comparison. To review export, choose **Export Photo** and select the format, metadata, and optional capture banner.

The Nikon USB workflow is optional. With a compatible camera set to MTP/PTP, choose **Device Manager → Connect**, then open **Library → Camera Photos** to browse the device and import pictures. Include the verified hardware model and macOS version in the submission. A separate physical-camera demonstration can show cable connection, thumbnail browsing, and import. [Apple 的审核资料说明](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/)

## 隐私政策草案

CameraStudio 在你的 Mac 上处理照片。应用无需账号，也不会把照片、照片元数据、调整记录或使用行为发送给开发者。应用不集成广告或第三方分析服务。

你打开照片或从相机导入时，应用将原片的副本和调整记录保存在 Mac 的应用数据中。语言及外观设置也保存在本机。USB 和照片访问用于读取你连接的 Nikon 相机与导入照片。对于机身允许删除的照片，应用在你确认后才向相机发出删除请求。

启用人像工具时，应用只在设备上定位脸部特征，用于调整皮肤、眼睛和嘴唇等区域。定位结果不上传，也不写入图库。

你可在导出时选择文件的位置和要保留的元数据。根据你的选择，导出文件可能含有拍摄时间、相机信息或位置信息。应用不会替你分享导出的文件。你可以通过 Finder 管理导出的文件和应用的本地项目数据。删除已导出的文件不会删除相机存储卡上的原片。

发布公开政策时补充开发者名称、联系方式和生效日期。App Store Connect 的隐私政策 URL 与 App 内的在线链接使用同一个 HTTPS 地址。当前版本只在设备上处理数据，隐私问卷可按实际发布构建选择 **Data Not Collected**。 [Apple 的隐私披露说明](https://developer.apple.com/app-store/app-privacy-details/)

## 归档与提交

- 在 `CameraStudioMac → Signing & Capabilities` 选择已加入 Apple Developer Program 的团队，使用自动签名。发布时在构建设置中提供 `CAMERASTUDIO_PRIVACY_POLICY_URL`，App 内的「帮助 → 隐私政策」会显示该在线链接。 [Apple 的签名说明](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/)
- 用 `CameraStudioMac` 的 Release 配置执行 Archive，再在 Organizer 验证并上传到 App Store Connect。归档需使用开发团队签名。本地临时签名归档用于验证构建。 [Apple 的分发说明](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases)
- App Store Connect 中补充公开隐私政策和支持网址、审核联系信息、年龄分级、发布范围与定价。可使用 2880 × 1800 的 [编辑工作台截图](store-assets/01-照片编辑.png)。画布展示的是生成的示例图像。 [Apple 的截图规格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications#mac)
- 在沙盒版连接 Nikon Z fc，验证首次连接、缩略图和导入。用备用测试照片确认删除行为，再填写支持机型与审核说明。Intel 构建可在 Intel Mac 上补充运行验证。

Debug 仍使用开发图库 `~/Library/Application Support/CameraStudio/`。Mac App Store 的 Release 使用 App Sandbox 容器中同名的应用数据目录，两个版本默认呈现各自的图库。

## iPhone 与 iPad

移动端由同一个 `CameraStudioiPad` 方案构建，Bundle ID 为 `com.imagelab.CameraStudioiPad`，要求 iOS／iPadOS 17 或以上。用通用 iOS 设备目标归档。App 内从工具栏「… → 隐私政策」打开隐私说明，公开网址仍由 `CAMERASTUDIO_PRIVACY_POLICY_URL` 指定。

使用 [13 英寸 iPad 截图](store-assets/02-iPad工作台.png)、[6.3 英寸 iPhone 截图](store-assets/03-iPhone工作台.png) 和 [6.9 英寸 iPhone 截图](store-assets/04-iPhone大屏工作台.png)。截图在模拟器里打开示例图像后拍摄。送审备注可说明从「照片」和「文件」导入，以及通过底部工具栏切换编辑。 [Apple 的截图规格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications)
