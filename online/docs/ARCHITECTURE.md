# 架构与协议说明 · 在线版 v0.3.0（P3+PPT / 手机 P1）

> **范围提示（2026-12-31 晨）**：本文是仓库公开的 **v0.3.0** 快照架构文档，只描述仓库内源码（WS 协议 1、房码房间制，不含短信验证）。线上现为后端 **v0.7.2**（WS 协议 2、单世界 `campus-main`、持久聊天与撤回原文存档等，2026-12-31 起已启用 PNVS 短信验证）、桌面 **P7 最终合并版**与手机 **M7 最终合并版**（短信注册/绑定 + 统一蓝白校服）；这些新版本的源码不在本仓库。当前线上进度、能力与边界见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)。

本文描述公开稳定快照中的实际组件、HTTP/WebSocket 协议、管理 API、服务总开关、用户 IP 台账与认证边界，面向开发者和审计者。安全控制与限制见 [`SECURITY.md`](SECURITY.md)。默认值来自 `online/backend/internal/relay/` 源码，生产部署可调整其中部分环境变量。

## 1. 组件与信任边界

```text
桌面浏览器（Godot Web P3+PPT） / 手机浏览器（触控版 P1，/m/）
  │  同源 HTTPS：静态页面、/api/*、/ws
  ▼
Caddy（公网 443，TLS 终止 / 自动证书 / 安全响应头 / 静态托管 / 反向代理）
  │  仅回环 http://127.0.0.1:8080
  ▼
Go relay v0.3.0（单进程）
  ├─ net/http：路由、安全中间件、JSON/Origin 校验、可信代理解析
  ├─ auth：Argon2id、玩家会话、限速、服务总开关门禁
  ├─ admin_auth + admin_handlers + service：单管理员、内存会话、管理 API/总开关
  ├─ ws_hub：内存房间/成员/在线连接、状态广播、踢出/封禁/全站下线断连
  └─ store：SQLite（modernc.org/sqlite 纯 Go 驱动，WAL）
```

- **浏览器端**：Godot 4.8 Web（GL Compatibility / WebGL2，单线程导出）负责渲染、输入/触控、本地移动与碰撞、登录门禁和联机 UI。Web 端不读取/不手写 `HttpOnly` Cookie；浏览器自动携带。远程玩家化身只用于显示，不参与本地物理碰撞，物理/地图不是服务器权威模拟。
- **Caddy 边界**：`/` 为桌面 P3+PPT 静态站点，`/m/` 为手机触控版静态站点；`/api/*` 与 `/ws` 反代至回环 relay；`/admin`、`/admin/`、`/admin/*` 由模板指向静态管理页并设 `no-store`。relay 配置校验强制 `LISTEN_ADDR` 为回环地址。
- **Go relay**：单实例。`App` 持有 HTTP mux、Store、内存 Hub、玩家认证限速器、可信代理 CIDR 与管理员内存会话。
- **SQLite**：保存玩家账号、会话哈希、封禁、服务总开关、用户 IP 台账与管理审计；房间、在线连接/位置和管理员 session 全在内存。WAL + 单连接串行写，适合小规模公测。
- **管理后台 UI**：单文件 `admin_ui/index.html`（v0.3 机械侧栏稳定布局，111,642 B）。Go 可在启用时通过 `embed` 从 `/admin/` 提供，或由 Caddy 同源托管同一文件；页面只调用同源 `/api/admin/*`，不内嵌管理员凭据。它包含 `SERVICE ONLINE/OFFLINE` 总控条、服务开关确认、用户 `IP 地址` 列与既有用户/审计操作；不含 v0.4 的电话列/行为日志/删除用户。

## 2. 账号、会话与 Cookie

### 2.1 玩家账号

