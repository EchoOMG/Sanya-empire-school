# 安全模型、运维边界与已知限制 · v0.2.0

本文说明公开快照中实际存在的安全控制、它们能抵御什么、不能抵御什么。它是一个**小规模公测原型**的安全说明，不是对“绝对安全”或生产合规性的保证；也不能替代针对你实际部署环境的安全评审。协议细节见 [`ARCHITECTURE.md`](ARCHITECTURE.md)。

## 1. 资产与威胁模型（简版）

需要保护的对象：

1. 玩家口令与账号（`users.password_hash`）、玩家会话 token（Cookie 值）；其中口令不应可逆还原，token 泄露不应让数据库读者直接登录。
2. 管理员口令哈希/明文与管理员会话；一旦失守，攻击者可查看用户列表、踢出/封禁玩家并查看审计。
3. SQLite 数据文件、env 配置、TLS 私钥、部署主机与备份。
4. 房间/位置中继的可用性与基本完整性（仅小规模公测，不承诺抗大规模拒绝服务）。

信任边界：

- 浏览器、Godot 客户端和网络输入一律不可信；Caddy 终结 TLS 并只把流量转到回环 relay。
- relay 进程与它读取的 env/SQLite 文件、管理员终端/密码管理器属于部署方信任域。
- 管理后台与玩家客户端共享同源域名，但使用独立凭证、独立 Cookie 名、独立认证表/内存 session 与独立限速。
- 房间成员能互相看到用户名和位置/动作；玩家不在房间时不向其他玩家广播位置；没有全局房间列表。管理员可看到在线状态、用户 ID/用户名、是否在房、房间码与封禁元数据，以及审计记录。

主要威胁与处置（含残余风险）：

| 威胁 | 现有控制 | 残余风险 / 不覆盖 |
|---|---|---|
| 窃取玩家口令 | Argon2id（默认 64 MiB、t=2、p=1）；口令不写日志/响应；未知用户也做 dummy 校验 | 弱口令/复用口令仍可被离线或在线猜测；没有 MFA、密码泄露检测、改密/找回密码功能 |
| 暴力枚举/撞库 | 注册/登录分 IP 令牌桶；同一 IP+规范化用户名的失败锁定（5 次后 30 秒起倍增，上限 15 分钟）；错误凭据统一响应；Argon2 并发槽限制资源占用 | 限速是单实例内存态，重启清零；分布式低慢速攻击、DDoS、CAPTCHA/邮箱验证不覆盖；注册接口开放，可被批量注册消耗资源（有限速但无人工审批） |
| 抢夺会话 / token 泄露 | 256-bit 随机 token；数据库只存 SHA-256(token)；Cookie `HttpOnly`、`SameSite=Strict`、生产 `Secure`、`__Host-` 前缀；传输依赖 HTTPS | 没有 MFA/设备绑定；登录会产生新 session 而不会自动撤销同一用户旧 session，直到过期或管理员 kick/ban；logout 只撤销当前 Cookie 对应 session；终端/浏览器被控或 TLS 被错误终结不在保护范围 |
| 跨站请求伪造 XSS 之外（CSRF） | SameSite=Strict Cookie；有 Origin 时按同源/`ALLOWED_ORIGINS` 校验；JSON Content-Type 限制；管理写请求额外要求自定义头 `X-Requested-With: sanya-admin` | 无 Origin 的原生/curl 请求被设计放行，因此 Origin 校验不是认证；若部署者把不可信源加入 `ALLOWED_ORIGINS` 会扩大边界；同源 XSS 可绕过 CSRF 概念（见下） |
| 跨站脚本 / 页面被篡改 | 管理页不加载外部脚本/CDN；内嵌页 CSP 限制为同源资源、`object-src 'none'`、`frame-ancestors 'none'`；管理页动态文本使用 `textContent` 写入，未发现 `innerHTML`/`eval` 类写入 | 管理页 CSP 为单文件内联脚本/样式允许 `'unsafe-inline'`，不是“禁止所有内联脚本”的严格 CSP；主游戏页是 Godot 导出的静态 HTML/JS，Caddy 模板主要设防嵌入/嗅探/引用来源等通用头，没有给游戏页设置严格 `script-src`。同源静态文件完整性、依赖供应链和 HTTPS 仍由部署方负责 |
| 管理后台被未授权访问 | 默认禁用；需 `ADMIN_USERNAME` + 恰好一种有效哈希；管理员不在 `users` 表；独立 `__Host-sidadmin` Cookie（永远 Secure/HttpOnly/SameSite=Strict）；session 仅内存、30 分钟空闲滑动/8 小时绝对过期、最多 64 个；独立登录限速/失败锁定；用户名常量时间比较与 dummy 哈希 | **单管理员、无 MFA、无多管理员/RBAC/操作审批**；管理员口令或终端失守即拥有全部管理能力；没有登录/查看类审计（审计只记录 kick/ban/unban 动作）；重启只清 session，不改变已泄露的管理员静态口令，需运维轮换 env 并重启 |
| 数据库/备份泄漏 | 玩家口令为 Argon2id 哈希；session 仅存 SHA-256；管理员口令哈希只在 env，不入库；不保存邮箱、手机、位置历史或聊天记录 | 数据库未内置静态加密；用户名、封禁原因/操作管理员名、审计与哈希仍在 DB/备份中；弱口令可离线猜测；备份访问控制与密钥管理是部署方责任 |
| 随机 IP/位置刷接口、慢连接拖垮中继 | WS 文本/严格 JSON/消息大小 8 KiB；`seq` 严格递增；state 令牌桶与非状态令牌桶；粗略移动速度预算；每 IP/全局连接配额；发送队列上限与慢客户端中止；HTTP 读头/读/写/空闲超时 | 客户端上报的位置并非权威物理模拟，作弊者可修改客户端或脚本；移动预算不是反外挂；没有 WAF/DDoS 清洗/多实例限流；256 条全局 WS 与内存限速桶是公测规模上限 |
| 封禁后换号/继续骚扰 | 封禁撤销该用户所有 session、立即断连并拒绝其登录；WebSocket 重验封禁状态；客户端停止自动重连并清本地房间 | 封禁只针对账号，不是设备/IP 封禁；注册开放，可注册新账号。没有内容审核/聊天（因为无聊天功能），但用户仍可用测试昵称；不验证真实身份 |
| 踢出/封禁与并发连接竞态 | 先事务撤销会话/写入封禁与审计，再断 Hub 连接；升级后再次校验 session/ban；被移除连接的在途帧被丢弃 | 若攻击者已经控制客户端，仍可在被踢前发送状态；这是即时最佳努力，不是分布式事务。单实例前提之外无保证（不要直接多实例共用一个 DB 来扩展） |

