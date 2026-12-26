# 校园互动原型 · 开发、接入与实时调参说明

这是三亚中学校园第一人称互动原型的 Godot 4.8 工程。当前包含标准 400m 操场外景、体育馆 v0.4（赭红格栅外观、室内篮球场）、东区 19号教学楼概念外观 v0.6（围合中庭、活动布置、可走的一层架空柱廊），以及 24 小时天气、实时热加载与截图自检。

## 运行

1. 安装 **Godot 4.8 stable**（标准 GDScript 版即可）。
2. 在仓库根目录执行：
   ```powershell
   godot --path game
   ```
   Windows 也可以设置环境变量 `GODOT_EXE` 指向自己的 Godot 可执行文件，然后运行 `game\launch_windows.bat`。
3. 如果刚克隆下来资产还没导入，先运行一次 `godot --headless --path game --import`。

启动脚本为便携写法，不要求 Godot 位于特定目录。

## 操作

| 键 | 行为 |
|---|---|
| 点击窗口 | 捕获鼠标；开始/继续 |
| 鼠标 | 视角 |
| W/A/S/D | 前/左/后/右 |
| Shift | 奔跑 |
| E | 靠近体育馆东门时进馆；内馆按 E 返回外景（体育馆东门外）。实际发生场景切换会清空 T 的返回记录 |
| T | 外景：从当前位置切到 19号教学楼东入口参观位；再按返回原地原向。首次去程临时 FOV 34°，返回恢复原 FOV |
| Tab | 打开/关闭当前场景的回忆卡 |
| P | 暂停 / 继续游戏内时间 |
| [ / ] | 游戏内时间倒退 / 前进 15 分钟（预览天气与光照） |
| 1 / 2 | 直接切外景 / 内馆预览（调试）；切到另一场景会清空 T 返回记录 |
| F5 | 立刻重读 `live_tuning.json` |
| F12 | 把当前画面保存到 `debug_capture/current.png`（相对工程目录） |
| F9 | HUD 开关 |
| Esc | 释放鼠标（第一次释放；可在窗口关闭或 Alt+F4 退出） |

### 19号楼参观键 T

- **只在外景生效**。第一次按 `T`：先保存按 T 前的位置（x/z）、水平朝向、俯仰和正常 FOV，再淡出切到**东侧 U 形中庭开口外的前广场参观位**，面向西翼大屏；参观期间临时使用 `34°` 中焦 FOV。按 T 前若已在东区或操场任意位置，都不影响保存原位置。
- **再按一次 `T`**：回到刚才保存的原位置、原水平朝向与原俯仰，并恢复按 T 前的正常 FOV（实时参数默认 `player.fov=50°`），同时清除返回记录。
- **内馆里按 `T`**：只弹出“19号教学楼在中庭外景，请先按 E 或 1 返回外景”的提示，不切换、不传送、不写返回记录。
- **何时清掉返回记录**：按 `E` 完成体育馆进出馆切换，或用 `1/2` 切到另一场景时，会清空 T 返回记录与参观 FOV。之后即使回到外景，下一次按 T 也会重新保存当前位置作为新起点。

## 布局（米；原点=操场中心，+X 东，+Z 南）

- 田径场：长轴南北；**400m 标准 8 道**——内沿半径 36.50m、直道段 84.39m、道宽 1.22m、外沿半径 46.26m；外轮廓约 **92.52m（东西）× 176.91m（南北）**。第一道实跑线距内沿 0.30m：`2×84.39+2π×(36.50+0.30)≈400.00m`。面层8条分道、**9条白线**，东直道南段有1–8道数字。
- 内场：内沿围合约73m宽×157.39m长；其上居中 **68m × 105m 标准足球场**（x∈[-34,34], z∈[-52.5,52.5]）与配套白线/球门；条纹草皮不越界、不盖跑道；剩余内场为缓冲草皮。
- 体育馆：默认 `x=-94.4, z=+13.5`，`yaw=-6.4°`；入口位于世界约 `(-74.8, +13.2)` 朝东。
- 室外蓝色篮球场：6 片，位于体育馆北侧/东北侧。
- 出生点：足球场草皮内 `(18, 0, 5)`，眼高 1.7m，FOV 50°。
- **外景可走范围**：`x∈[-135,290]`、`z∈[-100,100]`。东段新增且覆盖东区步道、入口广场与 19号楼楼前区域；体育馆外壳椭圆、场内树/球门柱、19号楼简化碰撞代理都会推出玩家。
- 内馆可走范围仍限制在篮球馆大厅矩形内（约 `x∈[-8.65,8.65]`、`z∈[-13.85,13.85]` 的本地代理），进内馆后仍是原体育馆灯光、天气暂停外景雨丝但时钟继续。
- 背景楼、远处树、水岸氛围、灯光环境是风格化示意，不是逐栋真实校园。

