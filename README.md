# Sanya-empire-school

> 三亚中学（海田路 528 号）校园复刻 · 可交互 3D 回忆游戏开发原型
>
> 目前进度：**体育馆完整版 v0.4 + 可玩的 Godot 第一人称实时调参原型 v0.1-dev**

这是一个从零搭建的校园数字复刻项目：用开源的 Blender / Godot 把高中母校做成可以走进去、能看、能触发回忆的三维空间。最终目标是可交互的单机 / 联网校园游戏，并逐步加入 **回忆录、个人照片上传、同学社交、账号登录** 以及 **3D Gaussian Splatting 实景记忆点**。

> 这是个人纪念性质的非官方项目，与三亚中学官方无关。仓库只包含**我们自己制作的代码、程序化模型、渲染截图与文档**；不包含卫星原始瓦片、公众号实拍照片、消防图等第三方/校内资料。模型是依据公开资料与校友口述做的**低精度示意复刻**，不是测绘、施工或结构模型。

---

## 现在已经有什么

### 1. 可以玩的游戏原型（Godot 4.8）

![游戏布局总览](docs/screenshots/game_overview.png)

- 第一人称在操场内走动，鼠标控制视角、WASD 移动、Shift 跑。
- 南北向的**标准 400m × 8 道田径场 / 标准足球场**与西侧偏南的**赭红格栅体育馆**；田径场场地按标准道宽/半径重建，体育馆相对位置按卫星图量测。
- 走到体育馆东侧正门按 **E** 进入**室内篮球馆**；按 E 返回操场。
- **自动昼夜与天气随时间演变**：游戏内 24 小时循环，清晨薄雾 → 上午晴 → 午后多云 → 傍晚阵雨 → 雨后晚霞 → 蓝调 → 月夜；天空、太阳/月光、云、雨丝、雾、湿润地面和路灯随时刻平滑变化。
- **实时热加载**：运行中修改 `game/live_tuning.json`，0.25 秒内画面直接变化，不中断游玩。
- **F12 截图**：当前画面写到 `game/debug_capture/current.png`，方便截图反馈、迭代对照。
- **回忆录骨架**：`Tab` 打开地点回忆卡；文案可热更新，为以后照片/文字上传留接口。

默认外景：

![游戏外景](docs/screenshots/game_exterior.png)

进入馆内：

![游戏内景](docs/screenshots/game_interior.png)

### 24 小时天气时间线

![天气时间线](docs/screenshots/weather_timeline.png)

默认 `16:00 · 阵雨` 开场，15 分钟走完游戏内 24 小时（1 小时≈37.5 秒）。右上 HUD 实时显示当前时刻与天气；`P` 暂停/继续时间，`[` / `]` 每次前后调 15 分钟，方便直接跳到日出、晚霞或夜景预览。

### 2. 体育馆完整模型 v0.4（外观全周 + 内馆）

| 外观 | 室内篮球馆 | 半剖结构 |
|---|---|---|
| ![模型外景](docs/screenshots/model_exterior.png) | ![模型内景](docs/screenshots/model_interior.png) | ![模型半剖](docs/screenshots/model_cutaway.png) |

- **外立面**：360° 椭圆形赭红陶土竖向格栅（14 簇 × 6 条 = 84 条竖板）+ 深色窗槽；米白石材基座与白色柱廊、深色玻璃、四扇独立命名主入口门扇、平屋顶女儿墙。
- **室内**：约 25×36m 球馆大厅、15×28m 标准篮球场、枫木条带地板、红蓝面层与白色球场线、两端篮球架、白墙高窗、钢桁架、30 盏吊灯、蓝色矮凳。
- **推定尺寸**：整体约 41.90m（东西）× 55.12m（南北）× 22.0m（高）。所有尺寸均为依据卫星轮廓与实景照片比例的**设计推定**，不是实测。
- 导出：`.blend`、合并 GLB、仅外观 GLB、仅内馆 GLB，可直接进 Godot / Unity。

---

## 快速开始

### 环境