- 用户名：3–24 位 ASCII 字母、数字、下划线；保存原始显示形式和小写唯一键，登录不区分大小写，不能重复注册仅大小写不同的名字。
- 密码：8–72 字节；只传给 relay 校验，不写日志/响应。默认 Argon2id 为 64 MiB 内存、2 次迭代、并行 1、16 B 随机 salt、32 B key；已有哈希按自身 PHC 参数验证。并发哈希槽默认 2，等待超过约 5 秒返回 `503 busy`（`Retry-After: 2`）。
- 成功注册返回 `201 {"user":{"id":<int>,"username":"<原样>"}}` 并下发 Cookie；成功登录返回 `200` 同样的 user 结构并下发 Cookie。`GET /api/me` 返回当前用户；`POST /api/auth/logout` 返回 `204`（有效会话则删除并清 Cookie；服务下线时 logout 仍可用）。
- 被封禁账号在密码验证通过后返回 `403 account_banned`；封禁期间不能建立新会话。用户名已存在返回 `409 username_taken`；错误凭据统一 `401 invalid_credentials`。
- 登录失败按 `IP + 规范化用户名` 累计：前 4 次失败不锁，达到 5 次后锁定 30 秒，此后每次继续失败时长翻倍，上限 15 分钟；成功登录清除。未知用户同样跑 dummy Argon2id 验证以减小枚举时间差。
- **新会话建立必须复查联机服务总开关**：注册、登录在事务内检查 `service_state`；离线返回 `503 service_offline`，不创建会话或记录 IP。

### 2.2 Cookie 与 HTTP 安全约定

- 玩家 Cookie `__Host-sid`：`Path=/`、`HttpOnly`、`SameSite=Strict`、`Secure` 由 `COOKIE_SECURE` 控制（生产必须 `true`）；无 `Domain`。值为 256-bit 随机 token 的 base64url；`sessions.token_hash` 只存 SHA-256(token)。默认有效期 7 天（`SESSION_TTL_HOURS=168`）。
- 管理员 Cookie `__Host-sidadmin`：同名属性且**始终 `Secure`**（不随玩家配置放宽）。原始 token 只在浏览器 Cookie；服务端仅在内存保存其 SHA-256 键对应的 session。
- 除健康检查外，JSON API 写操作要求 `Content-Type: application/json`；请求体上限 1 MiB，拒绝未知字段、尾随 JSON、重复字段/非严格类型。业务错误统一 `{"error":"<码>","message":"<中文>"}`（`service_offline` 响应另带同值 `code` 字段）。
- API/WS/管理响应设 `Cache-Control: no-store`；响应带 `X-Content-Type-Options: nosniff`、`Referrer-Policy: no-referrer`。管理页另带 CSP 与 `X-Frame-Options: DENY`；通用 Caddy 模板设 HSTS、`X-Frame-Options`、`frame-ancestors 'none'`、Permissions-Policy 等。
- **Origin 校验**：若带 `Origin`，只允许与请求 `Host` 同源或精确命中 `ALLOWED_ORIGINS`（仅 `scheme://host[:port]`）；无 `Origin` 的原生/非浏览器请求放行；多值拒绝。拒绝返回 `403 origin_forbidden`。该规则降低跨站风险，不替代认证；浏览器另有 `SameSite=Strict`。
- 登录/注册按客户端 IP 使用独立令牌桶（默认登录 burst 30 / 0.5 每秒；注册 burst 10 / 0.2 每秒）；超限 `429 rate_limited` + `Retry-After`。限速器是单实例进程内存态。

### 2.3 客户端 IP 解析与可信代理

- `TRUST_PROXY_CIDRS` 默认 `127.0.0.0/8,::1/128`（仅同机回环代理）；设为空字符串表示不信任任何转发头；格式非法启动失败。
- 仅当直接 TCP 对端属于受信 CIDR 时才读取 `X-Forwarded-For`：合并所有 XFF 头，超过 2048 字节或超过 32 项则回退直接对端；任一地址解析失败也回退对端。从右向左跳过受信代理，取第一个非受信地址；全部受信时取最左地址。结果做 IPv4-mapped Unmap、去端口/zone、IPv6 压缩规范形式。
- 直接对端不受信时完全忽略 XFF，不能通过伪造头改变限速分桶或 IP 台账。Caddy 模板不配置 `trusted_proxies`，默认用真实远端覆盖客户端伪造的 `X-Forwarded-*`。
- 该解析结果用于按 IP 限速、WS 连接上限、访问日志和用户 IP 台账；不保存原始 XFF。

## 3. 玩家 HTTP API（v0.3.0）

