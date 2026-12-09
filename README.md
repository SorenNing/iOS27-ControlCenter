# iOS27控制中心 (`com.ning.ios27controlcenter`) 2.0.7

面向 iOS 16–17 的完整 **iOS 27.3 (`24C5058a`) 液态玻璃控制中心**（双架构支持：`iphoneos-arm64` 普通无根版与 `iphoneos-arm64e` RootHide 版）。

## 核心特性
- **稳定原生多页控制中心内核**：完整保留原生下拉过渡、真实原生控制中心模块与滑杆交互、多页排布、自由编辑拖拽缩放（编辑缩放把手恢复原生精确位置）、实时预览控制项库、5 键连接卡片与中文原生设置集成。
- **全量 iOS 27.3 SF Symbols 8 图标体系（368 符号，单文件 8-bit Alpha 图集零解码直读）**：从本地 iOS 27.3 (`24C5058a`) 固件 `SFSymbols.framework`（`CoreGlyphs.bundle` + `CoreGlyphsPrivate.bundle`）全量提取并解码 368 个控制中心矢量符号（0 缺失），CI 阶段经 macOS 原生 `CoreSVG` 按光学留白比例光栅化并打包为单文件 `Symbols27/glyphs27.a8`（运行期 `mmap` 零 PNG 解码直读，同时使 368 套双字重符号体积下降约 72%），同步替换全部 65 个基线控制图标（原生 C `libz` 最优无损压缩并逐像素核同）；运行期 `C18Symbols27` 使用 4096 槽无锁 2-way 精确指针表与 `_dyld_register_func_for_add_image` 实时追踪，完整保留 CC18 调用方 `isSymbolImage`/`symbolConfiguration` 协同与动态尺寸接管。
- **严格复刻 iOS 27.3 原盘流体弹性物理与 G2 连续曲率圆角 (`C18GlassMath` / `C18GlassView` / `C18IOS27Experience`)**：
  - 按本地 iOS 27.3 (`24C5058a`) `ControlCenterUI` 反汇编常量（`CCUIInvokeSettings`、`CCUIFluidPagingSettings`、`CCUIStretchApplier`）直驱原生 `SBFFluidBehaviorSettings` + `+[UIView _animateUsingSpringBehavior:tracking:animations:completion:]`（`80..120Hz`、`highFrameRateReason = 0x1f0001`），仅对模块内容层 `_transformContainer` 施加面积守恒拉伸压缩（`±5%`）与扩散位移（翻页 `5pt` / 越界 `15pt`），零重捕整页 `CABackdropLayer`；
  - `C18GlassContinuousRectSDF` 采用精确 Voronoi 直线/圆弧法锥快路径 + 9 点 LUT 3 步牛顿迭代与深内区跳过，在 100% 逐字节保持 Apple G2 连续曲率光影精度的同时大幅降低边缘光栅 CPU 耗时；
  - 顶栏左上角 `+`（`_plus`）、右上角电源键（`_power`）与侧边分页活跃胶囊采用零模糊轻量半透明中性深灰（无乳白底、无外圈白边、零额外实时模糊开销）；保留通透液态玻璃缩放把手与全部现有视觉效果。
- **极限无损体积压缩 + 15 套 iOS 27.3 `.ca` 动态动画 + 27.3 CoreMaterial 样式集**：单文件 `glyphs27.a8` 合并 + 原生 C `libz` 逐像素核同无损 PNG 优化 + 非热点代码 `-Oz -Wl,-dead_strip` + 按扩展名/基名聚合 USTAR 排序 + LZMA2 `9e` `32MiB` 极限压缩；替换新版录屏 v3、低电量、静音、方向锁、镜像、深色外观、睡眠专注等；零 `backboardd` 液态玻璃引擎，覆盖安装后手动注销桌面即可生效。
- **包元数据**：`Package: com.ning.ios27controlcenter`，`Name: iOS27控制中心`，`Version: 2.0.7`，`Author: Ning`，`Maintainer: Ning`，与旧版 CC18 互斥自动替换。
