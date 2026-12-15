# KernelSU 透明代理模块（ksu-tproxy）

把 Android 应用流量（含 root / netd 的 DNS）经 netfilter 强制送入内嵌 mihomo，复用 FlClash 的配置和节点。无需开 VPN，不依赖 App 的 `HTTP_PROXY`。

## 组成

- `bin/mihomo`：Mihomo Meta v1.19.35，Android arm64-v8a 构建（sha256 `e46bfa99847ccfd88e68cd5b3afc522d90b132fd7b699ea92f4527ef13f86a79`）。
- `scripts/tproxy.sh`：配置生成、核心守护、iptables / ip rule 装配与清理。
- `scripts/gen_config.awk`：在 FlClash 生成的 mihomo 配置上覆盖端口、DNS 监听、routing-mark，并强制关闭 tun。
- `service.sh` / `customize.sh` / `uninstall.sh`：KernelSU 模块标准生命周期脚本。
- 运行状态写在 `/data/adb/ksu-tproxy/`（`config.yaml`、`tproxy.log`、`mihomo.pid`）。

## 数据流

| 流量 | 处理 |
|---|---|
| TCP（`uidrange 0-19999`，去掉 FlClash UID 与 mihomo 自己） | `nat OUTPUT` → `REDIRECT :7892` → mihomo redir |
| UDP（同上） | `mangle OUTPUT` 打 mark `0x1e2` → `ip rule fwmark 0x1e2 lookup 100`（table 100：`local 0.0.0.0/0 dev lo`）→ `mangle PREROUTING` TPROXY `:7893` |
| DNS（53/tcp+udp，`uidrange 0-19999`） | `nat OUTPUT` → `REDIRECT :1053` → mihomo DNS（fake-ip）；netd（UID 0）也会被劫持 |
| mihomo 自己的出站（含 DNS） | `routing-mark: 16777216` → socket mark `0x1000000`；各链首条 `-m mark --mark 0x1000000 -j RETURN`，防止回环 |
| 私网 / 回环 / 组播 / 广播 | 各链直接 RETURN，直连 |
| 应用 IPv6（`uidrange 0-19999`） | `ip6tables` REJECT，应用自动回退 IPv4（FlClash 配置 `ipv6: false`） |

端口：TCP redir `7892`，UDP TPROXY `7893`，DNS `1053`（127.0.0.1），外部控制器 `127.0.0.1:19097`。

配置来源：`/data/user/0/com.follow.clash/files/config.yaml`（FlClash 生成的 mihomo 配置）。服务每 15 秒检查一次其 mtime+size；FlClash 更新订阅后自动重新生成配置并重启核心。geo 数据从 FlClash 文件目录复制到 `/data/adb/ksu-tproxy/`。

## 安装

前提：已装 FlClash（包名 `com.follow.clash`）并且它已经生成过一份有效配置；KernelSU / APatch / Magisk 任一 root 环境。

```sh
# 电脑或本机：把 ksu-tproxy-v1.0.0.zip 放到 /sdcard/Download/DSH-Go/
# KernelSU 管理器 → 模块 → 从本地安装 → 选择 zip → 重启
```

重启后约 10 秒生效。日志：`/data/adb/ksu-tproxy/tproxy.log`。

## 验证

```sh
su -c 'ss -lntu | grep -E ":(7892|7893|1053) "'
su -c 'iptables -t nat -S OUTPUT | grep KSU'
su -c 'iptables -t mangle -S OUTPUT | grep KSU'
su -c 'ip rule show | grep 0x1e2'
su -c 'ip route show table 100'
su -c 'tail -n 30 /data/adb/ksu-tproxy/tproxy.log'
su -c '/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh status'
```

预期看到 7892/7893/1053 监听、`KSU_TPROXY_*` 链、`from all fwmark 0x1e2 lookup 100`、`local default dev lo scope host`，日志最后有 `core started` 与 `rules applied`。

## 停止 / 恢复 / 卸载

```sh
# 立刻停止并清理规则（下次开机仍会启动）
su -c '/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh stop'

# 停用模块（下次开机不启动）
su -c 'touch /data/adb/modules/ksu-tproxy/disable && /system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh stop'

# 重新启用
su -c 'rm -f /data/adb/modules/ksu-tproxy/disable'

# 从 KernelSU 管理器卸载模块；uninstall.sh 会清理规则、核心和 /data/adb/ksu-tproxy
```

