# ksu-tproxy

KernelSU 透明代理模块 + KSU WebUI + COUI Android 控制 App。

项目主页：https://github.com/liuqi176/ksu-tproxy

## 组成

- `module/`：KernelSU 模块（Android arm64-v8a）
  - 内嵌 **mihomo v1.19.35 低内存构建**（`with_low_memory`，裁剪未使用的 outbound），由模块开机时拉起独立核心；
  - TCP `REDIRECT :7892`、UDP `TPROXY :7893`、DNS `:1053`；`ip rule fwmark 0x1e2` → table `100`；
  - 复用 `com.follow.clash` 的 `config.yaml` 作为默认配置，也支持模块自有订阅 `subscription.yaml`；
  - 带 `webroot/index.html`，安装后在 KernelSU 管理器 / KSU WebUI 中打开；
  - WebUI 可查看状态、启用/停用、切换规则/全局/直连模式、更新/移除 Clash YAML 订阅、设置定时更新、重启核心、查看日志。
- `app/`：Android 控制 App（Jetpack Compose + **COUI 2.1.0**）
  - 透明代理开关、规则/全局/直连模式切换、状态、订阅更新/移除、重启核心、日志；
  - 通过 `su -c` 调用 `/data/adb/modules/ksu-tproxy/scripts/tproxy.sh`；
  - 首次操作时由 KernelSU 弹出 root 授权。

## 功能与数据流

| 流量 | 路径 |
|---|---|
| TCP（默认 UID 0–19999，排除 FlClash UID 10222 与 mihomo 自身 mark 0x1000000） | `nat OUTPUT` → `REDIRECT :7892` → mihomo redir |
| UDP（同上） | `mangle OUTPUT` mark `0x1e2` → `ip rule fwmark 0x1e2 lookup 100` → table 100 `local default dev lo` → `mangle PREROUTING` TPROXY `:7893` |
| DNS（TCP/UDP 53，覆盖 netd UID 0） | `nat OUTPUT` → `REDIRECT :1053` → mihomo fake-ip DNS；DNS 回复 `sport 1053` 与 mihomo 自身 mark `0x1000000` 做 RETURN 防回环 |
| 私网 / 回环 / 组播 / 广播 | 各链 RETURN |
| 应用 IPv6 | `ip6tables` REJECT，回退 IPv4（FlClash 配置默认 `ipv6: false`） |

订阅更新流程：`curl -fsSL` 下载（UA `ClashMeta/1.19.35`）→ 检查 `proxies:` / `proxy-groups:` / `proxy-providers:` → `gen_config.awk` 强制端口、DNS、routing-mark 16777216、关闭 tun → `mihomo -t` 校验 → 原子替换并重启核心；失败保留旧配置。

定时更新默认开启，间隔 `21600` 秒（6 小时），由模块守护服务在后台检查。到期后自动下载、校验并替换订阅；失败不覆盖旧订阅，15 分钟后重试。间隔保存在 `/data/adb/ksu-tproxy/subscription_interval`，写入 `0` 可关闭。

代理模式保存在 `/data/adb/ksu-tproxy/mode`（`rule` / `global` / `direct`），生成配置时始终覆盖订阅里的 `mode:` 字段，切换时重启核心并立即生效。

## 下载 / 安装

### 模块

- Release：https://github.com/liuqi176/ksu-tproxy/releases
- 文件：`ksu-tproxy-v1.1.7.zip`
- 安装：KernelSU 管理器 → 模块 → 从本地安装 → 选择 zip → 重启。
- 重启后在 KernelSU 管理器模块页或 KSU WebUI App 打开「透明代理」WebUI。

### 控制 App

- 文件：`ksu-tproxy-control.apk`（debug 签名）
- 安装：`adb install -r ksu-tproxy-control.apk` 或手机直接安装。
- 首次操作请允许 KernelSU root 授权。

## 模块命令