## 2. 口令、会话与管理员凭据

- 玩家 Argon2id 默认参数在 `internal/relay/config.go`：内存 65536 KiB、迭代 2、并行 1、salt 16 B、key 32 B。测试可能使用更小成本；生产默认用于新哈希。校验根据已有 PHC 参数进行。若调高成本，需要评估 2C/4G 主机的延迟与并发；当前全局哈希并发槽为 2，认证繁忙会 5 秒后返回 `busy`。
- `cmd/adminhash` 随机生成 24 随机字节（base64url，约 32 字符）的口令，再输出 Argon2id 哈希及环境变量行；也支持从标准输入读取 12–256 字节的自选强口令。**输出包含明文/哈希，只能留在可信终端与密码管理器/受保护 env，禁止提交到仓库、聊天或 issue。**
- 管理后台只在服务端配置启用。管理员用户名与哈希不存在数据库、不返回给浏览器；登录响应只返回管理员显示名与会话过期时间。管理员错误用户名/口令统一 `invalid_admin_credentials`，未知用户名仍做 dummy 哈希校验并使用常量时间比较用户名。
- 玩家与管理员会话 token 均为 32 随机字节；浏览器只在 HttpOnly Cookie 中持有原始 token。原生 Godot 客户端仅在内存捕获并回传会话 Cookie（不落盘）；Web 端依赖浏览器 Cookie。**不要将调试日志、抓包、浏览器 profile 或数据库副本提交/分享。**
- 管理员会话仅存在进程内，无分布式 session；滚动空闲过期通过每次有效请求延长，但不超过绝对过期时间。管理员重启后必须重新登录；更改管理员用户名/口令哈希需更新 env 并重启（无在线轮换 API）。管理员内存会话无单条撤销 UI，logout 只撤销当前会话，重启撤销全部 64 个以内会话。

## 3. CSRF、Origin、响应头与传输

- 玩家 Cookie `__Host-sid` 与管理员 Cookie `__Host-sidadmin` 都以 `__Host-` 开头且不设 `Domain`，浏览器只会在 HTTPS（或受信任本地环境）向精确主机发送。生产 `COOKIE_SECURE=true`；管理员 Cookie 无论配置都强制 `Secure`。
- `originAllowed`：`Origin` 缺失时放行（原生 Godot/非浏览器客户端本来就不带）；有一枚时只允许与 `Host` 同源或精确等于 `ALLOWED_ORIGINS` 列表项；多个 Origin 头直接拒绝。不要将 `*` 或无关站点配置到允许列表。
- 管理写操作（logout、kick/ban/unban）还要求自定义头 `X-Requested-With: sanya-admin`。浏览器跨源 JS 不能在不被 CORS 许可的情况下附加该头；relay 本身不返回 `Access-Control-Allow-Origin`，因此这是管理 CSRF 的额外防线，不是身份认证的替代。
- 管理页面 CSP 为 `default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'`；`X-Frame-Options: DENY`、`Referrer-Policy: no-referrer`。Caddy 模板还设 HSTS、`X-Content-Type-Options: nosniff`、`frame-ancestors 'none'`、Permissions-Policy 等。**不要把 `'unsafe-inline'` 的存在误解为全面 XSS 防护；它只是单文件内联脚本的妥协。**
- relay 只校验回环监听，不负责 TLS 证书；生产必须把 HTTPS 网关放在前面，关闭调试用的 `COOKIE_SECURE=false`。Caddy 模板禁用 :80 重定向并采用 TLS-ALPN；示例的 `203.0.113.10` 是 RFC 5737 文档占位地址，不是生产 IP。反向代理必须覆盖/清理客户端伪造的 `X-Forwarded-For`（模板默认满足），否则限速按伪造 IP 计。

