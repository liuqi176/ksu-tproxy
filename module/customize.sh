#!/system/bin/sh
# KernelSU install hook. Runs while the module zip is being installed.
if command -v ui_print >/dev/null 2>&1; then
  ui_print "- ksu-tproxy: 内嵌 Concord(Rust)/mihomo TPROXY 透明代理模块"
  ui_print "  TCP 7892 / UDP 7893 / DNS 1053，复用 FlClash 配置"
fi
chmod 0755 "$MODPATH/bin/mihomo" "$MODPATH/bin/concord" "$MODPATH/service.sh" "$MODPATH/uninstall.sh" "$MODPATH/scripts/tproxy.sh" 2>/dev/null
chmod 0644 "$MODPATH/bin/libc++_shared.so" 2>/dev/null
chmod 0644 "$MODPATH/module.prop" "$MODPATH/scripts/gen_config.awk" "$MODPATH/README.md" 2>/dev/null
