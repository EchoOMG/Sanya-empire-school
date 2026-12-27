# 体育馆概念模型 v0.4

本项目自制的程序化低模体育馆，由 `tools/blender/build_gym_v0.4.py` 生成。
它不是施工/测绘模型；精度依据与假设见根目录 `docs/ACCURACY.md`。

## 文件

| 文件 | 内容 |
|---|---|
| `gym_v0.4.blend` | Blender 4.5 LTS 工程；Exterior / Interior / SiteContext / Interior_Lights / Rig 分集合；可继续改 |
| `gym_v0.4_complete.glb` | 外观 + 内馆合并（272 mesh / 43 材质，不含灯光/相机/场地/背景楼） |
| `gym_v0.4_exterior.glb` | 仅外观（193 节点 / 20 材质） |
| `gym_v0.4_interior.glb` | 仅室内篮球馆（79 节点 / 23 材质） |

`game/assets/gym_exterior.glb`、`game/assets/gym_interior.glb` 是外景/内馆 GLB 的同内容副本，供 Godot 工程直接导入。

## 关键参数

- 外观包围盒：约 41.90m（东西）× 55.12m（南北）× 22.0m（高，推定）。
- 平面：椭圆基座，长轴南北偏东约 6.4°。
- 外立面：赭红竖向格栅 14 簇 × 6 条 = 84 条，14 道深色窗槽；米白基座；平屋顶女儿墙；主入口朝东；4 扇独立命名门扇；3 处次要出口为概念补全。
- 内馆：约 25m × 36m 矩形大厅、净高约 15.2m；15m × 28m 标准篮球场；枫木条带地面 + 红蓝面层与白线；两端篮球架；上部高窄窗；钢桁架、30 盏吊灯、18 张蓝凳。
- 材质：纯色 PBR（无外部贴图）。具体色值、格栅厚度、灯位/窗数等为美术推定。

## 重建 / 重新渲染

需要 Blender 4.5 LTS（带 Python `bpy`）。

```powershell
blender --background --factory-startup --python tools/blender/build_gym_v0.4.py
```

脚本默认在工作目录生成 `.blend`、`.glb` 与三张预览图；输出目录/分辨率等可在脚本顶部调整。

## 预览

见 `docs/screenshots/model_exterior.png`、`model_interior.png`、`model_cutaway.png`。

## 许可 / 致谢

自许可证变更提交起，本项目原创几何、材质与程序化建模代码、自制模型/GLB、自制渲染图及文档按仓库根 [PolyForm Noncommercial License 1.0.0](../../LICENSE) 发布，版权人署名为 `Copyright (c) 2026 Zixuan Wang`。仅允许许可证定义的非商业目的使用、修改与再分发，并须保留版权/许可声明；任何商业使用、销售、付费产品/服务集成、商业分发等须事先取得版权人书面许可。中文要点见根 [README](../../README.md) 的“许可”小节，以根 LICENSE 英文原文为准。

许可证变更自新提交起适用；先前按 MIT 发布的版本对该等既有副本的授权不追溯撤销，但新版本及后续分发不得商用。造型参考了学校公开实拍所见特征，仓库不包含原始照片；相关名称、商标等第三方权利仍归各自权利人。
