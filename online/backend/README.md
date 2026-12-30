# 在线中继后端 v0.3.0（Go + SQLite）

> **范围提示（2026-12-31 晨）**：本目录是仓库公开的 **v0.3.0** 后端源码快照，**不是当前线上版本、也不含短信验证功能**。线上 `sanya-relay` 仍为 **v0.7.2**（单世界、持久聊天、撤回原文存档等），并已于 2026-12-31 凌晨正式启用 **PNVS 短信验证**（新注册强制手机号 + 短信验证码）；桌面 P7 / 手机 M7 已换为统一蓝白校服与短信界面的最终合并版。这些新版本源码与私有部署材料不在本仓库；当前线上进度、能力与边界见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)。下文只描述本目录的 v0.3.0 源码。

面向「三亚中学校园复刻」在线版的轻量后端稳定源码：玩家账号与会话、房间/位置中继、持久化联机服务总开关、管理员用户 IP 台账与独立管理后台 API。**本目录是公开的 v0.3.0 稳定快照**；总览见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)，协议见 [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md)，安全边界见 [`../docs/SECURITY.md`](../docs/SECURITY.md)。

> 仓库不包含真实 env、口令/Argon2id 哈希、Cookie、SQLite 数据库、私钥、管理端截图、日志或编译产物。`deploy/` 是通用模板；测试中的 IP 使用文档保留网段或 RFC1918 合成夹具。

## 目录

```text
backend/
├── cmd/
│   ├── sanya-relay/        # 服务入口（HTTP + WebSocket），-version 输出 0.3.0 / protocol 1
│   ├── adminhash/          # 生成管理员随机强口令 + Argon2id 哈希（仅本地运行，输出不要提交）
│   ├── smoke/              # 可选：对本地构建的 relay 二进制作真实 HTTP/WS 冒烟
│   └── adminfixture/       # 可选：给本地管理后台浏览器测试灌入虚构演示账号/IP
├── internal/relay/
│   ├── app.go              # 路由、中间件、HTTP JSON 约定
│   ├── auth.go             # 注册/登录/退出/会话、Origin 与 Cookie、服务下线门禁
│   ├── clientip.go         # TRUST_PROXY_CIDRS + X-Forwarded-For 右向左解析与规范化
│   ├── admin_auth.go       # 管理员认证、内存会话、登录限速
│   ├── admin_handlers.go   # 管理 API、用户 IP 展示、审计与内嵌后台页面
│   ├── service.go          # 公开服务状态、管理员 service offline/online 总开关
│   ├── store.go            # SQLite schema/迁移、服务状态、user_ips、会话与审计事务
│   ├── ws_protocol.go      # WS 严格 JSON 解析、房间码与消息结构
│   ├── ws_hub.go           # 内存房间、状态广播、踢出/封禁/全站下线断连
│   ├── limiter.go          # 令牌桶与登录失败锁
│   └── *_test.go           # 单元/集成/并发/迁移门禁测试
├── admin_ui/               # 单文件机械侧栏管理后台（embed.go + index.html，v0.3 稳定布局）
├── deploy/                 # Caddyfile、systemd unit、env example（通用模板）
├── examples/               # Godot 客户端对接参考（非最终客户端）
├── scripts/                # 可选管理后台浏览器 E2E 脚本
├── go.mod / go.sum
└── README.md
```

## v0.3.0 关键能力

- **联机服务总开关（持久化）**：SQLite `service_state(id=1)` 保存全站 online/offline。管理员 `POST /api/admin/service/offline` 一键下线；同事务删除全部玩家会话、写全站审计，并把所有在线玩家 WS 同步摘除后发送 `{"type":"error","code":"service_offline",...}` + Close **4004**。下线期间玩家 `register`/`login`/`/api/me`/`/ws` 返回 HTTP **503** `service_offline`；`/api/healthz`、`/healthz`、玩家 logout、管理员后台仍可用。`POST /api/admin/service/online` 恢复后不复活旧会话，玩家需重新登录。
- **公开服务状态**：`GET /api/service/status` → `200 {"online":bool,"offlineSince":RFC3339|null}`；仅公开状态，不泄露人数、IP 或管理信息。
- **用户 IP 台账（仅管理员）**：SQLite `user_ips` 记录成功注册/登录、已认证 `/api/me` 与已建立 WS 的规范 IP（来源 `register|login|ws|me`、首次/最近时间毫秒、次数）。`GET /api/admin/users` 每项返回 `lastIp` 与按最近时间倒序的 `ips[]`；无记录为空字符串/空数组。玩家 API/WS/公开状态永不返回 IP；失败或封禁登录不登记 IP。
- **可信代理解析**：`TRUST_PROXY_CIDRS` 默认仅回环 `127.0.0.0/8,::1/128`（空值表示不信任转发头）。仅当直接对端属于受信 CIDR 才读取 `X-Forwarded-For`，从右向左跳过受信代理取第一个非受信地址；非法/过长/过多链路回退直接对端。模板 Caddy 不设 `trusted_proxies`，默认以真实远端覆盖伪造头。
- **机械侧栏管理后台**：稳定侧栏布局 + 服务总控条（`SERVICE ONLINE` / `SERVICE OFFLINE`、一键下线确认、恢复联机）+ 用户 `IP 地址` 列 + 既有用户/审计/封禁操作。**本 v0.3.0 快照不包含** v0.4 起新增的电话列、行为日志或删除用户界面；相关能力属于后续版本，源码不在本快照。
- **沿用并兼容**：玩家账号/Argon2id/Cookie、6 位房码 ≤8 人、WS 协议 `1`、踢出 4001、封禁 4003、管理动作与审计、`__Host-sidadmin` 独立管理员内存会话。

