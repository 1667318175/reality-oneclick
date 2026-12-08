#!/usr/bin/env bash
# =============================================================================
# xray-reality-oneclick — VLESS + Reality + XTLS-Vision 一键部署
# 无需域名、无需证书；探测者看到的是真实第三方站点
#
# 用法:
#   bash install.sh                       # 默认 443 端口，自动挑选伪装目标
#   bash install.sh --port 2096           # 指定端口
#   bash install.sh --dest www.cloudflare.com
#   bash install.sh --users 3             # 生成 3 个用户
#   bash install.sh --dry-run             # 只探测并打印方案，不改任何东西
# =============================================================================
set -euo pipefail

SCRIPT_VERSION="1.0.0"
XRAY_BIN="/usr/local/bin/xray"
XRAY_CFG_DIR="/usr/local/etc/xray"
XRAY_CFG="$XRAY_CFG_DIR/config.json"
OUT_DIR="/root/xray-client"

PORT="${PORT:-443}"
DEST="${DEST:-auto}"
SNI="${SNI:-}"
USERS="${USERS:-1}"
FINGERPRINT="${FINGERPRINT:-chrome}"
XRAY_VERSION="${XRAY_VERSION:-latest}"
DRY_RUN=0
NO_FIREWALL=0
NO_SERVICE=0
ASSUME_YES=0

c_r() { printf '\033[31m%s\033[0m\n' "$*"; }
c_g() { printf '\033[32m%s\033[0m\n' "$*"; }
c_y() { printf '\033[33m%s\033[0m\n' "$*"; }
c_b() { printf '\033[36m%s\033[0m\n' "$*"; }
die() { c_r "✗ $*"; exit 1; }
step() { printf '\n\033[36m▶ %s\033[0m\n' "$*"; }

usage() {
  cat <<'USAGE'
xray-reality-oneclick — VLESS + Reality + XTLS-Vision 一键部署

用法: bash install.sh [选项]

选项:
  --port <n>        监听端口（默认 443）
  --dest <domain>   伪装目标域名（默认自动测速挑选）
  --sni <domain>    serverNames（默认与 --dest 相同）
  --users <n>       生成 n 个用户 UUID（默认 1）
  --fingerprint <f> 客户端指纹提示，写入输出（默认 chrome）
  --xray-version v  指定 Xray 版本（默认 latest）
  --no-firewall     不自动改防火墙
  --no-service      只写配置并自测，不注册 systemd 服务（容器/CI 用）
  --dry-run         只探测并打印方案，不做任何修改
  -y, --yes         跳过确认
  -h, --help        显示帮助

示例:
  bash install.sh --port 443
  bash install.sh --port 2096 --dest www.microsoft.com --users 2
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --port)          PORT="${2:?}"; shift 2 ;;
    --dest)          DEST="${2:?}"; shift 2 ;;
    --sni)           SNI="${2:?}"; shift 2 ;;
    --users)         USERS="${2:?}"; shift 2 ;;
    --fingerprint)   FINGERPRINT="${2:?}"; shift 2 ;;
    --xray-version)  XRAY_VERSION="${2:?}"; shift 2 ;;
    --no-firewall)   NO_FIREWALL=1; shift ;;
    --no-service)    NO_SERVICE=1; shift ;;
    --dry-run)       DRY_RUN=1; shift ;;
    -y|--yes)        ASSUME_YES=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *) die "未知参数: $1（用 --help 查看用法）" ;;
  esac
done

# ---------------------------------------------------------------------------
# 0. 环境检查
# ---------------------------------------------------------------------------
need_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "请用 root 运行（sudo bash install.sh ...）"
}

