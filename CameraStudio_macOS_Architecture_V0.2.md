# macOS 优先 / iPadOS 适配 — 联机拍摄与图像后期处理软件 — 总体架构设计

| 属性 | 内容 |
|---|---|
| 版本 | V0.2 |
| 状态 | 初步设计 |
| 日期 | 2026-12-07 |
| 平台 | macOS（首发）；iPadOS（后续适配） |
| 语言 | Swift |
| 架构 | 分层架构 + 模块化单体 |

## 1. 项目概述

通过 USB 连接数码相机，在拍摄完成后自动接收并显示照片，支持照片管理、非破坏性后期编辑、风格预设及导出。实时显示指拍摄后自动显示，而非实时取景视频。

第一版以单相机、本地存储、JPEG/RAW、基础调整和 JPEG 导出为目标；远程快门、实时取景、多相机、云同步为后续方向；iPadOS 适配为明确的第二平台目标。

## 2. 技术选型

| 领域 | 技术 |
|---|---|
| 语言与环境 | Swift、Xcode |
| UI | SwiftUI、AppKit（Mac）、UIKit（iPad）、MVVM、Observation |
| 并发 | Swift Concurrency、Actor、AsyncStream |
| 相机 | ImageCaptureCore（候选，待真机验证） |
| 解码 | ImageIO、CIRAWFilter |
| 图像处理 | Core Image、Metal、Accelerate |
| 显示 | MetalKit |
| AI | Core ML、Vision |
| 存储 | SwiftData、FileManager、Codable |
| 模块 | Swift Package Manager |
| 测试 | Swift Testing、XCTest |

应用和核心框架均使用 Swift，不引入 C++；自定义 GPU 算子可使用 Metal Shading Language。

## 2.1 双平台开发策略

首期交付 macOS 原生应用，不使用 Mac Catalyst 作为主路线。共享 Swift Package 从第一天声明 macOS 与 iOS 平台支持（SPM 中 iPadOS 使用 `.iOS`），应用分别使用 macOS 和 iPadOS Target。暂定 macOS 14 / iPadOS 17 为最低版本候选，以 SwiftData、Observation 为基础；具体版本待设备确认。CI 同时编译两个平台，不能将 iPad 适配推迟到 Mac 完成之后才首次编译。

## 3. 总体架构

```mermaid
flowchart TD
 P[表现层 SwiftUI / ViewModel] --> A[应用层 Services]
 A --> D[领域层 Models / Protocols]
 I[基础设施层 Apple Framework Adapters] --> D
 C[Composition Root] --> P
 C --> A
 C --> I
```

表现层负责交互；应用层负责业务编排；领域层定义业务规则与接口；基础设施实现外部能力。领域层不依赖 UI 或具体存储实现。模块间不得循环依赖。

## 4. 模块划分

| 模块 | 职责 | 主要依赖 |
|---|---|---|
| App | 启动、导航、依赖装配 | 各模块 |
| Features | CaptureUI、EditorUI、LibraryUI | 应用服务接口 |
| CameraEngine | 发现、连接、协议适配 | 公共契约 |
| CaptureEngine | 拍摄会话、下载队列 | Camera、Asset、Preset 接口 |
| AssetEngine | 原图、元数据、缩略图、代理图 | 存储接口 |
| ImageEngine | 算法节点、处理图、执行器 | 图像与计算资源契约 |
| RenderEngine | 预览、缓存、显示调度 | Image、Asset |
| EditingEngine | 编辑配方、历史、参数 | Image 描述、Asset、Render、Preset |
| PresetEngine | 风格、LUT | 配方与节点描述契约 |
| ExportEngine | 编码、导出任务 | Image、Asset、配方契约 |
| Infrastructure | 存储、日志、文件系统 | 对应抽象接口 |
| SharedContracts | 跨模块共享值类型和协议 | 无业务实现依赖 |

```mermaid
flowchart TD
 F[Features] --> C[CaptureEngine]
 F --> E[EditingEngine]
 F --> X[ExportEngine]
 C --> CA[CameraEngine]
 C --> AS[AssetEngine]
 C --> P[PresetEngine]
 E --> R[RenderEngine]
 E --> P
 E --> AS
 R --> AS
 R --> I[ImageEngine]
 X --> I
 X --> AS
 P --> S[SharedContracts]
 I --> S
```

