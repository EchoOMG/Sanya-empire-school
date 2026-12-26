# 游戏原型 · 开发与实时调参说明

这是《三亚中学 · 体育馆互动原型》的 Godot 4.8 工程。当前是外景操场 + 体育馆（赭红格栅外观、内馆篮球场）的第一人称实时开发原型。

## 运行

1. 安装 **Godot 4.8 stable**（标准 GDScript 版即可）。
2. 在仓库根目录执行：
   ```powershell
   godot --path game
   ```
   Windows 也可以设置环境变量 `GODOT_EXE` 指向自己的 Godot 可执行文件，然后运行 `game\launch_windows.bat`。
3. 如果刚克隆下来资产还没导入，先运行一次 `godot --headless --path game --import`。

启动脚本不要求 Godot 位于特定目录。

## 操作

| 键 | 行为 |
|---|---|
| 点击窗口 | 捕获鼠标；开始/继续 |
| 鼠标 | 视角 |
| W/A/S/D | 前/左/后/右 |
| Shift | 奔跑 |
| E | 靠近体育馆东门时进馆；内馆靠近出口返回操场 |
| Tab | 打开/关闭当前场景的回忆卡 |
| P | 暂停 / 继续游戏内时间 |
| [ / ] | 游戏内时间倒退 / 前进 15 分钟（预览天气与光照） |
| 1 / 2 | 直接切外景 / 内馆预览 |
| F5 | 立刻重读 `live_tuning.json` |
| F12 | 把当前画面保存到 `debug_capture/current.png`（相对工程目录） |
| F9 | HUD 开关 |
| Esc | 释放鼠标（第一次释放；可在窗口关闭或 Alt+F4 退出） |

## 布局（米；原点=操场中心，+X 东，+Z 南）

- 田径场：长轴南北；**400m 标准 8 道**——内沿半径 36.50m、直道段 84.39m、道宽 1.22m、外沿半径 46.26m；外轮廓约 **92.52m（东西）× 176.91m（南北）**。第一道实跑线距内沿 0.30m：`2×84.39+2π×(36.50+0.30)≈400.00m`。面层8条分道、**9条白线**，东直道南段有1–8道数字。
- 内场：内沿围合约73m宽×157.39m长；其上居中 **68m × 105m 标准足球场**（x∈[-34,34], z∈[-52.5,52.5]）与配套白线/球门；条纹草皮不越界、不盖跑道；剩余内场为缓冲草皮。
- 体育馆：默认 `x=-94.4, z=+13.5`，`yaw=-6.4°`；入口位于世界约 `(-74.8, +13.2)` 朝东。
- 室外蓝色篮球场：6 片，位于体育馆北侧/东北侧。
- 出生点：足球场草皮内 `(18, 0, 5)`，眼高 1.7m，FOV 50°。
- 可走范围 x∈[-135,75]，z∈[-100,100]；体育馆外壳椭圆与场内树、球门柱有碰撞。
- 背景楼、树、灯光环境是风格化示意，不是逐栋真实校园。

以上位置来自对卫星影像的像素量测，模型/场景为低精度概念复刻，不是实测测绘。

## 自动昼夜与天气（默认开启）

- 时钟：`time.enabled=true`、`start_hour=16.0`、`day_length_seconds=900`、`paused=false`、`override_hour=-1`、`sync_system_clock=false`、`show_clock=true`。
- 流速：**15 分钟真实时间 = 游戏内 24 小时**（1 游戏小时 ≈ 37.5 秒）；进内馆时间继续运行，不重置。
- 时钟优先级：`override_hour >= 0`（冻结预览） > `sync_system_clock=true`（取系统本地时刻、按真实 1:1 走时，忽略 day_length/paused；仅同步时钟，天气仍是程序化日程） > `paused` > 自动循环。
- 太阳：日出约 06:15、日落约 18:35、正午最高约 70°；落山后同一盏方向光转为冷色月光，夜空出现月盘。
- HUD 右上显示 `HH:MM · 天气标签` 与时段。默认 `16:00 · 阵雨` 开场。

