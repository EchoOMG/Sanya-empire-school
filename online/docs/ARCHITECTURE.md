# 架构与协议说明 · 在线版 v0.2.0 / P2

本文描述公开快照中的实际组件、HTTP/WebSocket 协议、管理 API 与认证边界，面向开发者和审计者。安全控制与已知限制另见 [`SECURITY.md`](SECURITY.md)。文中默认值来自 `online/backend/internal/relay/` 源码；生产部署可以调整其中部分环境变量。

## 1. 组件与信任边界

```text
桌面浏览器（Godot Web P2 + 可选管理后台单页）
  │  HTTPS 同源：GET /、/static 文件；/api/*；/ws；/admin/
  ▼
Caddy（公网 443，TLS 终止 / 自动证书 / 安全响应头 / 静态托管 / 反向代理）
  │  仅回环 http://127.0.0.1:8080
  ▼
Go relay v0.2.0（单进程）
  ├─ net/http：路由、安全中间件、JSON 校验、Origin 校验
  ├─ internal/relay.auth：Argon2id、玩家会话、限速
  ├─ admin_auth + admin_handlers：单管理员、内存会话、管理 API
  ├─ ws_hub：内存房间/成员/在线连接、位置状态广播、踢出/封禁断连
  └─ store：SQLite（modernc.org/sqlite，纯 Go 驱动，WAL）
```

- **浏览器端**：Godot Web 导出负责渲染、输入、本地移动/碰撞和联机 UI；它把账号操作发给同源 HTTP API，把房间/位置状态发给同源 `/ws`。Web 端不读取/不手写 `HttpOnly` Cookie；浏览器自动携带。远程玩家化身只用于显示，不参与本地物理碰撞，游戏物理/地图不在服务器权威模拟。
- **Caddy 边界**：P2 静态导出、可选的静态管理页与同源 API/WS 共用一个站点。relay 只接受回环监听地址（配置校验强制 `LISTEN_ADDR` 为 loopback），不直接暴露到公网。Go 进程只信任来自回环对端的 `X-Forwarded-For`（取最右值）来识别真实客户端 IP；直连或非回环请求不使用该头。
- **Go relay**：单实例设计。`App` 持有 HTTP mux、SQLite Store、内存 Hub、玩家认证限速器与管理员内存会话；`Close` 时先停止 Hub 再关闭 Store。
- **SQLite**：保存玩家账号、会话哈希、封禁字段和管理员审计；房间、在线连接、在线位置和 admin session 全在内存，relay 重启即清空。WAL 模式 + 单连接串行写，适合小规模公测。
- **管理后台 UI**：单文件 `admin_ui/index.html`，既可由 Go 通过 `embed` 在启用管理后台时从 `/admin/` 提供，也可由 Caddy 从同源静态目录提供同一文件；它只调用同源 `/api/admin/*`。管理页面本身不内嵌任何管理员凭据。

## 2. 账号、会话与 Cookie

### 2.1 玩家账号

- 用户名：3–24 位 ASCII 字母、数字、下划线（`^[A-Za-z0-9_]{3,24}$`）；数据库保存显示形式和小写的规范化唯一键，所以登录不区分大小写，不能重复注册仅大小写不同的名字。
- 密码：8–72 字节（按字节计，不是字符数）；只传给 relay 校验，不写入日志或响应。创建/校验使用 Argon2id，默认创建参数为 64 MiB 内存、2 次迭代、并行度 1、16 字节随机 salt、32 字节 key；已有哈希按自身 PHC 参数验证。并发哈希槽默认 2，等待超过约 5 秒返回 `503 busy`（带 `Retry-After: 2`）。
- 成功注册返回 `201 {"user":{"id":<int>,"username":"<原样>"}}` 并下发玩家 Cookie；成功登录返回 `200` 同样的 user 结构并下发 Cookie。`GET /api/me` 返回当前用户；`POST /api/auth/logout` 返回 `204`（若携带有效会话则删除，并清除 Cookie）。
- 被封禁账号即使密码正确也在登录时返回 `403 {"error":"account_banned",...}`；封禁期间不能建立新会话。用户名已存在返回 `409 username_taken`；错误凭据统一 `401 invalid_credentials`，不区分用户不存在还是密码错。
- 密码校验失败按 `IP + 规范化用户名` 累计；前 5 次失败不锁，达到 5 次后锁定 30 秒，此后每次继续失败时长翻倍，上限 15 分钟。未知用户同样跑一次 dummy Argon2id 验证以减小账户枚举的时间差。