| 方法 | 路径 | 认证 | 成功响应 | v0.3 行为 |
|---|---|---|---|---|
| GET | `/healthz` | 无 | `200 text/plain "ok"` | 不查库、不受联机下线影响；Caddy 模板可直接返回 |
| GET | `/api/healthz` | 无 | `200 {"status":"ok"}` / `503 {"status":"unavailable"}` | SQLite `Ping`；服务下线时仍正常 |
| GET | `/api/service/status` | 无 | `200 {"online":bool,"offlineSince":RFC3339|null}` | 公开只读状态；不返回人数/IP/管理信息；存储失败 `503 service_unavailable` |
| POST | `/api/auth/register` | 无（Origin） | `201 {"user":{id,username}}` + Set-Cookie | 校验后若服务离线返回 `503 service_offline`；事务内再查；注册成功记 `register` IP |
| POST | `/api/auth/login` | 无（Origin） | `200 {"user":...}` + Set-Cookie | 服务离线 `503 service_offline`；成功事务记 `login` IP |
| POST | `/api/auth/logout` | 可无会话（要求 JSON） | `204` 无正文 | 删除当前有效会话、清 Cookie；服务下线时仍可调用 |
| GET | `/api/me` | 玩家 Cookie | `200 {"user":{id,username}}` | 服务离线返回 `503 service_offline`；成功后记录 `me` IP；无会话/过期/封禁失效 → `401` |
| GET | `/ws` | 玩家 Cookie | `101 Switching Protocols` | 升级前查 Origin、服务状态、会话、连接配额；离线返回 `503 service_offline`；见下节 |

**离线统一响应**（玩家 register/login/me/ws 升级前）：

```json
{"error":"service_offline","code":"service_offline","message":"联机服务已下线，暂停游玩，请稍后再试。"}
```

HTTP 状态为 `503 Service Unavailable`，不下发 Set-Cookie、不建 session、不记录 IP 台账。`/api/me` 若在服务状态读取与会话查询之间发生下线，会用第二次状态检查返回精确的 `503` 而非误导性的 401。`register` 的 `CreateUserAndSession`、`login` 的 `CreateLoginSession` 在 SQLite 事务内再次检查服务状态/封禁；`me` 与 WS 的 IP 登记使用 `RecordUserIPIfOnline` 同事务复查，避免下线切换与请求并发造成“已成功但已下线”的泄漏。

## 4. WebSocket 协议（协议版本 1，路径 `/ws`）

### 4.1 握手、连接生命周期与背压

1. 升级前顺序：Origin → 服务状态（离线直接 `503 service_offline`）→ 玩家 Cookie 会话（3 秒超时；若竞态中下线会复查并回 `503 service_offline`）→ Hub 连接槽预留。默认每 IP 最多 128 条、全局最多 256 条；被拒分别 `429 too_many_connections` 或 `503 server_busy`。
2. 升级后再次校验服务状态、会话与封禁（封堵与并发踢出/封禁/全站下线的竞态）。失败则发送错误/关闭或关闭连接。随后在发送 `welcome` 前以来源 `ws` 记录 IP（若已下线则直接 close 4004）；成功后发送 `{"type":"welcome","protocol":1,"userId":<int>,"username":"<name>"}`。
3. 只接受文本帧，单条消息默认上限 8 KiB；JSON 必须为扁平对象，拒绝重复键、多余字段、未知类型、null/字符串冒充数值、非有限数值与尾随数据。不合规发 `error`，连接通常保持。
4. 服务端约每 25 秒发送 Ping；超过约 60 秒无活动（含 Pong）判为断线。每连接发送队列 64；慢客户端队列满被主动中止。关闭时先尽力发最终 error JSON，再发 Close 帧，约 300 ms 未冲刷完则强制中止 TCP；连接已先从 Hub 摘除，在途缓冲帧被丢弃且不能重新入房。
5. 一个账号同时只在一个房间（`userRooms` 按账号 ID）；同账号可有多条连接，但每个 `create_room`/`join_room` 受“已在房”检查。断线自动离开房间并向其他成员广播 `peer_left`。

### 4.2 客户端 → 服务端

| `type` | 额外字段（严格） | 语义 |
|---|---|---|
| `ping` | 无 | 回 `{"type":"pong"}` |
| `create_room` | 无 | 创建新房间并加入，回复 `room_created` |
| `join_room` | `roomCode`: 6 位字符串 | 大写规范化后加入；字母表 `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`（无 `I/O/0/1`）；错误 `invalid_room_code`/`room_not_found`/`room_full`/`already_in_room` |
| `leave_room` | 无 | 离开当前房间；不在房 `not_in_room` |
| `state` | `seq`,`pos`,`yaw?`,`anim?` | 向同房间其他成员广播自身状态 |