## 说明与限制

- 只代理 IPv4。IPv6 被 REJECT 让应用回退 IPv4；需要 IPv6 代理时把 `scripts/tproxy.sh` 里的 IPv6 拒绝链改成 IPv6 TPROXY 规则（mihomo `tproxy-port` 同时支持 v6，并需 `ip -6 rule` / `route local ::/0 dev lo table 100`），同时把配置里的 `ipv6: false` 改掉。
- 代理核心是独立 mihomo 实例（端口 7892/7893/1053），不会占用 FlClash 的 7890。FlClash 保持安装用于维护配置与订阅即可；同时开启 FlClash 的 VPN/TUN 会造成重复路由，建议关闭 FlClash 的 VPN 和系统代理，只让模块接管。
- 默认 UID 范围 `0-19999`（root、netd、系统、用户 0 应用），排除 FlClash UID `10222`（安装时按目录自动解析）与 mihomo 自身（mark 0x1000000）。工作资料应用（`100000-199999`）不在此范围；要代理它们，修改 `scripts/tproxy.sh` 顶部 `UID_RANGE` 并让 owner 规则支持多段（新增 hook），或改成 `0-999999`（同时会包含系统隔离 UID）。
- 配置里 `sniffer`、规则、DNS 沿用 FlClash 的 profile；`fake-ip` 需要 TCP/UDP 同时被接管。如果某个 app 被排除在 UID 范围之外，它通过 netd 解析到的 fake-ip 会连不上——这是 fake-ip 方案的固有限制，保持 UID 范围覆盖即可避免。
- 改了 `scripts/tproxy.sh` 或 `scripts/gen_config.awk` 后需要把模块重新打包、覆盖安装并重启；只改 `/data/adb/ksu-tproxy/tproxy.log` 不需要。
- 设备重启后 `/data/adb/ksu-tproxy/` 会保留（配置与日志）。

## 构建

```sh
cd ksu-tproxy-src
./build.sh /sdcard/Download/DSH-Go/ksu-tproxy-v1.0.0.zip
```

## WebUI 与订阅控制（v1.1.0）

模块带 `webroot/index.html`，安装后 KernelSU 管理器（或 KSU WebUI App）的模块页会出现 WebUI 入口，页面通过 KernelSU 的 `ksu.exec` 桥接执行：

```sh
/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh get-status
/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh enable
/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh disable
/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh restart
/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh update-subscription 'https://example.com/clash.yaml'
/system/bin/sh /data/adb/modules/ksu-tproxy/scripts/tproxy.sh remove-subscription
```

- WebUI 功能：显示模块开关/守护服务/核心/iptables 规则/配置来源/订阅时间；开关透明代理；输入订阅 URL 下载并校验；移除订阅（回退到 FlClash 配置）；重启核心；查看最近 80 行日志。
- 订阅文件存于 `/data/adb/ksu-tproxy/subscription.yaml`，URL 存于 `subscription_url`，更新时间存于 `subscription_time`。存在订阅时优先于 FlClash 的 `config.yaml`；删除/移除后自动回退。
- 订阅更新流程：`/system/bin/curl -fsSL` 下载到临时文件 → 检查是否包含 `proxies:` / `proxy-groups:` / `proxy-providers:` → `gen_config.awk` 改写（强制 mixed-port 0、redir 7892、tproxy 7893、dns listen 1053、routing-mark 16777216、tun 关闭；缺键自动补全）→ `mihomo -t` 校验通过后才替换正式订阅并重启核心；失败保留旧配置并返回错误文本。
- `get-status` 输出单行 JSON，WebUI 与独立 App 共用：

```json
{"disabled":0,"service":1,"core":1,"rules":1,"source":"subscription","subscription_url":"https://example.com/clash.yaml","subscription_time":1797322703}
```

- `enable` 会移除 `disable` 标记并用 `setsid` 在后台拉起守护循环；`disable` 会写 `disable` 标记、杀掉守护循环、清 iptables/ip rule 并停核心，免重启即可切换。


## v1.1.1

- 修复 FlClash 更新配置时直接覆盖 `GEOIP.metadb` 导致 mihomo 内存映射文件 SIGBUS 崩溃：geo 数据先写临时文件、校验大小与源文件稳定后原子 rename。
- 订阅校验同样使用原子 geo 同步。
- 已验证移动数据（rmnet_data2，routing-mark 0x1000000）下模块工作正常。
