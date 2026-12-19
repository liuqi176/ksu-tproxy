# 第三方组件说明

| 项目 | 用途 | 许可证 | 链接 |
|---|---|---|---|
| [concord-net/concord](https://github.com/concord-net/concord) | Android arm64 Rust 透明代理核心，处理 TCP redir、UDP TPROXY、DNS 和 Clash 配置 | GPL-3.0-or-later | https://github.com/concord-net/concord |
| [Rust](https://www.rust-lang.org/) | Concord 二进制运行时 | MIT OR Apache-2.0 | https://www.rust-lang.org/ |
| [tiann/KernelSU](https://github.com/tiann/KernelSU) | 模块格式与 WebUI 桥接规范 | GPL-3.0 | https://github.com/tiann/KernelSU |
| [KernelSU WebUI JS API](https://www.npmjs.com/package/kernelsu) | WebUI `ksu.exec` 调用接口参考 | 上游许可证 | https://www.npmjs.com/package/kernelsu |
| [suqi8/coui](https://github.com/suqi8/coui) | Android 控制 App UI 组件库，版本 2.2.0 | Apache-2.0 | https://github.com/suqi8/coui |
| AndroidX / Jetpack Compose | Android UI、生命周期与 Activity 组件 | Apache-2.0 | https://developer.android.com/jetpack |
| Kotlin / kotlinx-coroutines | App 语言与异步执行 | Apache-2.0 | https://kotlinlang.org/ |

本项目代码以 GPL-3.0 发布，见仓库根目录 `LICENSE`。发布包只包含 Concord Rust 核心、其 `libc++_shared.so` 依赖和本项目脚本。
