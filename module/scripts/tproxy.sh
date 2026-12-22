#!/system/bin/sh
# KernelSU transparent proxy controller.
# Architecture:
#   apps (uid 10000-19999, minus FlClash) --TCP--> nat OUTPUT REDIRECT :7892 --> Concord redir
#                                          --UDP--> mangle OUTPUT mark 0x1e2
#                                                    ip rule fwmark 0x1e2 -> table 100 (local default lo)
#                                                    mangle PREROUTING TPROXY :7893 --> Concord tproxy
#   all processes except the Concord DNS path --53--> nat OUTPUT REDIRECT :1053 --> Concord DNS
#   root-owned core traffic is excluded before interception.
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
SUB_INTERVAL_FILE="$RUNDIR/subscription_interval"
SUB_LAST_TRY_FILE="$RUNDIR/subscription_last_try"
SUB_LOCK="$RUNDIR/subscription.lock"
MODE_FILE="$RUNDIR/mode"
SIG_FILE="$RUNDIR/source.sig"
APP_MODE_FILE="$RUNDIR/app_mode"
APP_LIST_FILE="$RUNDIR/apps_selected"
APP_TMP_FILE="$RUNDIR/apps_selected.tmp"
RULES_MODE_FILE="$RUNDIR/rules_mode"
RULES_UIDS_FILE="$RUNDIR/rules_uids"
RULES_UID_RANGES_FILE="$RUNDIR/rules_uid_ranges"
RULES_STATE_FILE="$RUNDIR/rules.state"
CONTROL_LOCK="$RUNDIR/control.lock"
NODE_SELECTED_FILE="$RUNDIR/node_selected"
NODE_GROUP_ENC_FILE="$RUNDIR/node_group_encoded"
DEFAULT_SUB_INTERVAL=21600
SUB_RETRY_DELAY=900
GEODIR=/data/user/0/com.follow.clash/files
PROXY_APP=com.follow.clash
LOG="$RUNDIR/tproxy.log"
LOG_GEN="$RUNDIR/gen.log"
LOG_TEST="$RUNDIR/configtest.log"
LOG_CLEAN_INTERVAL_FILE="$RUNDIR/log_cleanup_interval"
LOG_CLEAN_LAST_FILE="$RUNDIR/log_cleanup_last"
DEFAULT_LOG_CLEANUP_INTERVAL=86400
PIDFILE="$RUNDIR/concord.pid"
CORE_BIN="$MODDIR/bin/concord"

REDIR_PORT=7892
TPROXY_PORT=7893
DNS_PORT=1053
MARK=0x1e2
CORE_MARK=0x1000000
TABLE=100

IPT="/system/bin/iptables -w 1"
IPT6="/system/bin/ip6tables -w 1"
IPTSAVE=/system/bin/iptables-save
IP6TSAVE=/system/bin/ip6tables-save
IP=/system/bin/ip
SS=/system/bin/ss
AWK=/system/bin/awk
STAT=/system/bin/stat

log() {
  mkdir -p "$RUNDIR" 2>/dev/null
  echo "$(date '+%m-%d %H:%M:%S' 2>/dev/null) $*" >> "$LOG" 2>/dev/null
}

# Ask the optional control app to rebind its Quick Settings tile after a
# controller-initiated state change. Keep this asynchronous so `am` startup
# never delays enable/disable/restart.
notify_app_tile() {
  if [ -x /system/bin/am ]; then
    (/system/bin/am broadcast --user 0 --receiver-foreground \
      -n com.dsh.ksu.tproxy/.TileRefreshReceiver \
      -a com.dsh.ksu.tproxy.ACTION_REFRESH_TILE \
      >/dev/null 2>&1 &) 2>/dev/null || true
  fi
}

validate_core_config() {
  _cfg=$1
  LD_LIBRARY_PATH="$MODDIR/bin" "$CORE_BIN" -t -c "$_cfg" --android >"$RUNDIR/configtest.log" 2>&1
}

sync_geodata_aliases() {
  if [ -f "$RUNDIR/GEOIP.metadb" ]; then
    cp -f "$RUNDIR/GEOIP.metadb" "$RUNDIR/geoip.metadb" 2>/dev/null || true
  fi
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

pkg_uid() {
  if [ -d "/data/user/0/$1" ]; then
    u=$($STAT -c '%u' "/data/user/0/$1" 2>/dev/null)
    case "$u" in
      ''|*[!0-9]*) echo 0 ;;
      *) echo "$u" ;;
    esac
  else
    echo 0
  fi
}

read_app_mode() {
  _am=off
  if [ -f "$APP_MODE_FILE" ]; then
    IFS= read -r _am < "$APP_MODE_FILE" 2>/dev/null || _am=off
  fi
  case "$_am" in
    blacklist|whitelist) ;;
    *) echo off; return 0 ;;
  esac
  [ -s "$APP_LIST_FILE" ] || { echo off; return 0; }
  echo "$_am"
}

