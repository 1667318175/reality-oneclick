#!/usr/bin/env bash
# 健康检查：二进制 / 配置语法 / 服务 / 监听 / 时间 / TLS 握手
set -uo pipefail

XRAY_BIN="/usr/local/bin/xray"
XRAY_CFG="/usr/local/etc/xray/config.json"

ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
bad()  { printf '\033[31m✗\033[0m %s\n' "$*"; }
info() { printf '\033[36m·\033[0m %s\n' "$*"; }
fatal=0

echo "xray-reality 健康检查"
echo "----------------------------------------"

[[ -x "$XRAY_BIN" ]] && ok "Xray: $("$XRAY_BIN" version | head -1)" \
  || { bad "Xray 未安装"; exit 1; }

[[ -f "$XRAY_CFG" ]] || { bad "配置文件不存在: $XRAY_CFG"; exit 1; }
"$XRAY_BIN" run -test -config "$XRAY_CFG" >/dev/null 2>&1 \
  && ok "配置语法正确" || { bad "配置语法错误"; fatal=1; }

systemctl is-active --quiet xray \
  && ok "服务运行中（自 $(systemctl show -p ActiveEnterTimestamp --value xray)）" \
  || { bad "服务未运行：systemctl status xray"; fatal=1; }

# 从配置解析端口与 SNI（优先 python3，缺失则用 grep 兜底）
PARSE=$(python3 - "$XRAY_CFG" <<'PY' 2>/dev/null || true
import json,sys
c=json.load(open(sys.argv[1]))
i=c["inbounds"][0]
print(i["port"], i["streamSettings"]["realitySettings"]["serverNames"][0])
PY
)
if [[ -z "$PARSE" ]]; then
  PORT=$(grep -oE '"port": *[0-9]+' "$XRAY_CFG" | head -1 | grep -oE '[0-9]+')
  SNI=$(grep -A3 '"serverNames"' "$XRAY_CFG" | grep -oE '"[a-zA-Z0-9.-]+"' | tr -d '"' | head -1)
fi
read -r PORT SNI <<<"${PARSE:-443 www.example.com}"

if ss -H -tln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${PORT}$"; then
  ok "端口 TCP/$PORT 监听中"
else
  bad "端口 TCP/$PORT 未监听"; fatal=1
fi

[[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == "yes" ]] \
  && ok "系统时间已同步" || bad "系统时间未同步（Reality 要求误差 < 90s）"

if command -v openssl >/dev/null 2>&1; then
  out=$(echo | timeout 8 openssl s_client -connect "127.0.0.1:${PORT}" \
        -servername "$SNI" -tls1_3 2>/dev/null | grep -cE 'Cipher is|CONNECTED' || true)
  [[ "${out:-0}" -gt 0 ]] \
    && ok "本机 TLS1.3 握手正常（SNI=$SNI）" \
    || { bad "本机 TLS 握手异常（SNI=$SNI）"; fatal=1; }
else
  info "未安装 openssl，跳过 TLS 握手测试"
fi

echo "----------------------------------------"
if [[ "$fatal" -eq 0 ]]; then
  ok "全部检查通过"
else
  bad "存在异常，见上方"
fi
echo "提示: 外部可达性无法在本机判断，请从客户端实测。"
exit "$fatal"
