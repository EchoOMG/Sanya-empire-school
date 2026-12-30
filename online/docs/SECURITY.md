# 安全模型、运维边界与已知限制 · v0.3.0

> **范围提示（2026-12-31 晨）**：本文是仓库公开的 **v0.3.0** 快照安全文档，正文描述当时仓库内源码（房码房间制、无聊天、无短信验证）。线上现为后端 **v0.7.2**、桌面 **P7 最终合并版**、手机 **M7 最终合并版**（已启用 PNVS 短信验证、统一蓝白校服等），新增的持久聊天、短信验证、撤回原文存档、管理端能力等源码不在本仓库；正文涉及 v0.4 / 原生 App 的旧时点表述已按快照范围校正，当前线上能力、隐私规则与验证边界见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)。

本文说明公开稳定快照中实际存在的安全控制、能抵御与不能抵御的威胁。它是**小规模校园公测原型**的安全说明，不是合规认证或“绝对安全”保证，也不能替代针对实际部署环境的安全评审。协议见 [`ARCHITECTURE.md`](ARCHITECTURE.md)。

## 1. 资产、数据与信任边界

需要保护的对象：

1. 玩家口令与账号（`users.password_hash`）、玩家会话 token；口令不可逆，数据库读者不能直接拿会话哈希登录。
2. **管理员口令/哈希与会话**：管理员失守可查看用户列表及 IP 台账、踢出/封禁、全站下线并查看审计。
3. **v0.3 新增的账号来源 IP 台账**（`user_ips`）与服务总开关（`service_state`）：IP 属敏感运营数据，仅管理员经鉴权 API 可见，但仍存于 SQLite、备份与访问日志中。
4. SQLite 数据文件、env 配置、TLS 私钥、部署主机与备份。
5. 房间/位置中继与全站下线的可用性/基本完整性（不承诺抗大规模拒绝服务）。

信任边界：

- 浏览器/手机浏览器、Godot 客户端与所有网络输入不可信；Caddy 终结 TLS 并只把流量转到回环 relay。
- relay 进程、root-only env、SQLite 文件及其备份、管理员终端/密码管理器属于部署方信任域。
- 管理后台与玩家站点同源，但使用独立 Cookie 名/凭据/内存 session/登录限速。控制台启用后才存在管理 API 与 `/admin/`。
- 房间成员可见彼此的用户名、位置/动作；无公开房间列表。管理员可见用户 ID/用户名、在线/房间状态、封禁元数据、**最近/历史来源 IP**与审计；玩家 API/WS、公开 `/api/service/status` 永不返回 IP。

## 2. 主要威胁与处置（含残余风险）