selected_app_uids() {
  _am=$(read_app_mode)
  [ "$_am" = "off" ] && { echo ""; return 0; }
  _uids=""
  if [ -f "$APP_LIST_FILE" ]; then
    while IFS='|' read -r _pkg _uid; do
      case "$_pkg" in ''|'#'*) continue ;; esac
      case "$_uid" in ''|*[!0-9]*) continue ;; esac
      [ "$_uid" -gt 0 ] || continue
      case " $_uids " in *" $_uid "*) continue ;; esac
      _uids="$_uids $_uid"
    done < "$APP_LIST_FILE"
  fi
  echo "${_uids# }"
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
  _g_dst_now=$($STAT -c '%s:%Y' "$_g_dst" 2>/dev/null)
  if [ -n "$_g_before" ] && [ -n "$_g_dst_now" ]; then
    _g_src_size=${_g_before%%:*}
    _g_src_mtime=${_g_before##*:}
    _g_dst_size=${_g_dst_now%%:*}
    _g_dst_mtime=${_g_dst_now##*:}
    if [ "$_g_src_size" = "$_g_dst_size" ] && [ "$_g_src_mtime" -le "$_g_dst_mtime" ] 2>/dev/null; then
      return 0
    fi
  fi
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
  MODE=$(read_mode)
  for f in GEOIP.metadb GEOSITE.dat; do
    if [ -f "$GEODIR/$f" ]; then
      copy_geo_atomic "$GEODIR/$f" "$RUNDIR/$f"
    fi
  done
  sync_geodata_aliases
  if ! $AWK -v force_mode="$MODE" -f "$MODDIR/scripts/gen_config.awk" "$src" > "$CONF_TMP" 2>"$RUNDIR/gen.log"; then
    log "config gen failed"
    rm -f "$CONF_TMP"
    return 1
  fi
  if ! validate_core_config "$CONF_TMP"; then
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
      while [ $i -lt 30 ] && kill -0 "$p" 2>/dev/null; do
        sleep 0.1
        i=$((i + 1))
      done
      kill -9 "$p" 2>/dev/null
    fi
    rm -f "$PIDFILE"
  fi
  /system/bin/pkill -f "$MODDIR/bin/concord" 2>/dev/null
}

start_core() {
  [ -x "$CORE_BIN" ] || { log "core binary missing: $CORE_BIN"; return 1; }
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
  sync_geodata_aliases
  LD_LIBRARY_PATH="$MODDIR/bin" "$CORE_BIN" run -c "$CONF" -d "$RUNDIR" >> "$LOG" 2>&1 &
  p=$!
  echo "$p" > "$PIDFILE"
  i=0
  while [ $i -lt 40 ]; do
    if ports_ok; then
      log "core started pid=$p"
      return 0
    fi
    if ! kill -0 "$p" 2>/dev/null; then
      log "core exited during startup"
      break
    fi
    sleep 0.2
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
      pg=$($AWK '{print $5}' "/proc/$p/stat" 2>/dev/null)
      selfpg=$($AWK '{print $5}' "/proc/$$/stat" 2>/dev/null)
      if [ -n "$pg" ] && [ "$pg" = "$p" ] && [ "$pg" != "${selfpg:-$$}" ]; then
        kill -TERM -"$pg" 2>/dev/null
      else
        kill -TERM "$p" 2>/dev/null
      fi
      i=0
      while [ $i -lt 10 ] && kill -0 "$p" 2>/dev/null; do
        sleep 0.1
        i=$((i + 1))
      done
      if kill -0 "$p" 2>/dev/null; then
        if [ -n "$pg" ] && [ "$pg" = "$p" ] && [ "$pg" != "${selfpg:-$$}" ]; then
          kill -KILL -"$pg" 2>/dev/null
        else
          kill -KILL "$p" 2>/dev/null
        fi
      fi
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
  _s=$1
  case "$_s" in
    *\\*|*\"*) printf '%s' "$_s" | sed 's/\\/\\\\/g; s/"/\\"/g' ;;
    *) printf '%s' "$_s" ;;
  esac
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
  if [ -f "$RULES_STATE_FILE" ]; then
    IFS= read -r rule < "$RULES_STATE_FILE" 2>/dev/null || rule=0
    case "$rule" in 1) ;; *) rule=0 ;; esac
  fi
  src_kind=$(current_source)
  url=""
  if [ -f "$SUB_URL_FILE" ]; then
    IFS= read -r url < "$SUB_URL_FILE" 2>/dev/null || url=""
  fi
  st=0
  if [ -f "$SUB_TIME_FILE" ]; then
    IFS= read -r st < "$SUB_TIME_FILE" 2>/dev/null || st=0
  fi
  case "$st" in ''|*[!0-9]*) st=0 ;; esac
  interval=$(read_sub_interval)
  next=0
  if [ "$interval" -gt 0 ] && [ "$st" -gt 0 ]; then
    next=$((st + interval))
  fi
  mode=$(read_mode)
  log_interval=$(read_log_interval)
  log_last=0
  if [ -f "$LOG_CLEAN_LAST_FILE" ]; then
    IFS= read -r log_last < "$LOG_CLEAN_LAST_FILE" 2>/dev/null || log_last=0
  fi
  case "$log_last" in ''|*[!0-9]*) log_last=0 ;; esac
  log_next=0
  if [ "$log_interval" -gt 0 ] && [ "$log_last" -gt 0 ]; then
    log_next=$((log_last + log_interval))
  fi
  printf '{"disabled":%d,"service":%d,"core":%d,"rules":%d,"source":"%s","mode":"%s","subscription_url":"%s","subscription_time":%s,"subscription_interval":%s,"subscription_next":%s,"log_cleanup_interval":%s,"log_last_cleanup":%s,"log_next_cleanup":%s}\n' \
    "$disabled" "$svc" "$core" "$rule" "$src_kind" "$mode" "$(json_escape "$url")" "$st" "$interval" "$next" \
    "$log_interval" "$log_last" "$log_next"
}

read_mode() {
  _m=rule
  if [ -f "$MODE_FILE" ]; then
    IFS= read -r _m < "$MODE_FILE" 2>/dev/null || _m=rule
  fi
  case "$_m" in
    rule|global|direct) echo "$_m" ;;
    *) echo rule ;;
  esac
}

read_sub_interval() {
  _v=$DEFAULT_SUB_INTERVAL
  if [ -f "$SUB_INTERVAL_FILE" ]; then
    IFS= read -r _v < "$SUB_INTERVAL_FILE" 2>/dev/null || _v=""
  fi
  case "$_v" in
    ''|off|OFF|disable|false) echo 0; return 0 ;;
    *[!0-9]*) echo "$DEFAULT_SUB_INTERVAL"; return 0 ;;
  esac
  [ "$_v" -eq 0 ] && { echo 0; return 0; }
  [ "$_v" -lt 60 ] && _v=60
  [ "$_v" -gt 2592000 ] && _v=2592000
  echo "$_v"
}

sub_lock() {
  _i=0
  while ! mkdir "$SUB_LOCK" 2>/dev/null; do
    if [ -d "$SUB_LOCK" ]; then
      _t=$(cat "$SUB_LOCK/started" 2>/dev/null)
      case "$_t" in ''|*[!0-9]*) _t=0 ;; esac
      _n=$(date +%s)
      if [ "$_t" -gt 0 ] && [ $((_n - _t)) -gt 420 ]; then
        rm -rf "$SUB_LOCK"
        continue
      fi
    fi
    _i=$((_i + 1))
    [ "$_i" -ge 15 ] && return 1
    sleep 1
  done
  date +%s > "$SUB_LOCK/started" 2>/dev/null
  printf '%s\n' "$$" > "$SUB_LOCK/pid" 2>/dev/null
  return 0
}

sub_unlock() {
  rm -rf "$SUB_LOCK"
}