| 游戏时间（约） | HUD 天气 / 时段 | 画面 |
|---|---|---|
| 04:30–06:48 | 薄雾转晴 · 清晨 | 粉紫/暖橙晨光、低角度暖阳、薄雾柔化远景 |
| 06:48–12:48 | 晴到少云 / 晴间少云 · 上午/正午 | 清透蓝天、少量软云、高太阳 |
| 12:48–15:54 | 多云 → 多云转阵雨 · 午后 | 云量增多、日照转柔 |
| 15:54–17:36 | 阵雨 · 傍晚 | 雨丝明显、灰蓝压暗天空、草皮/跑道/铺装湿润变暗、路灯与远处窗灯亮起；16:30–17:24 最强 |
| 17:36–19:12 | 阵雨转多云 · 黄昏 | 橙红粉紫晚霞与暖色云、太阳已落、地面仍湿、暖灯全亮 |
| 19:12–22:00 | 少云 · 入夜 | 蓝调到深蓝夜空、冷色月光、暖色路灯/窗灯 |
| 22:00–04:30 | 晴夜/少云 · 深夜 | 月光、暗蓝云丝、建筑与草皮仍可辨 |

视觉由纯程序生成，无外部贴图/网络：10 簇柔边 billboard 云团；单 Mesh 的 1600 条面向相机雨丝；8 个可湿材质随雨量降低反照率亮度、降低粗糙度，雨停后慢慢变干；6 盏暖色路灯与远景窗灯随时间/阴雨亮起。室内不渲染雨、云、路灯，灯光保持明亮，窗外环境光略随昼夜天气变化。

`weather.mode`：`auto`（按日程自动）、`clear`（晴朗无云无雨）、`partly_cloudy`（多云）、`overcast`（阴天）、`rain`（阵雨，固定约0.95×scale）、`fog`（薄雾）。`weather.rain_intensity_scale` 0–2；`weather.wet_ground=false` 时雨仍下但地面不变湿。

**静态回退**：`time.enabled=false` 时回到静态 `lighting.*`；若同时 `weather.mode="clear"`，太阳/天空/雾/曝光严格等于手动 `lighting.*`。自动模式开启时，`lighting.*` 仅作为回退值，不再直接决定外景光照。

## `live_tuning.json` 实时调参

游戏每 0.25 秒检查一次工程根目录的 `game/live_tuning.json`（Godot 的 `res://live_tuning.json`）。保存后原地生效，HUD 出现 `LIVE RELOAD ✓ HH:MM:SS`。

- 只接受下面 schema 已知的键；未知键、类型错误、越界值、非法 JSON 会整份拒绝并保留上一份有效配置，HUD 出现 `Live JSON error`。
- 修改成功后不需要重启。颜色为 `#rrggbb` 十六进制。
- 修改参数建议一次只改一处并保存，便于观察反馈。

| 分组 | 键 | 类型 / 范围 | 说明 |
|---|---|---|---|
| 顶部 | `title` | string ≤120 | 左上标题 |
| | `subtitle` | string ≤240 | 副标题 |
| time | `enabled` | bool，默认 true | 自动昼夜开关；false 回退静态 lighting |
| | `start_hour` | float 0…23.999，默认16 | 起始/重置游戏内小时 |
| | `day_length_seconds` | float [30,3600]，默认900 | 游戏24h对应真实秒数；热改立即变流速不重置当前小时 |
| | `sync_system_clock` | bool，默认false | 跟随本机系统时间1:1走时（只同步时钟，不抓真实天气） |
| | `paused` | bool，默认false | 暂停/继续；P键为运行时切换 |
| | `override_hour` | float [-1,24]，默认-1 | ≥0冻结在指定时刻预览；-1恢复自动/系统时钟 |
| | `show_clock` | bool，默认true | 是否显示HUD时钟天气行 |
| weather | `mode` | string：`auto`/`clear`/`partly_cloudy`/`overcast`/`rain`/`fog` | 自动日程或强制天气预览 |
| | `rain_intensity_scale` | float [0,2]，默认1 | 雨强/雨丝密度/湿润目标倍率 |
| | `wet_ground` | bool，默认true | 雨天是否让地面变暗变湿 |
| exterior | `gym_x`, `gym_z` | float，约 [-180,180] / [-120,120] | 体育馆根坐标；入口触发与碰撞随之更新 |
| | `gym_yaw_deg` | float [-360,360] | 体育馆水平朝向（度） |
| | `gym_scale_uniform` | float [0.5,1.8] | 体育馆及碰撞整体缩放 |
| | `field_stripe_count` | int [2,30] | 草皮深浅条纹数 |
| | `field_green_a`,`field_green_b` | color | 草皮亮/暗条颜色 |
| | `track_red` | color | 跑道红 |
| | `line_white` | color | 场地白线 |
| | `court_blue` | color | 蓝球场/外围蓝 |
| | `paving_color` | color | 馆前铺装 |
| | `ground_green` | color | 校园草地绿 |
| lighting | `sun_azimuth_deg` | float [0,360] | 太阳方位角 |
| | `sun_elevation_deg` | float [3,88] | 太阳高度角 |
| | `sun_energy` | float [0,5] | 阳光强度 |
| | `sun_color` | color | 日光颜色 |
| | `sky_top_color`,`sky_horizon_color` | color | 天空顶/地平线颜色 |
| | `ambient_energy` | float [0,3] | 外景环境光 |
| | `fog_density` | float [0,0.03] | 雾密度 |
| | `exposure` | float [0.2,3] | 曝光 |
| interior_lighting | `ambient_energy` | float [0,3] | 内馆环境光 |
| | `fill_energy` | float [0,10] | 内馆补光强度 |
| | `fill_color` | color | 补光颜色 |
| | `tone_exposure` | float [0.2,3] | 内馆曝光 |
| | `lamp_energy` | float [0,8] | 吊灯亮度 |
| player | `move_speed` | float [0.5,20] | 基础移动速度 m/s |
| | `sprint_multiplier` | float [1,4] | Shift倍率 |
| | `mouse_sensitivity` | float [0.01,1] | 鼠标灵敏度 |
| | `fov` | float [40,110] | 视野角度 |
| | `eye_height` | float [1,2.2] | 眼高 |
| | `head_bob` | float [0,1.5] | 步行头晃 |
| interior | `light_scale` | float [0,4] | 内灯整体亮度 |
| | `light_color` | color | 内灯色 |
| ui | `show_hud` | bool | HUD开关 |
| | `hud_opacity` | float [0.1,1] | HUD透明度 |
| notes | `exterior_text` | string ≤800 | 外景回忆卡文案 |
| | `interior_text` | string ≤800 | 内馆回忆卡文案 |

