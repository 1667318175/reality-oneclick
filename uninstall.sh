#!/usr/bin/env bash
# 卸载：停止服务、移除配置与输出文件（可选择性删除 Xray 本体）
set -euo pipefail

XRAY_CFG_DIR="/usr/local/etc/xray"
XRAY_CFG="$XRAY_CFG_DIR/config.json"
OUT_DIR="/root/xray-client"
PURGE=0

for a in "$@"; do
  case "$a" in
    --purge) PURGE=1 ;;
    -h|--help) echo "用法: bash uninstall.sh [--purge]  (--purge 同时卸载 Xray 本体)"; exit 0 ;;
    *) echo "未知参数: $a"; exit 1 ;;
  esac
done

[[ ${EUID:-$(id -u)} -eq 0 ]] || { echo "请用 root 运行"; exit 1; }

echo "▶ 停止并禁用 xray"
systemctl stop xray 2>/dev/null || true
systemctl disable xray 2>/dev/null || true

if [[ -f "$XRAY_CFG" ]]; then
  BAK="$XRAY_CFG.removed.$(date +%s)"
  cp -a "$XRAY_CFG" "$BAK"
  echo "  配置已备份到 $BAK"
  rm -f "$XRAY_CFG"
fi

rm -rf "$OUT_DIR"
echo "  已清理 $OUT_DIR"

if [[ "$PURGE" -eq 1 ]]; then
  echo "▶ 卸载 Xray 本体"
  if [[ -x /usr/local/bin/xray ]]; then
    curl -fsSL --max-time 60 \
      https://github.com/XTLS/Xray-install/raw/main/install-release.sh -o /tmp/xray-install.sh \
      && bash /tmp/xray-install.sh remove || echo "  卸载脚本执行失败，可手动删除 /usr/local/bin/xray"
  fi
else
  echo "  保留 Xray 本体（如需彻底删除：bash uninstall.sh --purge）"
fi

echo
echo "✓ 完成。若防火墙规则需要回收，请手动执行："
echo "    ufw delete allow <端口>/tcp"
echo "    firewall-cmd --permanent --remove-port=<端口>/tcp && firewall-cmd --reload"