### 2.2 Cookie 与 HTTP 安全约定

- 玩家 Cookie 名称 `__Host-sid`：`Path=/`、`HttpOnly`、`SameSite=Strict`，`Secure` 由 `COOKIE_SECURE` 控制（生产必须 `true`）；不设 `Domain`，满足 `__Host-` 前缀约束。值为 256-bit 随机 token 的 base64url；数据库 `sessions.token_hash` 只存 SHA-256(token)，不存原始 token。默认有效期 7 天（`SESSION_TTL_HOURS=168`）。
- 管理员 Cookie 名称 `__Host-sidadmin`：同样 `Path=/`、`HttpOnly`、`SameSite=Strict`、无 `Domain`，且**始终 `Secure`**（不随玩家 `COOKIE_SECURE` 放宽）。值同样是 256-bit 随机 token；服务端仅在内存保存其 SHA-256 键对应的 session。
- 除 `/api/healthz` 外，JSON API 写操作要求 `Content-Type: application/json`；请求体上限 1 MiB，拒绝未知字段、尾随 JSON、重复字段/非严格类型（按对应处理器）。错误响应统一为 `{"error":"<机器码>","message":"<中文说明>"}`。
- API/WS/管理响应设 `Cache-Control: no-store`；所有响应带 `X-Content-Type-Options: nosniff`、`Referrer-Policy: no-referrer`。管理后台页面另带严格 CSP 与 `X-Frame-Options: DENY`；通用 Caddy 模板额外设 HSTS、`X-Frame-Options`、`frame-ancestors 'none'` 等响应头。
- **Origin 校验**：若请求带 `Origin`，只允许与请求 `Host` 同源，或命中 `ALLOWED_ORIGINS`（仅 `scheme://host[:port]`，规范化大小写）；无 `Origin` 的请求（原生 Godot、curl、非浏览器）放行。该规则用于降低跨站请求风险，不能替代认证；浏览器侧另有 `SameSite=Strict` Cookie 约束。Origin 拒绝返回 `403 origin_forbidden`。
- 登录与注册按客户端 IP 使用独立令牌桶限制（默认登录 burst 30 / 每秒回补 0.5，注册 burst 10 / 每秒回补 0.2）；超限返回 `429 rate_limited` 并带 `Retry-After`。这些限速器是进程内存态，重启即重置。

## 3. 玩家 HTTP API

| 方法 | 路径 | 认证 | 成功响应 | 说明 |
|---|---|---|---|---|
| GET | `/api/healthz` | 无 | `200 {"status":"ok"}` | 做 SQLite `Ping`；存储不可用返回 `503 {"status":"unavailable"}` |
| POST | `/api/auth/register` | 无（Origin 允许） | `201 {"user":{id,username}}` + Set-Cookie | 注册即建立会话；`invalid_username` / `invalid_password` / `username_taken` / `rate_limited` / `account_banned` 等 |
| POST | `/api/auth/login` | 无（Origin 允许） | `200 {"user":...}` + Set-Cookie | 凭据校验成功后创建会话；`invalid_credentials` / `login_locked` / `account_banned` / `rate_limited` 等 |
| POST | `/api/auth/logout` | 可无会话（要求 `application/json`） | `204` 无正文 | 若 Cookie 指向有效会话则删除该行，始终清 Cookie |
| GET | `/api/me` | 玩家 Cookie | `200 {"user":{id,username}}` | 无会话、过期或封禁会话失效 → `401 unauthorized` |
| GET | `/ws` | 玩家 Cookie | `101 Switching Protocols` | 见下一节；升级前可能返回 `401 unauthorized`、`429 too_many_connections`、`503 server_busy`、`403 origin_forbidden` |

- `SessionUser` 查询时若发现会话过期或用户已被封禁，会删除该 token 对应的 session 并返回无会话；这保证封禁/过期不会继续通过鉴权。
- 没有公开的玩家密码重置、改密、改用户名、账号删除或用户资料接口。`cmd/smoke` 等开发辅助工具中的测试用户名/口令是合成夹具，不代表线上数据。

## 4. WebSocket 协议（协议版本 1，路径 `/ws`）