set_subscription_interval() {
  _v=$(printf '%s' "${1:-}" | tr -d ' \t\r\n')
  case "$_v" in
    off|OFF|disable) _v=0 ;;
  esac
  case "$_v" in
    ''|*[!0-9]*) echo "ERR 间隔必须是秒数，或 off"; return 2 ;;
  esac
  if [ "$_v" -ne 0 ]; then
    [ "$_v" -lt 60 ] && _v=60
    [ "$_v" -gt 2592000 ] && _v=2592000
  fi
  mkdir -p "$RUNDIR"
  printf '%s\n' "$_v" > "$SUB_INTERVAL_FILE"
  rm -f "$SUB_LAST_TRY_FILE"
  if [ "$_v" -eq 0 ]; then
    echo "OK 已关闭订阅自动更新"
  else
    echo "OK 订阅自动更新间隔 ${_v} 秒"
  fi
  log "subscription interval set to $_v"
}

read_log_interval() {
  _v=$DEFAULT_LOG_CLEANUP_INTERVAL
  if [ -f "$LOG_CLEAN_INTERVAL_FILE" ]; then
    IFS= read -r _v < "$LOG_CLEAN_INTERVAL_FILE" 2>/dev/null || _v=""
  fi
  case "$_v" in
    ''|off|OFF|disable|false) echo 0; return 0 ;;
    *[!0-9]*) echo "$DEFAULT_LOG_CLEANUP_INTERVAL"; return 0 ;;
  esac
  [ "$_v" -eq 0 ] && { echo 0; return 0; }
  [ "$_v" -lt 60 ] && _v=60
  [ "$_v" -gt 2592000 ] && _v=2592000
  echo "$_v"
}

clear_log_files() {
  mkdir -p "$RUNDIR" 2>/dev/null
  for _f in "$LOG" "$LOG_GEN" "$LOG_TEST"; do
    if [ -f "$_f" ]; then
      : > "$_f" 2>/dev/null || true
    fi
  done
  date +%s > "$LOG_CLEAN_LAST_FILE" 2>/dev/null
}

clear_log() {
  clear_log_files
  echo "OK 日志已清空"
}

set_log_cleanup_interval() {
  _v=$(printf '%s' "${1:-}" | tr -d ' \t\r\n')
  case "$_v" in
    off|OFF|disable) _v=0 ;;
  esac
  case "$_v" in
    ''|*[!0-9]*) echo "ERR 日志清理间隔必须是秒数，或 off"; return 2 ;;
  esac
  if [ "$_v" -ne 0 ]; then
    [ "$_v" -lt 60 ] && _v=60
    [ "$_v" -gt 2592000 ] && _v=2592000
  fi
  mkdir -p "$RUNDIR"
  printf '%s\n' "$_v" > "$LOG_CLEAN_INTERVAL_FILE"
  date +%s > "$LOG_CLEAN_LAST_FILE" 2>/dev/null
  if [ "$_v" -eq 0 ]; then
    echo "OK 已关闭日志定时清理"
  else
    echo "OK 日志定时清理间隔 ${_v} 秒"
  fi
}

auto_log_cleanup_tick() {
  _interval=$(read_log_interval)
  [ "$_interval" -gt 0 ] || return 0
  _now=$(date +%s)
  _last=0
  if [ -f "$LOG_CLEAN_LAST_FILE" ]; then
    IFS= read -r _last < "$LOG_CLEAN_LAST_FILE" 2>/dev/null || _last=0
  fi
  case "$_last" in ''|*[!0-9]*) _last=0 ;; esac
  if [ "$_last" -le 0 ]; then
    printf '%s\n' "$_now" > "$LOG_CLEAN_LAST_FILE" 2>/dev/null
    return 0
  fi
  if [ $((_now - _last)) -lt "$_interval" ]; then
    return 0
  fi
  clear_log_files
  return 0
}

set_mode() {
  _m=$(printf '%s' "${1:-}" | tr -d ' \t\r\n' | tr 'A-Z' 'a-z')
  case "$_m" in
    rule|global|direct) ;;
    *) echo "ERR 模式必须是 rule|global|direct"; return 2 ;;
  esac
  if ! control_lock; then
    echo "ERR 已有模块操作正在进行"
    return 1
  fi
  case "$_m" in
    rule) _label="规则模式" ;;
    global) _label="全局模式" ;;
    direct) _label="直连模式" ;;
  esac
  mkdir -p "$RUNDIR"
  printf '%s\n' "$_m" > "$MODE_FILE"
  log "mode set to $_m"
  if [ -f "$MODDIR/disable" ]; then
    control_unlock
    echo "OK 已保存为${_label}，模块启用后生效"
    return 0
  fi
  do_stop
  start_service_bg
  control_unlock
  echo "OK 已切换到${_label}，核心重启中"
}

fetch_subscription() {
  _url=$1
  _out=$2
  if [ -x /system/bin/curl ]; then
    /system/bin/curl -fsSL --connect-timeout 10 --max-time 45 --retry 1 -A "ClashMeta/1.19.35" -H "Accept: */*" -o "$_out" "$_url"
  elif command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 10 --max-time 45 --retry 1 -A "ClashMeta/1.19.35" -H "Accept: */*" -o "$_out" "$_url"
  else
    return 127
  fi
}

sync_subscription_files() {
  _url=${1:-}
  case "$_url" in
    http://*|https://*) ;;
    *) echo "URL 必须以 http:// 或 https:// 开头"; return 2 ;;
  esac
  _url_clean=$(printf '%s' "$_url" | tr -d ' \t\r\n')
  if [ "$_url_clean" != "$_url" ]; then
    echo "URL 含空白字符"
    return 2
  fi
  mkdir -p "$RUNDIR"
  _tmp="$RUNDIR/subscription.tmp.$$"
  _test="$RUNDIR/subscription.test.$$.yaml"
  rm -f "$_tmp" "$_test"
  if ! fetch_subscription "$_url" "$_tmp" 2>>"$LOG"; then
    echo "下载失败，检查 URL 或系统 curl"
    rm -f "$_tmp"
    return 1
  fi
  if [ ! -s "$_tmp" ]; then
    echo "订阅返回空内容"
    rm -f "$_tmp"
    return 1
  fi
  if ! grep -q 'proxies:' "$_tmp" && ! grep -q 'proxy-groups:' "$_tmp" && ! grep -q 'proxy-providers:' "$_tmp"; then
    echo "内容不是 Clash 配置：缺少 proxies / proxy-groups / proxy-providers"
    rm -f "$_tmp"
    return 1
  fi
  for f in GEOIP.metadb GEOSITE.dat; do
    copy_geo_atomic "$GEODIR/$f" "$RUNDIR/$f"
  done
  sync_geodata_aliases
  if ! $AWK -v force_mode="$(read_mode)" -f "$MODDIR/scripts/gen_config.awk" "$_tmp" > "$_test" 2>"$RUNDIR/gen.log"; then
    echo "配置转换失败：$(tail -n 1 "$RUNDIR/gen.log" 2>/dev/null)"
    rm -f "$_tmp" "$_test"
    return 1
  fi
  if ! validate_core_config "$_test"; then
    echo "订阅校验失败：$(tail -n 1 "$RUNDIR/configtest.log" 2>/dev/null)"
    rm -f "$_tmp" "$_test"
    return 1
  fi
  if ! mv -f "$_tmp" "$SUB_SRC"; then
    echo "写入订阅配置失败"
    rm -f "$_tmp" "$_test"
    return 1
  fi
  printf '%s\n' "$_url" > "$SUB_URL_FILE"
  date +%s > "$SUB_TIME_FILE"
  rm -f "$_test"
  log "subscription sync ok"
  return 0
}