detect_env() {
  step "环境检测"
  [[ -f /etc/os-release ]] || die "无法识别系统（缺少 /etc/os-release）"
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_NAME="${PRETTY_NAME:-$ID}"
  ARCH="$(uname -m)"
  if ! command -v systemctl >/dev/null; then
    [[ $NO_SERVICE -eq 1 ]] || die "未检测到 systemd；如仅需生成配置，加 --no-service"
  fi
  command -v curl >/dev/null || die "缺少 curl，请先安装：apt install -y curl / yum install -y curl"
  c_g "  系统: $OS_NAME ($ARCH)"

  TIME_OK=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown)
  [[ "$TIME_OK" == "yes" ]] || c_y "  ⚠ 系统时间未同步，Reality 对时间敏感（误差需 < 90s）"

  PUBLIC_IP="${PUBLIC_IP:-}"
  if [[ -z "$PUBLIC_IP" ]]; then
    PUBLIC_IP=$(curl -4 -sS --max-time 6 https://api.ipify.org 2>/dev/null \
             || curl -4 -sS --max-time 6 https://ifconfig.me 2>/dev/null \
             || true)
  fi
  [[ -n "$PUBLIC_IP" ]] || die "无法探测公网 IP，请用 PUBLIC_IP=x.x.x.x 显式指定"
  c_g "  公网 IP: $PUBLIC_IP"
}

check_port() {
  step "端口检查 TCP/$PORT"
  if ss -H -tln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${PORT}$"; then
    c_y "  端口 $PORT 已被占用："
    ss -H -tlnp 2>/dev/null | grep -E "[:.]${PORT} " || true
    die "请换一个端口：--port 2096"
  fi
  c_g "  端口 $PORT 空闲"
}

# ---------------------------------------------------------------------------
# 1. 挑选伪装目标
# ---------------------------------------------------------------------------
# 按优先级排列：越靠前越"安全"（大厂中性站点、全球可达、大陆一般不被墙）
# 自动挑选 = 在可达的候选里，取 优先级*100 + 延迟 最小者，而不是单纯最快
PRIORITY="www.cloudflare.com www.microsoft.com www.apple.com www.bing.com \
www.samsung.com www.nvidia.com www.icloud.com www.adobe.com www.tesla.com \
www.wikipedia.org www.github.com"

probe_dest() {
  # $1 = domain -> 输出 "毫秒 http版本"，失败输出空
  local d="$1" out ms ver
  out=$(curl -sS -o /dev/null --max-time 8 --tlsv1.3 --http2 \
        -w "%{time_appconnect} %{http_version}" "https://$d/" 2>/dev/null || true)
  if [[ -z "$out" ]]; then
    # 老 curl 不支持 --tlsv1.3 时降级重试
    out=$(curl -sS -o /dev/null --max-time 8 \
          -w "%{time_appconnect} %{http_version}" "https://$d/" 2>/dev/null || true)
  fi
  ms=$(awk '{print $1}' <<<"$out")
  ver=$(awk '{print $2}' <<<"$out")
  [[ -z "$ms" || "$ms" == "0.000000" ]] && return 1
  echo "$(awk -v a="$ms" 'BEGIN{printf "%d", a*1000}') ${ver:-?}"
}

