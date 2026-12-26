# Rewrite a Clash profile (FlClash generated or subscription YAML)
# for the standalone Concord core.
# Usage: awk -f gen_config.awk source.yaml > config.yaml
BEGIN {
  in_dns = 0
  in_tun = 0
  dns_seen = 0
  dns_listen = 0
  dns_indent = "  "
  tun_enable = 0
  tun_indent = "  "

  seen_mixed = 0
  seen_socks = 0
  seen_port = 0
  seen_redir = 0
  seen_tproxy = 0
  seen_controller = 0
  seen_mark = 0
  seen_geoauto = 0
  seen_mode = 0
  seen_log = 0
  rules_pending = 0
  rules_injected = 0
  if (force_mode == "") force_mode = "rule"
}

function emit_missing() {
  if (!seen_mixed) print "mixed-port: 0"
  if (!seen_socks) print "socks-port: 0"
  if (!seen_port) print "port: 0"
  if (!seen_redir) print "redir-port: 7892"
  if (!seen_tproxy) print "tproxy-port: 7893"
  if (!seen_controller) print "external-controller: 127.0.0.1:19097"
  if (!seen_geoauto) print "geo-auto-update: false"
  if (!seen_mode) print "mode: " force_mode
  if (!seen_log) print "log-level: warning"
  if (!dns_seen) {
    print ""
    print "dns:"
    print "  enable: true"
    print "  listen: 127.0.0.1:1053"
    print "  ipv6: false"
    print "  enhanced-mode: fake-ip"
    print "  fake-ip-range: 198.18.0.1/16"
    print "  default-nameserver:"
    print "    - 223.5.5.5"
    print "    - 119.29.29.29"
    print "  nameserver:"
    print "    - 223.5.5.5"
    print "    - 119.29.29.29"
  }
}

/^dns:/ {
  dns_seen = 1
  in_dns = 1
  in_tun = 0
  dns_indent = ""
  print
  next
}

in_dns {
  if ($0 ~ /^[^[:space:]]/) {
    if (!dns_listen) {
      print (dns_indent == "" ? "  " : dns_indent) "listen: 127.0.0.1:1053"
      dns_listen = 1
    }
    in_dns = 0
    # fall through to the top-level rules below
  } else {
    if (dns_indent == "" && $0 ~ /^[[:space:]]+[^[:space:]]/) {
      match($0, /^[[:space:]]+/)
      dns_indent = substr($0, 1, RLENGTH)
    }
    if ($0 ~ /^[[:space:]]+listen:/) {
      print (dns_indent == "" ? "  " : dns_indent) "listen: 127.0.0.1:1053"
      dns_listen = 1
      next
    }
    print
    next
  }
}

/^tun:/ {
  in_tun = 1
  tun_indent = ""
  print
  next
}

in_tun {
  if ($0 ~ /^[^[:space:]]/) {
    if (!tun_enable) print (tun_indent == "" ? "  " : tun_indent) "enable: false"
    in_tun = 0
  } else {
    if (tun_indent == "" && $0 ~ /^[[:space:]]+[^[:space:]]/) {
      match($0, /^[[:space:]]+/)
      tun_indent = substr($0, 1, RLENGTH)
    }
    if ($0 ~ /^[[:space:]]+enable:/) {
      print (tun_indent == "" ? "  " : tun_indent) "enable: false"
      tun_enable = 1
      next
    }
    print
    next
  }
}

/^mixed-port:/ { print "mixed-port: 0"; seen_mixed = 1; next }
/^socks-port:/ { print "socks-port: 0"; seen_socks = 1; next }
/^port:/ { print "port: 0"; seen_port = 1; next }
/^redir-port:/ { print "redir-port: 7892"; seen_redir = 1; next }
/^tproxy-port:/ { print "tproxy-port: 7893"; seen_tproxy = 1; next }
/^external-controller:/ { print "external-controller: 127.0.0.1:19097"; seen_controller = 1; next }
/^routing-mark:/ { seen_mark = 1; next }
/^geo-auto-update:/ { print "geo-auto-update: false"; seen_geoauto = 1; next }
/^mode:/ { print "mode: " force_mode; seen_mode = 1; next }
/^log-level:/ { print "log-level: warning"; seen_log = 1; next }
/^rules:[[:space:]]*$/ {
  print
  rules_pending = 1
  next
}

function emit_process_rules(indent) {
  print indent "- 'PROCESS-NAME,com.tencent.mm,DIRECT'"
  print indent "- 'PROCESS-NAME,com.tencent.mobileqq,DIRECT'"
  print indent "- 'PROCESS-NAME,com.tencent.tim,DIRECT'"
  print indent "- 'PROCESS-NAME,com.tencent.qqlite,DIRECT'"
  print indent "- 'PROCESS-NAME,com.tencent.wework,DIRECT'"
  print indent "- 'PROCESS-NAME,com.ss.android.ugc.aweme,DIRECT'"
  print indent "- 'PROCESS-NAME,com.ss.android.ugc.aweme.lite,DIRECT'"
  # DSH Go 的模型 / 图片接口中转站（https://38.175.201.118/v1）经代理节点不可达，固定直连。
  print indent "- 'IP-CIDR,38.175.201.118/32,DIRECT,no-resolve'"
  rules_injected = 1
}

rules_pending && !rules_injected {
  if ($0 ~ /^[[:space:]]*$/) {
    print
    next
  }
  if ($0 ~ /^[^[:space:]]/) {
    emit_process_rules("  ")
    rules_pending = 0
  } else if ($0 ~ /^[[:space:]]*-/) {
    match($0, /^[[:space:]]+/)
    emit_process_rules(substr($0, 1, RLENGTH))
    rules_pending = 0
  } else {
    print
    next
  }
}

{
  gsub(/http:\/\/cp\.cloudflare\.com\/generate_204/, "https://cp.cloudflare.com/generate_204")
  print
}

END {
  if (rules_pending && !rules_injected) emit_process_rules("  ")
  if (in_dns && !dns_listen) print (dns_indent == "" ? "  " : dns_indent) "listen: 127.0.0.1:1053"
  if (in_tun && !tun_enable) print (tun_indent == "" ? "  " : tun_indent) "enable: false"
  emit_missing()
}
