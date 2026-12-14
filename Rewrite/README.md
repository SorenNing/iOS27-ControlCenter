# 2.0.23 核心源码替换工作区

行为基准：`920efa7061d27dfbd760523d0825be0ee55d5f42`。只替换四个无源码的核心实现；本仓库已有液态玻璃、图标、动画、五槽连接、设置开关等源码不改。本阶段只新增 `Rewrite/`；正式构建入口、包版本、两份 Vendor 输入维持原样。不改 11 个内置 bundle、7 个第三方 bundle 或独立辅助程序。

| 原包核心 | 当前实现 | 还没验证或实现 |
| --- | --- | --- |
| `ControlCenter27Modules.dylib` | `Modules/C27ModuleRepository.m` 重写注册目录、允许清单、SpringBoard 的 Ping My Watch 可见性例外；独立构建入口可对这一库做一换一，不改变包内其余模块注册。 | macOS 链接/签名及 iOS 16/17 双环境的注册顺序、Preferences/CCSupport 共存。 |
| `ControlCenter27.dylib` | `Shell/C27ShellGrid.h` 重写坐标换算、网格范围及碰撞。 | 布局存档、默认布局、分页、拖拽挤位、跨页、编辑、展开等实际控制中心宿主仍依赖原库；网格代码没有接入运行时。 |
| `ControlCenter27Settings.dylib` | `Settings/C27LayoutSettingsActions.*` 保留向主进程发出重置请求的协议；不由设置进程直接写布局。 | 原页提示、App 内访问、重置按钮及模块列表路由的完整等效替换。已有 `Settings/C27SettingsBridge.m` 与 `Settings/C27EnableControl.m` 原样保留。 |
| `ControlCenter27Favorite.dylib` | 静态核实是 `ru.yandex.mobile.music`（Yandex Music）的 17.0.x 专用兼容桥，不是控制中心里的收藏图标资源。 | 未替换或删除；不能仅凭过滤进程不含 SpringBoard 就认定可删除。需用已支持 App/系统组合确认原行为，再决定兼容策略。 |

## 静态依据

下列均为普通无根基准 arm64 切片的文件虚拟地址，不是真机地址。Vendor 输入由既有 `tools/package.py:BASELINES` 锁定 SHA256；可用 `llvm-objdump --macho --arch=arm64 --disassemble` 与 `--section=__objc_methname` 交叉复查。

- Modules：构造器 `0x4000` 查 major、`hw.machine` 和原域的 `Enabled`；装载回调 `0x413c` 开始查 `CCSModuleRepository`；两个类方法和一个实例方法的实现分别起于 `0x41f4`、`0x429c`、`0x4504`。仅追加模块目录，扫描对应 `Info.plist`，不替换目录或原允许清单。过滤仅向 SpringBoard 的原返回值补回 `com.apple.PingMyWatchControlCenterUI`，保持 NSArray/NSSet，不在设置进程注入例外。原 RootHide 版使用自己的逻辑根解析（arm64e `0x47bc`），候选改为以加载路径定位当前根目录，必须真机比对。
- 主核心：`0x3bba0`／`0x3bbc4` 是一基坐标与零基线性索引的转换；`0x3bbf4` 起是矩形交集。候选对不合法/越界坐标额外拒绝，不声称复刻异常输入。布局实际保存函数 `0x54bd8` 路径为 `CC27ControlsIconState.plist`（打包后的名称），经 plist 二进制格式、原子写入；`0x546b8` 起构造 `version`、`iconLists`、`fixedLocations`。嵌套结构和迁移尚不据此写回。现有外观钩子依赖 `C27Shell`、`C27ModuleView`、`C27ConnectivityView` 等运行时接口，不能光删主库。
- Settings：`0x4368` 起组合 specifiers，`0x4800` 起写入实际控制器 `_specifiers`；`0x496c` 发出 Darwin 重置通知，主核心 `0x5fa8` 在主队列订阅。原设置提示 `.ca` 资源已被正式裁剪，不应为重写任意补回。
- Favorite：filter 只有 Yandex Music；`0x4050` 同时判断 major 17、minor 0；`0x4154` 解析 `_availability_version_check`，`0x421c` 后按调用镜像范围判断。未把它误当成几何动画，也未以空实现替代。

## 本地校验与候选入口

运行（不出包）：

```sh
python3 tools/check_source.py
python3 Rewrite/Modules/verify_repository.py
python3 Rewrite/Modules/test_candidate.py
cc -std=c11 -O2 -Wall -Wextra -Werror Rewrite/Shell/test_grid.c -o /tmp/c27-grid-test
/tmp/c27-grid-test
```

`verify_repository.py` 比对两架构基准、注入清单、11 个模块注册和实际 `__TEXT,__text` SHA256；拒绝改名／裁切后重用旧代码。摘要检查用来防止由现有打包流程回填旧库，不宣称它能判定任意二进制的来源。`test_candidate.py` 使用非运行态合成夹具，不产生 deb。

`package_candidate.py` 是单独的 macOS 入口，只用于显式批准的候选构建：在独立干净工作树，根据现有工作流先准备 `C27ConnectivityFive`、`C27FourSettings`、`C27PowerHelper` 和 glyph 产物，**跳过现有的 prepare/package/verify 三步**，然后显式运行 `python3 Rewrite/Modules/package_candidate.py`。候选版号后缀为 `+repository1`。旧模块库从待准备清单中剔除，同路径置入源码产物，门禁验证该位置没有第二份库、所有内部模块保留、真正双切片/单切片符合各架构，以及正式验包仍通过。不改正式工作流、不自动触发 CI、不发布。

## 移除前的验收

至少对 iOS 16 与 17，普通无根 / RootHide，分别做同配置的 2.0.23 A/B：11 个模块可发现与可用、第三方模块无变化、Preferences 不崩溃、禁用后不注入注册逻辑、编辑后保存/重启恢复、重置归位、翻页/长按/展开及玻璃光影一致。任何一项未过都继续保留对应旧库在正式包中。当前没有真实候选包或真机结果；正式包仍依赖四个旧核心。
