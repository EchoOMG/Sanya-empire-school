# 在线中继后端 v0.2.0（Go + SQLite）

面向「三亚中学校园复刻」公测的轻量后端：玩家账号、登录会话、房间中继与管理后台 API。**本目录是公开的 v0.2.0 源码快照**，配套说明见 [`../README.md`](../README.md)、[`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md) 与 [`../docs/SECURITY.md`](../docs/SECURITY.md)。

> 仓库不包含真实 env、口令/Argon2id 哈希、Cookie、SQLite 数据库、私钥、日志、截图或编译产物。`deploy/` 是通用模板；示例域名/IP 使用占位符或 RFC 5737 文档地址。

## 目录

```text
backend/
├── cmd/
│   ├── sanya-relay/        # 服务入口（HTTP + WebSocket）
│   ├── adminhash/          # 生成管理员随机强口令 + Argon2id 哈希（仅本地运行，输出不要提交）
│   ├── smoke/              # 可选：对本地构建的 relay 二进制作真实 HTTP/WS 冒烟
│   └── adminfixture/       # 可选：给本地管理后台浏览器测试灌入虚构演示账号
├── internal/relay/         # 服务实现与单元/集成测试
│   ├── app.go              # 路由、中间件、HTTP JSON 约定
│   ├── auth.go             # 注册/登录/退出/会话、Origin 与 Cookie
│   ├── admin_auth.go       # 管理员认证、内存会话、登录限速
│   ├── admin_handlers.go   # 管理 API 与内嵌后台页面
│   ├── store.go            # SQLite 架构/增量迁移、账号会话与审计事务
│   ├── ws_protocol.go      # WS 严格 JSON 解析、房间码与消息结构
│   ├── ws_hub.go           # 内存房间、状态广播、断连/踢出/封禁
│   └── limiter.go          # 令牌桶与登录失败锁
├── admin_ui/               # 单文件管理后台（embed.go + index.html）
├── deploy/                 # Caddyfile、systemd unit、env example（通用模板）
├── examples/               # Godot 客户端对接参考（未作为正式客户端验收）
├── scripts/                # 可选管理后台浏览器 E2E 脚本
├── go.mod / go.sum
└── README.md
```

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

Windows 下可将输出文件名写为 `dist/sanya-relay-windows-amd64.exe`。版本可通过 `./sanya-relay -version` 查看（预期为 `sanya-relay 0.2.0 (ws protocol 1)`）。

## 本地运行与管理员哈希

从 `deploy/sanya-relay.env.example` 复制一份到**仓库之外**作为本地配置，按需设置变量。默认值包括：

| 变量 | 默认/示例 | 说明 |
|---|---|---|
| `LISTEN_ADDR` | `127.0.0.1:8080` | 仅允许回环地址，由同源 HTTPS 反向代理对外 |
| `DB_PATH` | `./data/app.db` | SQLite 数据库路径；不要放进提交，生产用系统服务数据目录 |
| `COOKIE_SECURE` | `true` | 玩家 Cookie 的 `Secure` 属性；生产必须为 `true`，仅本地调试可暂关 |
| `ALLOWED_ORIGINS` | 空 | 额外允许的跨源 Origin（逗号分隔）；空表示只允许同源浏览器和无 Origin 的原生客户端 |
| `SESSION_TTL_HOURS` | `168` | 玩家会话有效期（小时） |
| `LOGIN_IP_*` / `REGISTER_IP_*` | 模板值 | 按来源 IP 的登录/注册令牌桶限速 |
| `WS_MAX_CONNS_PER_IP` / `WS_MAX_CONNS_TOTAL` | `128` / `256` | 实时连接上限 |
| `ADMIN_USERNAME` | 未设置 | 管理员用户名；**只有与恰好一种管理员哈希同时设置才启用管理后台** |
| `ADMIN_PASSWORD_HASH_B64` | 未设置 | 推荐：管理员 Argon2id PHC 字符串的标准 Base64 |
| `ADMIN_PASSWORD_HASH` | 未设置 | 备选：原始 PHC 字符串；不能与 B64 变量同时设置 |
| `ADMIN_SESSION_TTL_MIN` / `ADMIN_IDLE_TIMEOUT_MIN` | `480` / `30` | 管理员会话绝对时长/空闲滑动超时（分钟） |
| `ADMIN_LOGIN_IP_*` | 模板值 | 管理员登录单独的 IP 限速 |

生成管理员凭据（**只在你自己的可信终端操作**；输出包含一次性口令/哈希，不要粘贴到聊天、issue、日志或提交）：

```sh
go run ./cmd/adminhash
```

或从标准输入读取一个已有的强口令（12–256 字节，仅示例，请换掉占位值）：

```sh
printf '%s' 'your-strong-password' | go run ./cmd/adminhash -stdin -username admin
```

- 上述命令会打印一次性管理员口令（随机生成模式）与环境变量行。把明文存入密码管理器；只把哈希放进服务读取的受保护 env 文件。
- 修改管理员用户名或密码后需重启 relay；旧的内存会话不会跨重启保留。半配置、同时设置两个哈希变量或哈希格式不合法时，服务会拒绝启动。
- 管理员登录页由 relay 在 `/admin/` 提供（启用时），生产也可由同源 Caddy 托管同一份 `admin_ui/index.html`。管理后台默认禁用；没有默认口令。

本地直接运行示例（Linux/macOS 风格；Windows 可在 `cmd`/PowerShell 中设置同等环境变量，数据库放仓库之外）：

```sh
COOKIE_SECURE=false \
LISTEN_ADDR=127.0.0.1:8080 \
DB_PATH=/tmp/sanya-relay-dev.db \
go run ./cmd/sanya-relay
```

> 本地开发才考虑 `COOKIE_SECURE=false`；管理员 Cookie 始终带 `Secure`，浏览器端实际使用管理后台建议通过 HTTPS 或合适的本地 HTTPS 反向代理。不要把调试配置或数据文件提交到仓库。

## 测试与可选开发工具

- 单元/集成测试：`go test ./...`。覆盖认证、Cookie/Origin、限流、SQLite 持久化/迁移、WebSocket 协议/房间、管理操作与审计、并发踢出/封禁等；测试中出现的口令/哈希都是运行时生成或显眼的测试夹具，不是生产凭据。
- 真实进程冒烟（可选）：`cmd/smoke` 对已构建的 relay 二进制启动临时回环实例并驱动真实 HTTP/WS。默认寻找 `dist/sanya-relay-windows-amd64.exe`，也可显式指定路径：

  ```sh
  go run ./cmd/smoke -binary dist/sanya-relay
  ```

- 管理后台浏览器 E2E（可选）：`scripts/admin_browser_test.mjs` 需要 Node.js 22+（内置 `WebSocket`/`fetch`）、本机 Chrome/Chromium，以及 `dist/` 下已构建的 relay 二进制；脚本每次运行随机生成临时管理员口令、临时数据库和截图目录（`admin_ui/screenshots/`，不入仓）。这是内部回归/截图工具，不是生产程序，也不是运行服务所必需。
- `cmd/adminfixture` 只在本地为管理后台浏览器测试灌入虚构的 `demo_*` 账号；它不是生产命令。
- `examples/godot_relay_client.gd` 是后端对接参考代码，未作为最终 P2 客户端验收；实际 P2 客户端源码见 `../client/`。

## 部署模板

- `deploy/sanya-relay.env.example`：环境变量示例，全部是占位/默认值，无真实管理员凭据。
- `deploy/sanya-relay.service`：systemd 最小权限单元模板，示例路径按部署环境调整。
- `deploy/Caddyfile`：Caddy v2 同源 HTTPS 网关模板；示例 IP 为 RFC 5737 文档地址 `203.0.113.10`，站点地址由 `SITE_ADDRESS` 提供。

部署概览只给出通用模板；实际域名、管理员凭据、服务器访问信息、备份路径与生产安全组规则不进入仓库。详见 [`../README.md`](../README.md) 与 [`../docs/SECURITY.md`](../docs/SECURITY.md)。

## 许可

沿用仓库根目录 [`LICENSE`](../../LICENSE)（PolyForm Noncommercial License 1.0.0）。Go 依赖的版权与许可信息以各自模块及 `go.sum` 为准。
