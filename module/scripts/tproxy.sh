#!/system/bin/sh
# KernelSU transparent proxy controller.
# Architecture:
#   apps (uid 10000-19999, minus FlClash) --TCP--> nat OUTPUT REDIRECT :7892 --> mihomo redir
#                                          --UDP--> mangle OUTPUT mark 0x1e2
#                                                    ip rule fwmark 0x1e2 -> table 100 (local default lo)
#                                                    mangle PREROUTING TPROXY :7893 --> mihomo tproxy
#   all processes except marked mihomo DNS --53--> nat OUTPUT REDIRECT :1053 --> mihomo DNS
#   proxy core's own DNS sockets are marked 0x1000000 by mihomo routing-mark and return early.
#   app IPv6 is rejected so it falls back to proxied IPv4 (FlClash profile has ipv6: false).
set -u

if [ -z "${MODDIR:-}" ]; then
  SELF_DIR=$(cd "${0%/*}" 2>/dev/null && pwd)
  MODDIR=$(cd "$SELF_DIR/.." 2>/dev/null && pwd)
fi

RUNDIR=${KSU_TP_RUNDIR:-/data/adb/ksu-tproxy}
CONF="$RUNDIR/config.yaml"
CONF_TMP="$RUNDIR/config.yaml.tmp"
FLCLASH_SRC=/data/user/0/com.follow.clash/files/config.yaml
SUB_SRC="$RUNDIR/subscription.yaml"
SUB_URL_FILE="$RUNDIR/subscription_url"
SUB_TIME_FILE="$RUNDIR/subscription_time"
GEODIR=/data/user/0/com.follow.clash/files
PROXY_APP=com.follow.clash
LOG="$RUNDIR/tproxy.log"
PIDFILE="$RUNDIR/mihomo.pid"

REDIR_PORT=7892
TPROXY_PORT=7893
DNS_PORT=1053
UID_RANGE=${KSU_TP_UID_RANGE:-0-19999}
MARK=0x1e2
CORE_MARK=0x1000000
TABLE=100

IPT=/system/bin/iptables
IPT6=/system/bin/ip6tables
IP=/system/bin/ip
SS=/system/bin/ss
AWK=/system/bin/awk
STAT=/system/bin/stat

log() {
  mkdir -p "$RUNDIR" 2>/dev/null
  echo "$(date '+%m-%d %H:%M:%S' 2>/dev/null) $*" >> "$LOG" 2>/dev/null
}

proxy_uid() {
  if [ -d "/data/user/0/$PROXY_APP" ]; then
    u=$($STAT -c '%u' "/data/user/0/$PROXY_APP" 2>/dev/null)
    case "$u" in
      ''|*[!0-9]*) echo 0 ;;
      *) echo "$u" ;;
    esac
  else
    echo 0
  fi
}

core_alive() {
  [ -f "$PIDFILE" ] || return 1
  p=$(cat "$PIDFILE" 2>/dev/null)
  [ -n "$p" ] || return 1
  kill -0 "$p" 2>/dev/null
}

ports_ok() {
  $SS -lnt 2>/dev/null | grep -q ":$REDIR_PORT " || return 1
  $SS -lnu 2>/dev/null | grep -q ":$TPROXY_PORT " || return 1
  $SS -lnu 2>/dev/null | grep -q ":$DNS_PORT " || return 1
  return 0
}