- `state`：`seq` 为本连接内严格递增的 ≥1 整数；`pos` 为 `[x,y,z]` 三个有限数，`x,z∈[-1000,1000]`、`y∈[-100,1000]`；`yaw` 可选有限数；`anim` 可选 `idle`/`walk`（默认 `idle`）；未知字段拒绝。
- `state` 令牌桶默认 burst 20、回补 20/s；非状态命令共用 burst 40、回补 20/s。超限 `rate_limited` 不转发。
- 位移预算默认最大持续速度 12 单位/秒、初始 burst 24；超限返回 `speed_exceeded`，不更新/不广播。该检查仅过滤明显异常，不是权威物理/反作弊。P3/手机客户端约每 100 ms（10 Hz）上报；单步 >10 m 本地触发离房重入同步。`seq` 重连后重新计数。

### 4.3 服务端 → 客户端

| `type` | 字段 | 语义 |
|---|---|---|
| `welcome` | `protocol`:1，`userId`，`username` | 连接就绪 |
| `room_created` | `roomCode` | 新房间已创建并加入 |
| `room_joined` | `roomCode`，`members:[{userId,username,state?}]` | 加入成功及成员最近状态快照 |
| `peer_joined` | `member:{userId,username}` | 同房其他成员加入 |
| `peer_left` | `userId` | 成员离房/断线/被移出 |
| `state` | `from`,`name`,`seq`,`pos`,`yaw`,`anim` | 同房其他玩家最新状态（不回显发送者） |
| `pong` | 无 | 对 `ping` 的响应 |
| `error` | `code`,`message` | 业务/协议错误或管理处置前导 |

常见 `error.code`：`invalid_json`、`invalid_message`、`bad_seq`、`rate_limited`、`speed_exceeded`、`already_in_room`、`invalid_room_code`、`room_not_found`、`room_full`、`not_in_room`、`kicked`、`banned`、`service_offline`、`internal_error`。

### 4.4 管理处置与关闭码

- **踢出**：管理员 API 先在 SQLite 事务删除该用户全部 session 并写审计，再断开该用户所有实时连接：先摘除 Hub/房间成员并向同房广播 `peer_left`，发送 `{"type":"error","code":"kicked",...}`，再 Close **4001**（reason `kicked`）。玩家可重新登录。
- **封禁**：事务内写封禁元数据、删除该用户全部 session、写审计，再断全部连接，发送 `error: banned` + Close **4003**（reason `banned`）。之后登录返回 HTTP `403 account_banned`，不能建立新会话/WS。
- **全站下线（v0.3）**：事务置 `service_state.online=0`、记录 `offline_since`、删除**所有**玩家 sessions、写 `service_offline` 审计（目标 `NULL`/“全站”）；随后 `DisconnectAllPlayers` 在 Hub 锁内同步移除全部连接/房间/在线计数并向其余成员广播 `peer_left`，再对每条连接发送 `{"type":"error","code":"service_offline","message":"联机服务已下线，暂停游玩，请稍后再试。"}` 并以 Close **4004**（reason `service_offline`）关闭。慢消费者仍受 300 ms 宽限/强制中止。玩家会话全部失效；管理员内存 session 不受影响。
- 客户端识别：`kicked`/`banned`/`service_offline` 与 Close 4001/4003/4004；P3+PPT 与手机 P1 在 `service_offline` 时进入 `SERVICE OFFLINE` 阻断页并约每 3 秒轮询 `/api/service/status`，恢复后回到登录门要求重新登录（旧会话不复活）。

## 5. 管理后台与 API（v0.3）

管理功能默认**关闭**。仅当 `ADMIN_USERNAME` 与 `ADMIN_PASSWORD_HASH_B64` / `ADMIN_PASSWORD_HASH` 中恰好一个同时有效配置时启用；缺项/双哈希非法时启动失败。管理员账号独立于玩家 `users` 表。

