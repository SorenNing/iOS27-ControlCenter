# iOS27控制中心 (`com.ning.ios27controlcenter` v1.0.0)

基于 iOS 27.3 (`24C5058a`) 固件反汇编参数与官方图标/动画资源，在 iOS 17 上完整重建整套控制中心体验（**纯原生 `MTMaterialView` 磨砂质感，零自定义玻璃着色器，零 `backboardd` 注入**）。

## 核心特性
- **全页彻底接管（含 ❤️ 常用页）**：完整替换原生单页布局，统一由 4×8 多页网格引擎驱动（❤️ 常用、🎵 媒体、📡 连接、自定义页及编辑态自动空白尾页）。
- **真系统模块 + 第三方越狱模块托管**：通过 `CCSModuleRepository` / `CCUIModuleCollectionViewController` 托管设备全部系统与第三方 `CCUIContentModuleContainerViewController`，保留真实图标、`.ca` 动画、亮度/音量滑杆与原生展开菜单。
- **27.3 独立无线控制页**：飞行模式、隔空投送、无线局域网、蜂窝数据、蓝牙、个人热点、VPN 全部支持独立 `1×1` / `2×1` / `4×1` / `2×2` 摆放与缩放，实时显示 SSID / 已连设备 / 隔空模式并支持长按快捷菜单。
- **完整编辑、拖拽换位、跨页拖放与弧形缩放把手**：按 27.3 反汇编参数实现脉冲空位网格、实时碰撞挤压重排、橡皮筋超拉回弹、触感反馈与自动持久化。
- **完整控制项库（Control Gallery）**：支持中英文实时搜索、按类别展示全设备系统与第三方控制项并一键添加。
- **纯 SpringBoard 注入**：不含 `backboardd` 动态库，仅需 Respring 生效，不增加 GPU 玻璃着色开销。

- **Author / Maintainer**: `Ning`