| 威胁 | 现有控制 | 残余风险 / 不覆盖 |
|---|---|---|
| 窃取玩家口令 | Argon2id（默认 64 MiB、t=2、p=1、16 B salt、32 B key）；口令不写日志/响应；未知用户 dummy 校验 | 弱/复用口令仍可离线或在线猜测；无 MFA、泄露库比对、玩家改密/找回 |
| 撞库、暴力枚举 | 注册/登录分 IP 令牌桶；同 IP+小写用户名的失败锁定（5 次后 30 秒倍增，上限 15 分钟）；统一错误响应；Argon2 并发槽（2） | 限速是单实例内存态，重启清零；分布式低慢速/多 IP、DDoS、验证码/邮箱验证不覆盖；开放注册可能被批量消耗资源 |
| 会话/token 窃取 | 256-bit 随机 token；DB 仅存 SHA-256；Cookie `HttpOnly`、`SameSite=Strict`、生产 `Secure`、`__Host-`；依赖 HTTPS | 无 MFA/设备绑定；登录不自动撤销同一用户旧 session（到期或踢出/封禁/全站下线才全撤）；logout 仅撤当前会话；终端/浏览器或 TLS 边界被控不在保护范围 |
| CSRF / 跨源请求 | SameSite=Strict；Origin 同源/允许列表；JSON Content-Type；管理写操作附加 `X-Requested-With: sanya-admin` | 无 Origin 的原生/脚本请求被设计放行（Origin 不是认证）；配置了不可信 `ALLOWED_ORIGINS` 会扩大边界；同源 XSS 不受 CSRF 保护 |
| XSS / 页面篡改 | 管理页无外部脚本/CDN，CSP `default-src 'self'`、`object-src 'none'`、`frame-ancestors 'none'`；动态文本经 `textContent` 写入；静态导出与源文件入仓可审查 | 管理页单文件 CSP 仍允许 `'unsafe-inline'` 脚本/样式；主游戏页由 Godot 导出，Caddy 模板只设通用防嵌/嗅探/引用源响应头，没有严格 `script-src`；同源静态完整性与供应链由部署方保护 |
| 管理后台被未授权访问 | 默认禁用；需 `ADMIN_USERNAME` + 恰好一种有效 Argon2id 哈希；管理员独立于 `users`；`__Host-sidadmin` 恒 Secure/HttpOnly/Strict；session 仅内存、30 min 空闲滑动、8 h 绝对、最多 64；独立 IP 限速/失败锁、常量时间用户名比较与 dummy 哈希 | **单管理员、无 MFA、无多管理员/RBAC/双人审批**；管理员口令/终端失守即拥有全部管理能力；登录/查看不写 `admin_audit`（只记 kick/ban/unban/service_offline/service_online）；重启不改变已泄露静态口令，需运维轮换 env；无单条管理员 session 撤销 UI |
| DB/备份泄漏 | 玩家口令 Argon2id；会话只存 SHA-256；管理员哈希只在 env；本 v0.3.0 快照不存手机号/邮箱/学号/位置轨迹 | DB 无内置静态加密；用户名、封禁原因/管理员名、**IP 台账**、审计与哈希仍在 DB/备份；弱口令可离线猜；备份访问/保留期/密钥由部署方负责 |
| **来源 IP 伪造 / 台账污染** | 默认仅信任回环 `TRUST_PROXY_CIDRS`；仅直接对端受信才读 XFF，从右向左跳过受信代理取首个非受信地址；超长/过多/非法链回退对端；规范化 IP；Caddy 模板不设 `trusted_proxies`，覆盖伪造 XFF | 若把不可信网段列入 `TRUST_PROXY_CIDRS`、直接把 8080 暴露给非受信网络、或前置代理未覆盖 XFF，客户端可伪造来源 IP 影响限速分桶/台账；NAT 后真实公网出口可能多人共用；IPv6 隐私地址轮换会形成多个记录；无法验证 IP 的真实身份归属 |
| IP 数据过度留存/滥用 | `user_ips` 只由成功 register/login/me/ws 触发；仅管理员可见；公开状态/玩家 API/WS 不返回 IP；玩家列表按需读取 | **没有自动保留期/删除 API、管理员读取 IP 不单独写审计**；管理员或 DB/备份读者可查看全部历史 IP；运营方需按适用隐私规范设置访问控制、保留期与清理流程。手机号/短信验证等机制自 v0.4 起加入后端，不在本 v0.3.0 快照（本快照不含短信功能） |
| 全站下线/踢出/封禁竞态 | 下线在单事务内置 offline、删全部玩家 sessions、写全站审计，再 Hub 同步摘除所有连接并关闭 4004；踢出/封禁同事务撤会话并断连；注册/登录/me/ws 入口及升级后事务复查；被移除连接丢缓冲帧不能回房 | 下线状态持久化，管理员需手动恢复且无自动到期；已持有客户端二进制者仍可尝试请求但被 503/断连；单实例事务/内存一致保证，不可多实例各跑内存 Hub 共享一个 DB 来扩展 |
| 慢连接/资源耗尽 | WS 文本/严格 JSON/8 KiB 上限；seq/令牌桶/移动预算；每 IP 与全局 WS 上限（128/256）；发送队列 64、写超时、Ping/Pong 60 s；HTTP 超时/1 MiB 正文；Argon 并发槽 | 不是 DDoS/WAF 防护；单实例无高可用；内存限速/房间管理员 session 重启清零；全局 256 WS 为小规模公测上限 |
| 换号/封禁绕过、骚扰 | 封禁撤销该账号全部 session、立即断连（4003）并阻止登录；客户端停自动重连并记录非凭据本地标记 | 封禁只针对账号，**非设备/IP 封禁**；开放注册可注册新账号；无实名/邮箱/短信验证（本 v0.3.0 快照不含；短信相关机制自 v0.4 起加入后端）；无聊天/语音/好友，用户名与位置对同房可见 |

## 3. 口令、会话与管理员凭据