pick_dest() {
  step "挑选伪装目标（白名单优先级 + 实测延迟）"
  local best="" best_score=999999 d info ms ver idx=0 score
  for d in $PRIORITY; do
    idx=$((idx + 1))
    info=$(probe_dest "$d" 2>/dev/null || true)
    if [[ -z "$info" ]]; then
      printf '   %-24s 跳过（不可达）\n' "$d"
      continue
    fi
    ms=${info% *}; ver=${info#* }
    score=$((idx * 100 + ms))
    printf '   %-24s %5sms  h%-4s 综合分 %s\n' "$d" "$ms" "$ver" "$score"
    if (( score < best_score )); then best="$d"; best_ms="$ms"; best_score=$score; fi
  done
  [[ -n "$best" ]] || die "没有可用伪装目标，请用 --dest 手动指定"
  DEST="$best"
  c_g "  → 选中: $DEST (${best_ms}ms)"
}

validate_dest() {
  local info
  info=$(probe_dest "$DEST" 2>/dev/null || true)
  [[ -n "$info" ]] || die "伪装目标 $DEST 不可达或不支持 TLS1.3，换一个"
  c_g "  伪装目标校验通过: $DEST ($info)"
}

# ---------------------------------------------------------------------------
# 2. 安装 Xray
# ---------------------------------------------------------------------------
install_xray() {
  step "安装 Xray-core"
  if [[ -x "$XRAY_BIN" ]]; then
    c_g "  已安装: $($XRAY_BIN version | head -1)"
    return
  fi
  local url="https://github.com/XTLS/Xray-install/raw/main/install-release.sh"
  curl -fsSL --max-time 60 "$url" -o /tmp/xray-install.sh \
    || die "下载安装脚本失败（检查网络或手动安装）"

  # 兜底：精简系统/容器/OpenVZ 可能没有 systemd-sysusers，
  # 官方安装脚本会因 "xray 用户不存在" 直接失败，这里先建好
  if ! id xray >/dev/null 2>&1; then
    getent group xray >/dev/null 2>&1 || groupadd -r xray 2>/dev/null || true
    local nologin
    nologin="$(command -v nologin || echo /usr/sbin/nologin)"
    useradd -r -g xray -d /var/lib/xray -s "$nologin" xray 2>/dev/null || true
  fi

  if [[ "$XRAY_VERSION" == "latest" ]]; then
    bash /tmp/xray-install.sh install
  else
    bash /tmp/xray-install.sh install --version "$XRAY_VERSION"
  fi
  [[ -x "$XRAY_BIN" ]] || die "Xray 安装失败"
  c_g "  已安装: $($XRAY_BIN version | head -1)"
}

# ---------------------------------------------------------------------------
# 3. 生成凭据（兼容各版本 x25519 输出格式）
# ---------------------------------------------------------------------------
gen_creds() {
  step "生成凭据"
  declare -gA UUIDS
  local i
  for i in $(seq 1 "$USERS"); do
    UUIDS[$i]="$("$XRAY_BIN" uuid)"
  done
  c_g "  UUID × $USERS 已生成"

  local kp
  kp="$("$XRAY_BIN" x25519)"
  # 新版: PrivateKey: / Password (PublicKey):
  # 旧版: Private key: / Public key:
  PRIVATE_KEY=$(awk -F': *' 'tolower($1) ~ /private/ {print $2; exit}' <<<"$kp")
  PUBLIC_KEY=$(awk -F': *' 'tolower($1) ~ /public/  {print $2; exit}' <<<"$kp")
  [[ -n "$PUBLIC_KEY" ]] || PUBLIC_KEY=$(awk -F': *' 'tolower($1) ~ /password/ {print $2; exit}' <<<"$kp")
  [[ -n "$PRIVATE_KEY" && -n "$PUBLIC_KEY" ]] \
    || die "解析 x25519 输出失败，请手动执行 xray x25519 查看格式"

  SHORT_ID="$(openssl rand -hex 8 2>/dev/null || head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  c_g "  Reality 密钥对 + ShortID 已生成"
}

# ---------------------------------------------------------------------------
# 4. 写配置
# ---------------------------------------------------------------------------
write_config() {
  step "写入配置 $XRAY_CFG"
  mkdir -p "$XRAY_CFG_DIR"
  if [[ -f "$XRAY_CFG" ]]; then
    local bak="$XRAY_CFG.bak.$(date +%s)"
    cp -a "$XRAY_CFG" "$bak"
    c_y "  已备份旧配置 → $bak"
  fi

  local clients="" i
  for i in $(seq 1 "$USERS"); do
    clients+="      { \"id\": \"${UUIDS[$i]}\", \"flow\": \"xtls-rprx-vision\", \"email\": \"user${i}\" }"
    [[ $i -lt $USERS ]] && clients+=","
    clients+=$'\n'
  done

  cat > "$XRAY_CFG" <<EOF
{
  "log": {
    "loglevel": "warning",
    "access": "none"
  },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
${clients}        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${DEST}:443",
          "xver": 0,
          "serverNames": [ "${SNI}" ],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": [ "${SHORT_ID}" ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [ "http", "tls", "quic" ]
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "routing": {
    "rules": [
      { "type": "field", "ip": [ "geoip:private" ], "outboundTag": "block" }
    ]
  }
}
EOF

  "$XRAY_BIN" run -test -config "$XRAY_CFG" >/dev/null 2>&1 \
    || die "配置校验失败，执行 xray run -test -config $XRAY_CFG 查看原因"
  c_g "  配置校验通过"
}

# ---------------------------------------------------------------------------
# 5. 防火墙
# ---------------------------------------------------------------------------
open_firewall() {
  [[ "$NO_FIREWALL" -eq 1 ]] && { c_y "  跳过防火墙（--no-firewall）"; return; }
  step "防火墙放行 TCP/$PORT"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "${PORT}/tcp" >/dev/null && c_g "  ufw 已放行"
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port="${PORT}/tcp" >/dev/null
    firewall-cmd --reload >/dev/null
    c_g "  firewalld 已放行"
  else
    c_y "  未检测到 ufw/firewalld；若为云服务器，请务必在安全组放行 TCP/$PORT"
  fi
}

# ---------------------------------------------------------------------------
# 6. 启动 + 自测
# ---------------------------------------------------------------------------
start_service() {
  step "启动服务"
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable xray >/dev/null 2>&1 || true
  systemctl restart xray
  sleep 2
  systemctl is-active --quiet xray || die "xray 启动失败：journalctl -u xray -n 50"
  c_g "  xray 已运行（开机自启）"

  # 端口级别的警告（Reality 官方建议 443）
  if [[ "$PORT" != "443" ]]; then
    c_y "  提示: Reality 在非 443 端口会增加被封锁概率（Xray 自身也会打印此警告）"
  fi
}

verify_loopback() {
  step "本机全链路自测"

  # 服务若未运行（例如 --no-service 模式），这里临时拉起来，测完关掉
  local srv_pid="" started_by_us=0
  if ! ss -H -tln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${PORT}$"; then
    "$XRAY_BIN" run -c "$XRAY_CFG" >/tmp/xray-selftest-server.log 2>&1 &
    srv_pid=$!
    started_by_us=1
    sleep 2
  fi

  local tmp port=18080
  tmp=$(mktemp /tmp/xray-selftest.XXXXXX.json)
  cat > "$tmp" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    { "listen": "127.0.0.1", "port": ${port}, "protocol": "socks",
      "settings": { "udp": true, "auth": "noauth" } }
  ],
  "outbounds": [
    { "protocol": "vless",
      "settings": { "vnext": [ { "address": "127.0.0.1", "port": ${PORT},
        "users": [ { "id": "${UUIDS[1]}", "encryption": "none",
                     "flow": "xtls-rprx-vision" } ] } ] },
      "streamSettings": { "network": "tcp", "security": "reality",
        "realitySettings": { "serverName": "${SNI}",
          "fingerprint": "${FINGERPRINT}",
          "publicKey": "${PUBLIC_KEY}", "shortId": "${SHORT_ID}" } } }
  ]
}
EOF
  "$XRAY_BIN" run -c "$tmp" >/tmp/xray-selftest.log 2>&1 &
  local pid=$!
  sleep 2
  local code
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 12 \
         -x "socks5h://127.0.0.1:${port}" https://www.gstatic.com/generate_204 2>/dev/null || true)
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -f "$tmp"

  # 清理临时拉起的服务端
  if [[ "$started_by_us" -eq 1 && -n "$srv_pid" ]]; then
    kill "$srv_pid" 2>/dev/null || true
    wait "$srv_pid" 2>/dev/null || true
  fi

  if [[ "$code" == "204" ]]; then
    c_g "  通过（Reality 握手 + Vision + 出站均正常）"
  else
    c_y "  自测返回 [$code]；日志: /tmp/xray-selftest.log"
    c_y "  常见原因: 伪装目标在本机不可达、时间未同步、端口被上游拦截"
  fi
}