update_subscription() {
  _url=${1:-}
  if ! control_lock; then
    echo "ERR 已有模块操作正在进行"
    return 1
  fi
  if ! sub_lock; then
    control_unlock
    echo "ERR 已有订阅更新正在进行"
    return 1
  fi
  _rc=0
  _out=$(sync_subscription_files "$_url" 2>&1) || _rc=$?
  sub_unlock
  if [ "$_rc" -ne 0 ]; then
    control_unlock
    echo "ERR $_out"
    return "$_rc"
  fi
  log "subscription updated"
  if [ ! -f "$MODDIR/disable" ]; then
    do_stop
    start_service_bg
  fi
  control_unlock
  echo "OK 订阅已更新并通过核心校验，核心重启中"
  return 0
}

auto_subscription_tick() {
  [ -f "$SUB_URL_FILE" ] || return 0
  _interval=$(read_sub_interval)
  [ "$_interval" -gt 0 ] || return 0
  _now=$(date +%s)
  _last=0
  if [ -f "$SUB_TIME_FILE" ]; then
    _last=$(cat "$SUB_TIME_FILE" 2>/dev/null)
    case "$_last" in ''|*[!0-9]*) _last=0 ;; esac
  fi
  if [ "$_last" -gt 0 ] && [ $((_now - _last)) -lt "$_interval" ]; then
    return 0
  fi
  _try=0
  if [ -f "$SUB_LAST_TRY_FILE" ]; then
    _try=$(cat "$SUB_LAST_TRY_FILE" 2>/dev/null)
    case "$_try" in ''|*[!0-9]*) _try=0 ;; esac
  fi
  _retry=$_interval
  [ "$_retry" -gt "$SUB_RETRY_DELAY" ] && _retry=$SUB_RETRY_DELAY
  [ "$_retry" -lt 60 ] && _retry=60
  if [ "$_try" -gt 0 ] && [ $((_now - _try)) -lt "$_retry" ]; then
    return 0
  fi
  # Never hold the service loop while curl downloads: a 45s network timeout
  # would otherwise delay core/rule health checks and user commands.
  if [ -d "$RUNDIR/subscription.auto.lock" ]; then
    return 0
  fi
  mkdir -p "$RUNDIR" 2>/dev/null
  mkdir "$RUNDIR/subscription.auto.lock" 2>/dev/null || return 0
  printf '%s\n' "$_now" > "$SUB_LAST_TRY_FILE"
  _url=$(cat "$SUB_URL_FILE" 2>/dev/null)
  (
    trap 'rm -rf "$RUNDIR/subscription.auto.lock"' 0 HUP INT TERM
    if ! sub_lock; then
      log "subscription auto update skipped: lock busy"
      exit 0
    fi
    _rc=0
    _out=$(sync_subscription_files "$_url" 2>&1) || _rc=$?
    sub_unlock
    if [ "$_rc" -eq 0 ]; then
      log "subscription auto updated"
    else
      log "subscription auto update failed: $_out"
    fi
  ) >> "$LOG" 2>&1 &
  return 0
}

remove_subscription() {
  if ! control_lock; then
    echo "ERR 已有模块操作正在进行"
    return 1
  fi
  rm -f "$SUB_SRC" "$SUB_URL_FILE" "$SUB_TIME_FILE"
  log "subscription removed; fallback to FlClash config"
  if [ ! -f "$MODDIR/disable" ]; then
    do_stop
    start_service_bg
  fi
  control_unlock
  echo "OK 已移除订阅，回退到 FlClash 配置"
}

rules_lock() {
  mkdir -p "$RUNDIR" 2>/dev/null || return 1
  _i=0
  while ! mkdir "$RUNDIR/rules.lock" 2>/dev/null; do
    if [ -d "$RUNDIR/rules.lock" ]; then
      _started=$(cat "$RUNDIR/rules.lock/started" 2>/dev/null)
      case "$_started" in ''|*[!0-9]*) _started=0 ;; esac
      _now=$(date +%s)
      if [ "$_started" -gt 0 ] && [ $((_now - _started)) -gt 120 ]; then
        rm -rf "$RUNDIR/rules.lock"
        continue
      fi
    fi
    _i=$((_i + 1))
    [ "$_i" -ge 50 ] && return 1
    sleep 0.1
  done
  date +%s > "$RUNDIR/rules.lock/started" 2>/dev/null
  printf '%s\n' "$$" > "$RUNDIR/rules.lock/pid" 2>/dev/null
  return 0
}

rules_unlock() {
  rm -rf "$RUNDIR/rules.lock" 2>/dev/null
}

control_lock() {
  mkdir -p "$RUNDIR" 2>/dev/null || return 1
  _i=0
  while ! mkdir "$CONTROL_LOCK" 2>/dev/null; do
    if [ -d "$CONTROL_LOCK" ]; then
      _started=$(cat "$CONTROL_LOCK/started" 2>/dev/null)
      case "$_started" in ''|*[!0-9]*) _started=0 ;; esac
      _now=$(date +%s)
      if [ "$_started" -gt 0 ] && [ $((_now - _started)) -gt 180 ]; then
        rm -rf "$CONTROL_LOCK"
        continue
      fi
    fi
    _i=$((_i + 1))
    [ "$_i" -ge 30 ] && return 1
    sleep 0.2
  done
  date +%s > "$CONTROL_LOCK/started" 2>/dev/null
  printf '%s\n' "$$" > "$CONTROL_LOCK/pid" 2>/dev/null
  return 0
}

control_unlock() {
  rm -rf "$CONTROL_LOCK"
}

uid_ranges() {
  if [ -n "${KSU_TP_UID_RANGE:-}" ]; then
    printf '%s\n' "$KSU_TP_UID_RANGE"
    return 0
  fi
  _ranges="0-19999"
  _users=$(/system/bin/pm list users 2>/dev/null | /system/bin/sed -n 's/.*UserInfo{\([0-9][0-9]*\):.*/\1/p')
  for _uid in $_users; do
    [ "$_uid" -eq 0 ] 2>/dev/null && continue
    _base=$((_uid * 100000))
    _ranges="$_ranges $((_base))-$((_base + 19999))"
  done
  printf '%s\n' "$_ranges"
}

