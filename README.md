# ksu-tproxy

KernelSU 透明代理模块 + KSU WebUI + COUI Android 控制 App。

Releases：https://github.com/liuqi176/ksu-tproxy/releases

## 组成

- **module/**：Android arm64-v8a KernelSU 模块
  - 内嵌 **mihomo v1.19.35** 低内存构建（`with_low_memory`，裁剪未使用 outbound）和 **Concord v0.1.0 Rust Android 独立核心**；默认优先使用 `bin/concord`，删除或重命名 `bin/concord` 即回退 `bin/mihomo`，也可用 `KSU_TP_CORE=mihomo` 覆盖
  - TCP `REDIRECT :7892`、UDP `TPROXY :7893`、DNS `:1053`
  - 代理规则显式排除 UID 0（核心自身流量），配置不写 `routing-mark`，避免 Android 移动数据下 `SO_MARK` 破坏默认网络路由；Wi-Fi 与移动数据均可透明代理
  - 默认复用 FlClash `config.yaml`，支持自有 Clash YAML 订阅与定时更新
  - 内置 WebUI：状态、开关、`rule/global/direct` 模式、订阅更新/移除、定时更新、应用代理黑白名单、重启核心、日志；应用列表常驻 DOM + 事件委托，搜索和勾选不重建节点；运行日志支持手动清空与定时清理；应用列表枚举所有用户的 UID 实例（含分身/多开），规则按 `pm list users` 动态覆盖各用户 UID 区间；节点页可查看当前节点组、测速并勾选切换节点，用户选中的节点持久化并在重启/订阅更新后恢复；健康检查统一使用 HTTPS 避免误判节点
- **app/**：Jetpack Compose + COUI 2.2.0 控制 App
  - 通过 `su -c` 调用 `/data/adb/modules/ksu-tproxy/scripts/tproxy.sh`
  - 控制中心磁贴：显示透明代理运行状态，点击切换启用/停用，长按打开 KSU WebUI 的透明代理页面
  - 应用代理控制页：跟随订阅 / 黑名单 / 白名单，读取全部应用 UID 实例（含分身/多开），支持“显示系统应用”开关
  - 订阅节点页：读取当前订阅的节点组，展示每个节点延迟，测速全部节点并勾选切换
  - 运行状态区仅“启用透明代理”可交互，守护服务 / 代理核心 / iptables 规则 / 配置来源 / 订阅更新时间均为只读展示
  - 运行日志卡片：显示日志大小、定时清理周期与下次清理时间，可清空日志或切换定时清理周期
  - 首次使用请在 KernelSU 管理器 → 超级用户 中手动授予本应用 root

## 安装

- 模块：下载 `ksu-tproxy-v1.1.22.zip` → KernelSU 管理器 → 模块 → 从本地安装 → 重启
- 控制 App：安装 `ksu-tproxy-control.apk`（release 构建，debug 签名）
- 重启后在 KernelSU 管理器模块页或 KSU WebUI 打开「透明代理」

## 常用命令

```sh
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh get-status
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh enable
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh disable
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh restart
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh update-subscription 'https://example.com/clash.yaml'
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh remove-subscription
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh set-subscription-interval 21600
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh set-mode rule
```

状态目录：`/data/adb/ksu-tproxy/`（`config.yaml`、`subscription.yaml`、`subscription_url`、`subscription_time`、`subscription_interval`、`mode`、`tproxy.log`）。

## 构建

```sh
# 模块（需要 git、go、python3、sha256sum）
cd module
./build_mihomo_lowmem.sh
./build_concord_android.sh
./build.sh /tmp/ksu-tproxy-v1.1.22.zip

# 控制 App（JDK 17、Android SDK Platform 37、Gradle wrapper 9.3.1）
cd app
./gradlew :app:assembleDebug
```

`build_mihomo_lowmem.sh` 从 `MetaCubeX/mihomo` `v1.19.35` 构建 Android arm64 低内存二进制（Go 1.22.2，build tags：`with_gvisor with_low_memory no_tailscale no_zerotier no_easytier no_fake_tcp`）；`build.sh` 校验二进制 sha256 后打包。完整构建参数见脚本内注释。

`build_concord_android.sh` 从 `concord-net/concord` 提交 `3eb1c48768551095ed85057169bfd1ab760c0261` 构建 Android arm64 独立 `concord`（Rust 1.100.0、`aarch64-linux-android` target、Android NDK r27c、宿主 clang/lld 18、cmake/make/perl/protoc）。脚本生成 NDK 编译器包装器并让 `boring-sys` 使用它们，产物连同 NDK 的 `libc++_shared.so` 复制到 `module/bin/`；模块脚本启动 Concord 时设置 `LD_LIBRARY_PATH`，并生成 `geoip.metadb` 别名供 Concord 读取。

## 致谢

感谢以下开源项目与工具（完整许可证和版本见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)）：

- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) — 透明代理核心（MIT）；模块发布包含基于 `v1.19.35` 源码自编译的 Android arm64 低内存二进制
- [Go](https://go.dev/) — mihomo 二进制内嵌的 Go 运行时与标准库（BSD-3-Clause）
- [concord-net/concord](https://github.com/concord-net/concord) — Android Rust 代理核心（GPL-3.0-or-later）；发布包内为 `v0.1.0`（提交 `3eb1c48`）自编译 Android arm64 独立可执行文件
- [Rust](https://www.rust-lang.org/) — Concord 二进制内嵌的 Rust 标准库（MIT OR Apache-2.0）
- [suqi8/coui](https://github.com/suqi8/coui) — 控制 App UI 组件库（Apache-2.0）
- AndroidX / Jetpack Compose（Apache-2.0）
- Kotlin / kotlinx-coroutines（Apache-2.0）
- material-kolor / material-color-utilities（Apache-2.0）

## 许可证

本仓库代码以 **GPL-3.0** 发布，见 [LICENSE](LICENSE)。第三方组件遵守其各自许可证；mihomo 二进制为 MIT 许可，源码见 https://github.com/MetaCubeX/mihomo 。

## 更新记录

完整 Changelog 见 [Releases](https://github.com/liuqi176/ksu-tproxy/releases)。