copy_geo_atomic() {
  _g_src=$1
  _g_dst=$2
  [ -f "$_g_src" ] || return 0
  _g_tmp="${_g_dst}.tmp.$$"
  _g_before=$($STAT -c '%s:%Y' "$_g_src" 2>/dev/null)
  cp "$_g_src" "$_g_tmp" 2>/dev/null || { rm -f "$_g_tmp"; return 0; }
  _g_after=$($STAT -c '%s:%Y' "$_g_src" 2>/dev/null)
  if [ -z "$_g_before" ] || [ "$_g_before" != "$_g_after" ]; then
    rm -f "$_g_tmp"
    return 0
  fi
  _g_src_size=${_g_before%%:*}
  _g_size=$($STAT -c '%s' "$_g_tmp" 2>/dev/null)
  case "${_g_size:-0}" in
    ''|*[!0-9]*) rm -f "$_g_tmp"; return 0 ;;
  esac
  if [ "${_g_size}" -lt 100000 ] || [ "$_g_size" != "$_g_src_size" ]; then
    rm -f "$_g_tmp"
    return 0
  fi
  mv -f "$_g_tmp" "$_g_dst" 2>/dev/null || rm -f "$_g_tmp"
}

prepare_config() {
  src="${1:-}"
  [ -n "$src" ] && [ -f "$src" ] || return 1
  mkdir -p "$RUNDIR"
  for f in GEOIP.metadb GEOSITE.dat; do
    if [ -f "$GEODIR/$f" ]; then
      copy_geo_atomic "$GEODIR/$f" "$RUNDIR/$f"
    fi
  done
  if ! $AWK -f "$MODDIR/scripts/gen_config.awk" "$src" > "$CONF_TMP" 2>"$RUNDIR/gen.log"; then
    log "config gen failed"
    rm -f "$CONF_TMP"
    return 1
  fi
  if ! "$MODDIR/bin/mihomo" -t -d "$RUNDIR" -f "$CONF_TMP" >"$RUNDIR/configtest.log" 2>&1; then
    log "config test failed: $(tail -n 1 "$RUNDIR/configtest.log" 2>/dev/null)"
    rm -f "$CONF_TMP"
    return 1
  fi
  mv -f "$CONF_TMP" "$CONF"
  log "config generated"
  return 0
}

stop_core() {
  if [ -f "$PIDFILE" ]; then
    p=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$p" ]; then
      kill "$p" 2>/dev/null
      i=0
      while [ $i -lt 10 ] && kill -0 "$p" 2>/dev/null; do
        sleep 1
        i=$((i + 1))
      done
      kill -9 "$p" 2>/dev/null
    fi
    rm -f "$PIDFILE"
  fi
  /system/bin/pkill -f "$MODDIR/bin/mihomo" 2>/dev/null
}

start_core() {
  [ -x "$MODDIR/bin/mihomo" ] || { log "mihomo binary missing"; return 1; }
  [ -f "$CONF" ] || { log "config missing"; return 1; }
  if core_alive && ports_ok; then
    return 0
  fi
  if core_alive; then
    # alive but ports not up yet; give it two seconds before declaring failure
    sleep 2
    ports_ok && return 0
    log "core alive but ports missing; restarting"
    stop_core
  fi
  "$MODDIR/bin/mihomo" -d "$RUNDIR" -f "$CONF" >> "$LOG" 2>&1 &
  p=$!
  echo "$p" > "$PIDFILE"
  i=0
  while [ $i -lt 8 ]; do
    if ports_ok; then
      log "core started pid=$p"
      return 0
    fi
    if ! kill -0 "$p" 2>/dev/null; then
      log "core exited during startup"
      break
    fi
    sleep 1
    i=$((i + 1))
  done
  kill "$p" 2>/dev/null
  rm -f "$PIDFILE"
  return 1
}