cleanup_rules() {
  _pmode=$(cat "$RULES_MODE_FILE" 2>/dev/null)
  _puids=$(cat "$RULES_UIDS_FILE" 2>/dev/null)
  _ranges=$(cat "$RULES_UID_RANGES_FILE" 2>/dev/null)
  _cur_ranges=$(uid_ranges)
  for _r in $_cur_ranges; do
    case " $_ranges " in *" $_r "*) ;; *) _ranges="$_ranges $_r" ;; esac
  done
  if [ "$_pmode" = "whitelist" ]; then
    for _u in $_puids; do
      while $IPT -t nat -D OUTPUT -p tcp -m owner --uid-owner "$_u" -j KSU_TPROXY_NAT 2>/dev/null; do :; done
      while $IPT -t nat -D OUTPUT -p tcp --dport 53 -m owner --uid-owner "$_u" -j KSU_TPROXY_DNS 2>/dev/null; do :; done
      while $IPT -t nat -D OUTPUT -p udp --dport 53 -m owner --uid-owner "$_u" -j KSU_TPROXY_DNS 2>/dev/null; do :; done
      while $IPT -t mangle -D OUTPUT -p udp -m owner --uid-owner "$_u" -j KSU_TPROXY_MARK 2>/dev/null; do :; done
      while $IPT6 -t filter -D OUTPUT -m owner --uid-owner "$_u" -j KSU_TPROXY_V6 2>/dev/null; do :; done
    done
  elif [ "$_pmode" = "blacklist" ]; then
    for _u in $_puids; do
      while $IPT -t nat -D OUTPUT -m owner --uid-owner "$_u" -j RETURN 2>/dev/null; do :; done
      while $IPT -t mangle -D OUTPUT -p udp -m owner --uid-owner "$_u" -j RETURN 2>/dev/null; do :; done
    done
  fi
  for _r in $_ranges; do
    while $IPT -t nat -D OUTPUT -p udp --dport 53 -m owner --uid-owner "$_r" -j KSU_TPROXY_DNS 2>/dev/null; do :; done
    while $IPT -t nat -D OUTPUT -p tcp --dport 53 -m owner --uid-owner "$_r" -j KSU_TPROXY_DNS 2>/dev/null; do :; done
    while $IPT -t nat -D OUTPUT -p tcp -m owner --uid-owner "$_r" -j KSU_TPROXY_NAT 2>/dev/null; do :; done
    while $IPT -t mangle -D OUTPUT -p udp -m owner --uid-owner "$_r" -j KSU_TPROXY_MARK 2>/dev/null; do :; done
    while $IPT6 -t filter -D OUTPUT -m owner --uid-owner "$_r" -j KSU_TPROXY_V6 2>/dev/null; do :; done
  done
  while $IPT -t mangle -D PREROUTING -p udp -m mark --mark "$MARK" -j KSU_TPROXY_UDP 2>/dev/null; do :; done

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
  rm -f "$RULES_MODE_FILE" "$RULES_UIDS_FILE" "$RULES_UID_RANGES_FILE"
  printf '0\n' > "$RULES_STATE_FILE"
}

