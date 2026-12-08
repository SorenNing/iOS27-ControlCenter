# iOS27控制中心 (`com.ning.ios27controlcenter`) 2.0.2

面向 iOS 16–17 的完整 **iOS 27.3 (`24C5058a`) 液态玻璃控制中心**（双架构支持：`iphoneos-arm64` 普通无根版与 `iphoneos-arm64e` RootHide 版）。

## 核心特性
- **稳定原生多页控制中心内核**：完整保留原生下拉过渡、真实原生控制中心模块与滑杆交互、多页排布、自由编辑拖拽缩放、实时预览控制项库、5 键连接卡片与中文原生设置集成。
- **全量 iOS 27.3 SF Symbols 8 图标体系（368 符号，含完整开/关双态与精确动态缩放）**：从本地 iOS 27.3 (`24C5058a`) 固件 `SFSymbols.framework`（`CoreGlyphs.bundle` + `CoreGlyphsPrivate.bundle`）全量提取并解码 368 个控制中心矢量符号（0 缺失），CI 阶段经 macOS 原生 `CoreSVG` 按光学留白比例光栅化替换全部 65 个基线控制图标；运行期 `C18Symbols27` 完整接管 `systemImageNamed:`、`imageByApplyingSymbolConfiguration:`、`imageWithRenderingMode:`/`imageWithTintColor:` 元数据透传、`UIButton -setConfiguration:`、`UIImageView -initWithImage:` 及仅限 CC18 调用方的 `isSymbolImage`/`symbolConfiguration` 协同，彻底解决 1×1 连接按钮与听觉耳朵缩死 17pt 的问题。
- **真有感 iOS 27.3 弹性物理与干净界面 (`C18IOS27Experience`)**：
  - 下拉展开控制中心阶梯弹跳、翻页欠阻尼回弹与落地过冲（`0.52 / 0.52`）、快速滑动速度拉伸（`0.11`）与模块间距扩散（`14pt`）及越界橡皮筋（`24pt`）；
  - 全模块（`C18ModuleView` / `CCUIButtonModuleView` / `C18Tile` / `C18RoundButton` / `C18FocusButton` / 顶栏与编辑按钮）按压缩放与释放回弹，以及亮度/音量滑杆端头越界弹性拉伸回弹；
  - 27.3 侧边液态玻璃分页胶囊底托（弹簧跟随、拖动放大、清除发黑滤镜恢复浅白通透配色）与编辑态通透液态玻璃缩放把手（无多余白边、无控制库方框、`+ 添加控制` 按钮清晰可读）。
- **15 套 iOS 27.3 更新版 `.ca` 动态动画 + 27.3 CoreMaterial 样式集**：替换新版录屏 v3、低电量、静音、方向锁、镜像、深色外观、睡眠专注等（其余 44 套 `.ca` 与 27.3 原盘逐字节一致）；零 `backboardd` 液态玻璃引擎，覆盖安装后手动注销桌面即可生效。
- **包元数据**：`Package: com.ning.ios27controlcenter`，`Name: iOS27控制中心`，`Version: 2.0.2`，`Author: Ning`，`Maintainer: Ning`，与旧版 CC18 互斥自动替换。
