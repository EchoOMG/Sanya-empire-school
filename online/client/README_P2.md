# P2 联机客户端 · Godot/Web 源码快照

本目录是「三亚中学校园复刻」**P2 联机公测客户端**的可构建 Godot 4.8 工程快照：浏览器里运行的校园第一人称场景 + 同源账号/房间中继客户端 + 远程同学化身 + 管理处置提示（踢出/封禁）。

> 这是从最终 P2 工程整理出的源码目录，**不包含已导出的 Web 静态成品**。正式 P2 的静态页面/PCK/WASM 等原样保存在 [`../releases/P2/`](../releases/P2/) 的正式公测包中；在线体验入口见 [`../README.md`](../README.md)。

## 环境要求

- **Godot 4.8 stable**；Web 导出还需安装同版本的 **Web 导出模板**。
- 桌面版 Chrome（当前公测验收环境；需要键盘、鼠标、WebGL2）。
- 使用时不需要额外插件；字体与 OFL 许可文本已随工程附带。

## 打开与运行

1. 在 Godot 4.8 Project Manager 中导入/打开本目录的 `project.godot`，等待首次资源导入。仓库未提交 `.godot/` 缓存目录，首次打开会在本地重新生成；随附的 `*.import` 是工程导入元数据，保留即可。
2. 主场景为 `main.tscn`（`res://main.gd` 构建校园、天气与在线入口）。离线可先运行看校园；在线功能需要可达的 relay 后端。
3. Windows 也可用本目录的 `launch_windows.bat` 启动原生工程：它优先读取环境变量 `GODOT_EXE` 指向的 Godot 可执行文件，否则使用 PATH 中的 `godot`。

原生/编辑器运行要联机时，让客户端指向同源可达的后端（用户参数需放在 Godot 的 `--` 分隔符之后）：

```sh
godot --path online/client -- --online-base <RELAY_BASE_URL>
```

或在启动环境中设置 `SANYA_RELAY_BASE_URL=<RELAY_BASE_URL>`。Web 导出不需要手填地址：客户端通过 `window.location.origin` 自动使用当前页面的同源 HTTPS/HTTP 地址，并将 `/ws` 升级为 `wss://` 或 `ws://`。

> 说明：本仓库整理/发布前没有在发布机上重新运行 Godot 编辑器导入、原生运行、Web 导出或浏览器联机回归；上述编辑器/命令步骤属于操作说明。最终线上 P2 行为以已验收的正式发布包和线上公测为准。

## Web 导出要点（操作说明）

1. 在 Godot 4.8 中打开本工程，确认已安装对应版本的导出模板。
2. 工程自带名为 `Web` 的导出预设（`export_presets.cfg`）：平台 Web，`variant/thread_support=false`（单线程导出，不要求额外跨源隔离头），渲染使用 `GL Compatibility` / WebGL2。
3. 选择导出为 `index.html`（建议输出到仓库外的临时构建目录）；生成静态文件包括 `index.html`、`index.js`、`index.wasm`、`index.pck` 及随附图标/音频 worklet 等。
4. 将整套导出静态文件发布到与 Go relay 同源的 HTTPS 站点根目录（由 Caddy 等网关托管静态文件并代理 `/api/*`、`/ws`）。静态文件单独用 `file://` 打开无法访问后端，不能作为实际联机体验。

## 源码要点

- `online_client.gd`：同源 Cookie 认证（Web 由浏览器自动携带 `HttpOnly` Cookie；原生仅内存捕获）、WebSocket 连接、约 10 Hz 位置上报、房间状态、重连退避（1/2/4/8/16/30 秒）、踢出/封禁处理。
- `online_root.gd` / `online_ui.gd` / `online_avatars.gd`：按 `O` 或 HUD 入口打开账号/联机面板；注册/登录、创建/加入/离开房间、成员列表；远程同学化身仅作显示，不参与碰撞。
- `main.gd`：校园场景、第一人称控制、天气/时间与单机交互；启动时装配在线模块。
- `assets/`：校园所需 Godot 可导入的 GLB 资产；`fonts/`：随工程附带的中文字体与 `OFL.txt`。
- `web_tuning_data.gd`：Web 构建用的冻结调参 JSON 内嵌副本（Web 端无本地文件热更新）；`live_tuning.json` 用于本地/原生调参。**只改 `live_tuning.json` 不会自动更新 Web 端内嵌副本**，需要同步更新该生成文件/重新生成后再导出。
- 处置提示：管理员踢出时客户端停止自动重连、清空房间与化身、回到登录视图（提示「你已被管理员移出，请重新登录。」）；封禁时还写入只含用户名的本地 `localStorage` 非凭据标记，与后端撤销会话配合，避免刷新后残留状态被误恢复为已登录（提示「该账号已被封禁，无法登录。」）；后续成功认证会清除该标记。

## 已排除的内容

本目录只收工程源文件、场景、必要资产/字体与导出预设。以下不随源码入仓：

- `.godot/` 导入缓存与编辑器状态；
- 原开发阶段 README（其内容包含早期本地调试记录，不适用于公开联机版；以本说明与上级 `online/README.md` 为准）；
- 导出产物（`*.wasm`、`*.pck`、发布目录）、截图、日志、本机绝对路径配置或任何账号/凭据。

正式 P2 静态成品请从正式公测包获取；源码与发布包中的资源按仓库根 [`LICENSE`](../../LICENSE) 和随附字体 `OFL.txt` 的许可使用。
