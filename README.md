# AoiStitcher

AoiStitcher 是一款面向 macOS 的原生照片拼图工具。先用项目素材整理照片，再用标准拼图、自由画布或长图拼接制作成品。

**系统要求：macOS 14.6 或更新版本。** AoiStitcher 3.3.0 提供 Apple Silicon（arm64）与 Intel（x86_64）通用版。

[产品主页](https://polo-aoi.github.io/aoistitcher/) · [GitHub 下载与版本](https://github.com/polo-aoi/AoiStitcher-Mac/releases) · [更新日志](CHANGELOG.md) · [提交问题](https://github.com/polo-aoi/AoiStitcher-Mac/issues)

## 下载与安装

在 [GitHub Releases](https://github.com/polo-aoi/AoiStitcher-Mac/releases) 中找到 [AoiStitcher v3.3.0](https://github.com/polo-aoi/AoiStitcher-Mac/releases/tag/v3.3.0)，或点击下表中的文件名直接下载。两个软件包功能相同，**任选一个**即可。

| 选择 | 下载文件 | 适合谁 |
| --- | --- | --- |
| **含素材版** | [`AoiStitcher-3.3.0-Universal-With-Papers.zip`](https://github.com/polo-aoi/AoiStitcher-Mac/releases/download/v3.3.0/AoiStitcher-3.3.0-Universal-With-Papers.zip) | 首次使用，想直接选用 70 张纸。已含完整软件，无需另下纸张包。 |
| **纯净版** | [`AoiStitcher-3.3.0-Universal.zip`](https://github.com/polo-aoi/AoiStitcher-Mac/releases/download/v3.3.0/AoiStitcher-3.3.0-Universal.zip) | 使用自己的底图和水印。完整软件，不预装纸张或水印。 |
| **独立纸张包** | [`AoiStitcher-AI-Papers-70.zip`](https://github.com/polo-aoi/AoiStitcher-Mac/releases/download/v3.3.0/AoiStitcher-AI-Papers-70.zip) | 已安装软件，只想添加纸张。仅含 PNG 图片，可按分类导入。 |

**安装软件：** 解压任一软件包，将 `AoiStitcher.app` 拖到「应用程序」。两版均支持 Apple Silicon 和 Intel Mac。

**导入纸张：** 这 70 张 PNG 均由项目作者使用 AI 生成，分为白纸、花朵、红色、橙色、黄色、绿色、蓝色 7 类，每类 10 张，作者授权用于拼图创作。使用独立包时，先解压，在「标准拼图」或「自由画布」右侧打开「纸张」，点击「导入文件夹…」（已有纸张时点「＋ → 导入文件夹…」），选择所需分类后点「添加到纸张库」。两个工具共用同一个库，只需导入一次。

3.3.0 的两个软件包均已通过本机临时签名验证，**没有使用 Developer ID 签名，也没有经过 Apple 公证**。首次打开时，macOS 可能显示无法验证开发者的提示。请先核对你从本项目 Releases 下载的文件，再按 macOS 的「隐私与安全性」提示操作。

**核对下载文件：** 三个 ZIP 的 SHA-256 见 [AoiStitcher-3.3.0-SHA256SUMS.txt](https://github.com/polo-aoi/AoiStitcher-Mac/releases/download/v3.3.0/AoiStitcher-3.3.0-SHA256SUMS.txt)。在「终端」中输入 `shasum -a 256`，再输入一个空格，把下载的 ZIP 拖进窗口，按回车。将结果与校验文件中**同名文件**那一行对照。例如，纯净版的 SHA-256 为：

```text
ce87553bca7bfa0f756a93aa891a37318db1ec739abde6d458585ec58548171c
```

## 3.3.0 新功能

- **按实际显示需求加载高清预览。** 标准拼图、自由画布和长图拼接先显示轻量预览；停止操作后，软件按视口大小、缩放倍率和屏幕像素密度为可见照片补充细节。照片仍引用原片，裁剪与导出继续读取原图或完整编辑结果。
- **纸张与水印库可迁移。** 在「设置 → 存储管理」选择目标位置后，软件检查空间、文件和库标识，再复制并切换到新库。可取消、恢复默认位置，也能在外置盘断开后重新连接。项目资料和预览缓存不随这次迁移移动。
- **预览缓存管理更灵活。** 新安装默认上限为 1 GB，可选 256 MB、512 MB、1 GB、2 GB、5 GB、10 GB 或「仅用内存」。缓存只包含可重新生成的预览；原片离线、项目异常或存在恢复记录时，软件会优先保留相关预览。
- **保留第一次使用引导与设置试用。** 鼠标、触控板和每个拼图工具的操作可分别设置；用户可先在示例中试用，再保存选择。
- **界面与文件操作统一。** 提供简体中文界面，统一文件面板、导出设置、外观控件和错误提示。

## 主要功能

### 项目素材

项目首页可以创建图片项目，也可以不建项目，直接进入任一拼图工具。导入文件夹时会读取其中的图片并按自然顺序整理；在项目中可建立照片组、拖动排序、多选与快速预览。项目记录照片的原始路径、排序、分组和成功导出记录。

打开拼图工具，在左侧「素材」栏右上角切换「已分组」和「未分组」。可以把一整组照片拖到画布，也可以直接选几张未分组照片拖入。

项目默认引用原片位置，不复制或移动原片。移动原片后，可从首页右键选择「修复项目…」重新定位。项目素材和分组会保存；未导出的编辑器排版只保留在当前会话中。关闭应用或切换到另一项目之前，请导出需要保留的成品。

### 标准拼图

- 支持 1–16 格；2–16 格按格数提供多种布局模板。
- 可调整画布比例、格子分割、间距、留白、圆角、纸张和照片填充方式。
- 拖动照片到另一格可交换内容；可独立调整每格取景、裁剪和水印。
- PNG 导出可保留透明区域，JPEG 使用白色填充。导出会读取原图或完整编辑结果。

### 自由画布

- 在画布上移动、缩放、旋转照片和纸张图层；可拖动图层列表调整前后顺序。
- 支持快捷左右排、上下排，以及单张、多张自由排版。
- 可使用纯色、透明背景、纸张库图片或自己的底图；纸张图层最多五层。
- 可从照片操作条进入裁剪与水印编辑。导出按原图或完整编辑结果渲染。

### 长图拼接

按照片顺序组成横向或纵向长图，可分别设置四边留白、间距、导出尺寸与 PNG/JPEG 格式；水印可放在留白中，并可直接在画布上移动和缩放。

### 设置与操作提示

「设置」中包括通用、导出、操作与快捷键、存储管理。三个拼图工具分别保存导出尺寸和格式，共用默认导出位置；可以固定目录，也可以沿用上一次成功导出的位置。滚轮、触控板、右键拖动和快捷键可按工具配置。按 ⌘, 打开设置。

应用主界面不包含边框工作区；图片压缩与输出锐化由独立应用 AoiGlow 提供。

## 文件与存储

| 内容 | 默认位置或规则 |
| --- | --- |
| 摄影原片 | 保留在导入前的位置；项目记录文件引用 |
| 项目资料 | `~/Library/Application Support/AoiStitcher/Projects/` |
| 纸张与水印 | `~/Library/Application Support/AoiStitcher/Assets/` 下的分类目录；可在「存储管理」迁移 |
| 磁盘预览 | `~/Library/Caches/AoiStitcher/Previews/`；可调整上限或清理 |
| 导出成品 | 保存到用户选择的目录 |

需要释放系统盘空间时，打开「设置 → 存储管理 → 迁移素材库…」，选择外置硬盘上的上级文件夹。纸张和水印会一起迁移，默认保留原库。确认新库可用后再清理旧库。项目库、原片、预览缓存和成品位置不变。

纸张和水印成功导入后会复制到素材库，因此删除下载来源不影响已导入文件。项目引用的摄影原片仍需保留。清理预览缓存不会删除原片、项目、纸张或水印。所有照片编辑与拼图均在本机进行；项目没有云同步功能。

## 构建与测试

需要 macOS 与 Xcode。打开 `AoiStitcher.xcodeproj`，选择 `AoiStitcher` 方案即可运行。最低部署版本为 macOS 14.6。

在工程根目录构建通用版：

```zsh
zsh scripts/build-universal.sh "../导出/AoiStitcher-本地版"
```

自动回归需要可用的 macOS 图形会话，使用临时资料库和测试图片：

| 命令 | 3.3.0 通过项 | 覆盖内容 |
| --- | ---: | --- |
| `zsh scripts/test-project-library.sh` | 1,627 | 项目素材、设置、引导、文件面板 |
| `zsh scripts/test-canvas.sh` | 520 | 自由画布、裁剪、操作和导出像素 |
| `zsh scripts/test-canvas-model.sh` | 138 | 画布图层、撤销、锁定与间距 |
| `zsh scripts/test-grid-collage.sh` | 36,959 | 标准拼图模型与布局 |
| `zsh scripts/test-grid-collage-render.sh` | 54 | 标准拼图渲染与导出 |
| `zsh scripts/test-paper-library.sh` | 73 | 纸张库、导入与拖动 |
| `zsh scripts/test-watermark-folder.sh` | 45 | 水印库、迁移、断盘与保护规则 |

以上 7 组共 39,416 项，**包括套件之间重复运行的检查**。另行运行 `zsh scripts/test-app-file-panels.sh` 的 16 项检查已包含在项目库测试中，不应重复累计。以上结果来自 Apple 芯片 Mac；Intel 真机、实体外置盘断开与重连以及大批量照片的内存峰值仍待实测。

## 仓库结构

- `AoiStitcher/`：SwiftUI 与 AppKit 应用源码。
- `AoiStitcher.xcodeproj/`：Xcode 工程与构建配置。
- `Tests/`：模型、渲染、交互、设置、存储迁移和缓存回归测试。
- `scripts/`：通用版构建、回归测试与可选资源同步脚本。
- `PublicAssets/BundledPapers/`：供构建打包的公开预装纸张目录；默认空库，不包含个人素材。
- [素材导入指南](素材导入指南.md)：安装纸张包、添加自己的底图和水印、迁移素材库。

## 许可证

AoiStitcher 源代码、测试、构建脚本与项目文档适用 [MIT License](LICENSE)。你可以使用、复制、修改、再发布以及商用，前提是在软件副本或实质性部分中保留版权声明和许可证文本。完整条款见仓库根目录的 LICENSE 文件。

照片、宣传图、截图、图标、品牌标识、纸张与水印等非代码素材，除非其文件或说明另有标注，不因源码许可自动获得使用或再发布授权；第三方组件仍遵循各自许可。

3.3.0 发布包中的 70 张纸张纹理由项目作者使用 AI 工具生成。作者授权将这套纸张用于拼图创作。素材的使用范围独立于源码的 MIT 许可证。