图中为主要依赖方向，实际通过接口隔离。ImageEngine 不依赖相机、编辑、渲染或 UI。

## 4.1 双平台装配及依赖

```mermaid
flowchart TD
 M[MacApp] --> F[SharedFeatures]
 P[iPadApp] --> F
 M --> MA[MacPlatformAdapters]
 P --> PA[iPadPlatformAdapters]
 F --> A[Application Services]
 A --> D[Shared Domain and Contracts]
 MA --> D
 PA --> D
 A --> I[Shared Image Runtime]
 I --> G[Core Image / Metal / ImageIO]
```

箭头表示编译依赖或接口使用；具体实现由各 App 的 CompositionRoot 注入。共享业务模块禁止导入 AppKit、UIKit，禁止暴露 NSImage、UIImage、NSView 或 UIView。共享 SwiftUI 组件可以依赖 SwiftUI，但不直接操作平台窗口、文件选择器或设备 API。GPU 资源接口可在计算运行时使用 Apple 共同框架类型，不必为了抽象而频繁复制像素。

| 平台契约 | Mac 实现 | iPad 实现 |
|---|---|---|
| CameraProvider | ImageCaptureCore 适配 | 独立验证后的 ImageCaptureCore 或合法设备接口适配 |
| FileAccessProvider | 沙盒、文件选择器、安全作用域书签 | 沙盒、文档选择器、安全作用域 URL |
| DisplaySurface | MTKView / NSViewRepresentable | MTKView / UIViewRepresentable |
| ExportDestination | 保存面板、文件目录 | 文件、分享面板、照片图库（授权后） |
| LifecycleProvider | 应用及窗口生命周期 | Scene 生命周期、后台限制 |
| ResourceBudget | Mac 内存及 GPU 预算 | iPad 更保守的内存与并发预算 |

优先复用业务和算法，而非强行复用全部 UI。平台条件编译集中在适配层；核心层通过协议和依赖注入获得平台能力。

## 5. CameraEngine

子模块：CameraDiscovery、CameraManager、CameraSession、CameraAdapter、CameraCapability、CameraEvent、CameraTransport、CameraFactory。

统一接口：connect、disconnect、capabilities、events、listFiles、download、capture（可选能力）。事件使用 AsyncStream 或 AsyncThrowingStream。采用 Adapter + Factory + Capability，先使用标准适配器，必要时增加 Nikon、Canon、Sony 或网络相机适配器；提供 MockCameraAdapter。

连接状态：disconnected、connecting、connected、disconnecting、failed。下载状态独立管理。设备连接生命周期不绑定页面生命周期。

### 5.1 Mac 优先通信验证

Mac 端优先验证标准 ImageCaptureCore 设备发现、会话打开、拍摄新增文件通知及下载。相机适配层应保留厂商特有 PTP 命令的扩展点，但不预设这些命令在所有平台可用。相机回调桥接到 Swift 并发模型时，遵守框架回调及对象线程约束，使用会话代次过滤断开后的旧回调；不得简单将非 Sendable 设备对象跨 Actor 传递。

Mac 与 iPad 分别记录设备型号、固件、USB 模式、系统版本、授权状态、事件与下载能力。Mac App Sandbox、USB 相关 entitlement 及分发要求需结合实际 API 验证；iPad 需验证系统授权、线缆及供电、设备识别和后台限制。Mac 专用 IOKit 或厂商 SDK 若成为必要依赖，只能放在 Mac 适配模块，不能承诺直接移植。

## 6. CaptureEngine

核心对象：CaptureService、CaptureSession、CaptureSessionManager、PhotoTransferTask、TransferScheduler、CapturePolicy、CaptureEvent。

CaptureSession 属性：id、name、cameraId、createdAt、defaultPresetId、storageLocation、autoImport、autoSelect、status。

下载状态：pending、downloading、completed、failed、cancelled。连续拍摄使用可靠队列，不能主动丢弃照片；设备支持时先获取缩略图。RAW+JPEG 应关联为一次拍摄，匹配规则待确认。断开设备不影响已导入照片。

```mermaid
sequenceDiagram
 participant C as CameraEngine
 participant T as CaptureEngine
 participant A as AssetEngine
 participant P as PresetEngine
 participant R as RenderEngine
 participant U as UI
 C->>T: 新照片事件
 T->>C: 下载文件
 C-->>T: 文件传输完成
 T->>A: 提交原图及元数据
 T->>P: 获取默认风格
 T->>A: 保存独立编辑配方
 T-->>U: 新资产通知
 U->>R: 请求预览
 R-->>U: 显示结果
```