apply_rules() {
  PROXY_UID=$(proxy_uid)
  APP_MODE=$(read_app_mode)
  APP_UIDS=$(selected_app_uids)
  [ -n "$APP_UIDS" ] || APP_MODE=off
  mkdir -p "$RUNDIR"
  _ranges=$(uid_ranges)

  $IPT -t nat -N KSU_TPROXY_DNS 2>/dev/null
  $IPT -t nat -F KSU_TPROXY_DNS
  $IPT -t nat -A KSU_TPROXY_DNS -m mark --mark "$CORE_MARK" -j RETURN
  $IPT -t nat -A KSU_TPROXY_DNS -m owner --uid-owner "$PROXY_UID" -j RETURN
  $IPT -t nat -A KSU_TPROXY_DNS -m owner --uid-owner 0 -j RETURN
  $IPT -t nat -A KSU_TPROXY_DNS -d 127.0.0.0/8 -j RETURN
  $IPT -t nat -A KSU_TPROXY_DNS -p udp -j REDIRECT --to-ports "$DNS_PORT"
  $IPT -t nat -A KSU_TPROXY_DNS -p tcp -j REDIRECT --to-ports "$DNS_PORT"

  $IPT -t nat -N KSU_TPROXY_NAT 2>/dev/null
  $IPT -t nat -F KSU_TPROXY_NAT
  $IPT -t nat -A KSU_TPROXY_NAT -p tcp --sport "$DNS_PORT" -j RETURN
  $IPT -t nat -A KSU_TPROXY_NAT -m mark --mark "$CORE_MARK" -j RETURN
  $IPT -t nat -A KSU_TPROXY_NAT -m owner --uid-owner "$PROXY_UID" -j RETURN
  $IPT -t nat -A KSU_TPROXY_NAT -m owner --uid-owner 0 -j RETURN
  for cidr in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4 255.255.255.255/32; do
    $IPT -t nat -A KSU_TPROXY_NAT -d "$cidr" -j RETURN
  done
  $IPT -t nat -A KSU_TPROXY_NAT -p tcp --dport 53 -j RETURN
  $IPT -t nat -A KSU_TPROXY_NAT -p tcp -j REDIRECT --to-ports "$REDIR_PORT"

  if [ "$APP_MODE" = "whitelist" ]; then
    for u in $APP_UIDS; do
      $IPT -t nat -I OUTPUT 1 -p tcp -m owner --uid-owner "$u" -j KSU_TPROXY_NAT
      $IPT -t nat -I OUTPUT 1 -p tcp --dport 53 -m owner --uid-owner "$u" -j KSU_TPROXY_DNS
      $IPT -t nat -I OUTPUT 1 -p udp --dport 53 -m owner --uid-owner "$u" -j KSU_TPROXY_DNS
    done
  else
    # Order after the three inserts: UDP53, TCP53, app TCP chain.
    for _r in $_ranges; do
      $IPT -t nat -I OUTPUT 1 -p tcp -m owner --uid-owner "$_r" -j KSU_TPROXY_NAT
      $IPT -t nat -I OUTPUT 1 -p tcp --dport 53 -m owner --uid-owner "$_r" -j KSU_TPROXY_DNS
      $IPT -t nat -I OUTPUT 1 -p udp --dport 53 -m owner --uid-owner "$_r" -j KSU_TPROXY_DNS
    done
    if [ "$APP_MODE" = "blacklist" ]; then
      for u in $APP_UIDS; do
        $IPT -t nat -I OUTPUT 1 -m owner --uid-owner "$u" -j RETURN
      done
    fi
  fi

  $IPT -t mangle -N KSU_TPROXY_MARK 2>/dev/null
  $IPT -t mangle -F KSU_TPROXY_MARK
  $IPT -t mangle -A KSU_TPROXY_MARK -p udp --sport "$DNS_PORT" -j RETURN
  $IPT -t mangle -A KSU_TPROXY_MARK -m mark --mark "$CORE_MARK" -j RETURN
  $IPT -t mangle -A KSU_TPROXY_MARK -m owner --uid-owner "$PROXY_UID" -j RETURN
  $IPT -t mangle -A KSU_TPROXY_MARK -m owner --uid-owner 0 -j RETURN
  for cidr in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4 255.255.255.255/32; do
    $IPT -t mangle -A KSU_TPROXY_MARK -d "$cidr" -j RETURN
  done
  $IPT -t mangle -A KSU_TPROXY_MARK -p udp --dport 53 -j RETURN
  $IPT -t mangle -A KSU_TPROXY_MARK -p udp -j MARK --set-mark "$MARK"

  $IPT -t mangle -N KSU_TPROXY_UDP 2>/dev/null
  $IPT -t mangle -F KSU_TPROXY_UDP
  $IPT -t mangle -A KSU_TPROXY_UDP -p udp -j TPROXY --on-port "$TPROXY_PORT" --tproxy-mark "$MARK"

  if [ "$APP_MODE" = "whitelist" ]; then
    for u in $APP_UIDS; do
      $IPT -t mangle -I OUTPUT 1 -p udp -m owner --uid-owner "$u" -j KSU_TPROXY_MARK
    done
  else
    for _r in $_ranges; do
      $IPT -t mangle -I OUTPUT 1 -p udp -m owner --uid-owner "$_r" -j KSU_TPROXY_MARK
    done
    if [ "$APP_MODE" = "blacklist" ]; then
      for u in $APP_UIDS; do
        $IPT -t mangle -I OUTPUT 1 -p udp -m owner --uid-owner "$u" -j RETURN
      done
    fi
  fi
  $IPT -t mangle -I PREROUTING 1 -p udp -m mark --mark "$MARK" -j KSU_TPROXY_UDP

  $IPT6 -t filter -N KSU_TPROXY_V6 2>/dev/null
  $IPT6 -t filter -F KSU_TPROXY_V6
  $IPT6 -t filter -A KSU_TPROXY_V6 -m owner --uid-owner "$PROXY_UID" -j RETURN
  $IPT6 -t filter -A KSU_TPROXY_V6 -m owner --uid-owner 0 -j RETURN
  for pkg in com.tencent.mm com.tencent.mobileqq com.tencent.tim com.tencent.qqlite com.tencent.wework com.ss.android.ugc.aweme com.ss.android.ugc.aweme.lite; do
    u=$(pkg_uid "$pkg")
    [ "$u" -gt 0 ] && $IPT6 -t filter -A KSU_TPROXY_V6 -m owner --uid-owner "$u" -j RETURN
  done
  if [ "$APP_MODE" = "blacklist" ]; then
    for u in $APP_UIDS; do
      $IPT6 -t filter -A KSU_TPROXY_V6 -m owner --uid-owner "$u" -j RETURN
    done
  fi
  $IPT6 -t filter -A KSU_TPROXY_V6 -p udp --dport 53 -j RETURN
  $IPT6 -t filter -A KSU_TPROXY_V6 -p tcp --dport 53 -j RETURN
  $IPT6 -t filter -A KSU_TPROXY_V6 -j REJECT --reject-with icmp6-adm-prohibited
  if [ "$APP_MODE" = "whitelist" ]; then
    for u in $APP_UIDS; do
      $IPT6 -t filter -I OUTPUT 1 -m owner --uid-owner "$u" -j KSU_TPROXY_V6
    done
  else
    for _r in $_ranges; do
      $IPT6 -t filter -I OUTPUT 1 -m owner --uid-owner "$_r" -j KSU_TPROXY_V6
    done
  fi

  $IP rule add fwmark "$MARK" lookup "$TABLE" pref 100
  $IP route replace local 0.0.0.0/0 dev lo table "$TABLE"
  printf '%s\n' "$APP_MODE" > "$RULES_MODE_FILE"
  printf '%s\n' "$APP_UIDS" > "$RULES_UIDS_FILE"
  printf '%s\n' "$_ranges" > "$RULES_UID_RANGES_FILE"
  printf '1\n' > "$RULES_STATE_FILE"
}

