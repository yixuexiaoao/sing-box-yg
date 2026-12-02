# 安全说明：sing-box-yg 管理 API（sbagent）

本文回答一个问题：**服务器安装 sing-box-yg 并开启 API 后，别人能否通过 API 接管服务器？**

结论：**在默认权限下不能。** API 中没有任何执行命令、读写任意文件、修改 API 权限/白名单/Token 的接口；能让服务器运行新代码的只有「远程升级」（脚本与 sing-box 内核），它需要在 VPS 上单独开启，而且只会从固定的官方来源下载，调用方不能指定代码或地址。

## 可能的攻击者与能力

| 攻击者 | 能做什么 | 不能做什么 |
|---|---|---|
| 互联网上的任何人（没有 Token） | 只能看到一个对所有请求返回 404 的端口 | 无法通过认证：每个请求必须用 Token 派生的密钥做 HMAC-SHA256 签名（256 位随机 Token）；在验证签名之前不做任何处理；同一 IP（IPv6 按 /64）10 分钟内认证失败 10 次封禁 1 小时；并发连接上限 32 |
| 持有 Token（只读 `read`） | 查看状态、访问日志、流量统计、在线IP | 看不到节点链接，不能做任何修改 |
| 持有 Token（`links`） | 另外可查看节点与订阅链接（即可以使用你的代理节点） | 同上 |
| 持有 Token（`manage`） | 另外可重置节点参数、重启 Sing-box、开关/清理日志与流量统计、设置定时重置与泄露检测 | **不能执行命令、不能读写任意文件、不能修改 API 权限/白名单/Token、不能安装任何代码**；日志策略总量上限 2GB、重置有最小间隔，防止被用来占满磁盘或反复重置；所有修改操作写入 `/etc/s-box/sbapi.log`（API 无法删除该审计日志） |
| 持有 Token（另外单独授予了 `upgrade`） | 让服务器升级到**本仓库最新版**脚本，或切换到 **SagerNet 官方发布**的某个 sing-box 版本 | 不能指定下载地址或上传代码；版本号格式严格校验；下载内容需通过语法检查 / 能运行且通过 `sing-box check` 才替换；失败自动回滚 |
| VPS 上的其他非特权用户 | — | `/etc/s-box` 权限 700（含 Reality 私钥、API Token、TG Token、流量数据），`sbapi.json` 600；加密密钥不出现在进程参数中；Clash API 只监听 127.0.0.1 且需要随机密钥；临时文件使用随机文件名 |
| 能控制本 GitHub 仓库的人（供应链） | 若你执行主菜单 7 更新，或在面板中远程升级，会安装被篡改的代码 | 不开启 `upgrade` 权限时，面板无法触发；建议为 GitHub 账户开启两步验证 |

### API 动作与所需权限

| 权限 | 动作 |
|---|---|
| 无需权限 | `ping`（返回版本与参数版本号，不含任何凭据） |
| `read` | `status` `logs` `stats` `peers` `rawlog` `traffic` `leakcheck` `apilog` `coreversions` |
| `links` | `links` |
| `manage` | `reset` `restart` `logon` `logoff` `clearlog` `logprune` `logpolicy` `schedule` `leakconf` `trafficon` `trafficoff` `trafficpurge` `trafficconf` |
| `upgrade`（默认不授予） | `upgrade`（脚本与 sbagent）`coreupgrade`（sing-box 内核） |

权限、IP 白名单、Token、重置间隔只能在 VPS 上通过 `sb` → 19 或 `sbagent.py apiset` 修改。

## 实现要点（可自行核对代码）

- **认证与报文**：AES-256-CBC 加密 + HMAC-SHA256（Encrypt-then-MAC），密钥由 Token 派生；`hmac.compare_digest` 比较；时间戳 ±300 秒 + 一次性 nonce 防重放；响应绑定请求 nonce
- **无命令注入**：所有外部命令使用参数列表，或是不含任何请求参数的固定命令；cron 内容只由白名单值拼成；SQL 的分组/排序字段为白名单、其余参数绑定
- **无路径穿越**：API 不接受任何文件路径；所有读写路径为 `/etc/s-box` 下的固定文件
- **升级**：下载地址写死在 sbagent 中（`UPDATE_BASE`、`CORE_RELEASE`），仅能通过 VPS 本机的环境变量修改；HTTPS 校验证书；sing-box 压缩包只读取其中固定名称的一个文件
- **进程**：sbagent 需要 root（管理 sing-box 服务、iptables、cron），systemd 单元启用 `NoNewPrivileges`、`PrivateTmp`、`UMask=0077`、`RestrictSUIDSGID` 等

## 本次审计修复的问题

### v26.12.2 远程升级恢复

- 脚本、agent 与版本文件共同恢复至升级前状态，以便面板核对 VPS 实际运行版本。

### v26.12.1.1 本机诊断与采集状态

- `apidiagnose` 为 VPS 本机只读命令。可分享摘要使用固定的阶段与建议，省略服务器地址、管理路径、Token 和原始审计行。
- 对外提供的采集状态使用时间戳、缺口原因类别和精度标记。最近的缺口数量有上限。