管理员登录创建内存 session（默认空闲 30 分钟滑动、绝对最长 8 小时，上限 64 个；重启清空）并下发 `__Host-sidadmin`（始终 Secure/HttpOnly/SameSite=Strict）。所有非登录管理路由先查 session，否则统一 `401 admin_unauthorized`。写操作（logout、用户动作、服务开关）还要求 Origin 允许、恰好一个 `X-Requested-With: sanya-admin` 头，并拒绝错误 `Content-Type`。管理员登录使用独立 IP 桶/失败锁定（5 次后 30 秒起倍增，上限 15 分钟）、用户名常量时间比较与 dummy Argon2id。

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/admin/login` | `{username,password}`；成功 `200 {ok:true,admin:{username},expiresAt,idleExpiresAt}` + Cookie |
| POST | `/api/admin/logout` | 需 session + 写保护 + JSON；删除当前管理员内存 session、清 Cookie，`204` |
| GET | `/api/admin/me` | 管理员名与过期时间 |
| GET | `/api/admin/overview` | `totalUsers`、`bannedUsers`、`onlineUsers`、`onlineConnections`、`inRoomUsers`、`roomCount`、**`serviceOnline`、`offlineSince`**、`serverTime`、`admin`、`expiresAt`、`idleExpiresAt` |
| GET | `/api/admin/users?q=&status=` | `status∈all/online/offline/banned`；`q` ≤64 码点，按用户名/ID 子串过滤；返回 `{users,total,totalUsers,serverTime}`。每项含 `id/username/createdAt/lastLoginAt/banned/bannedAt/bannedReason/bannedBy/online/wsConnections/inRoom/roomCode` **及 `lastIp`、`ips:[{ip,firstSeenAt,lastSeenAt,lastSource,seenCount}]`**；`ips` 按 `lastSeenAt` 倒序，无记录时 `lastIp:""`、`ips:[]` |
| GET | `/api/admin/audit?limit=` | `limit` 1–200，默认 50；按时间倒序；每项 `id/adminName/action/targetUserId(可空)/targetUsername/reason/createdAt`，动作含 kick/ban/unban/service_offline/service_online |
| POST | `/api/admin/users/{id}/kick` | 可空或 `{reason?}`；撤销全部 session、写审计、断 WS 4001；成功返回 `closedConnections/revokedSessions` 等 |
| POST | `/api/admin/users/{id}/ban` | `{reason}` 必填且清理控制/格式字符后非空、≤200 码点；封禁+删 session+审计原子；断 WS 4003 |
| POST | `/api/admin/users/{id}/unban` | 已封禁才可清空元数据并写审计；不创建 session；未封禁 `409 not_banned` |
| POST | `/api/admin/service/offline` | 需 session + 写保护 + JSON，请求体空或 `{}`；成功 `200 {ok:true,action:"service_offline",serviceOnline:false,offlineSince,closedConnections,revokedSessions}`；已下线 `409 already_offline` 不重复审计 |
| POST | `/api/admin/service/online` | 同上前提；成功 `200 {ok:true,action:"service_online",serviceOnline:true,offlineSince:null,closedConnections:0,revokedSessions:0}`；已在线 `409 already_online` 不重复审计 |
| GET | `/admin`、`/admin/` | 管理后台启用时返回内嵌单文件 HTML；否则 `404` 或由前置静态站点处理 |

- 用户动作原因经去除控制/格式字符（含换行和双向覆盖字符），封禁原因必须非空且最多 200 个 Unicode 码点；服务开关原因由服务端固定写入「管理员一键下线」/「管理员一键恢复联机」，客户端不能自定义。
- **用户 IP 台账**：`user_ips(user_id, ip, first_seen_at, last_seen_at, last_source, seen_count)`，主键 `(user_id,ip)`、FK users ON DELETE CASCADE。观测来源：成功 `register`/`login`、已认证 `/api/me`（`me`）、已建立 WS（`ws`）。失败登录、封禁账号登录不记录。同一用户时间戳用 Unix 毫秒并保证单调递增以确定性排序；`upsert` 更新最近时间/来源并递增次数，首次时间不变。仅管理员 `GET /api/admin/users` 可见；玩家 API、WS 和公开状态接口均不返回 IP。
- **管理后台 UI**：单文件内联脚本/样式，CSP 允许同源与 `'unsafe-inline'`，`object-src 'none'`、`frame-ancestors 'none'`。稳定 v0.3 机械侧栏布局含总控条、用户 IP 列（长 IPv6 换行、详情展示来源/次数/时间）、服务下线/恢复确认与 409 按概览纠正。**v0.4 的电话列、行为日志与删除用户不在本快照/页面内。**

## 6. 存储模型与迁移

SQLite 打开启用 WAL（必须成功）、`foreign_keys=ON`、`busy_timeout=5000`、`synchronous=NORMAL`，`MaxOpenConns(1)` 串行写；目录以 `0700` 创建。

- `users`：同 v0.2（`id,username,username_norm,password_hash,created_at,banned_at,ban_reason,banned_by,last_login_at`）。
- `sessions(token_hash PK, user_id FK CASCADE, expires_at, created_at)`：只存 token 的 SHA-256；过期清理与封禁/下线事务见前述。
- `service_state(id=1, online 0/1, offline_since NULL, updated_at)`：单例行，初始化 `online=1`，持久化全站开关。
- `user_ips` 如上，带 `(user_id,last_seen_at DESC)` 索引。
- `admin_audit(id, admin_name, action CHECK(kick/ban/unban/service_offline/service_online), target_user_id NULL, target_username, reason, created_at)`，带时间/id 倒序索引；不对 users 设外键，解封/未来删除用户不会抹掉历史。
- 全新库 `CREATE TABLE IF NOT EXISTS`；旧 v0.1/v0.2 库：`ensureUserColumns` 增量补列；`ensureAdminAuditSchema` 检查动作约束/目标可空性，需要时在事务内重建 `admin_audit` 并保留旧行/id后重建索引；新表 `service_state`/`user_ips` 自动创建。无通用 schema 版本表、无自动降级。
- 若库中已有 `service_offline/service_online` 审计行（目标 `NULL`），回滚到 v0.2 二进制的审计读取会失败；回滚应恢复升级前 SQLite 备份，并由运维评估数据保留。房间、在线成员、位置和管理员 session 不持久化。
- v0.3 不收集手机号、邮箱、真实姓名、学号、设备指纹或位置历史；但注册/登录/me/WS 来源 IP 会进入保留的 `user_ips`，访问日志也含 IP。保留期/访问控制/备份安全由部署方负责。

## 7. 客户端稳定版行为（P3+PPT / 手机 P1）

- **强制账号验证门禁**：`online_gate.gd` 覆盖全部游玩入口与输入，登录/注册验证通过前不可移动/参观/进房；已有有效会话自动恢复，没有默认账号、游客/免登录入口。验证后的单机校园可玩，按 `O` 或联机按钮可建房/入房（6 位房码、≤8 人）。
- **服务状态门禁**：启动先请求 `/api/service/status`；HTTP `503 service_offline`/业务离线/WS 错误或 Close 4004 均进入阻断页，停止自动重连、清房间与远程化身、每约 3 秒轮询；恢复后回登录门，旧会话不复活。
- **P3+PPT**：`b19_screen_video.gd` 以 16:9 Quad 覆盖 19 号楼中庭 LED，逐页解码 33 个最终公开 WebP 页面（`assets/slides/slide-01..33.webp.bin`，约 8 秒/页，只常驻一张 GPU 贴图）；登录且在现场正常游玩时可 `PageUp/PageDown` 手动翻页。页面是获授权公开展示的最终导出，仓库不含原始 PPTX。
- **手机 P1**：`mobile_touch.gd` 用多指 `ScreenTouch/ScreenDrag` 实现左下虚拟摇杆、右半屏拖动视角及互动(E)/19楼(T)/联机(O)/暂停动作键；`mobile_rotate.gd` 竖屏全屏提示「请旋转横屏」并拦截触摸。响应式布局适配小屏/软键盘；仅在桌面 Chrome 移动模拟验证，不是真机验收。旧 P2 客户端保留为历史源码。

## 8. 已知架构边界（摘要）

- 仅支持单个 relay 实例；限速、房间、管理员 session 都在进程内存，不能直接水平扩展。重启清空房间/在线状态/管理员 session，但保留 SQLite 中账号、封禁、服务状态、IP 台账与审计。
- 单管理员静态配置，无 MFA/多管理员/RBAC；封禁/全站下线无自动到期；用户/IP 列表全量载入内存、审计有限条数；无异步备份/清理任务。
- 中继只同步展示状态，不权威裁定位置；移动预算仅粗过滤。本快照对应的手机版 P1 仅用 Chrome 移动模拟验收，不是真机验收；原生移动 App POC 与 v0.4 起新增的能力不属于本 v0.3.0 快照。