### 4.1 握手、连接生命周期与背压

1. HTTP 升级前先做 Origin 校验、玩家 Cookie 会话认证（3 秒超时）和 Hub 连接配额预留。默认每 IP 最多 128 条、全局最多 256 条实时连接；被拒分别返回 `429 too_many_connections` 或 `503 server_busy`。
2. 升级后新增连接会再次检查会话/封禁状态以封堵与并发踢出、封禁的竞态；异常则发送错误/关闭或关闭连接。成功后发送 `{"type":"welcome","protocol":1,"userId":<int>,"username":"<name>"}`。
3. 只接受**文本帧**，单条消息默认上限 8 KiB；JSON 必须是扁平对象，拒绝重复键、多余字段、未知类型、`null`/字符串冒充数值、非有限数值和尾随数据。不合规发 `error`，不中断除严重资源问题外的连接。
4. 服务端每约 25 秒发 WebSocket Ping；客户端超过约 60 秒无活动（含 Pong）判为断线。每连接一个容量 64 的发送队列；慢客户端队列满会被主动中止，避免阻塞 Hub。关闭时先尽量发送最终错误 JSON，再发 Close 帧。
5. 连接断开时自动离开所在房间并向其他成员广播 `peer_left`；一个账号同时只在一个房间（`userRooms` 按账号 ID）；同一账号可以有多条连接，但每个 `create_room`/`join_room` 受“已在房”检查约束。

### 4.2 客户端 → 服务端

每条消息必须含字符串 `type`：

| `type` | 允许的额外字段（严格） | 语义 |
|---|---|---|
| `ping` | 无 | 服务端立即回 `{"type":"pong"}` |
| `create_room` | 无 | 创建一个新房间并将本连接加入，回复 `room_created` |
| `join_room` | `roomCode`: 字符串，6 位 | 规范化大写后加入；房码字母表为 `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`（32 符号，不含 `I/O/0/1`）；错误 `invalid_room_code` / `room_not_found` / `room_full` / `already_in_room` |
| `leave_room` | 无 | 离开当前房间并通知其他成员；不在房返回 `not_in_room` |
| `state` | 见下 | 广播自身位置/姿态给同房间其他成员；同连接 `seq` 必须严格递增（从 1 开始整数） |

`state` 字段与约束：

- `type`: `"state"`；`seq`: 从 1 开始的整数，同一连接严格递增；`pos`: `[x,y,z]` 三个有限数，`x,z ∈ [-1000,1000]`、`y ∈ [-100,1000]`；`yaw`: 可选有限数值（角度）；`anim`: 可选 `"idle"` 或 `"walk"`，默认 `"idle"`。不允许其他字段。
- 频率限制：`state` 默认令牌桶 burst 20、每秒回补 20；其他非状态命令共用 burst 40、每秒回补 20。超限返回 `rate_limited`，不转发。
- 移动约束：服务端按连接维护位移预算，默认最大持续速度 12 单位/秒、初始 burst 24；单次位移超过累计预算则返回 `speed_exceeded` 且不更新/不广播状态。此检查防止粗暴瞬移/刷位置，不是完整的物理反作弊。
- 客户端 P2 实际约每 100 ms（10 Hz）发一次状态；单步位移超过 10 m 时本地触发离房重入以重新同步。`seq` 只在单个 WS 连接内有意义，重连后重新计数。服务端只广播给**其他**成员，不回显给发送者；服务端只保留每个成员最近一次已接受状态供后加入者快照使用。

### 4.3 服务端 → 客户端

| `type` | 字段 | 语义 |
|---|---|---|
| `welcome` | `protocol`: 1，`userId`，`username` | 连接就绪 |
| `room_created` | `roomCode` | 新房已创建，创建者已成为成员 |
| `room_joined` | `roomCode`，`members`: 数组，每项 `{userId, username, state?}` | 加入成功及当前成员/最近状态快照；`state` 形如 `{seq,pos,yaw,anim}` 或省略 |
| `peer_joined` | `member`: `{userId, username}` | 同房其他成员加入；不广播给加入者本人 |
| `peer_left` | `userId` | 该成员离房/断线/被移出 |
| `state` | `from`，`name`，`seq`，`pos`，`yaw`，`anim` | 同房其他玩家的最新状态 |
| `pong` | 无 | 对 `ping` 的响应 |
| `error` | `code`，`message` | 业务/协议错误，连接通常保持（管理处置除外） |

