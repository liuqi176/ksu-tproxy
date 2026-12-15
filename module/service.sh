#!/system/bin/sh
# KernelSU late_start service: start the transparent proxy controller.
MODDIR=${0%/*}
[ -f "$MODDIR/disable" ] && exit 0
sleep 5
exec /system/bin/sh "$MODDIR/scripts/tproxy.sh" service