```sh
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh get-status
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh enable
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh disable
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh restart
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh update-subscription 'https://example.com/clash.yaml'
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh remove-subscription
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh set-subscription-interval 21600
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh set-subscription-interval off
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh set-mode rule
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh set-mode global
sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh set-mode direct
```

状态目录：`/data/adb/ksu-tproxy/`（`config.yaml`、`tproxy.log`、`subscription.yaml`、`subscription_url`、`subscription_time`、`subscription_interval`、`mode`）。

## 构建

### 模块

```sh
cd module
./build_mihomo_lowmem.sh
./build.sh /tmp/ksu-tproxy-v1.1.7.zip
```

`build_mihomo_lowmem.sh` 需要 `git`、`go` 和网络；从 `MetaCubeX/mihomo` `v1.19.35` 源码构建 Android arm64 二进制，构建标签为 `with_gvisor with_low_memory no_tailscale no_zerotier no_easytier no_fake_tcp`，固定 `BUILD_TIME=2026-12-15T14:00:00Z`，Go 版本 `1.22.2`（脚本使用 `GOTOOLCHAIN=go1.22.2`）。产物 `bin/mihomo` 大小 `42,139,952` 字节，sha256 为 `a0879a9cd81da58a2096ad1490c03091d1c8fb085358d69868271d96e9d0da38`。

`build.sh` 需要 `sha256sum`、`python3`，并校验上面的低内存二进制 sha256；缺少 `bin/mihomo` 时会自动调用 `build_mihomo_lowmem.sh`；zip 内含 `webroot/index.html`。

### 控制 App

要求：JDK 17、Android SDK Platform 37（COUI 2.1.0 的 AAR 要求 `compileSdk 37`）、Gradle wrapper 9.3.1；网络可访问 Google Maven / Maven Central（或使用镜像）。

```sh
cd app
./gradlew :app:assembleDebug
```

产物：`app/build/outputs/apk/debug/app-debug.apk`。

ARM64 主机上若 Android SDK 的 `aapt2` 不可执行，可传入自备 aapt2：

```sh
./gradlew :app:assembleDebug -Pandroid.aapt2FromMavenOverride=/path/to/aapt2
```

本仓库使用 AGP 9.1.1；为复用现有 `org.jetbrains.kotlin.android` 2.4.10 配置，`gradle.properties` 设置了 `android.builtInKotlin=false` 与 `android.newDsl=false`。

## 致谢 / Third-Party

感谢所有上游项目，完整列表、许可证和链接见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。特别感谢：

- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) — 内核级透明代理核心（MIT）。Releases 中的模块 zip 内含基于 `v1.19.35` 源码自编译的 Android arm64-v8a 低内存二进制（`with_gvisor with_low_memory no_tailscale no_zerotier no_easytier no_fake_tcp`，`42,139,952` 字节，sha256 `a0879a9cd81da58a2096ad1490c03091d1c8fb085358d69868271d96e9d0da38`）；对应源码见上游仓库。
- [Go](https://go.dev/) — 上述 mihomo 二进制内嵌 Go 运行时与标准库（BSD-3-Clause）；构建版本 `go1.22.2`。
- [suqi8/coui](https://github.com/suqi8/coui) — 控制 App 的 ColorOS 风格 UI 组件库（Apache-2.0）。
- [tiann/KernelSU](https://github.com/tiann/KernelSU) — 模块机制与 WebUI `ksu.exec` 接口（GPL-3.0）。
- [FlClash](https://github.com/concord-net/FlClash) — 默认配置格式兼容来源（GPL-3.0）。
- AndroidX / Jetpack Compose、Kotlin、Gradle、Android Gradle Plugin 以及 material-kolor。

## 许可证

本仓库代码以 **GPL-3.0** 发布，见 [LICENSE](LICENSE)。第三方组件遵守其各自许可证；mihomo 二进制为 MIT 许可，源码见 https://github.com/MetaCubeX/mihomo 。

## Changelog

### v1.1.7
- Optimize WebUI status polling: pause when the page is hidden, reduce the background interval from `10s` to `30s`, guard against overlapping status calls, and skip DOM repaint when status JSON is unchanged.
- Reduce `get-status` cost from roughly `350-450ms` to `80-260ms` (measured on device: `80-96ms` warm, `199-261ms` during WebUI polling) by replacing 8 separate `iptables -C` checks with one `iptables-save` + one `ip6tables-save` pass, reading mode/interval/URL/time with shell builtins, and avoiding external `tr`/`sed` in the JSON hot path.
- `rules_present` still verifies all TPROXY, DNS and IPv6 DNS-exception rules before reporting `rules=1`.

### v1.1.6
- Allow IPv6 DNS queries (UDP/TCP 53) through before the IPv6 rejection rule. Android `netd` uses IPv6 DNS servers on dual-stack Wi-Fi/cellular networks; rejecting them caused DNS lookup failures and slow/broken network access.
- `rules_present` now checks the IPv6 DNS exceptions, so an existing rule set missing them is repaired automatically on service start.

### v1.1.5
- Replace the bundled mihomo binary with a low-memory Android arm64 build: `with_low_memory`, plus `no_tailscale`, `no_zerotier`, `no_easytier`, `no_fake_tcp`.
- Binary size reduced from `64,060,568` bytes to `42,139,952` bytes (~34%); built from `MetaCubeX/mihomo` tag `v1.19.35` with Go 1.22.2 and validated with `mihomo -t` against the current subscription config.
- Add `build_mihomo_lowmem.sh` and pin the new sha256 in `build.sh`; update `THIRD_PARTY_NOTICES.md` with the custom build details and Go runtime acknowledgement.

### v1.1.4
- Add persisted mihomo proxy mode switching: `rule` / `global` / `direct`, via `set-mode` command, KSU WebUI buttons, and the COUI control app.
- `gen_config.awk` now rewrites the `mode:` field from the selected mode during config generation, so subscription updates keep the chosen mode.
- `get-status` exposes `mode`; the service config signature includes the mode and switching regenerates config and restarts the core.
- Control app bumped to 1.1.4 (versionCode 2) and installed on device.

### v1.1.3
- Add scheduled subscription refresh in the service loop. Default interval is `21600` seconds (6 hours); successful refresh atomically replaces the subscription and restarts the core, failures keep the previous config and retry after 900 seconds.
- Add `set-subscription-interval <seconds|off>` command and WebUI controls. `get-status` exposes `subscription_interval` and `subscription_next`.
- Serialize manual and scheduled subscription updates with a lock; temporary files are per-process to avoid collisions.

### v1.1.2
- Subscription downloads now send the ClashMeta User-Agent (`ClashMeta/1.19.35`), so subscription endpoints return Clash YAML instead of raw VLESS base64.
- `gen_config.awk` now detects the existing DNS/TUN child indentation and inserts `listen: 127.0.0.1:1053` / `enable: false` at the same level, fixing 4-space and 2-space subscription YAML alike.
- Subscription update validated end-to-end on Android: download, YAML transform, `mihomo -t`, core restart, and rule application all pass.

### v1.1.1
- Fix `SIGBUS` crash in mihomo's GEOIP/GeoSite lookup when FlClash rewrites its config: geo databases are copied to a temporary file, verified, and atomically renamed instead of overwriting the mmap'd file in place.
- Same atomic geo sync used by subscription validation.
- Mobile data (cellular) routing verified with `routing-mark: 0x1000000（16777216）` on `rmnet_data2`; default UID bypass and IPv6 fallback work on cellular networks.

### v1.1.0
- Add KSU WebUI (`webroot/index.html`): status, enable/disable, subscription update/remove, core restart, log.
- Add subscription support (`/data/adb/ksu-tproxy/subscription.yaml`) with `mihomo -t` validation and FlClash fallback.
- Add COUI Android control app.