常见 `error.code`：`invalid_json`、`invalid_message`、`bad_seq`、`rate_limited`、`speed_exceeded`、`already_in_room`、`invalid_room_code`、`room_not_found`、`room_full`、`not_in_room`、`kicked`、`banned`、`internal_error`。

### 4.4 管理员处置与关闭码

- **踢出**：管理员 API 先在 SQLite 事务中删除该用户全部 session 并写审计，再调用 Hub 断开该用户所有实时连接。被断开连接先从 Hub/房间状态摘除（其他成员立即收到 `peer_left`），随后收到 `{"type":"error","code":"kicked",...}` 和 WebSocket Close **4001**（reason `kicked`）。用户可以重新登录。
- **封禁**：同一事务中写封禁字段、删除全部 session、写审计，再断开全部实时连接并发送 `error: banned` + Close **4003**（reason `banned`）。之后登录返回 HTTP 403 `account_banned`，且不能重新建立 WS 会话。
- 对慢客户端，服务端尽力按 error JSON → Close 的顺序写入；队列满或约 300 ms 内未冲刷完则强制中止 TCP，但该账号的连接已从 Hub 摘除，不能继续发消息或占房。连接循环还会检查“已移除”标志，丢弃已在途缓冲帧。
- P2 客户端识别 `error.code` 的 `kicked`/`banned` 以及 Close 4001/4003：停止自动重连、清空本地房间与远程化身、回到登录视图；封禁时额外记住非凭据的本地用户名标记。`state` 被 `speed_exceeded` 拒绝时客户端会重新同步房间位置。
- 这不是账号删除或 IP 封禁；封禁作用于该玩家账号，其他账号/同 IP 连接不自动受影响。

## 5. 管理后台 API 与 UI

管理功能默认**关闭**。仅当 `ADMIN_USERNAME` 与 `ADMIN_PASSWORD_HASH_B64` / `ADMIN_PASSWORD_HASH` 中恰好一个同时有效配置时才启用；缺少任一项或设置两个哈希会启动失败，不会回退到默认口令。管理员账号独立于玩家 `users` 表。

管理员登录成功创建内存 session（默认空闲 30 分钟滑动、绝对最长 8 小时，最多保留 64 个；重启即清空）并下发 `__Host-sidadmin`。所有非登录管理路由先检查管理员 session，否则统一 `401 admin_unauthorized`。写操作（logout 与用户动作）除 session 外还要求：通过 Origin 校验，且恰好一个 `X-Requested-With: sanya-admin` 请求头；缺失/错误返回 `403 csrf_header_required`。管理员登录有独立 IP 令牌桶与失败锁定（默认 burst 5、回补 0.05/s；5 次失败后 30 秒起倍增，上限 15 分钟）。

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/admin/login` | 请求 `{username,password}`；校验配置中的单一管理员；成功 `200 {ok:true,admin:{username},expiresAt,idleExpiresAt}` 并设 Cookie；失败 `401 invalid_admin_credentials`、`429 admin_rate_limited`/`admin_locked` |
| POST | `/api/admin/logout` | 需 session + 写保护；删除当前管理员内存 session 并清 Cookie，`204` |
| GET | `/api/admin/me` | 返回 `{admin:{username},expiresAt,idleExpiresAt}` |
| GET | `/api/admin/overview` | 返回 `totalUsers`、`bannedUsers`、`onlineUsers`、`onlineConnections`、`inRoomUsers`、`roomCount`、`serverTime`、`admin`、`expiresAt`、`idleExpiresAt` |
| GET | `/api/admin/users?q=&status=` | `status ∈ all/online/offline/banned`（默认 `all`）；`q` 最多 64 Unicode 码点，按用户名子串或 ID 子串筛选；返回 `{users,total,totalUsers,serverTime}`。用户字段含 `id/username/createdAt/lastLoginAt/banned/bannedAt/bannedReason/bannedBy/online/wsConnections/inRoom/roomCode`；不含密码哈希或 token |
| GET | `/api/admin/audit?limit=` | `limit` 为 1–200 的整数，默认 50；返回 `{items,count,serverTime}`，每项 `id/adminName/action/targetUserId/targetUsername/reason/createdAt`，按时间倒序（同秒按 id 倒序） |
| POST | `/api/admin/users/{id}/kick` | 请求可空或 `{reason?}`；撤销全部 session、写审计、断 WS（4001）；返回动作结果统计 |
| POST | `/api/admin/users/{id}/ban` | 请求 `{reason}` 必填且清理控制/格式字符后非空、最多 200 个 Unicode 码点；设封禁、撤销全部 session、写审计、断 WS（4003） |
| POST | `/api/admin/users/{id}/unban` | 对已封禁账号清空封禁字段并写审计；不创建 session、不自动登录；未封禁返回 `409 not_banned` |
| GET | `/admin`、`/admin/` | 管理后台启用时返回内嵌单文件 HTML；禁用时 `404` 或由前置静态站点处理（取决于部署） |

- 用户动作成功返回 `{ok:true, action, userId, username, closedConnections, revokedSessions, banned, reason}`；对不存在用户 `404 user_not_found`；重复封禁 `409 already_banned`。原因经过去除控制/格式字符（含换行、双向覆盖字符）并截断校验；封禁必须非空。
- 管理后台内嵌页面自带 CSP：`default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'`。因为单文件页面内联脚本/样式，需允许 `'unsafe-inline'`；页面没有外部 CDN 依赖。Caddy 模板中对全站设置 `frame-ancestors 'none'`、`X-Frame-Options: DENY` 等。
- 用户列表实现是 `ListUsers` 读取全部玩家后，在 Go 内存按状态/搜索过滤；审计一次最多返回 200 条。没有分页、导出、多管理员角色或批量操作接口。