以上位置来自对公开卫星影像的像素量测、现场确认与概念建模；模型/场景为低精度示意复原，不是实测测绘。

### 19号教学楼 v0.6 的加载、落位与东区地面

- **加载资源**：`_build_b19()` 直接从 `res://assets/b19_v0.6_event.glb`（磁盘上的 `game/assets/b19_v0.6_event.glb`）实例化。它是 `models/b19_v0.6/b19_v0.6_event.glb` 的逐字节同内容副本；约 9.7 MiB，包含 105 个网格节点、50 种材质、217,808 个三角面，以及默认可见的活动布置。Godot 首次导入后生成 `.godot/imported/*.scn`，缓存不提交。
- **根位置与朝向只是估测**：运行时 `B19Root` 原点约在世界 `(205.51, 3.02)`，楼体绕 Y 轴 `-11°`，AABB 几何中心被对齐到拟定的世界 `(226.0, 7.0)`。这些数值由卫星像素相对位置估算、模型本地 AABB 反算与手工软值得到，**不是现场测量坐标**；根位置、中心、朝向与模型尺寸都不要当作测绘或施工数据。
- **东区地面由游戏代码搭建**：`_build_b19_east_ground()` 在 `B19EastGround` 节点下生成（1）从操场东侧到楼前基座的步道 `B19ApproachWalk`，约 3.6m 宽，带边条与分缝；（2）位于东侧 U 形开口外的前广场 `B19EntranceForecourt`，带网格分缝，T 参观位就站在这个广场上。铺地范围、宽度与分缝是为游戏内连通和取景设置的概念参数，不是校园实测总平面。
- **不新增远景楼/水面**：东区仍沿用原有草坪、操场铺装材质与天空背景；湖岸/远处水面仅作为概念预览或远景氛围，不是可交互实测场景。

### 一层碰撞与活动布置

- 碰撞是 **2D 简化静态代理**（模型本地 X/Z，玩家半径 0.32m，两步投影松弛），只覆盖地面层永久几何：**7 个矩形 + 39 个圆形代理**。矩形包括北翼一层封闭体、四角楼梯间/塔体、东端北侧一层墙与西翼 LED 硬件包围盒；圆形包括中庭柱列与南翼外檐落地柱。
- **可走**：东入口前广场 → U 形开口 → 一楼中庭铺地，以及面向西翼时左手边的**南翼一层架空柱廊**（现场确认无教室）；柱间可穿行，中庭大屏、柱体与墙体按半径阻挡，不能穿墙或穿屏。
- **不可进入**：北翼一层整块封闭；四角楼梯间塔体与未建内部不可入；没有室内教室、楼梯、上层外廊或屋顶的步行碰撞，也**不提供上楼**。模型上层立面与栏杆只是从外部可见的视觉几何，不能把贴墙或穿模当成室内路线。
- 活动横幅、竖幅、挂牌与 LED 文字/发光件只是活动布置或薄片视觉，不参与永久体块碰撞；干净版 GLB 去掉它们并保留熄屏 LED 硬件，但游戏默认仍加载活动版。

### Godot 运行时材质 / 文字修复

这些操作只在 Godot 实例材质与显示节点上进行，**不改写源 GLB**，所以游戏画面与 Blender 成品预览不是逐像素相同：

1. **拼砖底色**：源 GLB 的 7 种铺砖材质 `M19_Pave_BeigeLight / Beige / Tan / Camel / Brown / DarkBrown / GreyBlue` 导出后丢失底色因子，直接导入会让中庭铺砖偏白；运行时按建模时的暖灰、棕、灰蓝调色板恢复 7 个材质底色与粗糙度。程序化木纹以平色近似，因此游戏内是分块拼砖的色彩节奏，而非 Blender 里逐块纹理。
2. **LED 底板渐变**：`M19_Screen_Event_RedGold` 只导出白色高发光会过曝，运行时换成 Godot `ShaderMaterial` 按竖向高度混合深红、橙红、暗红并自发光，恢复红金主色与层次；原 GLB 里的金字、放射光、金线、深红托条仍用原材质的其余几何。
3. **控制过曝**：金色主标题 `M19_ScreenEvent_TitleGold` 的实例发光倍率略收低，避免远距 bloom 糊掉笔画。
4. **徽章与副标重绘**：隐藏 GLB 中远距会粘连的两片细字网格 `B19_WestScreen_LED_EventYearBadge`、`B19_WestScreen_LED_EventSubtitle`，保留徽章底板/金框/托条，在原位置用 Godot 高分辨率 `Label3D` 重绘 **“2026届”** 与 **“三亚中学2026届高三百日冲刺誓师大会”**。运行时会打印 `B19_LED_LABELS`、`B19_READY`（含 `pave_materials_fixed=7`、`led_gradient=true`、`led_text_redrawn=2`、`labels=2`）。