service_alive() {
  [ -f "$RUNDIR/service.pid" ] || return 1
  p=$(cat "$RUNDIR/service.pid" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null
}

stop_service() {
  if [ -f "$RUNDIR/service.pid" ]; then
    p=$(cat "$RUNDIR/service.pid" 2>/dev/null)
    if [ -n "$p" ] && [ "$p" != "$$" ] && kill -0 "$p" 2>/dev/null; then
      kill "$p" 2>/dev/null
      i=0
      while [ $i -lt 10 ] && kill -0 "$p" 2>/dev/null; do
        sleep 1
        i=$((i + 1))
      done
      kill -9 "$p" 2>/dev/null
    fi
    rm -f "$RUNDIR/service.pid"
  fi
}

start_service_bg() {
  if service_alive; then
    return 0
  fi
  mkdir -p "$RUNDIR"
  if [ -x /system/bin/setsid ]; then
    /system/bin/setsid /system/bin/sh "$MODDIR/scripts/tproxy.sh" service >> "$LOG" 2>&1 < /dev/null &
  else
    nohup /system/bin/sh "$MODDIR/scripts/tproxy.sh" service >> "$LOG" 2>&1 < /dev/null &
  fi
  return 0
}

do_stop() {
  stop_service
  cleanup_rules
  stop_core
}

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' '
}

current_source() {
  if [ -f "$SUB_SRC" ]; then
    echo subscription
  elif [ -f "$FLCLASH_SRC" ]; then
    echo flclash
  else
    echo none
  fi
}

print_status_json() {
  disabled=0
  [ -f "$MODDIR/disable" ] && disabled=1
  svc=0
  service_alive && svc=1
  core=0
  core_alive && core=1
  rule=0
  rules_present && rule=1
  src_kind=$(current_source)
  url=""
  [ -f "$SUB_URL_FILE" ] && url=$(cat "$SUB_URL_FILE" 2>/dev/null)
  st=0
  [ -f "$SUB_TIME_FILE" ] && st=$(cat "$SUB_TIME_FILE" 2>/dev/null)
  case "$st" in ''|*[!0-9]*) st=0 ;; esac
  printf '{"disabled":%d,"service":%d,"core":%d,"rules":%d,"source":"%s","subscription_url":"%s","subscription_time":%s}\n' \
    "$disabled" "$svc" "$core" "$rule" "$src_kind" "$(json_escape "$url")" "$st"
}

fetch_subscription() {
  _url=$1
  _out=$2
  if [ -x /system/bin/curl ]; then
    /system/bin/curl -fsSL --connect-timeout 15 --max-time 90 --retry 2 -A "ClashMeta/1.19.35" -H "Accept: */*" -o "$_out" "$_url"
  elif command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 15 --max-time 90 --retry 2 -A "ClashMeta/1.19.35" -H "Accept: */*" -o "$_out" "$_url"
  else
    return 127
  fi
}

update_subscription() {
  _url=${1:-}
  case "$_url" in
    http://*|https://*) ;;
    *) echo "ERR URL 必须以 http:// 或 https:// 开头"; return 2 ;;
  esac
  _url_clean=$(printf '%s' "$_url" | tr -d ' \t\r\n')
  if [ "$_url_clean" != "$_url" ]; then
    echo "ERR URL 含空白字符"
    return 2
  fi
  mkdir -p "$RUNDIR"
  _tmp="$RUNDIR/subscription.tmp"
  _test="$RUNDIR/subscription.test.yaml"
  rm -f "$_tmp" "$_test"
  if ! fetch_subscription "$_url" "$_tmp" 2>>"$LOG"; then
    echo "ERR 下载失败，检查 URL 或系统 curl"
    rm -f "$_tmp"
    return 1
  fi
  if [ ! -s "$_tmp" ]; then
    echo "ERR 订阅返回空内容"
    rm -f "$_tmp"
    return 1
  fi
  if ! grep -q 'proxies:' "$_tmp" && ! grep -q 'proxy-groups:' "$_tmp" && ! grep -q 'proxy-providers:' "$_tmp"; then
    echo "ERR 内容不是 Clash/mihomo 配置：缺少 proxies / proxy-groups / proxy-providers"
    rm -f "$_tmp"
    return 1
  fi
  for f in GEOIP.metadb GEOSITE.dat; do
    copy_geo_atomic "$GEODIR/$f" "$RUNDIR/$f"
  done
  if ! $AWK -f "$MODDIR/scripts/gen_config.awk" "$_tmp" > "$_test" 2>"$RUNDIR/gen.log"; then
    echo "ERR 配置转换失败"
    rm -f "$_tmp" "$_test"
    return 1
  fi
  if ! "$MODDIR/bin/mihomo" -t -d "$RUNDIR" -f "$_test" >"$RUNDIR/configtest.log" 2>&1; then
    echo "ERR 订阅校验失败：$(tail -n 1 "$RUNDIR/configtest.log" 2>/dev/null)"
    rm -f "$_tmp" "$_test"
    return 1
  fi
  mv -f "$_tmp" "$SUB_SRC"
  printf '%s\n' "$_url" > "$SUB_URL_FILE"
  date +%s > "$SUB_TIME_FILE"
  rm -f "$_test"
  log "subscription updated"
  if [ ! -f "$MODDIR/disable" ]; then
    do_stop
    start_service_bg
  fi
  echo "OK 订阅已更新并通过 mihomo 校验，核心重启中"
  return 0
}

