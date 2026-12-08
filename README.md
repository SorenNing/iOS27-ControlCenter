# iOS27控制中心 (`com.ning.ios27controlcenter`) 2.0.0

面向 iOS 16–17 的完整 **iOS 27.3 (`24C5058a`) 液态玻璃控制中心**（双架构支持：`iphoneos-arm64` 普通无根版与 `iphoneos-arm64e` RootHide 版）。

## 核心特性
- **稳定原生多页控制中心内核**：完整保留原生下拉过渡、真实原生控制中心模块与滑杆交互、多页排布、自由编辑拖拽缩放、实时预览控制项库、5 键连接卡片与中文原生设置集成。
- **全套 iOS 27.3 SF Symbols 8 图标体系**：从本地 iOS 27.3 (`24C5058a`) 固件 `SFSymbols.framework` (`CoreGlyphs.bundle` + `CoreGlyphsPrivate.bundle`) 精准切片 150 个控制中心矢量符号（0 缺失），CI 阶段经 macOS 原生 `CoreUI` 光栅化替换全部 65 个基线控制图标，并通过 `C18Symbols27` 运行时钩子在 SpringBoard 中无缝将控制中心旧图标替换为真 27.3 图标。
- **15 套 iOS 27.3 更新版 `.ca` 动态动画**：替换新版录屏 `replaykit-recording-v3.ca` / `_IC`、`LowPower.ca` / `_IC`、`Mute.ca` / `_IC`、`OrientationLock.ca` / `_IC`、`Mirroring.ca` / `_IC`、`StyleMode.ca`、`AnnounceNotifications.ca`、`VolumeBold.ca`、`Focus-sleep_cg_02.ca` 及 `Skip.ca`（含全部模块嵌套副本，已移除 iOS 27 私有属性确保 iOS 16/17 无警告加载）。
- **iOS 27.3 CoreMaterial 视觉样式 + 零 `backboardd` 液态玻璃**：集成 27.3 `moduleFill.visualstyleset` / `moduleStroke.visualstyleset` 与已深度降耗优化的零 `backboardd` 液态玻璃引擎（无需重启用户空间，覆盖安装后注销桌面即可生效）。
- **包元数据**：`Package: com.ning.ios27controlcenter`，`Name: iOS27控制中心`，`Version: 2.0.0`，`Author: Ning`，`Maintainer: Ning`，与旧版 CC18 互斥自动替换。