活动大字、横幅和竖幅是纪念性活动视觉的程序化重制，不是原海报/照片的贴图。运行时没有读取任何外部照片或网络图片。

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

视觉由纯程序生成，无外部贴图/网络：10 簇柔边 billboard 云团；单 Mesh 的 1600 条面向相机雨丝；8 个可湿材质随雨量降低反照率亮度、降低粗糙度，雨停后慢慢变干；6 盏暖色路灯与远景窗灯随时间/阴雨亮起。室内不渲染雨、云、路灯，灯光保持明亮，窗外环境光略随昼夜天气变化。19号教学楼的玻璃、屋檐与铺砖等使用模型自带材质并参与外景环境光；它没有独立的室内天气模拟。

`weather.mode`：`auto`（按日程自动）、`clear`（晴朗无云无雨）、`partly_cloudy`（多云）、`overcast`（阴天）、`rain`（阵雨，固定约0.95×scale）、`fog`（薄雾）。`weather.rain_intensity_scale` 0–2；`weather.wet_ground=false` 时雨仍下但地面不变湿。

**静态回退**：`time.enabled=false` 时回到静态 `lighting.*`；若同时 `weather.mode="clear"`，太阳/天空/雾/曝光严格等于手动 `lighting.*`。自动模式开启时，`lighting.*` 仅作为回退值，不再直接决定外景光照。

## `live_tuning.json` 实时调参

游戏每 0.25 秒检查一次工程根目录的 `game/live_tuning.json`（Godot 的 `res://live_tuning.json`）。保存后原地生效，HUD 出现 `LIVE RELOAD ✓ HH:MM:SS`。当前默认标题 / 副标题已同步为“三亚中学校园互动原型 · 19号教学楼”与东区介绍，其余默认美术/手感沿用原原型。

- 只接受下面 schema 已知的键；未知键、类型错误、越界值、非法 JSON 会整份拒绝并保留上一份有效配置，HUD 出现 `Live JSON error`。
- 修改成功后不需要重启。颜色为 `#rrggbb` 十六进制。
- 修改参数建议一次只改一处并保存，便于观察反馈。
- 19号楼资产路径、落位、东区步道、碰撞与运行时材质修复逻辑不在热更白名单内；这些需要改代码/模型并重启。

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
| | `fov` | float [40,110] | 普通视野角度（T 参观期间临时为 34°，返回后恢复此值，默认 50°） |
| | `eye_height` | float [1,2.2] | 眼高 |
| | `head_bob` | float [0,1.5] | 步行头晃 |
| interior | `light_scale` | float [0,4] | 内灯整体亮度 |
| | `light_color` | color | 内灯色 |
| ui | `show_hud` | bool | HUD开关 |
| | `hud_opacity` | float [0.1,1] | HUD透明度 |
| notes | `exterior_text` | string ≤800 | 外景回忆卡文案 |
| | `interior_text` | string ≤800 | 内馆回忆卡文案 |

完整默认值见 [`live_tuning.json`](live_tuning.json)；校验/白名单实现见 [`tuning_schema.gd`](tuning_schema.gd)。

### 实时工作流

1. 运行游戏，点窗口开始玩；`P` 暂停时间，`[`/`]` 每次调15分钟即可快速查看各时刻天气。
2. 需要改时间流速/强制天气/改色/挪体育馆/改手感/改文案时，修改 `game/live_tuning.json` 并保存。
3. 游戏 0.25s 内弹出 `LIVE RELOAD ✓` 并在原位置生效。
4. 想反馈现场问题时按 F12；画面保存到 `game/debug_capture/current.png`，可留作对比或反馈。
5. 若改坏了 JSON，恢复有效内容或按 F5 重试；游戏不会崩。

**能热更的**：时间/日程流速/强制天气/湿润地面/灯光/天空/颜色/体育馆位置与缩放/视角手感/回忆文案。调整 `time.day_length_seconds`、`weather.mode` 等不会重置时钟；改 `start_hour`/`override_hour`/`sync_system_clock` 按设计会重置或锁定时钟。