remove_subscription() {
  rm -f "$SUB_SRC" "$SUB_URL_FILE" "$SUB_TIME_FILE"
  log "subscription removed; fallback to FlClash config"
  if [ ! -f "$MODDIR/disable" ]; then
    do_stop
    start_service_bg
  fi
  echo "OK 已移除订阅，回退到 FlClash 配置"
}

cleanup_rules() {
  while $IPT -t nat -D OUTPUT -p udp --dport 53 -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_DNS 2>/dev/null; do :; done
  while $IPT -t nat -D OUTPUT -p tcp --dport 53 -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_DNS 2>/dev/null; do :; done
  while $IPT -t nat -D OUTPUT -p tcp -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_NAT 2>/dev/null; do :; done
  while $IPT -t mangle -D OUTPUT -p udp -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_MARK 2>/dev/null; do :; done
  while $IPT -t mangle -D PREROUTING -p udp -m mark --mark "$MARK" -j KSU_TPROXY_UDP 2>/dev/null; do :; done
  while $IPT6 -t filter -D OUTPUT -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_V6 2>/dev/null; do :; done

  for ch in KSU_TPROXY_DNS KSU_TPROXY_NAT; do
    $IPT -t nat -F "$ch" 2>/dev/null
    $IPT -t nat -X "$ch" 2>/dev/null
  done
  for ch in KSU_TPROXY_MARK KSU_TPROXY_UDP; do
    $IPT -t mangle -F "$ch" 2>/dev/null
    $IPT -t mangle -X "$ch" 2>/dev/null
  done
  $IPT6 -t filter -F KSU_TPROXY_V6 2>/dev/null
  $IPT6 -t filter -X KSU_TPROXY_V6 2>/dev/null

  while $IP rule del fwmark "$MARK" lookup "$TABLE" 2>/dev/null; do :; done
  while $IP route del local 0.0.0.0/0 dev lo table "$TABLE" 2>/dev/null; do :; done
}