- Windows 10/11（本机开发环境）
- [Godot 4.8 stable](https://godotengine.org/) 标准版（GDScript，无需 .NET/C#）
- 可选：[Blender 4.5 LTS](https://www.blender.org/) 用来改模型 / 重新渲染

### 运行游戏

```powershell
# 方式一：Godot 在 PATH
godot --path game

# 方式二：指定可执行文件
set GODOT_EXE=D:\Tools\Godot\Godot_v4.8-stable_win64.exe
game\launch_windows.bat
```

Windows 下也可以直接双击 `game\launch_windows.bat`；如果 Godot 不在 PATH 且不在默认位置，先把环境变量 `GODOT_EXE` 指向自己的 Godot 4.8 可执行文件。

首次从源码运行，如资产未导入，先执行一次：

```powershell
godot --headless --path game --import
godot --path game
```

### 操作

| 按键 | 功能 |
|---|---|
| 鼠标点击窗口 | 捕获鼠标，开始控制视角 |
| 鼠标移动 | 转动视角 |
| W A S D | 前 / 左 / 后 / 右移动 |
| Shift | 加速跑 |
| E | 在体育馆东门附近进入内馆；内馆靠近出口返回操场 |
| Tab | 打开 / 关闭当前地点的“回忆卡” |
| P | 暂停 / 继续游戏内时钟 |
| [ / ] | 时间倒退 / 前进 15 分钟（预览不同时段天气） |
| 1 / 2 | 直接切到外景 / 内馆（调试） |
| F5 | 手动重读 `live_tuning.json`（平时自动检测） |
| F12 | 保存当前画面到 `game/debug_capture/current.png` |
| F9 | 显示 / 隐藏 HUD |
| Esc | 释放鼠标 |

> 本仓库版本未附带导出的独立 Windows exe，需要已安装的 Godot 4.8 来运行。启动脚本为便携写法，不依赖作者的目录结构。

---

## 实时调参：边玩边改

运行中的游戏每 0.25 秒检查一次 `game/live_tuning.json`。保存有效修改后，窗口内会显示 **`LIVE RELOAD ✓`**，画面即时更新；非法 JSON 不崩溃，会保留上一份有效配置并提示 `Live JSON error`。

可实时修改的主要参数（完整 50 项见 [`game/README.md`](game/README.md) 与 [`game/tuning_schema.gd`](game/tuning_schema.gd)）：

- **时间**：`time.enabled`、`start_hour`、`day_length_seconds`（默认900秒/24h）、`sync_system_clock`（可选跟随系统本地时间）、`paused`、`override_hour`（固定某时刻预览）、`show_clock`。
- **天气**：`weather.mode = auto | clear | partly_cloudy | overcast | rain | fog`；`rain_intensity_scale`（0–2）、`wet_ground`。
- **天文 / 大气**：太阳方位角、高度角、强度、色温、天空上下色、环境光、雾、曝光。
- **颜色材质**：草皮明暗条纹、跑道红、白线、蓝球场、铺装、背景楼墙面。
- **场景变换**：体育馆 X/Z 位置、水平朝向（yaw）、整体缩放（碰撞和入口判定同步变化）。
- **第一人称**：移动速度、奔跑倍率、鼠标灵敏度、FOV、眼高、头部晃动。
- **室内照明**：环境亮度、补光强度/颜色、曝光、吊灯亮度。
- **界面 / 回忆录**：标题、副标题、HUD 显隐/透明度、外景与内馆回忆文案。

示例：

```json
{
  "time": {
    "enabled": true,
    "start_hour": 16.0,
    "day_length_seconds": 900.0,
    "sync_system_clock": false,
    "paused": false,
    "override_hour": -1.0,
    "show_clock": true
  },
  "weather": {
    "mode": "auto",
    "rain_intensity_scale": 1.0,
    "wet_ground": true
  },
  "exterior": {
    "gym_x": -94.4,
    "gym_z": 13.5,
    "gym_yaw_deg": -6.4,
    "field_green_a": "#56a552",
    "field_green_b": "#327a3d",
    "track_red": "#b44b3b"
  },
  "lighting": {
    "sun_energy": 0.85,
    "sun_azimuth_deg": 35.0,
    "sun_elevation_deg": 39.0
  }
}
```

实时热更适用于昼夜天气、灯光、材质颜色、参数、位置、文案等；**几何结构、模型文件、核心逻辑**的改动仍需要修改 Blender/Godot 源文件并重启。

完整说明、字段列表、自检方式与已知限制见 [`game/README.md`](game/README.md)。

---

## 校园布局基准

世界原点为操场中心，+X 向东、+Z 向南（Godot 约定）；单位 1 = 1 米。

| 对象 | 位置 / 尺寸（由卫星图量取，低精度示意） |
|---|---|
| 田径场 | **400m 标准 8 道**：内沿半径36.50m、直道段84.39m、道宽1.22m；外沿半径46.26m；外轮廓约 **92.52m（东西）× 176.91m（南北）**；长轴南北向；第一道实跑线（+0.30m）周长约400.00m |
| 足球场 / 内场 | 内沿围合约73m宽×157.39m长；中间标准足球场 **68m × 105m**，条纹草皮与缓冲区不压跑道 |
| 体育馆 | 中心约 **(-94.4, +13.5)**，位于操场西侧偏南；北端向东偏约 6.4°；主入口朝东 |
| 室外篮球场 | 体育馆北侧 / 东北侧，6 片蓝色场地 |
| 可走动范围 | x ∈ [-135, 75]，z ∈ [-100, 100] |

这些相对位置来自完整卫星图的像素量测；校园其他区域仍是**占位背景楼/示意绿化**，不是逐栋复刻。

---

## 仓库结构

```text
.
├── game/                       # 可玩的 Godot 4.8 原型（第一人称 + 热调参）
│   ├── assets/                 # 外景/内馆 GLB（由本项目模型导出）
│   ├── main.gd                 # 场景生成、控制、碰撞、热加载、F12截图、回忆卡
│   ├── tuning_schema.gd        # live_tuning.json 默认值与类型校验
│   ├── live_tuning.json        # 实时可调参数（游戏运行中修改即生效）
│   ├── project.godot
│   ├── launch_windows.bat
│   └── README.md
├── models/gym_v0.4/            # 体育馆完整模型：.blend + 3 个 GLB
├── tools/blender/              # 体育馆程序化建模脚本（Blender Python）
├── docs/
│   ├── ACCURACY.md             # 精度等级、依据、假设与未建部分
│   ├── ROADMAP.md              # 后续路线
│   └── screenshots/            # 本项目渲染/游戏截图（含24h天气时间线）
├── LICENSE                     # MIT
└── README.md
```

---

## 精度与边界

- 体育馆造型依据：公开规划/环评文本（体育馆为多层大空间建筑、位于操场一侧）+ 官方公众号地面实拍外观 + 校友指认机位 + 全景卫星轮廓。
- 室内依据：官方公众号球馆活动照片（白墙高窗、钢桁架、吊灯、木地板红蓝区）。
- 22m 总高、基座高度、格栅条数/厚度、入口细节、背面与次要出口、窗数、桁架与吊灯具体布置、场地标线等均为**美术推定/概念补全**，不是实测。
- 当前只细建了体育馆一栋；其余校园为示意。完整校区、账号登录、云社交、照片上传、Unity/移动端和 3DGS 实景记忆点仍在路线图中。

更多见 [`docs/ACCURACY.md`](docs/ACCURACY.md)。

---

## 技术债与后续路线

1. **校园继续扩展**：按校友指认与官方实拍逐栋还原 19 号教学楼（围合中庭）、15 号竞赛楼、高中食堂、行政楼、礼堂、主席台、高中部校门等。
2. **回忆录系统**：地点回忆点、照片本地导入、文字/日期记录；之后再做云同步和按用户授权分享。
3. **多用户 / 云**：账号登录、个人资料、好友、动态流；建议采用托管 Auth + PostgreSQL + 对象存储 + Realtime（而非自写认证）。
4. **高保真补充**：局部静态记忆点用 3D Gaussian Splatting，与低模网格混合。
5. **引擎迁移**：当前原型使用 Godot 4.8 快速验证；核心资产是标准 glTF/GLB，可在 Unity 6 LTS 里重建交互层。

## 许可

代码与自制模型/渲染以仓库根目录 [LICENSE](LICENSE) 的 MIT License 发布。第三方名称、校园名称、校徽等权利归其各自权利人；仓库不包含原始卫星瓦片、官方公众号照片、消防图纸等原始资料。
