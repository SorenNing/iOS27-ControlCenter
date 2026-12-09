# iOS27控制中心 (`com.ning.ios27controlcenter`)

- **Version**: `2.0.8`
- **Author / Maintainer**: `Ning`
- **Architectures**: `iphoneos-arm64e` (RootHide) & `iphoneos-arm64` (Rootless), single-arch thinned Mach-O slices per package

## 2.0.8 变更摘要
1. **全包彻底重命名 `C27` / `ControlCenter27`（零 `C18` 残留）**：
   - 全部 17 个闭源预编译 Mach-O 二进制通过 `tools/patch_macho_c27.py` 等长安全改写字符串段、ObjC 元数据、符号表、`LC_ID_DYLIB` 与 ULEB128 导出树，不改动 `__TEXT,__text` 与 `arm64e` PAC 指针，并在 macOS CI 上严格重签验签；
   - 全部自研源码文件、类名、函数名、3 个自编译二进制（`C27ConnectivityFive.dylib`、`C27FourSettings.dylib`、`C27PowerHelper`）及全部目录/plist/bundle 同步重命名为 `C27*` / `ControlCenter27`。
2. **彻底移除卡顿流体弹簧与发热优化**：
   - 删净 `C27IOS27Experience.m` 中每帧 `scrollViewDidScroll:` 缩放与 `SBFFluidBehaviorSettings` 弹簧轰炸，恢复零模糊重建的原生 120Hz 顺滑体验；
   - `C27GlassHost.m` 低优先级整树重扫节流放宽至 `65ms`，降低静态/秒跳表态 CPU 唤醒；
   - 保留中性灰无白边顶栏 `+`/电源圆底、侧边活跃胶囊、原位通透缩放把手、编辑边框与 27.3 图标尺寸兜底。
3. **整包极限瘦身**：
   - 按目标架构单切片去肥（移除未用架构切片）；
   - `Symbols27` 升级为 4-bit 紧凑单文件 Alpha 图集（`glyphs27.a4`，内存与体积双减半）；
   - 彻底删除 Sileo 包图标与 `Icon:` 字段；
   - 语言资源仅保留中文（`zh_CN`/`zh_HK`/`zh_TW`/`zh-Hans`），删除其余 53 种外语 `.lproj` 与 `Strings.plist` 键值；
   - 清除 `.ca` 内 14 个未被引用的 `.eps`/`.ai` 设计源文件。