**不能热更的**：新增几何体、修改 GLB 造型（包括 19号楼）、改核心脚本与 B19 碰撞/材质修复逻辑——这些要改模型/代码并重启。

### 无需交互操作的验证（开发者）

在仓库根目录、安装好 Godot 4.8 后：

```powershell
# 导入新资产与脚本；本次接入的 b19_v0.6_event.glb 会在此生成导入缓存
godot --headless --path game --import

# 无头启动冒烟：仅用于查看初始化日志，不用于截图/性能测试
godot --headless --path game --quit-after 3

# 真实渲染窗口的完整自动回归；需要可用的图形显示。
# selftest 会临时改写 --tuning 指向的覆盖配置，请先准备可写副本（推荐放在被忽略的 debug_capture 下）
New-Item -ItemType Directory -Force game\debug_capture | Out-Null
Copy-Item game\live_tuning.json game\debug_capture\selftest_tuning.json
godot --path game -- --selftest --tuning debug_capture/selftest_tuning.json
```

- `main.gd` 处理 `OS.get_cmdline_user_args()`：`--selftest`、`--tuning <相对/绝对路径>`，以及自动截图参数（如 `--capture-b19-tour`、`--qa-cam` 等）；自动截图/自检输出在 `game/debug_capture/qa_*.png`，被 `.gitignore` 忽略，不要提交。
- 完整自检会走真实按键注入、模型加载、T 往返、天气/热加载/F12 等路径，最后一行 `SELFTEST_RESULT checks=73 failures=0 ...` 并以退出码 0 结束；热加载测试中的 `error_count=2` 来自两次故意写入非法 JSON 的负例，是保留上一份配置的预期行为。
- 本次发布验收记录（Godot 4.8 stable）：`--import` exit 0；无头启动 exit 0，日志含 `SANYA_GAME_START`、`GAME_READY`、`B19_READY`、`B19_COLLISION rects=7 circles=39`；窗口自检 exit 0，`checks=73 failures=0`，窗口 1600×900、`forward_plus`、引擎报告 144 FPS，测试各阶段实测 PERF 片段约 130–144 FPS（内馆与外景不同）。帧率依机器与显卡而异。

## 当前限制

- 只细建了体育馆 v0.4 与 19号教学楼 v0.6 概念外观；其他建筑仍为低模占位/背景，没有做真实校园的逐栋位置、立面与室内。
- **19号教学楼没有室内**：只提供外观、U 形中庭、一层架空柱廊/前广场的步行探索和 T 参观位；无教室内部、家具、楼梯、楼层切换或屋顶路线，不能上楼。碰撞是服务游戏的简化二维代理，不是结构仿真。
- 19号楼为照片推断、现场确认与卫星估测的概念复原：六层、尺寸、跨数、开间细节、功能布局与落位都是推定/手工软值，不是实测；红金屏幕画面与横幅是阶段性活动内容，不是永久立面。
- 体育馆内馆仅限篮球馆矩形大厅，未做更衣室、器材室、办公室等辅助用房；天气是程序化固定日程视觉模拟，不是真实气象 API，也没有雷声/闪电；`sync_system_clock` 只同步本地时刻，不获取实时天气。
- 这是开发原型，没有导出独立 exe（需要安装 Godot 4.8 运行，或自行配置导出模板打包）。
- 没有账号、云同步、照片上传或多人；`Tab` 只是回忆录的界面占位。后续规划见根目录 [`README.md`](../README.md) 与 [`ROADMAP.md`](../docs/ROADMAP.md)。

## 文件

- `project.godot`：Godot 工程设置与项目标题。
- `main.tscn` / `main.gd`：入口场景与主逻辑（程序化操场、体育馆、19号楼加载/材质修复/碰撞/参观位、第一人称、热加载、截图、自检）。
- `tuning_schema.gd`：实时参数 schema、默认值、校验。
- `live_tuning.json`：当前生效的可热更参数与默认标题/文案。
- `assets/gym_exterior.glb`, `assets/gym_interior.glb`：体育馆外观与内馆（来自 `models/gym_v0.4/` 的同一模型导出）。
- `assets/b19_v0.6_event.glb`（及 `.import`）：19号教学楼 v0.6 活动版主成品，来自 `models/b19_v0.6/`，包含大屏与活动横幅，由 Godot 在运行时修复材质细节。
- `launch_windows.bat`：便携 Windows 启动包装。

模型来源、精度等级与边界见 [`../docs/ACCURACY.md`](../docs/ACCURACY.md)；19号楼两个最终 GLB 的统计与证据说明见 [`../models/b19_v0.6/README.md`](../models/b19_v0.6/README.md)。
