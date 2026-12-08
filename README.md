# reality-oneclick

一条命令在任何 Linux VPS 上部署 **VLESS + Reality + XTLS-Vision**。
**不需要域名、不需要证书**；探测者访问你的端口，看到的是真实第三方网站。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/1667318175/reality-oneclick/main/install.sh) --port 443
```

---

## 特性

- **零域名、零证书**：Reality 借用真实站点的 TLS 证书，主动探测无解
- **自动挑选伪装目标**：从候选站点里实测 TLS1.3 可达性与延迟，选最快的
- **兼容各版本 `xray x25519` 输出**：新版是 `Password (PublicKey):`，旧版是 `Public key:`，两种都能解析
- **部署后自测**：自动起一个临时客户端做真实拨号，返回 204 才算成功
- **开箱产出客户端配置**：vless 链接、Clash YAML、base64 订阅，统一放在 `/root/xray-client/`
- **幂等**：重复执行会备份旧配置，不会把机器搞乱
- **可回滚**：`uninstall.sh` 一键卸载

## 环境要求

| 项 | 要求 |
|---|---|
| 系统 | Debian 10+ / Ubuntu 18.04+ / CentOS 8+ / Rocky / Alma / Fedora 等（需 systemd） |
| 权限 | root |
| 依赖 | `curl`、`ss`（iproute2）、`systemctl` |
| 网络 | 能访问 GitHub（下载 Xray） |
| 云安全组 | **必须放行你选的 TCP 端口**（这一步脚本无法代办） |

## 快速开始

### 1. 交互式部署

```bash
git clone https://github.com/1667318175/reality-oneclick.git
cd reality-oneclick
sudo bash install.sh --port 443
```

### 2. 非交互（适合自动化）

```bash
sudo bash install.sh --port 443 --users 2 -y
```

### 3. 先看方案不动手

```bash
sudo bash install.sh --port 443 --dry-run
```

会打印：系统信息、公网 IP、端口占用、**所有候选伪装目标的实测延迟**，然后退出。

## 参数

| 参数 | 说明 | 默认 |
|---|---|---|
| `--port <n>` | 监听端口 | `443` |
| `--dest <domain>` | 伪装目标域名 | 自动测速挑选 |
| `--sni <domain>` | `serverNames` | 与 `--dest` 相同 |
| `--users <n>` | 生成 n 个 UUID | `1` |
| `--fingerprint <f>` | 客户端指纹（写入输出） | `chrome` |
| `--xray-version <v>` | 指定 Xray 版本 | `latest` |
| `--no-firewall` | 不改防火墙 | 关闭 |
| `--no-service` | 只写配置并自测，不注册 systemd（容器/CI 用） | 关闭 |
| `--dry-run` | 只探测不修改 | 关闭 |
| `-y, --yes` | 跳过确认 | 关闭 |

## 部署后产出

```
/root/xray-client/
├── links.txt     # 每行一条 vless:// 链接，直接粘进 v2rayN
├── clash.yaml    # Clash / Mihomo 完整配置
└── sub.txt       # base64 订阅（v2rayN 订阅用）
```

### v2rayN

`服务器 → 从剪贴板导入`，粘贴 `links.txt` 里的一条即可。
或手动填写：

| 字段 | 值 |
|---|---|
| 地址 / 端口 | 你的 IP / 部署端口 |
| 用户ID | `links.txt` 里的 UUID |
| 流控 | `xtls-rprx-vision` |
| 传输层安全 | `reality` |
| SNI | 部署时打印的 `serverNames` |
| Fingerprint | `chrome` |
| PublicKey | 部署时打印的 `pbk` |
| ShortId | 部署时打印的 `sid` |

### Clash / Mihomo

直接把 `clash.yaml` 作为配置，或把其中 `proxies:` 段并入现有配置。
**必须用 Mihomo 内核**（Clash Verge Rev / FlClash / Nyanpasu），原版 Clash 不支持 Reality。

## 运维

```bash
bash check.sh                     # 健康检查（配置/服务/端口/时间/TLS 握手）
systemctl status xray
journalctl -u xray -f
xray run -test -config /usr/local/etc/xray/config.json
bash uninstall.sh                 # 卸载（保留 Xray 本体）
bash uninstall.sh --purge         # 彻底卸载
```

## 选端口：为什么默认 443，但你可能要用别的

Reality 官方建议 443，因为"TLS 服务开在非标端口"本身就是个弱信号。但现实中：

1. 443 常被 nginx/Caddy 占用 → 脚本会报错让你换端口
2. **某些 IP 的 443 会在大陆方向被针对性 RST**（连明文 HTTP 都断），而同 IP 的 8443 正常 → 这时必须换端口
3. 部分机房只放行少数端口 → 换端口后还要去云安全组加规则

判断方法（从大陆客户端执行）：

```bash
curl -k -I --max-time 8 https://你的IP:端口/
# 返回 200/400/证书错误 都说明端口通；连接被重置或超时 = 端口被拦
```

## 选伪装目标：最容易踩的坑

脚本会自动测速，但**自动挑选无法判断"这个域名在中国大陆是否被墙"**。这是实战中翻车最多的地方：

> 我们曾用 `www.hk01.com` 做伪装目标，结果 `hk01.com` 本身被 GFW 封锁 —— 任何 IP 上带这个 SNI 的 TLS 握手都会被 RST。**代理直接不可用，而且看起来像是"配置错了"。**

所以：

- **不要用被墙的域名**（新闻站、境外社交、部分香港媒体）
- 优先用大厂中性站点：`www.cloudflare.com`、`www.microsoft.com`、`www.apple.com`
- 部署后在**大陆客户端**实测一次；如果握手失败，换 `--dest` 重跑

改目标只需重跑（会自动备份旧配置）：

```bash
sudo bash install.sh --port 443 --dest www.microsoft.com
```

## 排错

| 现象 | 原因 / 处理 |
|---|---|
| `端口 x 已被占用` | 换端口：`--port 2096` |
| 客户端连不上、超时 | ① 云安全组没放行 ② 本机防火墙 ③ 端口被上游拦截 |
| 握手失败 / `invalid user` | ① 时间未同步（`timedatectl`）② `pbk` 与 `privateKey` 不配对 ③ `sni` 填错 |
| 能连上但打不开网页 | 伪装目标在本机不可达；换 `--dest` |
| 本机自测失败 | 看 `/tmp/xray-selftest.log` 与 `journalctl -u xray -n 50` |
| 部署成功但很快被封 | 多半是 IP/端口被盯上，换 IP 比换端口有效 |

## 安全建议

- **不要在同一 IP 上堆服务**：面板、图床、下载器都会扩大画像面
- 面板端口（宝塔 8888/18324 等）不要对全网开放
- 定期 `bash check.sh`，尤其是系统时间
- 客户端**不要开 mux**（多路复用会破坏 Vision 的填充节奏）

## 已验证

| 环境 | 结果 |
|---|---|
| Debian 13 (trixie) 实机 | 部署成功，客户端实测 50Mbps+ |
| Debian 12 (bookworm) 干净容器，从零开始 | 安装 → 配置 → **自测 204 通过** → 产出完整 |
| 容器无 systemd（`--no-service`） | 自测可独立完成（脚本会临时拉起服务再清理） |

## 大陆网络注意事项（重要）

`raw.githubusercontent.com` 在大陆多数网络会被 RST，直接执行一键命令会卡住或报错。
本机实测：`raw.githubusercontent.com` 与 `cdn.jsdelivr.net` 均不通，`github.com` 通。

```bash
# 方式 1：服务器在海外（推荐，本仓库已实测可用）
bash <(curl -fsSL https://raw.githubusercontent.com/1667318175/reality-oneclick/main/install.sh) --port 443

# 方式 2：本地有代理，让 curl 走代理
https_proxy=http://127.0.0.1:7890 bash <(curl -fsSL https://raw.githubusercontent.com/1667318175/reality-oneclick/main/install.sh) --port 443

# 方式 3：git clone（github.com 通常可达），再本地执行
git clone https://github.com/1667318175/reality-oneclick.git
sudo bash reality-oneclick/install.sh --port 443
```

## 想要自己的副本

直接 Fork 本仓库即可；或按上面「方式 3」clone 到本地改动。
提交前请确认 `.gitattributes` 存在，否则 Windows 下的 CRLF 会破坏脚本：

```bash
git add --renormalize .
```

## 目录结构

```
.
├── .gitattributes  # 强制 LF，防止 Windows 提交破坏脚本
├── install.sh      # 一键部署（主脚本）
├── check.sh        # 健康检查
├── uninstall.sh    # 卸载
├── PROMPT.md       # 给 AI 助手用的部署提示词
├── LICENSE
└── README.md
```

## 许可

MIT
