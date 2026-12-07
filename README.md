# iOS27控制中心 (`com.ning.ios27controlcenter`)

完全自包含的 iOS 27.3 控制中心移植插件（适配 iOS 16/17，`arm64` 普通无根与 `arm64e` RootHide 双架构，零外部插件依赖）。

## 核心架构与低发热 120Hz 液态玻璃方案

所有物理参数、背景配方与光学默认曲线均直接提取自本地 `iPhone16,2_27.3_24C5058a_Restore.ipsw` 固件：

1. **单遍低耗 Metal 液态玻璃引擎（`backboard/CC27Backboard.dylib`）**
   - **零额外模糊 Pass**：全屏背景遵循 27.3 原生 `modulesBackgroundSheer.descendantrecipe`（`backdropScale = 0.25`、`blurRadius = 10`、`saturation = 1.45`），模块着色器在单遍片元着色中完成连续方圆/真圆弧胶囊解析 SDF（0 纹理采样）、27.3 边缘凸透镜折射、边缘限定 3-tap 棱镜色散（中心平区 1-tap）、4-tap 旋角微磨砂、Rec.709 自适应暗部托底与白底防过曝、双瓣菲涅尔亮边高光及 `DarkSpecular` 轮廓接触投影（零离屏阴影 Pass）。
   - **64 槽无锁原子路由表**：`backboardd` 热路径零 `os_unfair_lock` 锁竞争，系统其余 `gaussianBlur` 流量纳秒级直通。
   - **CI 预编译 `.metallib` 嵌入**：零运行期 Shader 编译卡顿，同时保留源码回退与 `MTLTextureUsageUnknown (0)` 兼容。
   - **60 秒 3 次崩溃安全模式自保护**：异常时自动退回原生材质，不引发反复黑屏。

2. **SpringBoard 零轮询前端与 27.3 完整交互（`frontend/CC27SpringBoard.dylib`）**
   - **原生 `CABackdropLayer` 可逆暂停**：液态玻璃在线时自动暂停被遮挡的 ~20+ 个原生 `MTMaterialView` 模糊层，显著降低发热与录屏掉帧；关闭总开关时完整还原。
   - **共享 `CABackdropLayer` 背景捕获组（`CC27Grid.L0`）**：同平面网格模块共享背景采样，展开或拖动前自动解绑独立采样。
   - **发热 / 录屏自动降档器**：监听 `NSProcessInfoThermalStateDidChangeNotification` 与 `UIScreenCapturedDidChangeNotification`，高热或录屏时自动降档至 `0.35x` 无色散节能档，恢复后自动升回。
   - **27.3 控制中心体验**：全屏 `modulesBackgroundSheer` + 顶部 `controlCenterFeatherBlur`、滑杆零延迟真圆弧 `CALayer` 白填充蒙版（`2/3 pt` 内缩）、顶栏 `+` 控件画廊与长按电源键、右侧多页页标（常用 / 连接 / 快捷）、独立连接与工具控制项、编辑模式 3.0pt 呼吸框与弧形缩放把手（`1×1` / `2×1` / `1×2` / `2×2` / `4×2` / `2×4`）。

3. **打包自带的 27.3 原生资产（`resources/CC27Assets.bundle`）**
   - 12 份 27.3 原生 `CoreMaterial` / `SpringBoardFoundation` / `ControlCenterUI` 配方与默认模块清单。
   - 8 套 27.3 原生控制中心 `.ca` 核心动画（亮度、深浅色、低电量、静音、方向锁定、计时器、录屏、听歌识曲）。

## 安装与维护说明
- 仅依赖 `mobilesubstrate` 与 `preferenceloader`，无需额外安装 `LiquidGlassEngine` 或其他插件。
- 因包含 `backboardd` 液态玻璃渲染引擎，首次安装或更新版本后需手动执行一次 **重启用户空间（Userspace Reboot）** 以加载新渲染器（在重启用户空间之前，前端会自动降级为柔和原生磨砂 + 亮边，不会白屏或无显示）。
- 作者：`Ning`