## 4. 管理动作、审计与数据一致性

- **kick**：`AdminKickUser` 一个 SQLite 事务里删除目标玩家全部 `sessions` 并插入 `kick` 审计，随后 `Hub.DisconnectUser` 摘除该账号的所有实时连接并发 `error: kicked` + WS Close 4001。玩家仍在 `users` 中，可重新登录。慢连接强制中断也已在 Hub 侧移除，后续缓冲帧不处理。
- **ban**：`AdminBanUser` 同一事务设置 `banned_at/ban_reason/banned_by`、删除目标全部 session、插入 `ban` 审计；随后断连并发 `error: banned` + Close 4003。必须填写清理后非空的原因（去控制/格式字符，最多 200 Unicode 码点）。被封禁账号登录返回 HTTP 403 `account_banned`。`CreateSession`/`CreateLoginSession` 事务重查封禁，封禁不会与并发登录留下可用 session。**封禁不会自动到期。**
- **unban**：仅当当前确实处于封禁态时清空封禁字段并插入 `unban` 审计（原因可选）；不创建登录 session，不发送通知给玩家。不会删除账号、历史审计或已过期 session。
- 审计仅覆盖 kick/ban/unban，记录操作管理员名、动作、目标 ID/用户名、原因、Unix 时间转 UTC RFC3339；管理员登录/失败/查看列表与普通玩家操作不写入 `admin_audit`。审计每次 API 最多读最近 200 条（默认 50），没有归档/清理/防篡改机制；生产日志与 DB 备份由运营方保护。
- 管理员动作在 HTTP 请求超时/并发下可能与玩家重新连接发生竞态，由 SQLite 事务 + 升级后重校验 + 断连摘除共同收敛（详见架构 4.4）。该保证仅适用于单 relay 进程；不要通过多个 relay 同时写同一 DB/内存状态不同步的方式扩展。

## 5. SQLite 迁移与运维边界

- 启动 `OpenStore` 必须成功启用 WAL；数据库目录以 `0700` 创建。连接 `foreign_keys=ON`、`busy_timeout=5000`、`synchronous=NORMAL`；只有一条数据库连接（`MaxOpenConns(1)`）来串行化写。
- v0.1 → v0.2 的 `ensureUserColumns` 是**加列型幂等迁移**：检查 `PRAGMA table_info(users)`，仅对缺失列执行 `ALTER TABLE users ADD COLUMN ...`，不清空/重建表，不改既有账号与会话。其余表用 `CREATE TABLE IF NOT EXISTS` 建立。没有通用 schema 版本表，也没有自动降级/回滚；升级前应由运维按自己的流程备份 SQLite 文件与 WAL。公测期 schema 可能变化，不能把本说明当作任意版本间兼容承诺。
- `sessions` 外键 `ON DELETE CASCADE`；本版本没有删除玩家的公开 API，`admin_audit` 无外键且不随解绑/解封删除。过期 session 在创建新 session 时清理；`SessionUser` 发现过期或封禁会删除当前 token 行。房间、在线成员、最近位置和管理员 session 不持久化，重启丢失。
- 文件权限、磁盘/备份加密、备份保留期、密钥管理、主机防火墙/安全组、SSH 管理、系统打补丁、日志轮转与监控报警都不由仓库自动完成；`deploy/` 只是无秘密的通用模板。**不要在仓库或工单中提交真实 env、DB 文件、私钥、Cookie、管理员口令/哈希或用户数据。**

## 6. 已知限制清单（交付验收前请读）

- [ ] 单管理员；无 MFA、多管理员、RBAC、SSO、操作审批、管理员登录/查看审计。
- [ ] 封禁仅账号级、手动解封、不自动到期；无设备/IP 封禁、封禁申诉或用户自助注销。
- [ ] 无玩家改密/找回密码/邮箱或手机验证；无 CAPTCHA、邀请码或注册人工审核。
- [ ] 限速、房间、管理员 session 都在单进程内存；重启清零，不可直接多实例水平扩展。
- [ ] 玩家列表全量载入内存后在 Go 层过滤；审计接口有限条数上限；没有分页或批量导出。
- [ ] 管理页 CSP 必须允许内联脚本/样式（单文件），主游戏页没有严格脚本 CSP；同源静态资源需完整性与 HTTPS 保障。
- [ ] 位置/朝向同步是非权威展示层，移动预算只做粗粒度异常过滤，不能替代服务器权威物理或专业反作弊。
- [ ] SQLite 静态加密、密钥托管、备份恢复演练、监控告警、DDoS/WAF、合规审计日志（登录/读取/操作全量）均不在本快照范围内。
- [ ] 没做第三方安全渗透/认证，也没有生产 SLA；公开公测环境可能调整或清理数据。

如发现可能影响玩家账号、管理员边界或部署安全的问题，请私下联系维护者，并提供最小复现；不要在公开渠道贴出真实口令、Cookie、token、env、数据库或完整生产日志。
