#!/system/bin/sh
# KernelSU uninstall hook: remove rules/core/runtime state.
MODDIR=${0%/*}
/system/bin/sh "$MODDIR/scripts/tproxy.sh" stop >/dev/null 2>&1
rm -rf /data/adb/ksu-tproxy