## 7. AssetEngine

核心对象：PhotoAsset、AssetRepository、AssetImporter、MetadataReader、ThumbnailGenerator、ProxyGenerator、AssetFileStore。

PhotoAsset 属性：id、sessionId、originalFile、companionFile、thumbnailFile、proxyFile、format、width、height、metadata、captureTime、importTime、recipeId、status。

相机、本地文件、系统图库统一为 PhotoAsset。原图不可被编辑覆盖。临时下载完成后再提交正式资产；启动时检查未完成提交及孤立文件。

## 8. ImageEngine

### 8.1 内部模块

| 子模块 | 职责 |
|---|---|
| ProcessingCore | 节点协议、参数、描述 |
| ProcessingRegistry | 注册与工厂 |
| ProcessingGraph | 节点及依赖关系 |
| ProcessingRuntime | 管线执行 |
| ProcessingResources | GPU/CPU 资源上下文 |
| ProcessingCache | 中间结果缓存 |
| CoreImageNodes | 基础算法 |
| MetalNodes | 自定义 GPU 算法 |
| AccelerateNodes | CPU 算法 |
| CoreMLNodes | AI 算法 |

```mermaid
flowchart TD
 A[原始图像] --> G[ProcessingGraph]
 B[EditRecipe] --> G
 G --> E[PipelineExecutor]
 N[NodeRegistry] --> E
 C[ProcessingContext] --> E
 E --> P[ProcessingNode]
 P --> CI[Core Image]
 P --> M[Metal]
 P --> V[Accelerate / Core ML]
 E --> O[处理结果]
```

### 8.2 节点接口（概念设计）

```swift
protocol ProcessingNode {
    var descriptor: NodeDescriptor { get }
    func process(inputs: [ImageBuffer],
                 parameters: ParameterSet,
                 context: ProcessingContext) async throws -> ImageBuffer
}

protocol ProcessingModule {
    static func register(in registry: NodeRegistry)
}
```

上述接口为草案，资源所有权、Sendable 约束及多输出端口将在详细设计中确定。

NodeDescriptor 包含 typeId、version、name、category、parameters、inputPorts、outputPorts、supportedFormats、colorSpaceRequirement、processingStage、supportedModes。节点类型 ID 与实例 ID 分离。

ParameterDescriptor 包含 key、name、type、defaultValue、minValue、maxValue、step、unit、controlType。支持 Float、Int、Bool、Enum、Color、Curve、LUTReference。简单参数可自动生成 UI，曲线和蒙版允许专用控件。

### 8.3 管线与算法

```mermaid
flowchart TD
 A[RAW / JPEG] --> B[解码与输入转换]
 B --> C[基础校正与明暗调整]
 C --> D[曲线 / HSL / 色彩分级]
 D --> E[LUT / 胶片风格]
 E --> F[细节及输出处理]
 F --> G[预览]
 F --> H[全分辨率导出]
```

顺序为示意，实际由色彩空间和算法约束决定。算法包括 RAW 解码、镜头校正、白平衡、曝光、高光阴影、曲线、HSL、LUT、颗粒、降噪、锐化、裁剪旋转等。首期线性 Pipeline，后续 DAG 支持多输入、蒙版、局部调整、图层混合。

### 8.4 扩展机制

新增算法：实现 ProcessingNode → 定义描述和参数 → 注册工厂 → 编写测试 → 启动时装配。无需修改通用执行器。复杂算法可增加专用 UI。

| 扩展 | 方式 | App 更新 |
|---|---|---|
| 风格 | JSON 配方 | 否 |
| LUT | .cube 资源 | 否 |
| 算法组合 | 已有节点配置 | 否 |
| 新算法 | Swift 节点模块 | 是 |
| GPU 算子 | Metal | 通常需要 |
| AI 模型 | Core ML 与对应节点 | 视实现而定 |

采用编译期模块化、运行期注册、数据驱动，不照搬 DLL 动态插件模式。

## 9. EditingEngine

负责 EditingService、EditingSession、EditRecipe、NodeConfiguration、EditCommand、EditHistory、UndoRedoManager、ParameterValidator。只管理编辑行为，不计算像素。