- 玩家 Argon2id 默认参数：内存 65536 KiB、迭代 2、并行 1、salt 16 B、key 32 B；校验按 PHC 自带参数。哈希并发槽 2，等待 >5 秒返回 `503 busy`。
- `cmd/adminhash` 随机生成 24 随机字节（base64url，约 32 字符）口令并输出 Argon2id 哈希/env 行，也支持 stdin 读取 12–256 字节自选强口令。**输出含明文与哈希，只能留在可信终端、密码管理器与受保护 env；禁止入库、聊天或 issue。**
- 管理员默认禁用；配置为 `ADMIN_USERNAME` + 恰好一种 `ADMIN_PASSWORD_HASH_B64`/`ADMIN_PASSWORD_HASH`；半配置/双哈希/非法参数启动失败；无默认口令。管理员不在 `users` 表，登录错误统一 `invalid_admin_credentials`，未知用户名仍走 dummy Argon 且用户名常量时间比较；管理员 Argon 独立并发槽（1）。
- 管理员 session 仅内存、键为 token 的 SHA-256，最多 64 个；空闲滑动 + 绝对过期。重启/退出清当前或全部 session；**全站下线不影响管理员 session**（避免自锁）。管理员 env 轮换需更新受保护文件并重启。
- 原生 Godot 会话 Cookie 只保存在进程内存；Web 依赖浏览器 `HttpOnly` Cookie。不要在日志/抓包/浏览器 profile/DB 副本公开泄露 token。

## 4. CSRF、Origin、响应头与传输

- 玩家 `__Host-sid` 与管理员 `__Host-sidadmin` 均为 `Path=/`、无 `Domain`、`HttpOnly`、`SameSite=Strict`；生产 `COOKIE_SECURE=true`，管理员 Cookie 恒 `Secure`（要求 HTTPS）。无 `Secure` 的本地调试只限开发。
- `originAllowed`：多个 Origin 直接拒绝；有 Origin 时必须同源或精确在 `ALLOWED_ORIGINS`；无 Origin 放行（原生/curl）。不要把 `*`/无关站点加入允许列表。Origin 规则降低浏览器跨站风险，不替代认证。
- 管理写操作（logout、kick/ban/unban、**service/offline|online**）还要求唯一自定义头 `X-Requested-With: sanya-admin` 与有效 JSON Content-Type；relay 不返回 CORS 允许头，跨源页面不能在无授权情况下附加该头/读响应。
- 管理页 CSP：`default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'`；另有 `X-Frame-Options: DENY`、`Referrer-Policy: no-referrer`、`Cache-Control: no-store`。Caddy 模板设 HSTS 等；`/admin` 系列模板设 `no-store`。
- relay 不终止 TLS；部署须在 HTTPS 网关后并保持 `COOKIE_SECURE=true`。Caddy 模板不配置 `trusted_proxies`，默认覆盖客户端伪造的 `X-Forwarded-*`；不要直接公网暴露 8080。`TRUST_PROXY_CIDRS` 仅填实际前置代理地址并遵循最小权限；设为空可完全忽略 XFF（代价是 Caddy 后所有玩家被视作回环同一 IP，不适合多用户）。

## 5. 管理动作、全站开关、审计与一致性

- **kick**：单事务删除目标全部 sessions + 写 `kick` 审计；Hub `DisconnectUser` 摘除连接/房间并发 error+Close 4001。可立即重登；重复 kick 幂等成功并各记审计。
- **ban**：必须填写清理后的原因（去掉控制/格式字符，≤200 码点）；单事务写封禁字段+删除全部 sessions+写审计；断连发 error+Close 4003。登录在密码验证后返回 `403 account_banned`。不自动到期。
- **unban**：仅当前已封禁账号可解封并写审计；不创建会话、不自动登录、不删历史审计。
- **全站下线**：`POST /api/admin/service/offline` 需 session+写保护+JSON（body 空/`{}`）；事务内 `online=0`、置 `offline_since`、删除**所有玩家 sessions**、写 `service_offline` 审计（`target_user_id=NULL`、`target_username="全站"`、固定原因「管理员一键下线」）。成功后 Hub 同步摘除全部在线玩家连接/房间/在线计数并发送 error `service_offline` + Close **4004**；玩家后续 register/login/me/ws 返回 `503 service_offline`。`/healthz` 仍 200、`/api/healthz` 仍按 DB ping、logout 仍 204、管理员后台仍可用。重复下线 `409 already_offline` 不重复审计。
- **恢复上线**：`POST /api/admin/service/online` 事务置 `online=1`、清 `offline_since`、写 `service_online` 审计（固定原因「管理员一键恢复联机」）；不创建/恢复旧 session/连接，玩家必须重新登录；重复上线 `409 already_online`。
- **审计**只记录上述五类动作（kick/ban/unban/service_offline/service_online），包含管理员名、动作、目标（全站为 NULL）、原因、时间；管理员登录/失败与查看列表（包括看 IP）不写审计，且无篡改签名/归档/自动清理。
- 竞态：注册/登录事务复查服务状态并建 session；全站下线单事务串行；WS 升级后复查服务状态、会话、封禁并登记 IP；Hub/DB 锁顺序固定（先 DB 后 Hub）；被撤销连接在关闭宽限期的在途帧被丢弃且不能重新入房。以上保证以**单 relay 进程**为前提。