## 环境与构建

- Go **1.27.5**（与 `go.mod` 一致；使用 Go modules 下载依赖）。
- 纯 Go SQLite 驱动（`modernc.org/sqlite`），正常构建不需要 C 编译器；`-race` 视平台需要 C 工具链。

```sh
cd online/backend

# 运行全部测试
go test ./...

# 静态检查
go vet ./...

# 本机构建服务（产物不入仓）
go build -trimpath -o dist/sanya-relay ./cmd/sanya-relay
```

Linux amd64 静态发布构建示例：

```sh
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags='-s -w' \
  -o dist/sanya-relay-linux-amd64 ./cmd/sanya-relay
```

版本可通过 `./sanya-relay -version` 查看（预期为 `sanya-relay 0.3.0 (ws protocol 1)`）。

## 配置与本地运行

从 `deploy/sanya-relay.env.example` 复制一份到**仓库之外**作为本地配置。主要变量/默认值：

| 变量 | 默认/示例 | 说明 |
|---|---|---|
| `LISTEN_ADDR` | `127.0.0.1:8080` | 仅允许回环地址；由同源 HTTPS 反向代理对外 |
| `DB_PATH` | `./data/app.db` | SQLite 路径；不要放进提交，生产用服务数据目录 |
| `COOKIE_SECURE` | `true` | 玩家 Cookie 的 `Secure`；生产必须 `true`，仅本地调试可暂关 |
| `ALLOWED_ORIGINS` | 空 | 额外允许的跨源 Origin；空表示仅同源浏览器和无 Origin 原生客户端 |
| `TRUST_PROXY_CIDRS` | 未设置→仅回环 | 可信反向代理 CIDR/IP 列表；空字符串=不信任任何 `X-Forwarded-For` |
| `SESSION_TTL_HOURS` | `168` | 玩家会话有效期（小时） |
| `LOGIN_IP_*` / `REGISTER_IP_*` | 模板值 | 按来源 IP 的登录/注册令牌桶限速 |
| `WS_MAX_CONNS_PER_IP` / `WS_MAX_CONNS_TOTAL` | `128` / `256` | 实时连接上限 |
| `ADMIN_USERNAME` | 未设置 | 管理员用户名；与恰好一种管理员哈希同时设置才启用 |
| `ADMIN_PASSWORD_HASH_B64` | 未设置 | 推荐：管理员 Argon2id PHC 字符串的标准 Base64 |
| `ADMIN_PASSWORD_HASH` | 未设置 | 备选：原始 PHC；不能与 B64 变量同时设置 |
| `ADMIN_SESSION_TTL_MIN` / `ADMIN_IDLE_TIMEOUT_MIN` | `480` / `30` | 管理员会话绝对/空闲滑动超时（分钟） |
| `ADMIN_LOGIN_IP_*` | 模板值 | 管理员登录独立 IP 限速 |

生成管理员凭据（**仅在你自己的可信终端操作**；输出包含一次性口令/哈希，不要粘贴到聊天、issue、日志或提交）：

```sh
go run ./cmd/adminhash
# 或从标准输入读取已有的 12–256 字节强口令（仅示例，请替换占位值）：
printf '%s' 'your-strong-password' | go run ./cmd/adminhash -stdin -username admin
```

- 随机生成模式会打印一次性管理员口令与 `ADMIN_USERNAME` / `ADMIN_PASSWORD_HASH_B64` 行；把明文存入密码管理器，仅把哈希放入受保护的仓库外 env 文件。
- 修改管理员用户名/口令哈希后需重启 relay；管理员内存会话不跨重启保留。半配置、同时设置两个哈希或哈希非法时启动失败；管理后台在未配置时默认禁用且无默认口令。
- 本地直接运行示例（POSIX 风格；Windows 可在 cmd/PowerShell 设置同等环境变量，DB 放在仓库之外）：