```json
{
  "schemaVersion": 1,
  "assetId": "photo_001",
  "revision": 1,
  "nodes": [
    {"instanceId":"n1","typeId":"adjustment.exposure","version":1,"enabled":true,"parameters":{"ev":0.5}},
    {"instanceId":"n2","typeId":"style.lut","version":1,"enabled":true,"parameters":{"lutId":"film_01","intensity":0.8}}
  ]
}
```

原图 + 编辑配方 = 编辑结果。保存节点版本、连接关系、修改时间和配方修订号。支持参数修改、启停、重置、风格应用、复制粘贴、撤销重做、原图对比。一次滑块拖动合并为一条历史记录。历史算法版本须保留兼容实现或明确迁移规则。

## 10. RenderEngine

核心对象：RenderingService、RenderScheduler、RenderRequest、RenderResult、PreviewRenderer、RenderCache、DisplaySurface、HistogramProvider。

请求包含资产 ID、配方快照及修订号、目标分辨率、质量、色彩空间、渲染区域、请求 ID。

| 模式 | 用途 |
|---|---|
| Thumbnail | 缩略图 |
| Interactive | 拖动参数，优先响应 |
| Preview | 正常浏览 |
| FullResolution | 原图检查或局部高精度 |
| Export | 全分辨率输出 |

Latest Wins：取消旧请求或丢弃过期结果，校验资产 ID 和配方修订号。GPU 未完成前不得释放相关资源。缩放和平移与编辑参数分离。

## 11. PresetEngine

核心对象：Preset、PresetRepository、PresetService、PresetImporter、PresetExporter、LUTResource、LUTRepository、PresetPreviewGenerator。

支持内置、自定义、导入、LUT 和会话默认风格。应用策略包括合并、替换指定类别、重置后应用；具体默认策略待确认。会话默认风格在新资产创建时生成独立配方，修改默认风格不影响历史照片。

## 12. ExportEngine

核心对象：ExportService、ExportTask、ExportScheduler、ExportConfiguration、ImageEncoder、MetadataWriter。

支持格式、分辨率、质量、色彩空间、命名、元数据策略和保存位置。首期 JPEG，后续 HEIF、PNG、TIFF。创建任务时冻结配方快照，导出不受后续编辑影响。

## 13. 核心业务场景

| 编号 | 场景 | 目标 |
|---|---|---|
| S01 | 启动 | 初始化及设备发现 |
| S02 | 连接相机 | 建立会话 |
| S03 | 创建拍摄会话 | 建立工作环境 |
| S04 | 相机拍摄 | 接收事件 |
| S05 | 下载照片 | 获取原图 |
| S06 | 创建资产 | 保存文件及元数据 |
| S07 | 显示照片 | 展示预览 |
| S08 | 默认风格 | 创建配方 |
| S09 | 参数调整 | 实时渲染 |
| S10 | 切换照片 | 恢复编辑状态 |
| S11 | 应用风格 | 更新配方 |
| S12 | 保存风格 | 参数复用 |
| S13 | 撤销重做 | 恢复历史 |
| S14 | 导出 | 生成文件 |
| S15 | 断开相机 | 清理会话及任务 |
| S16 | 本地导入 | 独立后期处理 |
| S17 | 重启 | 恢复资产及编辑状态 |

## 14. 并发与生命周期

| 执行环境 | 职责与策略 |
|---|---|
| MainActor | UI 更新 |
| CameraSession Actor | 设备状态隔离、协议协调 |
| TransferScheduler | 可靠下载队列 |
| AssetStore Actor | 资产与存储协调 |
| ProcessingRuntime | 有限并发计算 |
| RenderScheduler Actor | Latest Wins |
| GPU Command Queue | GPU 执行与资源生命周期 |
| ExportScheduler | 有限并发可靠队列 |

Actor 不是独立线程；注意跨 await 的重入及状态变化。后台执行受系统限制，应记录恢复状态。断开相机不影响已下载资产；用户编辑 A 时接收 B 不应打断编辑。

## 15. 数据存储

```text
ApplicationSupport/
  Sessions/
  Originals/
  Recipes/
  Presets/
  LUTs/
  Database/
Caches/
  Thumbnails/
  Proxies/
  RenderCache/
Temporary/
  Transfers/
  Exports/
```