### v26.12.1 本地订阅路径与 Serv00 脚本更新

- 菜单和管理 API 将订阅密码用作单个目录名。轮换前检查已有路径，拒绝点目录、路径分隔符及控制字符。遇到异常旧配置时，在 VPS 菜单卸载本地 IP 订阅后重新设置。
- Serv00 更新先下载脚本到目标目录下的临时文件，检查 Bash 脚本头和语法。下载或检查失败时，保留对应的已安装脚本以便重试。

### v26.11.28 管理接口边界

- 权限字段缺省时使用旧版默认权限，显式空列表只保留认证后的探活操作。无效权限配置会报错。绑定指定 IPv6 地址失败时服务报错，防止监听范围扩大。
- 请求行和头部、请求体分别有 15 秒总时限，管理 POST 使用单一的定长报文。限制认证失败表、封禁表和重放状态的容量，重放表满时拒绝新的请求，保留有效防重放记录。
- 审计写入和轮转使用同一锁，每个文件限 2 MiB，读取仅取活跃文件的有界尾部。普通认证拒绝由封禁汇总记录，减少逐请求日志写入。

### v26.11.22 管理权限和凭据

- sbagent 1.4.8 对没有 `links` 权限的管理令牌仅返回重置项目名和状态。API、CLI 和后台任务共享状态文件锁，序列化对配置、crontab 和日志归档的修改。
- Serv00 网页管理使用独立的管理令牌，重启、重置端口和保活操作需要认证。状态查询返回忙闲状态。已有部署应更新网页并重启 Node.js。若曾公开提供完整进程输出或 Actions 日志中包含隧道令牌，请轮换受影响的凭据。
- GitLab 推送和订阅读取使用不同凭据。重新配置只读令牌后应撤销已经分发的旧写令牌，并更新客户端订阅。只读令牌持有者拥有该令牌授权的读取范围，宜限定到用于发布订阅的项目。

### v26.11.21 资源与更新可靠性

- 日志查询和增量索引按字节预算读取，避免大归档一次载入。下载失败或脚本无法通过 Bash 语法校验时，VPS 手动更新保留原脚本。

### v26.11.19 公告核对

- **CVE-2023-43644** 涉及旧版 sing-box 带用户认证的 SOCKS 入站。当前 VPS 默认安装选项避开了公告列出的版本，但旧版本可通过指定版本入口下载。从 v26.11.19 起，VPS 脚本和 sbagent 阻止重新安装这些旧版本。升级脚本本身不会替换已装内核。[SagerNet 公告](https://github.com/advisories/GHSA-r5hm-mp3j-285g)
- **压缩请求资源消耗**。sbagent 先验证报文签名，再限制解压后的管理请求最多 2 MiB。远程更新脚本必须通过 `bash -n` 才能替换现有文件。[CWE-409](https://cwe.mitre.org/data/definitions/409.html)
- **传输身份校验**。`kp.sh` 和 `SSH.yml` 接受经核验的 SSH 主机密钥。VPS 网络探测及保活工作流启用 HTTPS 证书校验。支持的 HTTP 保活端点仍以明文传输。[OpenSSH 配置手册](https://man.openbsd.org/ssh_config) · [curl TLS 校验](https://curl.se/libcurl/c/CURLOPT_SSL_VERIFYPEER.html)

| 级别 | 问题 | 来源 |
|---|---|---|
| 高 | 脚本自更新与 WARP-plus 程序下载使用 `curl --insecure`（不校验 HTTPS 证书），可被中间人替换为任意以 root 运行的代码 | 原版遗留 |
| 中 | 远程升级只需 `manage` 权限：Token 泄露即可让服务器运行新代码 | 本仓库 |
| 中 | AES 密钥通过 `openssl -K` 出现在进程参数中，本地用户可读 | 本仓库 |
| 低 | crontab 修改使用固定路径 `/tmp/crontab.tmp`，本地用户可预先放置符号链接 | 原版遗留 |
| 低 | 日志策略可被设为约 50GB，占满磁盘 | 本仓库 |
| 低 | API 并发连接不限量；TG 参数未校验写入 root 脚本 | 本仓库 / 原版遗留 |
| 低 | 公网IP探测使用 `curl -k`；sbwpph 程序下载无校验；重启后可重放启动前的请求；慢速请求体可占满并发连接 | v26.11.16 / sbagent 1.4.3 修复 |
| 低 | 已有安装的 `/etc/s-box` 目录为 755 | 原版遗留（sbagent 启动时自动修正） |

## 仍需了解的风险与建议

- API 使用应用层加密而非 TLS，传输内容无法被读取或篡改，但服务器 IP 与 API 端口对网络可见；可在 19 → 7 设置 IP 白名单（注意 Cloudflare Worker 出口 IP 不固定）
- Token 等同于对应权限，请勿泄露；泄露后在 19 → 3 更换
- 不需要面板远程升级时，保持 `upgrade` 权限关闭（默认）
- 证书申请（acme-yg）、WARP（warp-yg）、BBR（teddysun）菜单会在线下载并运行第三方脚本，与原版一致
- 发现安全问题请通过 GitHub Issues 私下联系仓库所有者