完整默认值见 `live_tuning.json`；校验/白名单实现见 `tuning_schema.gd`。

### 实时工作流

1. 运行游戏，点窗口开始玩；`P` 暂停时间，`[`/`]` 每次调15分钟即可快速查看各时刻天气。
2. 需要改时间流速/强制天气/改色/挪体育馆/改手感/改文案时，修改 `game/live_tuning.json` 并保存。
3. 游戏 0.25s 内弹出 `LIVE RELOAD ✓` 并在原位置生效。
4. 想指出现场问题时按 F12；画面保存到 `game/debug_capture/current.png`，可以截图发给协作者或自己留下对比。
5. 若改坏了 JSON，恢复有效内容或按 F5 重试；游戏不会崩。

**能热更的**：时间/日程流速/强制的天气/湿度地面/灯光/天空/颜色/物体整体位置与缩放/视角手感/回忆文案。调整 `time.day_length_seconds`、`weather.mode` 等不会重置时钟；改 `start_hour`/`override_hour`/`sync_system_clock` 按设计会重置或锁定时钟。
**不能热更的**：新增几何体、修改 GLB 造型、改核心脚本逻辑——这些要改模型/代码并重启。

### 无需界面即可验证（开发者）

```powershell
godot --headless --path game --import
godot --headless --path game -- --selftest
```

`main.gd` 还支持自动截图参数（用于 CI/回归），例如查看源码顶部处理 `OS.get_cmdline_user_args()` 的分支；它会生成 `debug_capture/qa_*.png`，这些生成物被 `.gitignore` 忽略。

## 当前限制

- 只细建了体育馆一栋；其余建筑为低模占位/背景，没有做真实校园的逐栋位置与立面。
- 外景可走范围限制在操场/体育馆周边；内馆可走范围限制在篮球馆矩形大厅内；未做楼梯、更衣室、器材室等。
- 这是开发原型，没有导出独立 exe（需要安装 Godot 4.8 运行，或自行配置 Godot 导出模板打包）。
- 没有账号、云同步、照片上传或多人；`Tab` 只是回忆录的界面占位。后续规划见根目录 README。

## 文件

- `project.godot`：Godot 工程设置
- `main.tscn` / `main.gd`：入口场景与主逻辑（程序化生成操场、第一人称、交互、热加载、截图、自检）
- `tuning_schema.gd`：实时参数 schema、默认值、校验
- `live_tuning.json`：当前生效的可热更参数
- `assets/gym_exterior.glb`, `assets/gym_interior.glb`：体育馆外观与内馆（来自 `models/gym_v0.4/` 的同一模型导出）
- `launch_windows.bat`：Windows 启动包装

模型来源与精度说明见 [`../docs/ACCURACY.md`](../docs/ACCURACY.md)。