原图、LUT 和风格文件持久保存；SwiftData 保存会话、资产元数据及配方索引；Codable 保存配方；UserDefaults 保存设置；缩略图、代理图和渲染结果可重建。原图不可放在可自动清理的缓存目录。文件提交与数据库记录需设计恢复机制。

### 15.1 平台存储差异

首期默认使用应用容器内的项目存储，Mac 可选用户授权的外部项目目录。持久化使用相对路径及稳定资产 ID，不将 Mac 绝对路径写入可迁移配方。外部文件授权由平台适配器负责，书签不可假定跨设备有效。迁移项目时复制原图、配方、LUT、会话及元数据清单，重新建立数据库索引与缓存；不直接复制运行中的数据库或平台授权数据。项目清单与配方均需版本化。

## 16. 性能与色彩管理

采用代理图像、有限并发、GPU 资源池、缓存预算、LRU 和必要时分块处理。避免每个节点实体化整张图像，利用 Core Image 延迟计算和算子融合。节点变化仅使自身及下游缓存失效；缓存键包含原图版本、节点版本、参数、上游输入、分辨率、色彩空间和模式。

识别输入 ICC 配置，明确内部工作空间、线性/非线性转换、浮点精度、LUT 输入输出空间及显示/导出转换。不得统一转为 8-bit sRGB 后再完成所有处理。

| 指标 | 初步目标（未实测） |
|---|---|
| UI | 尽量 60 FPS |
| 常规参数预览 | 低于 100 ms |
| 照片列表 | 千张级 |
| 图像尺寸 | 4500 万像素级 |
| 下载 | 队列不主动丢失照片 |
| 内存 | 有预算及压力响应 |

## 17. UI 总体设计

首页、相机连接、联机拍摄工作台、编辑工作台、风格管理、导出、设置。Mac 优先桌面可调整窗口布局：顶部设备及会话状态、左侧工具导航、中间照片、右侧直方图及参数、底部缩略图。支持跟随最新照片及锁定当前照片两种模式。

Mac 使用菜单栏、快捷键、拖放、文件选择器及可调整侧栏；iPad 使用触控、手势、紧凑布局和系统分享。共享 ViewModel 管理编辑状态，平台 View 管理窗口与交互。Mac 多窗口如后续启用，应由应用级相机服务持有唯一设备会话，各窗口独立维护选择与编辑状态；首期可限制单工作台窗口。

## 18. 工程结构

```text
CameraStudio/
  CameraStudio.xcodeproj/
  Apps/
    MacApp/                 # macOS target
      CompositionRoot/
      Views/
      Resources/
    iPadApp/                # iPadOS target / 初期验证壳
      CompositionRoot/
      Views/
      Resources/
  Packages/
    CameraStudioCore/
      Package.swift
      Sources/
        SharedContracts/
        CameraEngine/
        CaptureEngine/
        AssetEngine/
        ProcessingCore/
        ProcessingRuntime/
        CoreImageNodes/
        MetalNodes/
        EditingEngine/
        RenderEngine/
        PresetEngine/
        ExportEngine/
        Infrastructure/
        SharedFeatures/
      Tests/
    PlatformAdapters/
      Package.swift
      Sources/
        MacPlatformAdapters/
        iPadPlatformAdapters/
      Tests/
  Fixtures/
  docs/
```

逻辑模块可通过同一 Swift Package 的多个 Target 实现，无须每个子模块独立 Package。

## 19. 测试设计

设备发现、连接断开、模拟相机、连续拍摄、文件完整性、算法单元与图像回归、管线顺序、缓存失效、编辑历史、风格兼容、快速切换照片、并发参数修改、前后台切换、异常恢复、内存及 GPU 性能、导出色彩与尺寸。ImageEngine 必须可脱离 UI 和相机独立测试。

## 20. 实施计划

| 阶段 | 任务 | 验收 |
|---|---|---|
| 1 | USB 真机技术验证 | 拍摄后自动下载并显示 |
| 2 | 工程框架、契约、模拟相机 | 模块独立编译测试 |
| 3 | 联机拍摄及资产管理 | 完整接收、浏览、恢复 |
| 4 | 节点注册、管线、GPU 预览 | 新节点无需修改执行器 |
| 5 | 编辑配方、历史、实时预览 | 原图不变且编辑可恢复 |
| 6 | 风格、LUT、JPEG 导出 | 完整摄影工作流 |
| 7 | DAG、蒙版、AI、多品牌 | 按后续需求验收 |

