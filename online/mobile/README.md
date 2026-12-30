# 手机触控版 P1 · 公开源码快照（`/m/`）

> **范围提示（2026-12-31 晨）**：本目录是仓库公开的 **P1** 可构建工程快照，**不是当前线上手机版、不含短信注册/绑定与新版统一蓝白校服**；线上 `/m/` 已为 **M7 最终合并版**（短信注册/绑定 + 统一蓝白校服 + 第三人称触控/紧凑聊天），M7 源码未进入本仓库。当前进度、能力与验证边界见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)；下文只描述 P1 快照。

本目录是手机触控版 **P1** 的 Godot 4.8 可构建工程快照：响应式布局、横屏触控操作、强制登录门禁、联机服务状态门禁与既有房间/校园内容。

- **线上入口**：<https://8-163-119-163.sslip.io/m/>（当前线上已是 M7 最终合并版）
- **当前总览**：[`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)
- **验证边界（重要，针对 P1 快照）**：P1 的页面/触控/布局验证**仅使用桌面 Chrome 的移动设备模拟（横屏与窄屏）完成，不是真机验证**；真实手机型号、移动系统浏览器、触控精度/性能与不同 DPR 尚未单独验收。原生 Android/iOS App 不在本仓库发布范围（Android POC/UI 壳未入仓；线上 M7 的验证边界见进度页）。

## 已公开稳定功能

- **响应式门禁与界面**：账号验证门以 ScrollContainer/紧凑布局适配小屏与软键盘；横屏优先，竖屏时顶层旋转遮罩提示「请旋转横屏」并拦截触摸，不出现半可用界面。
- **触控操作**（`mobile_touch.gd`）：
  - 左下虚拟摇杆：移动；
  - 右半屏拖动：转动视角；
  - 右侧方形动作键：**互动（E）**、**19楼（T）**、**联机（O）**、**暂停**；
  - 启动按钮与屏幕方向变化会重新布局；桌面键鼠路径保留。
- **强制登录与联机**：启动探测同源 `GET /api/service/status`，未验证账号不可游玩，无游客/默认账号；登录后可单机或进房（6 位房码、每房 ≤8 人、状态同步）。管理员踢出/封禁沿用 WS `4001`/`4003`、HTTP `403 account_banned` 提示并停止自动重连。
- **SERVICE OFFLINE**：后端 v0.3.0 下线时阻断页接管输入、断开 WS 并轮询服务状态（约 3 秒）；恢复后回到登录门要求重新登录，旧会话不复活。
- **19 号楼 33 页 PPT 大屏**：与桌面 P3+PPT 相同，仅随工程附带最终公开授权的 WebP 静态页（`assets/slides/slide-01..33.webp.bin`，每页约 8 秒自动切换），不含原始 PPTX 或未授权中间件。

## 打开与导出（操作说明）

- 环境：**Godot 4.8 stable** + 对应 Web 导出模板；桌面 Chrome 可用来做移动模拟验证。
- 用 Godot 打开 `project.godot`，等待首次导入（`.godot/` 本地重建；随附 `*.import` 保留）。
- 自带 `Web` 导出预设：单线程（`variant/thread_support=false`）、GL Compatibility/WebGL2，并已在预设中注入移动 viewport/禁用缩放/触控 CSS 元数据。导出到仓库外目录，再发布到同源 HTTPS 站点的 `/m/` 路径（`/api/*`、`/ws` 仍由 Caddy 反代到 relay v0.3.0）。
- 桌面 Chrome 测试触控界面可用带 `?touch=1` 的 `/m/` 地址强制启用触控层（源码的检测还支持粗指针/触屏设备及首次真实 ScreenTouch）。
- 原生/编辑器调试：`godot --path online/mobile -- --online-base <RELAY_BASE_URL>` 或环境变量 `SANYA_RELAY_BASE_URL`；Web 导出自动同源。

> 本次公开整理未在发布机重新运行 Godot 导入/导出或真机测试；本快照对应 P1 当时的验证范围以 P1 的线上验收记录为准，当前线上 `/m/` 已升级为 M7 最终合并版（其验证边界见 [`../ONLINE_PROGRESS.md`](../ONLINE_PROGRESS.md)）。`.godot/` 缓存、导出产物、测试日志、截图、原开发 README、临时 Chrome profile 与原生 App POC 均未入仓。

## 许可

沿用仓库根 [`LICENSE`](../../LICENSE)（PolyForm Noncommercial License 1.0.0）与 `fonts/OFL.txt` 的字体许可；33 页课件为已获公开展示授权的最终公开内容。
