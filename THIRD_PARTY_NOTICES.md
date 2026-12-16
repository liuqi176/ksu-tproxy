# Third-Party Acknowledgements / 第三方致谢

本项目使用了以下开源项目、二进制或工具，感谢作者和贡献者：

## Runtime / bundled / linked

| 项目 | 用途 | 许可证 | 链接 |
|---|---|---|---|
| [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) | Android 端透明代理核心；模块发布包含从 `v1.19.35` 源码自编译的低内存 Android arm64 二进制（build tags：`with_gvisor with_low_memory no_tailscale no_zerotier no_easytier no_fake_tcp`，Go 1.22.2，`42,139,952` 字节，sha256 `a0879a9cd81da58a2096ad1490c03091d1c8fb085358d69868271d96e9d0da38`），负责 TCP redir、UDP TPROXY、fake-ip DNS 与规则分流；构建脚本见 `module/build_mihomo_lowmem.sh` | MIT | https://github.com/MetaCubeX/mihomo |
| [Go](https://go.dev/) | mihomo 二进制内嵌的 Go 运行时与标准库 | BSD-3-Clause | https://go.dev/ |
| [suqi8/coui](https://github.com/suqi8/coui) | Android 控制 App 的 UI 组件库（COUI 2.1.0：`coui-ui`、`coui-preference`，自动带入 `coui-core` / `coui-squircle` / `coui-shader`） | Apache-2.0 | https://github.com/suqi8/coui |
| [tiann/KernelSU](https://github.com/tiann/KernelSU) | KernelSU 模块格式、`module.prop` / `service.sh` / `webroot` WebUI 规范与 `ksu.exec` JS 接口；WebUI 页面依据官方 `Module WebUI` 文档编写 | 见项目 LICENSE（GPL-3.0） | https://github.com/tiann/KernelSU |
| [KernelSU WebUI JS API](https://www.npmjs.com/package/kernelsu) | WebUI 中 `ksu.exec` 的调用方式参考；页面内联实现了同协议的 Promise 封装，未直接打包该 npm 包 | 见上游项目 | https://www.npmjs.com/package/kernelsu |

## Android / Kotlin build stack

| 项目 | 用途 | 许可证 | 链接 |
|---|---|---|---|
| [Android Jetpack Compose](https://developer.android.com/jetpack/compose) / [AndroidX](https://developer.android.com/jetpack/androidx) | Compose runtime、foundation、UI、Activity Compose | Apache-2.0 | https://developer.android.com/jetpack |
| [Kotlin](https://kotlinlang.org/) / [Kotlin Gradle plugin](https://github.com/JetBrains/kotlin) | Android App 语言与编译插件（Kotlin 2.4.10） | Apache-2.0 | https://kotlinlang.org/ |
| [kotlinx-coroutines](https://github.com/Kotlin/kotlinx.coroutines) | 控制 App 异步任务与状态刷新（`kotlinx-coroutines-android` 1.9.0） | Apache-2.0 | https://github.com/Kotlin/kotlinx.coroutines |
| [Gradle](https://gradle.org/) | 构建系统与 wrapper（Gradle 9.3.1） | Apache-2.0 | https://gradle.org/ |
| [Android Gradle Plugin](https://developer.android.com/build) | Android 构建插件（AGP 9.1.1） | Apache-2.0 | https://developer.android.com/build |
| [material-kolor / material-color-utilities](https://github.com/material-kolor/material-color-utilities) | COUI 的主题与动态配色传递依赖（`com.materialkolor:material-color-utilities:5.0.0`） | Apache-2.0 | https://github.com/material-kolor/material-color-utilities |

## Compatibility / data source

| 项目 | 用途 | 许可证 | 链接 |
|---|---|---|---|
| [FlClash](https://github.com/concord-net/FlClash) | 模块默认兼容 `com.follow.clash` 生成的 `config.yaml` 与 geo 数据；不包含、不修改 FlClash 源码或 APK | GPL-3.0 | https://github.com/concord-net/FlClash |

说明：本仓库自身代码以 GPL-3.0 发布。各第三方组件仍遵循其各自的许可证；发布二进制时请附带或链接其对应许可证与源码获取方式（见根目录 `README.md`）。
