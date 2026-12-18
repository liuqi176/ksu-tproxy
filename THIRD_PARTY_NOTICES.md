# Third-Party Acknowledgements / 第三方致谢

以下第三方组件包含在本项目发布物中（内核二进制或 Android App 运行时依赖）：

## Module / bundled binary

| 项目 | 用途 | 许可证 | 链接 |
|---|---|---|---|
| [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) | Android 端透明代理核心；模块发布包含从 `v1.19.35` 源码自编译的低内存 Android arm64 二进制（build tags：`with_gvisor with_low_memory no_tailscale no_zerotier no_easytier no_fake_tcp`，Go 1.22.2，`42,139,952` 字节，sha256 `a0879a9cd81da58a2096ad1490c03091d1c8fb085358d69868271d96e9d0da38`），负责 TCP redir、UDP TPROXY、fake-ip DNS 与规则分流；构建脚本见 `module/build_mihomo_lowmem.sh` | MIT | https://github.com/MetaCubeX/mihomo |
| [Go](https://go.dev/) | mihomo 二进制内嵌的 Go 运行时与标准库 | BSD-3-Clause | https://go.dev/ |
| [concord-net/concord](https://github.com/concord-net/concord) | Android 端 Rust 独立透明代理核心（默认优先）；模块发布包含从提交 `3eb1c48768551095ed85057169bfd1ab760c0261` 自编译的 Android arm64 独立可执行文件（Rust 1.100.0，`47,410,600` 字节，sha256 `fa5176703459aee53143410b749391efd06bbfc7fa645f2ae89832b13fb0aeff`），配套 NDK r27c `libc++_shared.so`（`1,794,776` 字节）；构建脚本见 `module/build_concord_android.sh`，第三方依赖清单见上游 `THIRD_PARTY_NOTICES.md` | GPL-3.0-or-later | https://github.com/concord-net/concord |
| [Rust](https://www.rust-lang.org/) | Concord 二进制内嵌的 Rust 标准库 | MIT OR Apache-2.0 | https://www.rust-lang.org/ |

## Android App runtime libraries

| 项目 | 用途 | 许可证 | 链接 |
|---|---|---|---|
| [Android Jetpack Compose](https://developer.android.com/jetpack/compose) / [AndroidX](https://developer.android.com/jetpack/androidx) | Compose runtime、foundation、UI、Activity Compose | Apache-2.0 | https://developer.android.com/jetpack |
| [Kotlin](https://kotlinlang.org/) | Android App 语言与运行时标准库（Kotlin 2.4.10） | Apache-2.0 | https://kotlinlang.org/ |
| [kotlinx-coroutines](https://github.com/Kotlin/kotlinx.coroutines) | 控制 App 异步任务与状态刷新（`kotlinx-coroutines-android` 1.9.0） | Apache-2.0 | https://github.com/Kotlin/kotlinx.coroutines |
| [suqi8/coui](https://github.com/suqi8/coui) | Android 控制 App 的 UI 组件库（COUI 2.2.0：`coui-ui`、`coui-preference`，自动带入 `coui-core` / `coui-squircle` / `coui-shader`） | Apache-2.0 | https://github.com/suqi8/coui |
| [material-kolor / material-color-utilities](https://github.com/material-kolor/material-color-utilities) | COUI 的主题与动态配色传递依赖（`com.materialkolor:material-color-utilities:6.1.0`） | Apache-2.0 | https://github.com/material-kolor/material-color-utilities |

说明：本仓库自身代码以 GPL-3.0 发布。各第三方组件仍遵循其各自的许可证；发布二进制时请附带或链接其对应许可证与源码获取方式（见根目录 `README.md`）。