apply_rules() {
  PROXY_UID=$(proxy_uid)
  mkdir -p "$RUNDIR"

  $IPT -t nat -N KSU_TPROXY_DNS 2>/dev/null
  $IPT -t nat -F KSU_TPROXY_DNS
  $IPT -t nat -A KSU_TPROXY_DNS -m mark --mark "$CORE_MARK" -j RETURN
  $IPT -t nat -A KSU_TPROXY_DNS -m owner --uid-owner "$PROXY_UID" -j RETURN
  $IPT -t nat -A KSU_TPROXY_DNS -d 127.0.0.0/8 -j RETURN
  $IPT -t nat -A KSU_TPROXY_DNS -p udp -j REDIRECT --to-ports "$DNS_PORT"
  $IPT -t nat -A KSU_TPROXY_DNS -p tcp -j REDIRECT --to-ports "$DNS_PORT"

  $IPT -t nat -N KSU_TPROXY_NAT 2>/dev/null
  $IPT -t nat -F KSU_TPROXY_NAT
  $IPT -t nat -A KSU_TPROXY_NAT -p tcp --sport "$DNS_PORT" -j RETURN
  $IPT -t nat -A KSU_TPROXY_NAT -m mark --mark "$CORE_MARK" -j RETURN
  $IPT -t nat -A KSU_TPROXY_NAT -m owner --uid-owner "$PROXY_UID" -j RETURN
  for cidr in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4 255.255.255.255/32; do
    $IPT -t nat -A KSU_TPROXY_NAT -d "$cidr" -j RETURN
  done
  $IPT -t nat -A KSU_TPROXY_NAT -p tcp --dport 53 -j RETURN
  $IPT -t nat -A KSU_TPROXY_NAT -p tcp -j REDIRECT --to-ports "$REDIR_PORT"

  # Order after the three inserts: UDP53, TCP53, app TCP chain.
  $IPT -t nat -I OUTPUT 1 -p tcp -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_NAT
  $IPT -t nat -I OUTPUT 1 -p tcp --dport 53 -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_DNS
  $IPT -t nat -I OUTPUT 1 -p udp --dport 53 -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_DNS

  $IPT -t mangle -N KSU_TPROXY_MARK 2>/dev/null
  $IPT -t mangle -F KSU_TPROXY_MARK
  $IPT -t mangle -A KSU_TPROXY_MARK -p udp --sport "$DNS_PORT" -j RETURN
  $IPT -t mangle -A KSU_TPROXY_MARK -m mark --mark "$CORE_MARK" -j RETURN
  $IPT -t mangle -A KSU_TPROXY_MARK -m owner --uid-owner "$PROXY_UID" -j RETURN
  for cidr in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4 255.255.255.255/32; do
    $IPT -t mangle -A KSU_TPROXY_MARK -d "$cidr" -j RETURN
  done
  $IPT -t mangle -A KSU_TPROXY_MARK -p udp --dport 53 -j RETURN
  $IPT -t mangle -A KSU_TPROXY_MARK -p udp -j MARK --set-mark "$MARK"

  $IPT -t mangle -N KSU_TPROXY_UDP 2>/dev/null
  $IPT -t mangle -F KSU_TPROXY_UDP
  $IPT -t mangle -A KSU_TPROXY_UDP -p udp -j TPROXY --on-port "$TPROXY_PORT" --tproxy-mark "$MARK"

  $IPT -t mangle -I OUTPUT 1 -p udp -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_MARK
  $IPT -t mangle -I PREROUTING 1 -p udp -m mark --mark "$MARK" -j KSU_TPROXY_UDP

  $IPT6 -t filter -N KSU_TPROXY_V6 2>/dev/null
  $IPT6 -t filter -F KSU_TPROXY_V6
  $IPT6 -t filter -A KSU_TPROXY_V6 -m owner --uid-owner "$PROXY_UID" -j RETURN
  $IPT6 -t filter -A KSU_TPROXY_V6 -j REJECT --reject-with icmp6-adm-prohibited
  $IPT6 -t filter -I OUTPUT 1 -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_V6

  $IP rule add fwmark "$MARK" lookup "$TABLE" pref 100
  $IP route replace local 0.0.0.0/0 dev lo table "$TABLE"
}

rules_present() {
  $IPT -t nat -C OUTPUT -p tcp -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_NAT 2>/dev/null || return 1
  $IPT -t nat -C OUTPUT -p tcp --dport 53 -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_DNS 2>/dev/null || return 1
  $IPT -t nat -C OUTPUT -p udp --dport 53 -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_DNS 2>/dev/null || return 1
  $IPT -t mangle -C OUTPUT -p udp -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_MARK 2>/dev/null || return 1
  $IPT -t mangle -C PREROUTING -p udp -m mark --mark "$MARK" -j KSU_TPROXY_UDP 2>/dev/null || return 1
  $IPT6 -t filter -C OUTPUT -m owner --uid-owner "$UID_RANGE" -j KSU_TPROXY_V6 2>/dev/null || return 1
  $IP rule show 2>/dev/null | grep -q "fwmark $MARK lookup $TABLE" || return 1
  $IP route show table "$TABLE" 2>/dev/null | grep -q "^local default dev lo" || return 1
  return 0
}