rules_present() {
  _amode=$(read_app_mode)
  _auids=$(selected_app_uids)
  [ -n "$_auids" ] || _amode=off
  _saved_mode=$(cat "$RULES_MODE_FILE" 2>/dev/null)
  _saved_uids=$(cat "$RULES_UIDS_FILE" 2>/dev/null)
  [ "$_amode" = "${_saved_mode:-off}" ] || return 1
  [ "$_auids" = "${_saved_uids:-}" ] || return 1

  _all=$($IPTSAVE 2>/dev/null)
  _all6=$($IP6TSAVE 2>/dev/null)
  _ranges=$(uid_ranges)
  if [ "$_amode" = "whitelist" ]; then
    for _u in $_auids; do
      case "$_all" in
        *"-A OUTPUT -p tcp -m owner --uid-owner $_u -j KSU_TPROXY_NAT"*) ;;
        *) return 1 ;;
      esac
      case "$_all" in
        *"-A OUTPUT -p udp -m udp --dport 53 -m owner --uid-owner $_u -j KSU_TPROXY_DNS"*) ;;
        *) return 1 ;;
      esac
      case "$_all" in
        *"-A OUTPUT -p tcp -m tcp --dport 53 -m owner --uid-owner $_u -j KSU_TPROXY_DNS"*) ;;
        *) return 1 ;;
      esac
      case "$_all" in
        *"-A OUTPUT -p udp -m owner --uid-owner $_u -j KSU_TPROXY_MARK"*) ;;
        *) return 1 ;;
      esac
      case "$_all6" in
        *"-A OUTPUT -m owner --uid-owner $_u -j KSU_TPROXY_V6"*) ;;
        *) return 1 ;;
      esac
    done
  else
    for _r in $_ranges; do
      case "$_all" in
        *"-A OUTPUT -p tcp -m owner --uid-owner $_r -j KSU_TPROXY_NAT"*) ;;
        *) return 1 ;;
      esac
      case "$_all" in
        *"-A OUTPUT -p udp -m udp --dport 53 -m owner --uid-owner $_r -j KSU_TPROXY_DNS"*) ;;
        *) return 1 ;;
      esac
      case "$_all" in
        *"-A OUTPUT -p tcp -m tcp --dport 53 -m owner --uid-owner $_r -j KSU_TPROXY_DNS"*) ;;
        *) return 1 ;;
      esac
      case "$_all" in
        *"-A OUTPUT -p udp -m owner --uid-owner $_r -j KSU_TPROXY_MARK"*) ;;
        *) return 1 ;;
      esac
      case "$_all6" in
        *"-A OUTPUT -m owner --uid-owner $_r -j KSU_TPROXY_V6"*) ;;
        *) return 1 ;;
      esac
    done
    if [ "$_amode" = "blacklist" ]; then
      for _u in $_auids; do
        case "$_all" in
          *"-A OUTPUT -m owner --uid-owner $_u -j RETURN"*) ;;
          *) return 1 ;;
        esac
        case "$_all" in
          *"-A OUTPUT -p udp -m owner --uid-owner $_u -j RETURN"*) ;;
          *) return 1 ;;
        esac
        case "$_all6" in
          *"-A KSU_TPROXY_V6 -m owner --uid-owner $_u -j RETURN"*) ;;
          *) return 1 ;;
        esac
      done
    fi
  fi

  case "$_all" in
    *"-A KSU_TPROXY_DNS -m owner --uid-owner 0 -j RETURN"*) ;;
    *) return 1 ;;
  esac
  case "$_all" in
    *"-A KSU_TPROXY_NAT -m owner --uid-owner 0 -j RETURN"*) ;;
    *) return 1 ;;
  esac
  case "$_all" in
    *"-A KSU_TPROXY_MARK -m owner --uid-owner 0 -j RETURN"*) ;;
    *) return 1 ;;
  esac
  case "$_all6" in
    *"-A KSU_TPROXY_V6 -m owner --uid-owner 0 -j RETURN"*) ;;
    *) return 1 ;;
  esac

  case "$_all" in
    *"-A PREROUTING -p udp -m mark --mark $MARK -j KSU_TPROXY_UDP"*) ;;
    *) return 1 ;;
  esac

  case "$_all6" in
    *"-A KSU_TPROXY_V6 -p udp -m udp --dport 53 -j RETURN"*) ;;
    *) return 1 ;;
  esac
  case "$_all6" in
    *"-A KSU_TPROXY_V6 -p tcp -m tcp --dport 53 -j RETURN"*) ;;
    *) return 1 ;;
  esac
  for pkg in com.tencent.mm com.tencent.mobileqq com.ss.android.ugc.aweme; do
    u=$(pkg_uid "$pkg")
    if [ "$u" -gt 0 ]; then
      case "$_all6" in
        *"-A KSU_TPROXY_V6 -m owner --uid-owner $u -j RETURN"*) ;;
        *) return 1 ;;
      esac
    fi
  done

  $IP rule show 2>/dev/null | grep -q "fwmark $MARK lookup $TABLE" || return 1
  $IP route show table "$TABLE" 2>/dev/null | grep -q "^local default dev lo" || return 1
  return 0
}

ensure_rules() {
  if rules_present; then
    printf '1\n' > "$RULES_STATE_FILE"
    return 0
  fi
  if ! rules_lock; then
    log "rules lock busy"
    return 1
  fi
  if rules_present; then
    rules_unlock
    printf '1\n' > "$RULES_STATE_FILE"
    return 0
  fi
  cleanup_rules
  apply_rules
  if rules_present; then
    log "rules applied"
    rules_unlock
    printf '1\n' > "$RULES_STATE_FILE"
    return 0
  fi
  log "rules apply failed"
  rules_unlock
  return 1
}

set_app_filter() {
  _mode=${1:-off}
  case "$_mode" in
    off|blacklist|whitelist) ;;
    *) echo "ERR 模式必须是 off|blacklist|whitelist"; return 2 ;;
  esac
  mkdir -p "$RUNDIR"
  if [ -f "$APP_TMP_FILE" ]; then
    _valid="$RUNDIR/apps_selected.new.$$"
    : > "$_valid"
    while IFS='|' read -r _pkg _uid; do
      case "$_pkg" in ''|*[!A-Za-z0-9._]*) continue ;; esac
      case "$_uid" in ''|*[!0-9]*) continue ;; esac
      [ "$_uid" -gt 0 ] || continue
      printf '%s|%s\n' "$_pkg" "$_uid" >> "$_valid"
    done < "$APP_TMP_FILE"
    if [ -s "$_valid" ]; then
      mv -f "$_valid" "$APP_LIST_FILE"
    else
      rm -f "$_valid" "$APP_LIST_FILE"
    fi
    rm -f "$APP_TMP_FILE"
  fi
  [ -s "$APP_LIST_FILE" ] || _mode=off
  printf '%s\n' "$_mode" > "$APP_MODE_FILE"
  log "app filter mode=$_mode"
  if [ -f "$MODDIR/disable" ]; then
    echo "OK 应用过滤已保存，模块启用后生效"
    return 0
  fi
  if ! rules_lock; then
    echo "ERR 规则正在被其他操作修改，请稍后重试"
    return 1
  fi
  cleanup_rules
  apply_rules
  if rules_present; then
    rules_unlock
    echo "OK 应用过滤已应用"
  else
    rules_unlock
    echo "ERR 应用过滤规则应用失败"
    return 1
  fi
}

get_app_filter() {
  _mode=$(read_app_mode)
  _items=""
  if [ -f "$APP_LIST_FILE" ]; then
    while IFS='|' read -r _pkg _uid; do
      case "$_pkg" in ''|'#'*) continue ;; esac
      case "$_uid" in ''|*[!0-9]*) continue ;; esac
      [ -n "$_items" ] && _items="$_items,"
      _items="$_items\"$_pkg|$_uid\""
    done < "$APP_LIST_FILE"
  fi
  printf '{"mode":"%s","apps":[%s]}\n' "$_mode" "$_items"
}

set_node_selection() {
  _group_enc=$(printf '%s' "${1:-}" | tr -d ' \t\r\n')
  _node="${2:-}"
  [ -n "$_group_enc" ] || { echo "ERR 缺少分组参数"; return 2; }
  [ -n "$_node" ] || { echo "ERR 缺少节点参数"; return 2; }
  mkdir -p "$RUNDIR"
  printf '%s\n' "$_group_enc" > "$NODE_GROUP_ENC_FILE"
  printf '%s\n' "$_node" > "$NODE_SELECTED_FILE"
  echo "OK 已保存节点选择"
}