# ---------------------------------------------------------------------------
# 7. 输出客户端配置
# ---------------------------------------------------------------------------
emit_clients() {
  step "生成客户端配置"
  mkdir -p "$OUT_DIR"
  local i link
  : > "$OUT_DIR/links.txt"
  for i in $(seq 1 "$USERS"); do
    link="vless://${UUIDS[$i]}@${PUBLIC_IP}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=${FINGERPRINT}&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp#Reality-${PUBLIC_IP}-${i}"
    echo "$link" >> "$OUT_DIR/links.txt"
  done

  {
    echo "# Clash / Mihomo — 由 xray-reality-oneclick 生成"
    echo "mixed-port: 7890"
    echo "allow-lan: false"
    echo "mode: rule"
    echo "log-level: info"
    echo "ipv6: false"
    echo "proxies:"
    for i in $(seq 1 "$USERS"); do
      cat <<EOF
  - name: "Reality-${i}"
    type: vless
    server: ${PUBLIC_IP}
    port: ${PORT}
    uuid: ${UUIDS[$i]}
    network: tcp
    tls: true
    udp: true
    flow: xtls-rprx-vision
    servername: ${SNI}
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: ${SHORT_ID}
    client-fingerprint: ${FINGERPRINT}
EOF
    done
    echo "proxy-groups:"
    echo "  - name: \"PROXY\""
    echo "    type: select"
    printf '    proxies: ['
    for i in $(seq 1 "$USERS"); do printf '"Reality-%s", ' "$i"; done
    echo "DIRECT]"
    echo "rules:"
    echo "  - GEOIP,CN,DIRECT"
    echo "  - MATCH,PROXY"
  } > "$OUT_DIR/clash.yaml"

  base64 -w0 "$OUT_DIR/links.txt" > "$OUT_DIR/sub.txt" 2>/dev/null \
    || base64 "$OUT_DIR/links.txt" | tr -d '\n' > "$OUT_DIR/sub.txt"

  chmod 600 "$OUT_DIR"/* 2>/dev/null || true
  c_g "  已写入 $OUT_DIR/"
}

print_summary() {
  echo
  c_g "════════════════════════════════════════════════════════════"
  c_g " 部署完成（xray-reality-oneclick v${SCRIPT_VERSION}）"
  c_g "════════════════════════════════════════════════════════════"
  echo
  printf '  服务器      : %s:%s\n' "$PUBLIC_IP" "$PORT"
  printf '  伪装目标    : %s（TLS1.3，探测者看到的是它）\n' "$DEST"
  printf '  serverNames : %s\n' "$SNI"
  printf '  ShortID     : %s\n' "$SHORT_ID"
  printf '  用户数      : %s\n' "$USERS"
  echo
  c_b "  v2rayN / vless 链接:"
  cat "$OUT_DIR/links.txt" | sed 's/^/    /'
  echo
  c_b "  Clash / Mihomo 配置:  $OUT_DIR/clash.yaml"
  c_b "  订阅(base64):         $OUT_DIR/sub.txt"
  echo
  c_y "  客户端关键参数:"
  printf '    flow=%s  security=reality  fp=%s\n' "xtls-rprx-vision" "$FINGERPRINT"
  printf '    pbk=%s\n' "$PUBLIC_KEY"
  printf '    sid=%s\n' "$SHORT_ID"
  echo
  c_y "  运维:"
  echo "    systemctl status xray"
  echo "    journalctl -u xray -f"
  echo "    xray run -test -config $XRAY_CFG"
  echo "    卸载: bash uninstall.sh"
  echo
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
main() {
  echo
  c_b "xray-reality-oneclick v${SCRIPT_VERSION}"
  c_b "VLESS + Reality + XTLS-Vision 一键部署"
  need_root
  detect_env

  [[ "$DEST" == "auto" ]] && pick_dest || validate_dest
  [[ -z "$SNI" ]] && SNI="$DEST"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo
    c_y "  [dry-run] 将执行: 安装 Xray → 写 $XRAY_CFG → 放行 TCP/$PORT → 启动 → 自测"
    c_y "  [dry-run] 以上仅探测，未做任何修改"
    echo
    exit 0
  fi

  check_port
  if [[ "$ASSUME_YES" -eq 0 ]]; then
    echo
    c_y "  即将部署到 $PUBLIC_IP:$PORT，伪装目标 $DEST"
    read -rp "  继续？[y/N] " ans
    [[ "$ans" =~ ^[Yy]$ ]] || die "已取消"
  fi

  install_xray
  gen_creds
  write_config
  if [[ $NO_SERVICE -eq 0 ]]; then
    open_firewall
    start_service
  else
    c_y "  跳过服务注册与防火墙（--no-service）"
  fi
  verify_loopback
  emit_clients
  print_summary
}

main "$@"
