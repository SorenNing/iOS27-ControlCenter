# iOS27控制中心 (`com.ning.ios27controlcenter`) 2.0.6

面向 iOS 16–17 的完整 **iOS 27.3 (`24C5058a`) 液态玻璃控制中心**（双架构支持：`iphoneos-arm64` 普通无根版与 `iphoneos-arm64e` RootHide 版）。

## 核心特性
- **稳定原生多页控制中心内核**：完整保留原生下拉过渡、真实原生控制中心模块与滑杆交互、多页排布、自由编辑拖拽缩放、实时预览控制项库、5 键连接卡片与中文原生设置集成。
- **全量 iOS 27.3 SF Symbols 8 图标体系（368 符号，低开销精确表）**：从本地 iOS 27.3 (`24C5058a`) 固件 `SFSymbols.framework`（`CoreGlyphs.bundle` + `CoreGlyphsPrivate.bundle`）全量提取并解码 368 个控制中心矢量符号（0 缺失），CI 阶段经 macOS 原生 `CoreSVG` 按光学留白比例光栅化替换全部 65 个基线控制图标；运行期 `C18Symbols27` 使用不饱和 512 槽无锁 2-way 精确指针表（`~1ns` 直通）、裁剪冗余全局 Hook（25 → 17）、配置解析缓存与 8-bit 标准色域模板纹理，完整保留 CC18 调用方 `isSymbolImage`/`symbolConfiguration` 协同与动态尺寸接管。
- **iOS 27.3 G2 连续曲率圆角与轻量视觉适配 (`C18GlassMath` / `C18GlassView` / `C18IOS27Experience`)**：
  - `C18GlassContinuousRectSDF` 采用精确 Voronoi 直线/圆弧法锥快路径 + 9 点 LUT 3 步牛顿迭代与深内区跳过，在 100% 逐字节保持 Apple G2 连续曲率光影精度的同时大幅降低边缘光栅 CPU 耗时；
  - 顶栏左上角 `+`（`_plus`）、右上角电源键（`_power`）与侧边分页活跃胶囊采用零模糊轻量半透明中性深灰（无乳白底、无外圈白边、零额外实时模糊开销）；
  - 完全移除全部自定义弹性/弹簧/翻页波浪/过拉/按压回弹钩子，彻底还原原生跟手滚动与零额外开销；保留通透液态玻璃缩放把手与全部现有视觉效果。
- **15 套 iOS 27.3 更新版 `.ca` 动态动画 + 27.3 CoreMaterial 样式集**：替换新版录屏 v3、低电量、静音、方向锁、镜像、深色外观、睡眠专注等（其余 44 套 `.ca` 与 27.3 原盘逐字节一致）；零 `backboardd` 液态玻璃引擎，覆盖安装后手动注销桌面即可生效。
- **包元数据**：`Package: com.ning.ios27controlcenter`，`Name: iOS27控制中心`，`Version: 2.0.6`，`Author: Ning`，`Maintainer: Ning`，与旧版 CC18 互斥自动替换。