apply_saved_node() {
  [ -f "$NODE_SELECTED_FILE" ] || return 1
  [ -f "$NODE_GROUP_ENC_FILE" ] || return 1
  IFS= read -r _node < "$NODE_SELECTED_FILE" 2>/dev/null || return 1
  IFS= read -r _group_enc < "$NODE_GROUP_ENC_FILE" 2>/dev/null || return 1
  [ -n "$_node" ] && [ -n "$_group_enc" ] || return 1
  _json=$(printf '%s' "$_node" | sed 's/\\/\\\\/g; s/"/\\"/g')
  /system/bin/curl -fsS --max-time 6 -o /dev/null \
    -X PUT -H 'Content-Type: application/json' \
    -d "{\"name\":\"$_json\"}" \
    "http://127.0.0.1:19097/proxies/$_group_enc" 2>/dev/null
}

service_loop() {
  mkdir -p "$RUNDIR"
  trap 'cleanup_rules; stop_core; rm -f "$RUNDIR/service.pid"; exit 0' HUP INT TERM
  # single instance guard
  if [ -f "$RUNDIR/service.pid" ]; then
    old=$(cat "$RUNDIR/service.pid" 2>/dev/null)
    if [ -n "$old" ] && [ "$old" != "$$" ] && kill -0 "$old" 2>/dev/null; then
      exit 0
    fi
  fi
  echo "$$" > "$RUNDIR/service.pid"

  src_sig=""
  IFS= read -r src_sig < "$SIG_FILE" 2>/dev/null || src_sig=""
  node_applied_key=""
  rules_active=0
  if rules_present; then
    rules_active=1
    printf '1\n' > "$RULES_STATE_FILE"
  fi
  notify_app_tile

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
      notify_app_tile
      exit 0
    fi
    if [ -d "$CONTROL_LOCK" ]; then
      _control_started=$(cat "$CONTROL_LOCK/started" 2>/dev/null)
      case "$_control_started" in ''|*[!0-9]*) _control_started=0 ;; esac
      _control_now=$(date +%s)
      if [ "$_control_started" -gt 0 ] && [ $((_control_now - _control_started)) -gt 180 ]; then
        rm -rf "$CONTROL_LOCK"
      fi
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

    sig="$cur_src:$($STAT -c '%Y:%s' "$cur_src" 2>/dev/null):$(read_mode):$($STAT -c '%Y:%s' "$MODDIR/scripts/gen_config.awk" 2>/dev/null)"
    if [ "$sig" != "$src_sig" ] || [ ! -f "$CONF" ]; then
      if prepare_config "$cur_src"; then
        if [ -n "$src_sig" ] || core_alive; then
          stop_core
        fi
        src_sig="$sig"
        printf '%s\n' "$sig" > "$SIG_FILE"
      fi
    fi

    if start_core; then
      if ensure_rules; then
        if [ "$rules_active" != "1" ]; then
          notify_app_tile
        fi
        rules_active=1
      fi
    else
      if [ "$rules_active" = "1" ]; then
        cleanup_rules
        rules_active=0
        notify_app_tile
      fi
      log "core unavailable; rules removed"
    fi
    auto_subscription_tick
    auto_log_cleanup_tick
    node_key=""
    if [ -f "$PIDFILE" ]; then
      node_key="$(cat "$PIDFILE" 2>/dev/null):$src_sig"
    fi
    if [ -n "$node_key" ] && [ "$node_key" != "$node_applied_key" ] && [ -f "$NODE_SELECTED_FILE" ] && [ -f "$NODE_GROUP_ENC_FILE" ]; then
      if apply_saved_node; then
        node_applied_key="$node_key"
      fi
    fi
    # Recover quickly when the core/rules are down; use a lighter interval
    # while everything is healthy.
    if [ "$rules_active" = "1" ]; then
      sleep 15
    else
      sleep 5
    fi
  done
}

case "${1:-service}" in
  service)
    service_loop
    ;;
  enable)
    if ! control_lock; then
      echo "ERR 已有模块操作正在进行"
      exit 1
    fi
    rm -f "$MODDIR/disable"
    start_service_bg
    control_unlock
    notify_app_tile
    echo "OK 已启用，核心启动中"
    ;;
  disable)
    if ! control_lock; then
      echo "ERR 已有模块操作正在进行"
      exit 1
    fi
    mkdir -p "$RUNDIR"
    : > "$MODDIR/disable"
    do_stop
    control_unlock
    notify_app_tile
    log "module disabled via control"
    echo "OK 已停用并清理规则"
    ;;
  restart)
    if ! control_lock; then
      echo "ERR 已有模块操作正在进行"
      exit 1
    fi
    if [ -f "$MODDIR/disable" ]; then
      control_unlock
      echo "ERR 模块处于停用状态，先启用"
      exit 3
    fi
    stop_service
    stop_core
    start_service_bg
    control_unlock
    notify_app_tile
    echo "OK 正在重启核心"
    ;;
  stop)
    if ! control_lock; then
      echo "ERR 已有模块操作正在进行"
      exit 1
    fi
    do_stop
    control_unlock
    notify_app_tile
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
  set-subscription-interval)
    set_subscription_interval "${2:-}"
    ;;
  set-mode)
    set_mode "${2:-}"
    ;;
  clear-log)
    clear_log
    ;;
  set-log-cleanup-interval)
    set_log_cleanup_interval "${2:-}"
    ;;
  set-node-selection)
    set_node_selection "${2:-}" "${3:-}"
    ;;
  get-app-filter)
    get_app_filter
    ;;
  set-app-filter)
    set_app_filter "${2:-off}"
    ;;
  status)
    echo "core_pid=$(cat "$PIDFILE" 2>/dev/null || echo none)"
    if rules_present; then echo "rules=present"; else echo "rules=missing"; fi
    echo "source=$(current_source)"
    echo "service_alive=$(service_alive && echo 1 || echo 0)"
    $SS -lntu 2>/dev/null | grep -E ":$REDIR_PORT|:$TPROXY_PORT|:$DNS_PORT" || true
    ;;
  *)
    echo "usage: $0 service|enable|disable|restart|stop|status|get-status|update-subscription <url>|remove-subscription|set-subscription-interval <seconds|off>|set-mode <rule|global|direct>|clear-log|set-log-cleanup-interval <seconds|off>|set-node-selection <group_encoded> <node>|get-app-filter|set-app-filter <off|blacklist|whitelist>"
    exit 2
    ;;
esac
