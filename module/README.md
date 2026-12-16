# ksu-tproxy

KernelSU 透明代理模块 + KSU WebUI + COUI Android 控制 App。

Releases：https://github.com/liuqi176/ksu-tproxy/releases

## 组成

- **module/**：Android arm64-v8a KernelSU 模块
  - 内嵌 **mihomo v1.19.35** 低内存构建（`with_low_memory`，裁剪未使用 outbound）
  - TCP `REDIRECT :7892`、UDP `TPROXY :7893`、DNS `:1053`
  - 默认复用 FlClash `config.yaml`，支持自有 Clash YAML 订阅与定时更新
  - 内置 WebUI：状态、开关、`rule/global/direct` 模式、订阅更新/移除、定时更新、重启核心、日志
- **app/**：Jetpack Compose + COUI 2.1.0 控制 App
  - 通过 `su -c` 调用 `/data/adb/modules/ksu-tproxy/scripts/tproxy.sh`
  - 首次操作时由 KernelSU 弹出 root 授权

## 安装

- 模块：下载 `ksu-tproxy-v1.1.7.zip` → KernelSU 管理器 → 模块 → 从本地安装 → 重启
- 控制 App：安装 `ksu-tproxy-control.apk`（debug 签名）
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
./build.sh /tmp/ksu-tproxy-v1.1.7.zip

# 控制 App（JDK 17、Android SDK Platform 37、Gradle wrapper 9.3.1）
cd app
./gradlew :app:assembleDebug
```

`build_mihomo_lowmem.sh` 从 `MetaCubeX/mihomo` `v1.19.35` 构建 Android arm64 低内存二进制（Go 1.22.2，build tags：`with_gvisor with_low_memory no_tailscale no_zerotier no_easytier no_fake_tcp`）；`build.sh` 校验二进制 sha256 后打包。完整构建参数见脚本内注释。

## 致谢

感谢以下开源项目与工具（完整许可证和版本见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)）：

- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) — 透明代理核心（MIT）；模块发布包含基于 `v1.19.35` 源码自编译的 Android arm64 低内存二进制
- [Go](https://go.dev/) — mihomo 二进制内嵌的 Go 运行时与标准库（BSD-3-Clause）
- [tiann/KernelSU](https://github.com/tiann/KernelSU) — 模块机制、WebUI 与 `ksu.exec` 接口（GPL-3.0）
- [KernelSU WebUI JS API](https://www.npmjs.com/package/kernelsu) — WebUI `ksu.exec` 调用方式参考
- [concord-net/FlClash](https://github.com/concord-net/FlClash) — 默认 `config.yaml` 兼容来源（GPL-3.0）
- [suqi8/coui](https://github.com/suqi8/coui) — 控制 App UI 组件库（Apache-2.0）
- AndroidX / Jetpack Compose（Apache-2.0）
- Kotlin / kotlinx-coroutines（Apache-2.0）
- Gradle / Android Gradle Plugin（Apache-2.0）
- material-kolor / material-color-utilities（Apache-2.0）

## 许可证

本仓库代码以 **GPL-3.0** 发布，见 [LICENSE](LICENSE)。第三方组件遵守其各自许可证；mihomo 二进制为 MIT 许可，源码见 https://github.com/MetaCubeX/mihomo 。

## 更新记录

完整 Changelog 见 [Releases](https://github.com/liuqi176/ksu-tproxy/releases)。
