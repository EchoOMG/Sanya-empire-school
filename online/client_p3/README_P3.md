# P3 + PPT 桌面客户端 · 公开源码快照（Godot/Web）

> **范围提示（2026-12-31 晨）**：本目录是仓库公开的 **P3 + PPT** 可构建工程快照，**不是当前线上桌面版、不含短信注册/绑定与新版统一蓝白校服**；线上桌面已为 **P7 最终合并版**（短信注册/绑定 + 统一蓝白校服 + 第三人称/聊天），P7 源码未进入本仓库。当前进度、能力与验证边界见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)；下文只描述 P3 + PPT 快照。

本目录是「**P3 + PPT**」的 Godot 4.8 可构建工程快照：强制账号验证门禁、联机服务总开关感知（`SERVICE OFFLINE`）、房间/位置同步、既有校园探索，以及 19 号楼中庭 LED 的 **33 页公开授权 WebP 课件轮播**。

- **线上入口**：<https://8-163-119-163.sslip.io/>（当前线上已是 P7 最终合并版；桌面版 Chrome，需键盘鼠标与 WebGL2）
- **当前总览**：[`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)
- 旧 P2 工程仍保留在 [`../client/`](../client/README_P2.md)

> 本目录只含可构建源码与必要资源，不含 `.godot/` 缓存、导出成品、日志、截图、原始 PPTX 或任何凭据。线上行为以已验收发布版本为准。

## 环境与打开

- **Godot 4.8 stable**；Web 导出需安装同版本 Web 导出模板。桌面 Chrome。
- 打开 `project.godot` 后等待首次导入（`.godot/` 会在本地重新生成）；主场景 `main.tscn`。`*.import` 是必要的导入元数据，保留；`launch_windows.bat` 可用 `GODOT_EXE` 指定 Godot 可执行文件。
- 原生/编辑器联机调试：`godot --path online/client_p3 -- --online-base <RELAY_BASE_URL>`，或设置环境变量 `SANYA_RELAY_BASE_URL`。Web 导出自动使用同源 `window.location.origin` 并切换 `ws(s)://.../ws`。
- 本次整理未在发布机重新运行 Godot 导入、导出或浏览器回归（环境无可用 Godot 可执行文件）；以下导出要点是操作说明。本快照对应的 P3 + PPT 当时已完成线上稳定验收；当前线上桌面端已迭代为 P7 最终合并版（见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)）。

## Web 导出要点

1. Godot 中打开本工程，确认安装 4.8 对应 Web 导出模板。
2. 自带导出预设 `Web`：单线程（`variant/thread_support=false`）、`GL Compatibility` / WebGL2；输出 `index.html` 等静态文件到仓库外临时目录。
3. 把导出静态文件发布到与 Go relay v0.3.0 同源的 HTTPS 站点根目录（Caddy 等托管静态并代理 `/api/*`、`/ws`）；不要在 `file://` 下当作联机游戏打开。

## 稳定行为要点

- **强制账号验证门禁**（`online_gate.gd` + `online_client.gd` + `online_root.gd`）：未验证账号前覆盖全部游玩入口并锁定游戏输入；没有免登录/游客入口或默认账号。已有有效会话会自动验证恢复，否则必须注册/登录（用户名 3–24 位字母/数字/下划线，密码 8–72 字节）。登录是游玩前置，不强制进房；通过后可单机走校园，或按 `O` 打开账号/联机面板。
- **联机服务总开关**：启动即探测同源 `GET /api/service/status`；服务为 offline 或业务请求返回 `503 service_offline` / WS 报错 `service_offline` / Close `4004` 时，进入 **`SERVICE OFFLINE`** 阻断页，停止自动重连、清空房间与远程化身并锁住本地输入；约每 3 秒轮询状态。恢复后回到登录门，**旧会话不会复活**，须重新输入账号密码。
- **账号/房间**：沿用 P2 的房间创建/6 位房码加入/每房 ≤8 人/约 10 Hz 位置同步、重连退避、同学化身显示。管理员踢出（WS Close `4001`）与封禁（`4003` / HTTP `403 account_banned`）继续显示明确的登录提示并停止自动重连。
- **19 号楼 PPT 大屏**（`b19_screen_video.gd`）：19 号楼场景的中庭 LED 替换为 16:9 四边形，逐页解码播放 `assets/slides/slide-01.webp.bin` … `slide-33.webp.bin`，每页约 **8 秒**自动切换；仅常驻一张 GPU 贴图。登录并处于 19 号楼现场正常游玩时可用 `PageUp` / `PageDown` 手动翻页。文件扩展名虽为 `.bin`，实际字节均是标准 WebP（RIFF/WEBP 头），只包含已获公开展示授权的最终页面；**原始 `.pptx`/未授权中间件不在仓库**。
- **单机校园内容**：继承操场/体育馆/19 号楼外观、天气昼夜、本地调参等；`web_tuning_data.gd` 是 Web 使用的冻结内嵌调参 JSON，仅修改 `live_tuning.json` 不会自动更新 Web 构建。

## 资产与许可

- `assets/`：3 个 GLB 与 33 张最终公开 WebP 课件页（`.webp.bin`）及导入元数据。
- `fonts/`：界面字体与 `OFL.txt`（与原发布字体许可一致）。
- 课件页面是已授权公开的最终演示内容，随稳定 P3+PPT 工程公开；请勿将其用于未授权用途。其余代码/资源沿用仓库根 [`LICENSE`](../../LICENSE)。
- 已排除：`.godot/` 缓存、原开发说明文档（含早期本地调试信息）、任何原始 PPTX、临时构建/日志/截图/导出产物。