ensure_rules() {
  if rules_present; then
    return 0
  fi
  cleanup_rules
  apply_rules
  if rules_present; then
    log "rules applied"
    return 0
  fi
  log "rules apply failed"
  return 1
}

service_loop() {
  mkdir -p "$RUNDIR"
  # single instance guard
  if [ -f "$RUNDIR/service.pid" ]; then
    old=$(cat "$RUNDIR/service.pid" 2>/dev/null)
    if [ -n "$old" ] && [ "$old" != "$$" ] && kill -0 "$old" 2>/dev/null; then
      exit 0
    fi
  fi
  echo "$$" > "$RUNDIR/service.pid"

  src_sig=""
  rules_active=0

  while true; do
    mkdir -p "$RUNDIR"
    if [ -f "$MODDIR/disable" ]; then
      if [ "$rules_active" = "1" ]; then
        cleanup_rules
        rules_active=0
      fi
      stop_core
      rm -f "$RUNDIR/service.pid"
      log "module disabled; stopped"
      exit 0
    fi
    cur_src="$FLCLASH_SRC"
    [ -f "$SUB_SRC" ] && cur_src="$SUB_SRC"
    if [ ! -f "$cur_src" ]; then
      if [ "$rules_active" = "1" ]; then
        cleanup_rules
        rules_active=0
      fi
      stop_core
      log "source config not found: $cur_src"
      sleep 20
      continue
    fi

    sig="$cur_src:$($STAT -c '%Y:%s' "$cur_src" 2>/dev/null)"
    if [ "$sig" != "$src_sig" ] || [ ! -f "$CONF" ]; then
      if prepare_config "$cur_src"; then
        if [ -n "$src_sig" ] || core_alive; then
          stop_core
        fi
        src_sig="$sig"
      fi
    fi

    if start_core; then
      if ensure_rules; then
        rules_active=1
      fi
    else
      if [ "$rules_active" = "1" ]; then
        cleanup_rules
        rules_active=0
      fi
      log "core unavailable; rules removed"
    fi
    sleep 15
  done
}

case "${1:-service}" in
  service)
    service_loop
    ;;
  enable)
    rm -f "$MODDIR/disable"
    start_service_bg
    echo "OK 已启用，核心启动中"
    ;;
  disable)
    mkdir -p "$RUNDIR"
    : > "$MODDIR/disable"
    do_stop
    log "module disabled via control"
    echo "OK 已停用并清理规则"
    ;;
  restart)
    if [ -f "$MODDIR/disable" ]; then
      echo "ERR 模块处于停用状态，先启用"
      exit 3
    fi
    do_stop
    start_service_bg
    echo "OK 正在重启核心"
    ;;
  stop)
    do_stop
    log "stopped"
    echo "OK 已停止"
    ;;
  get-status)
    print_status_json
    ;;
  update-subscription)
    update_subscription "${2:-}"
    ;;
  remove-subscription)
    remove_subscription
    ;;
  status)
    echo "core_pid=$(cat "$PIDFILE" 2>/dev/null || echo none)"
    if rules_present; then echo "rules=present"; else echo "rules=missing"; fi
    echo "source=$(current_source)"
    echo "service_alive=$(service_alive && echo 1 || echo 0)"
    $SS -lntu 2>/dev/null | grep -E ":$REDIR_PORT|:$TPROXY_PORT|:$DNS_PORT" || true
    ;;
  *)
    echo "usage: $0 service|enable|disable|restart|stop|status|get-status|update-subscription <url>|remove-subscription"
    exit 2
    ;;
esac
