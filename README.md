# iOS27控制中心 (`com.ning.ios27controlcenter`) 2.0.3

面向 iOS 16–17 的完整 **iOS 27.3 (`24C5058a`) 液态玻璃控制中心**（双架构支持：`iphoneos-arm64` 普通无根版与 `iphoneos-arm64e` RootHide 版）。

## 核心特性
- **稳定原生多页控制中心内核**：完整保留原生下拉过渡、真实原生控制中心模块与滑杆交互、多页排布、自由编辑拖拽缩放、实时预览控制项库、5 键连接卡片与中文原生设置集成。
- **全量 iOS 27.3 SF Symbols 8 图标体系（368 符号，无锁低开销）**：从本地 iOS 27.3 (`24C5058a`) 固件 `SFSymbols.framework`（`CoreGlyphs.bundle` + `CoreGlyphsPrivate.bundle`）全量提取并解码 368 个控制中心矢量符号（0 缺失），CI 阶段经 macOS 原生 `CoreSVG` 按光学留白比例光栅化替换全部 65 个基线控制图标；运行期 `C18Symbols27` 引入 4096-bit 无锁原子指针布隆过滤（99%+ 非控制中心图像 ~2ns 直通零锁）、配置解析缓存与 8-bit 标准色域模板纹理（显存与带宽减半），完整保留 CC18 调用方 `isSymbolImage`/`symbolConfiguration` 协同与动态尺寸接管。
- **原生 120Hz iOS 27.3 流体弹性物理与双顶栏玻璃底托 (`C18IOS27Experience`)**：
  - 严格对齐 27.3 `CCUIFluidPagingSettings` 参数（翻页 `0.70 / 0.40`、落定 `0.80 / 0.50`、拉伸 `0.75 / 0.35`、`quantum = 0.01` 量化防抖、`5pt` 纯平移模块扩散、`24pt` 橡皮筋），采用 Render Server 硬件级 `80–120Hz` `CASpringAnimation` 与页面级单一容器拉伸（避免逐帧缩放 25 个模块导致 `CABackdropLayer` 反复重绘卡顿发热）；
  - 恢复**左上角 `+`（`_plus`）与右上角电源键（`_power`）**对称 34×34pt 圆形液态玻璃底托，与侧边分页活跃胶囊共享同一 `C18GlassChrome.L0` 模糊捕获组（零额外 GPU 捕获开销），不动编辑态底部 `+ 添加控制` 按钮；
  - 缓存全部类指针与 `ptrdiff_t` 成员变量偏移（零热路径反射查找）并全链路脏检查，保留通透液态玻璃缩放把手与全部现有视觉效果。
- **15 套 iOS 27.3 更新版 `.ca` 动态动画 + 27.3 CoreMaterial 样式集**：替换新版录屏 v3、低电量、静音、方向锁、镜像、深色外观、睡眠专注等（其余 44 套 `.ca` 与 27.3 原盘逐字节一致）；零 `backboardd` 液态玻璃引擎，覆盖安装后手动注销桌面即可生效。
- **包元数据**：`Package: com.ning.ios27controlcenter`，`Name: iOS27控制中心`，`Version: 2.0.3`，`Author: Ning`，`Maintainer: Ning`，与旧版 CC18 互斥自动替换。
