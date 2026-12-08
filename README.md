# iOS27控制中心 (`com.ning.ios27controlcenter`) 2.0.1

面向 iOS 16–17 的完整 **iOS 27.3 (`24C5058a`) 液态玻璃控制中心**（双架构支持：`iphoneos-arm64` 普通无根版与 `iphoneos-arm64e` RootHide 版）。

## 核心特性
- **稳定原生多页控制中心内核**：完整保留原生下拉过渡、真实原生控制中心模块与滑杆交互、多页排布、自由编辑拖拽缩放、实时预览控制项库、5 键连接卡片与中文原生设置集成。
- **全量 iOS 27.3 SF Symbols 8 图标体系（368 符号，含完整开/关双态与动态缩放）**：从本地 iOS 27.3 (`24C5058a`) 固件 `SFSymbols.framework`（`CoreGlyphs.bundle` + `CoreGlyphsPrivate.bundle`）全量提取并解码 368 个控制中心矢量符号（0 缺失），CI 阶段经 macOS 原生 `CoreSVG` 按光学留白比例光栅化替换全部 65 个基线控制图标；运行期 `C18Symbols27` 完整接管 `systemImageNamed:`、`imageByApplyingSymbolConfiguration:`、`UIImageView/UIButton preferredSymbolConfiguration` 与 `HearingAidsModule18.bundle`，彻底解决静态位图缩死 17pt 与留白失衡问题。
- **完整 iOS 27.3 弹性物理与交互体验 (`C18IOS27Experience`)**：
  - 翻页欠阻尼回弹（`0.70 / 0.40`）、落定（`0.80 / 0.50`）、快速滑动速度拉伸与模块间距扩散（`0.75 / 0.35`，`0.05 / 5pt`）及橡皮筋过拉；
  - 按钮点击/开关/媒体路由/控件库卡片欠阻尼弹性按压与亮度/音量滑杆端头弹性过拉；
  - 27.3 侧边液态玻璃分页胶囊底托（弹簧跟随、拖动放大、清除发黑滤镜恢复浅白通透配色）；
  - 顶栏 `+` 与电源键圆形液态玻璃底托、全屏背景对齐 27.3 `modulesBackgroundSheer`（`blurRadius=10, zoom=0.01`）、浅色玻璃主内容柔影、编辑模式 3pt/0.7s 脉冲呼吸边框与玻璃空槽、开启态微透玻璃与展开面板/媒体控件统一。
- **15 套 iOS 27.3 更新版 `.ca` 动态动画 + 27.3 CoreMaterial 样式集**：替换新版录屏 v3、低电量、静音、方向锁、镜像、深色外观、睡眠专注等（其余 44 套 `.ca` 与 27.3 原盘逐字节一致）；零 `backboardd` 液态玻璃引擎，覆盖安装后手动注销桌面即可生效。
- **包元数据**：`Package: com.ning.ios27controlcenter`，`Name: iOS27控制中心`，`Version: 2.0.1`，`Author: Ning`，`Maintainer: Ning`，与旧版 CC18 互斥自动替换。