```sh
COOKIE_SECURE=false \
LISTEN_ADDR=127.0.0.1:8080 \
DB_PATH=/tmp/sanya-relay-dev.db \
go run ./cmd/sanya-relay
```

> `COOKIE_SECURE=false` 只用于本地开发；管理员 Cookie 始终 `Secure`，实际使用管理后台建议通过 HTTPS 或本地 HTTPS 反向代理。不要提交调试配置或数据。

## 服务总开关与 IP 台账接口摘要

- 公开：`GET /api/service/status`（总是 `200` / `503 service_unavailable`；不含统计/IP）。
- 管理概览：`GET /api/admin/overview` 新增 `serviceOnline`、`offlineSince`。
- 管理开关：`POST /api/admin/service/offline`、`POST /api/admin/service/online`；需管理员会话、同源 Origin、`X-Requested-With: sanya-admin`、`Content-Type: application/json`，请求体为空或 `{}`。已在目标态返回 `409 already_offline`/`already_online` 且不重复写审计。服务级审计动作 `service_offline`/`service_online`、`targetUserId=null`、`targetUsername="全站"`、固定原因「管理员一键下线」/「管理员一键恢复联机」。
- 管理用户：`GET /api/admin/users?q=&status=` 每项新增 `lastIp`、`ips:[{ip,firstSeenAt,lastSeenAt,lastSource,seenCount}]`；时间戳 UTC RFC3339Nano，最新在前；旧数据无记录时 `lastIp:""`、`ips:[]`。
- 完整 HTTP/WS/管理 API 契约见 [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md)。

## 迁移与兼容提示

- `OpenStore` 对全新库创建完整 v0.3 schema；对旧 v0.1/v0.2 库只做增量/兼容迁移，保留 `users`、哈希、现有会话（升级前有效的会话仍可用于认证，但全站下线会撤销全部会话）及 `admin_audit` 旧行/id。新增 `service_state`（默认 online）、`user_ips`，`admin_audit` 扩展 `service_offline/service_online` 且目标可空。
- 回滚运维需使用升级前 SQLite 备份；若库中已写入 `service_offline/service_online` 审计行（目标为 NULL），旧 v0.2 二进制的审计读取可能失败。本仓库不附 DB/备份，也不替代运维迁移计划。

## 测试与可选开发工具

- `go test ./...` 覆盖认证、Cookie/Origin、限流、可信代理 IP、SQLite 持久化/迁移、WS 协议/房间/连接上限、管理操作/审计、服务下线并发门禁与 `user_ips` 记录/读出等；测试内出现的管理员哈希是运行时生成或非法负向夹具，不是生产凭据。
- `cmd/smoke`（可选）：对已构建 relay 启动随机回环端口实例并驱动真实 HTTP/WS。默认寻找 `dist/sanya-relay-windows-amd64.exe`，也可指定：`go run ./cmd/smoke -binary dist/sanya-relay`。
- `scripts/admin_browser_test.mjs`（可选）：管理后台浏览器 E2E/截图工具，需要 Node.js 22+、本机 Chrome/Chromium 与 `dist/` 下的 relay 二进制；每次运行随机生成管理员口令、临时 DB，截图输出到不入仓的 `admin_ui/screenshots*` 目录。它不是生产程序，本仓不包含截图/测试日志。
- `cmd/adminfixture`（可选）：给本地 E2E 灌入虚构 `demo_*` 账号与文档网段 IP；不是生产命令。
- `examples/godot_relay_client.gd`：后端对接参考片段，未作为最终 P3/手机客户端验收；实际稳定源码在 `../client_p3/` 与 `../mobile/`。

## 部署模板

- `deploy/sanya-relay.env.example`：环境变量示例，全部为占位/默认值，无真实管理员凭据。
- `deploy/sanya-relay.service`：systemd 最小权限单元模板，示例路径按部署环境调整。
- `deploy/Caddyfile`：Caddy v2 同源 HTTPS 网关模板；`/admin`、`/admin/`、`/admin/*` 指向静态管理页且 `no-store`；示例 IP 为 RFC 5737 文档地址 `203.0.113.10`，站点地址由 `SITE_ADDRESS` 提供。实际域名、管理员凭据、服务器访问信息、备份路径与生产安全组规则不进入仓库。

## 许可

沿用仓库根目录 [`LICENSE`](../../LICENSE)（PolyForm Noncommercial License 1.0.0）。Go 依赖的版权与许可信息以各自模块及 `go.sum` 为准。