## 6. 用户 IP 台账的隐私与保留边界

- 仅以下成功事件 upsert `user_ips`：注册（与建号/首会话同事务）、登录（与创建会话同事务）、已认证 `/api/me`（同事务复查在线）、WS 建立（升级后复查并登记；登记失败或已下线则不发 welcome/关闭）。失败登录、封禁账号、管理员请求、普通静态请求不写入 `user_ips`（但访问日志仍记录 IP）。
- 数据字段：`user_id`、规范 IP、首次/最近毫秒时间、最近来源（register/login/ws/me）、次数。按用户保留多个不同 IP；不保存原始 XFF、地理位置、设备指纹。
- API：仅 `GET /api/admin/users` 对已认证管理员返回 `lastIp`/`ips`；玩家 API/WS 和公开 `/api/service/status` 无 IP 字段。准入控制依赖管理员 Cookie 与 HTTP 访问边界；没有逐次读取审计、字段级脱敏/加密、自动保留期或用户删除权接口。
- 运维建议（非代码强制）：将数据库/备份视作含个人数据的敏感资产，限 root/服务用户权限并加密备份；为 `sanya-relay`/Caddy 日志配置保留上限；按实际法域与校内规范制定 IP 台账保留/清理/访问审批策略；若发生管理员凭据泄露，轮换管理员口令哈希并重启，同时评估数据库/备份暴露范围。

## 7. SQLite 迁移与运维边界

- 启动必须启用 WAL；目录 `0700`；`foreign_keys=ON`、`busy_timeout=5000`、`synchronous=NORMAL`、单连接串行写。
- 迁移策略：全新库建全量 v0.3 schema；旧 v0.1/v0.2 保留 users/哈希/会话并增量补列；`admin_audit` 在事务内重建以扩展 CHECK 与可空目标、保留旧行/id；新表 `service_state`（默认在线）与 `user_ips`；无 schema 版本表，无自动降级。
- 回滚风险：如果 DB 已写 `service_offline/service_online` 审计行（`target_user_id NULL`），旧 v0.2 二进制的审计扫描可能报错；回滚前备份并恢复升级前 SQLite 或使用明确兼容的回滚方案。升级前建议先停写/备份 DB+WAL。
- 文件权限、磁盘/备份加密、保留期、密钥托管、防火墙/安全组、SSH、补丁、日志轮转、监控告警不由仓库自动完成；`deploy/` 是无秘密通用模板。

## 8. 已知限制清单

- [ ] 单管理员；无 MFA、多管理员、RBAC、SSO、操作审批；查看/登录不写管理审计。
- [ ] 封禁/全站下线均手动恢复、不自动到期；封禁仅账号级，无设备/IP 封禁。
- [ ] 本 v0.3.0 快照无玩家改密/找回密码、邮箱验证、短信验证、玩家自助注销账号、CAPTCHA/邀请制（短信验证等为后续版本能力）。
- [ ] IP 台账、限速、房间、管理员 session 均为单实例设计；无保留期/删除 API/读取审计/字段加密；反向代理配置错误可污染 IP 观测。
- [ ] 用户/IP 列表全量载入内存后过滤；审计接口有限条数，无分页/导出/防篡改归档。
- [ ] 管理页 CSP 单文件需 `'unsafe-inline'`；主游戏/手机页无严格脚本 CSP；原生 Android App 仍只是未公开发布的 POC/UI 壳。v0.4 及后续版本逐步加入的管理端能力（服务器遥测、行为日志、永久删除用户、聊天管理、撤回原文存档等）已在线上可用，但不属于本 v0.3.0 快照，源码未入仓。
- [ ] 未做第三方渗透测试/认证，无生产 SLA；请把公测数据视为可调整/清理的测试数据，不要提交真实敏感个人信息。