### 20.1 Mac → iPad 迁移路线及验收门槛

| 阶段 | 任务 | 验收条件 |
|---|---|---|
| P0 | Mac 与 iPad 最小 USB 验证 | 分别记录发现、连接、事件、下载能力；不通过则重新评估通信路线 |
| P1 | 双平台工程骨架 | 共享 Target 同时编译，Mac 与 iPad App 均可启动 |
| P2 | Mac 联机拍摄与资产管理 | 真实相机及模拟相机完成接收、断线恢复 |
| P3 | Mac 图像处理与编辑 | 新节点可注册；固定样本回归；原图不变 |
| P4 | Mac MVP | 完成拍摄、编辑、风格、导出闭环 |
| P5 | iPad 平台适配 | 替换设备、文件、显示、生命周期适配器；核心算法无需重写 |
| P6 | iPad 性能及交互验收 | 真机连续拍摄、内存压力、触控、前后台及色彩回归 |

共享核心测试在两平台运行；GPU 输出采用明确的容差比较，不要求不同硬件逐像素完全一致。Mac 性能目标不得直接视为 iPad 已达标。若 P0 的 iPad USB 验证失败，可继续开发 Mac 版本及 iPad 本地编辑功能，但 iPad 联机拍摄应标记为阻塞，待合法兼容通信方案确认。

## 21. 风险与待确认事项

| 风险 | 等级 | 应对 |
|---|---|---|
| USB 通信及拍摄事件兼容性 | 高 | 首先真机验证，不假定所有型号可用 |
| RAW 兼容性 | 高 | 建立型号与格式矩阵 |
| 大图内存及色彩准确性 | 高 | 性能测试与色彩回归 |
| 连拍吞吐 | 中 | 队列与压力测试 |
| GPU 生命周期 | 中 | 明确资源所有权 |
| 算法版本兼容 | 中 | 版本及迁移机制 |
| 后台限制 | 中 | 状态恢复 |
| 外部风格兼容 | 中 | 校验及版本管理 |

待确认：最低 macOS、目标 Mac 型号及 Apple Silicon/Intel 支持范围、最低 iPadOS、目标 iPad 型号、首批相机型号、远程快门、实时取景、RAW+JPEG 关联规则、首期算法范围、外置存储、系统图库导入、第三方风格格式。ImageCaptureCore 是候选方案，尚未进行真机验证。

## 22. 架构决策记录

| ADR | 决策 |
|---|---|
| 001 | 全 Swift 原生应用 |
| 002 | 分层 + 模块化单体 |
| 003 | SwiftUI + MVVM |
| 004 | Swift Concurrency |
| 005 | Adapter + Capability |
| 006 | Protocol + Registry + Factory |
| 007 | 节点化 Pipeline |
| 008 | 预留 DAG |
| 009 | 非破坏性编辑 |
| 010 | Core Image 优先 |
| 011 | Metal 扩展 |
| 012 | 数据驱动风格与 LUT |
| 013 | Swift Package Manager |
| 014 | 文件系统 + SwiftData |
| 015 | Latest Wins 渲染 |
| 016 | 可靠下载队列 |
| 017 | 原图不可被覆盖 |
| 018 | macOS 优先交付，iPadOS 后续适配 |
| 019 | 独立原生 App Target，共享 Swift Package |
| 020 | 平台能力通过协议注入，双平台持续编译 |
| 021 | iPad USB 验证前置，不以 Mac 成功替代 |
| 022 | 项目数据使用可迁移清单及相对路径 |

## 23. 总结与后续文档

CameraEngine 解决图像来源，ImageEngine 解决算法计算与扩展，EditingEngine 解决编辑行为。各引擎保持独立，通过明确契约协作。

后续文档：DOC-002 相机引擎详细设计；DOC-003 图像处理引擎详细设计；DOC-004 图像编辑与渲染引擎详细设计。本文件 DOC-001 为初步架构基线，单相机、本地存储、线性管线、SwiftData 均为暂定方案。

## 24. 版本变更

V0.2 基于 V0.1：调整首发平台为 macOS，保留全 Swift、非破坏性编辑及节点化图像处理，新增平台适配层、双 Target 工程结构、可迁移存储及分阶段迁移验收。最低系统版本、Mac 窗口策略和具体设备兼容性仍为待确认项；本文未进行实际编译或硬件验证。
