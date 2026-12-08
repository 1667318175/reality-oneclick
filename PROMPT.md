# 一键部署提示词（给 AI 助手用）

下面两段任选其一，替换尖括号内容后整段发给 AI 助手。

---

## 版本 A：有仓库（推荐）

适用于仓库已推到 GitHub 的情况。

```text
你是 Linux 运维工程师。请在目标服务器上部署 VLESS + Reality + XTLS-Vision 代理。

【目标服务器】
- IP：<服务器 IP>
- SSH：root@<IP> -p <SSH 端口>，密码：<密码>（或使用我提供的密钥）
- 系统：<Debian 12 / Ubuntu 22.04 / CentOS 9>

【部署方式】
使用开源仓库 https://github.com/<用户名>/xray-reality-oneclick 的 install.sh，
不要自己从零写配置。

【硬性要求】
1. 先跑 --dry-run，把候选伪装目标的实测结果贴给我看，再正式部署。
2. 端口优先 443；若 443 被占用，或你从大陆客户端判断该端口被拦，改用 2096。
3. 伪装目标：脚本会自动选，但你必须额外判断"该域名在中国大陆是否被墙"。
   被墙的域名（部分境外新闻站、香港媒体）绝对不能用，否则代理会直接不可用。
4. 不要改动服务器上已有的 nginx / 宝塔 / docker / 数据库等任何服务。
5. 部署完成后必须做验收：
   - systemctl is-active xray 返回 active
   - 用本机自测返回 204
   - 从我的客户端实测：curl -x socks5h://127.0.0.1:<本地端口> https://www.gstatic.com/generate_204 返回 204
   - 出口 IP 必须等于服务器 IP

【交付物】
- vless:// 链接（可直接粘进 v2rayN）
- Clash / Mihomo 的 YAML 片段
- 部署过程中遇到的问题和你的处理
- 如果失败，说明卡在哪一步、依据是什么，不要盲目重装

【排错依据】
- 配置：xray run -test -config /usr/local/etc/xray/config.json
- 日志：journalctl -u xray -n 50
- 端口：ss -tlnp | grep <端口>
- 时间：timedatectl（Reality 要求误差 < 90 秒）
```

---

## 版本 B：无仓库（自包含步骤）

适用于不想依赖仓库、让 AI 直接执行的场景。

```text
你是 Linux 运维工程师。请在 <服务器 IP>（root，SSH 端口 <端口>，密码 <密码>）上
部署 VLESS + Reality + XTLS-Vision，要求如下：

【1. 前置检查（先只读，不要改任何东西）】
- cat /etc/os-release、uname -m、systemctl is-active --quiet xray
- timedatectl（时间必须已同步，误差 < 90 秒）
- ss -tlnp | grep ':443 '（确认 443 是否被占用）
- 告诉我这台机器上已经跑了什么服务，避免冲突

【2. 安装 Xray】
curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh -o /tmp/xray.sh
bash /tmp/xray.sh install

【3. 生成凭据】
- UUID：xray uuid
- 密钥对：xray x25519
  注意：新版输出是 "PrivateKey:" 和 "Password (PublicKey):"，
  旧版是 "Private key:" 和 "Public key:"，解析时要兼容。
- ShortID：openssl rand -hex 8

【4. 挑选伪装目标】
从下列候选中实测 TLS1.3 可达性与延迟（time_appconnect），选最快的：
www.cloudflare.com / www.microsoft.com / www.apple.com / www.bing.com /
www.tesla.com / www.samsung.com / www.icloud.com / www.nvidia.com
要求：能完成 TLS1.3 握手。避开已知被墙的域名（如 www.hk01.com）。

【5. 写配置 /usr/local/etc/xray/config.json】
- 入站：0.0.0.0:<端口>，protocol vless，flow xtls-rprx-vision，decryption none
- streamSettings：network tcp，security reality
  realitySettings：dest <目标>:443，xver 0，serverNames [<目标>]，
                   privateKey <私钥>，shortIds [<shortid>]
- sniffing：enabled true，destOverride ["http","tls","quic"]
- outbounds：freedom(direct) + blackhole(block)
- routing：geoip:private → block
- log：loglevel warning，access "none"

【6. 放行与启动】
- ufw allow <端口>/tcp（或 firewalld 对应命令）
- xray run -test -config ... 通过后 systemctl enable --now xray

【7. 自测（必须做）】
在服务器本机跑一个临时 xray 客户端（socks 127.0.0.1:18080 指向 127.0.0.1:<端口>），
然后 curl -x socks5h://127.0.0.1:18080 https://www.gstatic.com/generate_204，
必须返回 204，否则排查并告诉我原因。

【8. 交付】
- vless:// 链接
- Clash YAML 片段
- 服务器上做了什么改动（逐条列出）
- 未解决的风险点

【约束】
- 不要动服务器上已有的其它服务
- 不要开 mux
- 不要用随机化 TLS 指纹
```

---

## 用完之后

把结果贴回来，可以让 AI 帮你做这几件事：

1. **核对指纹**：客户端 `fingerprint` 是否与真实浏览器一致、有没有误开 mux
2. **解读出口属性**：`hosting=true` / `proxy=false` 意味着什么，会不会影响目标网站
3. **判断是否被墙**：端口级 RST 与域名被墙的区别、各自怎么处理
4. **写进 GitHub**：README / 截图 / 变更记录