## 6. 存储模型与迁移

SQLite 打开时启用 `journal_mode=WAL`（必须成功）、`foreign_keys=ON`、`busy_timeout=5000`、`synchronous=NORMAL`，`SetMaxOpenConns(1)` 让单实例写入串行化。目录以 `0700` 创建（若不存在）。

- `users(id INTEGER PK AUTOINCREMENT, username, username_norm UNIQUE, password_hash, created_at, banned_at NULL, ban_reason NULL, banned_by NULL, last_login_at NULL)`：`password_hash` 是 Argon2id PHC 字符串；`username_norm` 是小写唯一键。
- `sessions(token_hash BLOB PK, user_id REFERENCES users(id) ON DELETE CASCADE, expires_at, created_at)`，带 `expires_at`、`user_id` 索引；`token_hash` 是原始 256-bit token 的 SHA-256，不是 token 本身。
- `admin_audit(id PK AUTOINCREMENT, admin_name, action CHECK IN ('kick','ban','unban'), target_user_id, target_username, reason, created_at)`，带时间倒序索引；不对 `users` 设外键，因此解封/未来删除用户不会抹掉历史。
- 无单独 schema 版本表。新库 `CREATE TABLE IF NOT EXISTS` 建立完整 v0.2 结构；旧 v0.1 库通过对 `users` 做 `PRAGMA table_info` 检查并逐列 `ALTER TABLE ADD COLUMN`（`banned_at`、`ban_reason`、`banned_by`、`last_login_at`）完成**增量、保留现有行的迁移**。迁移在启动打开 Store 时执行，失败则不启动。
- `CreateSession`/`CreateLoginSession` 在事务内检查封禁状态、清理过期 session 并插入新 session；封禁/踢出事务与 session 创建由 SQLite 单连接串行化，避免并发留下可用 session。封禁/踢出后的在线断连由 Hub 完成（见 4.4 的竞态复查）。
- 房间、成员、最近位置、在线计数、管理员 session 不持久化；DB 不包含玩家聊天、邮箱、手机号、学号或位置轨迹（这些功能不存在）。

## 7. 已知架构边界（摘要）

- 仅支持单个 relay 实例；限速、房间、管理员 session 都在进程内存，不能直接水平扩展。重启会清空房间/在线状态/管理员 session，但保留 SQLite 中的玩家账号、封禁与审计。
- 一个管理员静态账号，无 MFA/多管理员/RBAC；封禁无自动过期；用户列表全量载入内存、审计返回条数有限；没有异步任务/队列/备份自动化。生产监控、备份、日志轮转、证书与主机加固由部署者负责。
- 中继只同步展示状态，不权威裁定玩家位置；移动速率校验用于过滤明显异常，不是反外挂系统。浏览器/Godot 客户端和操作系统的安全更新由使用者负责。
