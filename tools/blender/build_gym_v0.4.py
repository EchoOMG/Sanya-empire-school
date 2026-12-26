# -*- coding: utf-8 -*-
"""
三亚中学 11# 体育馆 · 完整版 v0.4（外观全周 + 室内篮球馆）
================================================================================
依据：项目组指认的 P01 官方实拍外观（赭红竖格栅+米白基座+平屋顶；白塔/背景楼不建模）
      + 官方室内实拍 carved_276 / 295 / 312 / 502（白墙、高窄上窗、下层大窗、深灰钢桁架、
      多排吊灯、浅枫木球场、红色中圈/边带、蓝色外围观众区、蓝色矮凳）。

高度参数：TARGET_HEIGHT = 22.0 m（推荐版，设计推定非实测）。
  理由：P01“宽而低”的外观比例 + 室内实拍显示为双层高大球馆空间（高白墙+高窗+钢屋架）；
  原 43.07m（此前口述×2）与实拍/环评“2层”冲突，本版以22.0m出完整建筑并保留一键改参。
  绝不并入 P01 后方白色多层楼（别栋），所有尺寸/G LB均不含白塔。

用法：
  blender --background --factory-startup --python 建模脚本_v0.4.py -- preview --views field,interior,cutaway
  blender --background --factory-startup --python 建模脚本_v0.4.py -- final --views field,interior,cutaway
  --views 可取 field / interior / cutaway 的逗号组合；渲染视图会临时切换隐藏/灯光，不写回已保存的完整 .blend/GLB。
"""
import bpy, bmesh, math, sys, time, json
from pathlib import Path
from mathutils import Vector

BASE = Path(__file__).resolve().parent
WORK = BASE / "_render_cache"; WORK.mkdir(exist_ok=True)
ARGS = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
MODE = "preview" if "preview" in ARGS else "final"
VIEWS = ["field", "interior", "cutaway"]
for _i, _a in enumerate(ARGS):
    if _a == "--views" and _i + 1 < len(ARGS):
        VIEWS = [v.strip() for v in ARGS[_i + 1].split(",") if v.strip()]

# -----------------------------------------------------------------------------
# 全局参数
# -----------------------------------------------------------------------------
TARGET_HEIGHT = 22.0       # ★ 用户可改：推荐22.0m（非实测）；改后所有外观竖向比例随K自动缩放
REF_HEIGHT_V03 = 43.07
K = TARGET_HEIGHT / REF_HEIGHT_V03
ROOF_TILT_DEG = 6.42
ROT = -math.radians(ROOF_TILT_DEG); COS_R, SIN_R = math.cos(ROT), math.sin(ROT)
def W(lx, ly, z=0.0):
    return (COS_R * lx - SIN_R * ly, SIN_R * lx + COS_R * ly, z)
def wrapdeg(a):
    return ((a + 180.0) % 360.0) - 180.0

# 平面（沿用v0.3 / 卫星椭圆量级）
BASE_RX, BASE_RY = 19.35, 26.85
CORE_RX, CORE_RY = 18.90, 26.40
T_BASE, T_CORE = 0.45, 0.40
BASE_CORNICE_OUT = 0.30; TOP_CORNICE_OUT = 0.18; PARAPET_T = 0.32
# 竖向：由 v0.3 的 43.07m 比例整体缩放到 TARGET_HEIGHT（基座/格栅/窗槽比例沿用P01读图）
BASE_WALL_TOP = 10.35 * K
BASE_CORNICE_Z0, BASE_CORNICE_Z1 = BASE_WALL_TOP, 10.90 * K
PLINTH_TOP = 0.25 * K
CORE_WALL_TOP = 40.72 * K
TOP_CORNICE_Z0, TOP_CORNICE_Z1 = 40.32 * K, 40.78 * K
ROOF_DECK_Z = 41.08 * K
PARAPET_TOP = 41.34 * K
COPING_TOP = 41.40 * K
FIN_Z0, FIN_Z1 = 12.60 * K, TARGET_HEIGHT
FIN_IN, FIN_OUT, BACK_OFFSET = 0.04, 0.50, 0.36
SLOT_Z0, SLOT_SPLIT, SLOT_Z1 = 14.90 * K, 22.0 * K, 34.60 * K
N_CLUSTERS = 14; PITCH_DEG = 360.0 / N_CLUSTERS
SLOT_GAP_DEG = 5.2; CL_WIDTH_DEG = PITCH_DEG - SLOT_GAP_DEG
SLAT_PX = [9.0, 14.0, 14.0, 14.0, 14.0, 16.0]
GAP_PX = [1.3, 1.3, 1.3, 1.3, 7.0]
PXR_TOTAL = sum(SLAT_PX) + sum(GAP_PX)
COLONNADE_ZONES = [(-50.0, -15.0, "南前翼"), (34.0, 58.0, "北前翼"),
                   (122.0, 154.0, "北后翼"), (-154.0, -122.0, "南后翼")]
ENT_TH_C, ENT_TH_HALF = 10.0, 5.0
ENT_Z0, ENT_Z1 = 0.32 * K, 7.20 * K
DOOR_TOP = 4.76 * K
CANOPY_Z0, CANOPY_Z1 = 7.50 * K, 7.72 * K
SEC_EXITS = [(82.0, "北侧"), (-86.0, "南侧"), (180.0, "西侧")]  # 概念补全次要出入口
# 室内参数（全部为照片反推近似）
HALL_HX, HALL_HY = 12.5, 18.0     # 室内大厅矩形半宽/半长（25×36m）
HALL_H = 15.2                     # 室内墙顶/屋架下净高
HALL_WT = 0.24
COURT_HX, COURT_HY = 7.5, 14.0    # 28×15m 球场
RED_HX, RED_HY = 10.2, 16.6       # 红色宽边带外框 20.4×33.2m
BAY_Y = [-16, -12, -8, -4, 0, 4, 8, 12, 16]   # 长墙9跨×4m
BAY_X = [-10, -5, 0, 5, 10]                   # 端墙5跨×5m
BAY_BOUND_Y = [-18, -14, -10, -6, -2, 2, 6, 10, 14, 18]
BAY_BOUND_X = [-12.5, -7.5, -2.5, 2.5, 7.5, 12.5]
LOW_Z0, LOW_Z1 = 0.45, 4.95
BELT_Z0, BELT_Z1 = 4.95, 6.50
HIGH_Z0, HIGH_Z1 = 8.20, 13.50
TRUSS_TOP_Z, TRUSS_BOT_Z = 15.05, 13.75

T0 = time.time()
def log(m): print(f"[gym04 {time.time()-T0:5.1f}s] {m}", flush=True)

# -----------------------------------------------------------------------------
# 场景、集合
# -----------------------------------------------------------------------------
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene; scene.name = "体育馆_完整版_v0.4_外观与内馆"
scene.unit_settings.system = 'METRIC'; scene.unit_settings.scale_length = 1.0; scene.unit_settings.length_unit = 'METERS'
def new_coll(name):
    c = bpy.data.collections.new(name); scene.collection.children.link(c); return c
COL_EXT = new_coll("Exterior")
COL_INT = new_coll("Interior")
COL_SITE = new_coll("SiteContext")
COL_ILIT = new_coll("Interior_Lights")
COL_RIG = new_coll("Rig")
EXT_OBJS, INT_OBJS, SITE_OBJS, ILIT_OBJS = [], [], [], []

def tag(ob, group, angle=None, cut_hide=False):
    if angle is not None: ob["cut_angle_deg"] = float(wrapdeg(angle))
    if cut_hide: ob["cutaway_hide"] = 1
    group.append(ob); return ob

# -----------------------------------------------------------------------------
# 材质
# -----------------------------------------------------------------------------
def srgb_lin(v):
    v=v/255.0; return v/12.92 if v<=0.04045 else ((v+0.055)/1.055)**2.4
def mat(name, rgb, metallic=0.0, roughness=0.5, coat=0.0, spec=0.5, emission=None, estr=0.0):
    m=bpy.data.materials.new(name); m.use_nodes=True; bs=m.node_tree.nodes.get("Principled BSDF")
    col=(srgb_lin(rgb[0]),srgb_lin(rgb[1]),srgb_lin(rgb[2]),1.0); bs.inputs["Base Color"].default_value=col
    bs.inputs["Metallic"].default_value=metallic; bs.inputs["Roughness"].default_value=roughness
    for k,v in (("Coat Weight",coat),("Specular IOR Level",spec)):
        if k in bs.inputs: bs.inputs[k].default_value=v
    if emission is not None and "Emission Color" in bs.inputs:
        bs.inputs["Emission Color"].default_value=(srgb_lin(emission[0]),srgb_lin(emission[1]),srgb_lin(emission[2]),1.0)
        bs.inputs["Emission Strength"].default_value=estr
    m.diffuse_color=col; return m
M={}
# 外观（沿用v0.3调色）
M["terracotta"]=mat("赭红陶土格栅_主色",(144,46,17),roughness=0.72,spec=0.32)
M["backing"]=mat("格栅簇米白背板",(224,210,194),roughness=0.64,spec=0.4)
M["core"]=mat("上部墙头_暖米白石材",(200,189,171),roughness=0.78,spec=0.4)
M["base_stone"]=mat("基座_浅灰米白石材",(177,172,162),roughness=0.82,spec=0.4)
M["base_light"]=mat("基座柱廊立柱_米白石材",(230,226,218),roughness=0.68,spec=0.42)
M["base_cornice"]=mat("基座线脚_浅灰白石材",(188,183,172),roughness=0.74,spec=0.4)
M["base_plinth"]=mat("基座勒脚_中灰石",(150,146,136),roughness=0.86)
M["roof"]=mat("平屋面_浅灰防水面层",(190,189,182),roughness=0.68,spec=0.35)
M["coping"]=mat("女儿墙压顶_浅暖灰石",(208,203,192),roughness=0.70,spec=0.4)
M["roof_joint"]=mat("平屋面细线分格_中灰",(128,134,136),roughness=0.58,metallic=0.12)
M["slot_upper"]=mat("窗槽上段_灰蓝玻璃",(48,56,64),metallic=0.32,roughness=0.33,coat=0.15,spec=0.5)
M["slot_lower"]=mat("窗槽下段_近黑深蓝玻璃",(14,22,30),metallic=0.25,roughness=0.18,coat=0.25,spec=0.5)
M["slot_frame"]=mat("窗槽金属格栅框_灰",(76,82,86),metallic=0.55,roughness=0.38)
M["base_glass"]=mat("基座柱廊_深蓝灰玻璃",(39,57,67),metallic=0.28,roughness=0.24,coat=0.2,spec=0.55)
M["entrance_glass"]=mat("入口门_深色玻璃",(16,25,33),metallic=0.28,roughness=0.15,coat=0.3,spec=0.55)
M["door_glass"]=mat("入口门扇_深色玻璃(可独立控制)",(26,36,44),metallic=0.30,roughness=0.13,coat=0.35,spec=0.6)
M["dark_frame"]=mat("入口门框_深古铜灰金属",(45,48,51),metallic=0.60,roughness=0.35)
M["canopy"]=mat("入口轻薄雨棚_深暖灰金属",(74,70,64),metallic=0.35,roughness=0.40)
M["steel"]=mat("门拉手_拉丝不锈钢",(186,186,180),metallic=0.85,roughness=0.25)
# 场地
M["ground"]=mat("场外地_中性暖灰绿",(120,132,108),roughness=0.95)
M["paving"]=mat("馆前铺装_浅暖灰",(194,192,183),roughness=0.88)
M["turf_light"]=mat("人工草皮_亮绿条纹",(126,172,20),roughness=0.92)
M["turf_dark"]=mat("人工草皮_深绿条纹",(62,116,30),roughness=0.92)
M["turf_line"]=mat("球场白线_暖白",(240,238,226),roughness=0.86)
M["track"]=mat("跑道_赭红",(174,70,50),roughness=0.90)
M["track_line"]=mat("跑道分道线_暖白",(236,230,218),roughness=0.85)
# 室内
M["int_white"]=mat("内馆_白色乳胶漆墙",(236,235,231),roughness=0.82,spec=0.35)
M["int_trim"]=mat("内馆_白色壁柱/梁带",(244,243,239),roughness=0.72,spec=0.4)
M["int_ceiling"]=mat("内馆_深灰屋面板底",(64,68,72),roughness=0.82)
M["int_frame"]=mat("内馆_深灰门窗框",(46,50,54),metallic=0.45,roughness=0.40)
M["int_lower_glass"]=mat("内馆_下层大窗_浅蓝绿透光感",(82,126,138),metallic=0.12,roughness=0.24,coat=0.18,spec=0.5,emission=(115,170,178),estr=0.22)
M["int_upper_glass"]=mat("内馆_上部高窄窗_深蓝灰",(24,34,46),metallic=0.25,roughness=0.22,coat=0.2,spec=0.5,emission=(25,38,52),estr=0.05)
M["int_entrance_glass"]=mat("内馆_东侧入口门洞_深色玻璃",(18,27,35),metallic=0.25,roughness=0.16,coat=0.3,spec=0.55)
M["exit_sign"]=mat("内馆_绿色出口指示发光",(30,120,74),roughness=0.5,emission=(45,210,110),estr=2.2)
M["wood_a"]=mat("木地板_浅枫木A",(205,164,105),roughness=0.44,spec=0.45,coat=0.12)
M["wood_b"]=mat("木地板_浅枫木B",(196,154,96),roughness=0.46,spec=0.45,coat=0.12)
M["wood_seam"]=mat("木地板拼缝_深木色",(130,95,55),roughness=0.55)
M["court_red"]=mat("球场_红色面层",(196,82,74),roughness=0.50,spec=0.4,coat=0.08)
M["court_blue"]=mat("球场_蓝色外围区",(70,134,190),roughness=0.56,spec=0.4)
M["court_white"]=mat("球场_白色标线",(244,243,236),roughness=0.52,spec=0.4)
M["bench_blue"]=mat("观众区_蓝色软包矮凳",(48,122,186),roughness=0.62,spec=0.35)
M["bench_blue_top"]=mat("观众区_蓝色软垫顶面",(66,146,208),roughness=0.58,spec=0.35)
M["truss"]=mat("钢桁架_深灰钢",(62,66,72),metallic=0.40,roughness=0.44)
M["lamp_shade"]=mat("吊灯_深灰灯罩",(58,62,66),metallic=0.45,roughness=0.42)
M["lamp_emit"]=mat("吊灯_暖白发光面",(255,246,226),roughness=0.4,emission=(255,246,226),estr=14.0)
M["board_white"]=mat("篮球架_白色篮板",(240,240,238),roughness=0.32,spec=0.5)
M["board_red"]=mat("篮球架_红色篮板框/目标框",(194,62,48),roughness=0.42)
M["rim_orange"]=mat("篮球架_橙色篮筐",(232,105,32),metallic=0.25,roughness=0.30)
M["net_white"]=mat("篮球架_白色球网",(238,238,232),roughness=0.75)
M["base_pad"]=mat("篮球架_蓝色软包底座",(36,80,132),roughness=0.62,spec=0.35)
M["base_dark"]=mat("篮球架_深灰配重/立柱",(54,58,64),metallic=0.45,roughness=0.42)
M["corridor"]=mat("外观内馆之间_中性灰楼板",(150,148,142),roughness=0.86)

# -----------------------------------------------------------------------------
# 网格工具
# -----------------------------------------------------------------------------
def mesh_obj(name, verts, faces, m=None, coll=None, smooth=False):
    me=bpy.data.meshes.new(name+"_mesh"); me.from_pydata(verts,[],faces); me.validate(verbose=False); me.update()
    if smooth:
        for p in me.polygons: p.use_smooth=True
    ob=bpy.data.objects.new(name,me); (coll or COL_EXT).objects.link(ob)
    if m is not None: me.materials.append(m)
    return ob
def recalc(ob):
    bm=bmesh.new(); bm.from_mesh(ob.data); bmesh.ops.recalc_face_normals(bm,faces=list(bm.faces)); bm.to_mesh(ob.data); bm.free(); ob.data.update()
def cube_append(verts,faces,lx,ly,z,rot,sx,sy,sz):
    c,s=math.cos(rot),math.sin(rot); base=len(verts)
    for dx in (-sx/2,sx/2):
        for dy in (-sy/2,sy/2):
            for dz in (-sz/2,sz/2):
                verts.append(W(c*dx-s*dy+lx,s*dx+c*dy+ly,z+dz))
    for f in [(0,1,3,2),(4,6,7,5),(0,4,5,1),(2,3,7,6),(0,2,6,4),(1,5,7,3)]:
        faces.append(tuple(base+k for k in f))
def grouped_boxes(name, boxes, m, coll, ang=None, cut_hide=False, group=EXT_OBJS):
    verts,faces=[],[]
    for b in boxes: cube_append(verts,faces,*b)
    ob=mesh_obj(name,verts,faces,m,coll); recalc(ob); tag(ob,group,ang,cut_hide); return ob
def local_box(name,cx,cy,zc,sx,sy,sz,m,coll,rot=0.0,ang=None,cut_hide=False,group=INT_OBJS):
    verts,faces=[],[]; cube_append(verts,faces,cx,cy,zc,rot,sx,sy,sz)
    ob=mesh_obj(name,verts,faces,m,coll); recalc(ob); tag(ob,group,ang,cut_hide); return ob
def ellipse_point_normal(rx,ry,theta,center=(0.0,0.0)):
    px=center[0]+rx*math.cos(theta); py=center[1]+ry*math.sin(theta)
    nx,ny=math.cos(theta)/rx,math.sin(theta)/ry
    L=math.hypot(nx,ny)
    return px,py,nx/L,ny/L
def arc_surface(name,rx,ry,z0,z1,th0,th1,m,coll,segs=24,center=(0.0,0.0),full=False,ang=None,cut_hide=False,group=EXT_OBJS):
    verts,faces=[],[]; count=segs if full else segs+1
    for i in range(count):
        th=th0+(th1-th0)*i/segs; x=center[0]+rx*math.cos(th); y=center[1]+ry*math.sin(th)
        verts.append(W(x,y,z0)); verts.append(W(x,y,z1))
    for i in range(segs):
        j=(i+1)%count if full else i+1
        faces.append((2*i,2*j,2*j+1,2*i+1))
    ob=mesh_obj(name,verts,faces,m,coll,smooth=True); tag(ob,group,ang,cut_hide); return ob
def append_arc_band(verts,faces,rx,ry,thick,z0,z1,th0,th1,segs=3):
    base=len(verts); n=segs+1
    for i in range(n):
        th=th0+(th1-th0)*i/segs
        for rr in (0.0,thick):
            for z in (z0,z1): verts.append(W((rx+rr)*math.cos(th),(ry+rr)*math.sin(th),z))
    for i in range(segs):
        a,b=base+4*i,base+4*(i+1)
        faces += [(a+2,b+2,b+3,a+3),(a+0,a+1,b+1,b+0),(a+1,a+3,b+3,b+1),(a+0,b+0,b+2,a+2)]
    faces += [(base,base+2,base+3,base+1),(base+4*segs,base+4*segs+1,base+4*segs+3,base+4*segs+2)]
def append_ring_sector(verts,faces,rx_in,ry_in,rx_out,ry_out,z0,z1,th0,th1,segs):
    base=len(verts)
    for i in range(segs+1):
        th=th0+(th1-th0)*i/segs; ca,sa=math.cos(th),math.sin(th)
        verts += [W(rx_in*ca,ry_in*sa,z0),W(rx_in*ca,ry_in*sa,z1),W(rx_out*ca,ry_out*sa,z0),W(rx_out*ca,ry_out*sa,z1)]
    for i in range(segs):
        a,b=base+4*i,base+4*(i+1)
        faces += [(a+2,b+2,b+3,a+3),(a+0,a+1,b+1,b+0),(a+1,b+1,b+3,a+3),(a+0,a+2,b+2,b+0)]
    e=base+4*segs; faces += [(base,base+1,base+3,base+2),(e,e+2,e+3,e+1)]
def ring_sector_solid(name,rx_out,ry_out,rx_in,ry_in,z0,z1,th0,th1,m,coll,segs=16,ang=None,cut_hide=False,group=EXT_OBJS):
    v,f=[],[]; append_ring_sector(v,f,rx_in,ry_in,rx_out,ry_out,z0,z1,th0,th1,segs)
    ob=mesh_obj(name,v,f,m,coll); recalc(ob); tag(ob,group,ang,cut_hide); return ob
def annular_sector_solid(name,rx_in,ry_in,rx_out,ry_out,z0,z1,th0,th1,m,coll,segs=32,ang=None,cut_hide=False,group=EXT_OBJS):
    v,f=[],[]; append_ring_sector(v,f,rx_in,ry_in,rx_out,ry_out,z0,z1,th0,th1,segs)
    ob=mesh_obj(name,v,f,m,coll); recalc(ob); tag(ob,group,ang,cut_hide); return ob
def ellipse_disk_local(name,cx,cy,rx,ry,z,m,coll,segs=64,ang=None,cut_hide=False,group=INT_OBJS,smooth=False):
    v=[W(cx,cy,z)]+[W(cx+rx*math.cos(2*math.pi*i/segs),cy+ry*math.sin(2*math.pi*i/segs),z) for i in range(segs)]
    f=[(0,1+i,1+(i+1)%segs) for i in range(segs)]
    ob=mesh_obj(name,v,f,m,coll,smooth=smooth); tag(ob,group,ang,cut_hide); return ob
def ellipse_ring_local(name,cx,cy,rx_out,ry_out,rx_in,ry_in,z,m,coll,segs=96,ang=None,cut_hide=False,group=INT_OBJS):
    v,f=[],[]
    for rx,ry in ((rx_out,ry_out),(rx_in,ry_in)):
        for i in range(segs):
            a=2*math.pi*i/segs; v.append(W(cx+rx*math.cos(a),cy+ry*math.sin(a),z))
    for i in range(segs):
        j=(i+1)%segs; f.append((i,j,segs+j,segs+i))
    ob=mesh_obj(name,v,f,m,coll); tag(ob,group,ang,cut_hide); return ob
def arc_strip_local(name,cx,cy,r,width,th0,th1,z,m,coll,segs=32,group=INT_OBJS,ang=None,cut_hide=False):
    v,f=[],[]
    for i in range(segs+1):
        th=th0+(th1-th0)*i/segs
        for rr in (r+width/2,r-width/2): v.append(W(cx+rr*math.cos(th),cy+rr*math.sin(th),z))
    for i in range(segs):
        a,b=2*i,2*(i+1); f.append((a,b,b+1,a+1))
    ob=mesh_obj(name,v,f,m,coll); tag(ob,group,ang,cut_hide); return ob
def half_ellipse_slab(name,rx,ry,z0,z1,side,m,coll,segs=36,cut_hide=False,group=EXT_OBJS):
    # side 'east' = local x>=0: angles -90..90; west x<=0: angles 90..270
    if side=='east': a0,a1=-math.pi/2,math.pi/2
    else: a0,a1=math.pi/2,3*math.pi/2
    pts=[W(rx*math.cos(a0+(a1-a0)*i/segs),ry*math.sin(a0+(a1-a0)*i/segs),0.0) for i in range(segs+1)]
    v=[]
    for z in (z0,z1):
        for x,y,_ in pts: v.append((x,y,z))
    n=segs+1; f=[]
    f.append(tuple(range(n))); f.append(tuple(reversed(range(n,2*n))))
    for i in range(n-1):
        f.append((i,n+i,n+i+1,i+1))
    # closing straight diameter edge at local x=0 (last->first arc endpoint)
    f.append((segs,2*segs,n,n-1))
    ob=mesh_obj(name,v,f,m,coll); recalc(ob); tag(ob,group,cut_hide=cut_hide); return ob
def append_beam_world(verts,faces,p1,p2,w,h=None):
    p1=Vector(p1); p2=Vector(p2); d=p2-p1; L=d.length
    if L<1e-6: return
    z=d/L
    up=Vector((0,0,1))
    if abs(z.dot(up))>0.98: up=Vector((0,1,0))
    x=z.cross(up).normalized(); y=z.cross(x).normalized(); hh=w if h is None else h; base=len(verts)
    for p in (p1,p2):
        for sx in (-w/2,w/2):
            for sy in (-hh/2,hh/2): verts.append(tuple(p+x*sx+y*sy))
    for f in [(0,1,3,2),(4,6,7,5),(0,4,5,1),(2,3,7,6),(0,2,6,4),(1,5,7,3)]:
        faces.append(tuple(base+k for k in f))
def append_torus_local(verts,faces,cx,cy,cz,R,r,segs_major=24,segs_minor=8):
    base=len(verts)
    for i in range(segs_major):
        u=2*math.pi*i/segs_major
        for j in range(segs_minor):
            v=2*math.pi*j/segs_minor
            rr=R+r*math.cos(v)
            verts.append(W(cx+rr*math.cos(u),cy+rr*math.sin(u),cz+r*math.sin(v)))
    for i in range(segs_major):
        ni=(i+1)%segs_major
        for j in range(segs_minor):
            nj=(j+1)%segs_minor
            faces.append((base+i*segs_minor+j,base+ni*segs_minor+j,base+ni*segs_minor+nj,base+i*segs_minor+nj))
def append_vcyl_local(verts,faces,cx,cy,r,z0,z1,segs=12):
    base=len(verts)
    for z in (z0,z1):
        for i in range(segs):
            a=2*math.pi*i/segs; verts.append(W(cx+r*math.cos(a),cy+r*math.sin(a),z))
    for i in range(segs):
        j=(i+1)%segs; faces.append((base+i,base+j,base+segs+j,base+segs+i))
    faces.append(tuple(base+i for i in range(segs)))
    faces.append(tuple(base+segs+i for i in reversed(range(segs))))

# -----------------------------------------------------------------------------
# 1. 外观：分段闭合壳体（可剖切）、全周格栅、窗槽、基座、入口
# -----------------------------------------------------------------------------
log("exterior shell sectors")
N_SHELL=8
SHELL_CENTERS=[i*45.0+22.5 for i in range(N_SHELL)]
for i in range(N_SHELL):
    th0=math.radians(i*45.0); th1=math.radians((i+1)*45.0); ang=SHELL_CENTERS[i]
    ring_sector_solid(f"外壳_基座石墙_{i:02d}",BASE_RX,BASE_RY,BASE_RX-T_BASE,BASE_RY-T_BASE,0.0,BASE_WALL_TOP,th0,th1,M["base_stone"],COL_EXT,segs=16,ang=ang)
    ring_sector_solid(f"外壳_基座勒脚_{i:02d}",BASE_RX+0.06,BASE_RY+0.06,BASE_RX-0.04,BASE_RY-0.04,0.0,PLINTH_TOP,th0,th1,M["base_plinth"],COL_EXT,segs=16,ang=ang)
    ring_sector_solid(f"外壳_基座顶线脚_{i:02d}",BASE_RX+BASE_CORNICE_OUT,BASE_RY+BASE_CORNICE_OUT,BASE_RX-0.05,BASE_RY-0.05,BASE_CORNICE_Z0,BASE_CORNICE_Z1,th0,th1,M["base_cornice"],COL_EXT,segs=16,ang=ang)
    ring_sector_solid(f"外壳_核心筒墙_{i:02d}",CORE_RX,CORE_RY,CORE_RX-T_CORE,CORE_RY-T_CORE,BASE_CORNICE_Z1,CORE_WALL_TOP,th0,th1,M["core"],COL_EXT,segs=16,ang=ang)
    ring_sector_solid(f"外壳_顶部檐口线脚_{i:02d}",CORE_RX+TOP_CORNICE_OUT,CORE_RY+TOP_CORNICE_OUT,CORE_RX-T_CORE-0.04,CORE_RY-T_CORE-0.04,TOP_CORNICE_Z0,TOP_CORNICE_Z1,th0,th1,M["base_cornice"],COL_EXT,segs=16,ang=ang)
    ring_sector_solid(f"外壳_浅色女儿墙_{i:02d}",CORE_RX,CORE_RY,CORE_RX-PARAPET_T,CORE_RY-PARAPET_T,CORE_WALL_TOP,PARAPET_TOP,th0,th1,M["core"],COL_EXT,segs=16,ang=ang)
    ring_sector_solid(f"外壳_女儿墙压顶_{i:02d}",CORE_RX,CORE_RY,CORE_RX-PARAPET_T-0.04,CORE_RY-PARAPET_T-0.04,PARAPET_TOP,COPING_TOP,th0,th1,M["coping"],COL_EXT,segs=16,ang=ang)
# 水平屋面板：西半保留，东半剖切时可隐藏
half_ellipse_slab("屋顶_水平金属屋面板_西半",CORE_RX-0.03,CORE_RY-0.03,ROOF_DECK_Z-0.28,ROOF_DECK_Z,'west',M["roof"],COL_EXT)
half_ellipse_slab("屋顶_水平金属屋面板_东半",CORE_RX-0.03,CORE_RY-0.03,ROOF_DECK_Z-0.28,ROOF_DECK_Z,'east',M["roof"],COL_EXT,cut_hide=True)
# 屋面细部：周边天沟线、4个贴面雨水口（剖切时隐藏）
ring_sector_solid("屋面周边天沟细线_西半",CORE_RX-PARAPET_T-0.42,CORE_RY-PARAPET_T-0.42,CORE_RX-PARAPET_T-0.50,CORE_RY-PARAPET_T-0.50,ROOF_DECK_Z+0.004,ROOF_DECK_Z+0.010,math.pi/2,3*math.pi/2,M["roof_joint"],COL_EXT,segs=32,cut_hide=True)
ring_sector_solid("屋面周边天沟细线_东半",CORE_RX-PARAPET_T-0.42,CORE_RY-PARAPET_T-0.42,CORE_RX-PARAPET_T-0.50,CORE_RY-PARAPET_T-0.50,ROOF_DECK_Z+0.004,ROOF_DECK_Z+0.010,-math.pi/2,math.pi/2,M["roof_joint"],COL_EXT,segs=32,cut_hide=True)
for j,(lx,ly,tg) in enumerate([(CORE_RX-1.6,0.0,"东"),(-(CORE_RX-1.6),0.0,"西"),(0.0,CORE_RY-1.8,"北"),(0.0,-(CORE_RY-1.8),"南")]):
    vv,ff=[],[]; append_vcyl_local(vv,ff,lx,ly,0.14,ROOF_DECK_Z+0.002,ROOF_DECK_Z+0.020,segs=18)
    ob=mesh_obj(f"屋面雨水口_{tg}",vv,ff,M["roof_joint"],COL_EXT); tag(ob,EXT_OBJS,cut_hide=True)
# 楼层之间/外观与内馆之间填充楼板（仅剖切可见，提升闭合感）
ellipse_disk_local("外观内腔_底层楼板填充",0,0,CORE_RX-T_CORE-0.02,CORE_RY-T_CORE-0.02,0.012,M["corridor"],COL_EXT,segs=96,group=EXT_OBJS)

# 格栅簇：每簇独立对象，便于剖切隐藏
log("exterior grille clusters (14x6) and slots")
PITCH=2*math.pi/N_CLUSTERS; SLOT_GAP=math.radians(SLOT_GAP_DEG); CL_WIDTH=PITCH-SLOT_GAP
fin_total=0
for k in range(N_CLUSTERS):
    c=(k+0.5)*PITCH; cdeg=wrapdeg(math.degrees(c)); start=c-CL_WIDTH/2
    arc_surface(f"格栅簇米白背板_{k+1:02d}",CORE_RX+BACK_OFFSET,CORE_RY+BACK_OFFSET,FIN_Z0+0.10*K,FIN_Z1-0.10*K,start,start+CL_WIDTH,M["backing"],COL_EXT,segs=8,ang=cdeg)
    fv,ff=[],[]; cur=start
    for i in range(len(SLAT_PX)):
        w=CL_WIDTH*SLAT_PX[i]/PXR_TOTAL; segs=max(2,int(math.ceil(math.degrees(w)/1.8)))
        append_ring_sector(fv,ff,CORE_RX+FIN_IN,CORE_RY+FIN_IN,CORE_RX+FIN_OUT,CORE_RY+FIN_OUT,FIN_Z0,FIN_Z1,cur,cur+w,segs)
        fin_total+=1; cur+=w
        if i<len(GAP_PX): cur+=CL_WIDTH*GAP_PX[i]/PXR_TOTAL
    ob=mesh_obj(f"赭红陶土格栅_簇{k+1:02d}_6条",fv,ff,M["terracotta"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,cdeg)
# 14 窗槽（每槽独立玻璃+独立横/竖框，便于剖切；常规渲染与GLB完整）
for k in range(N_CLUSTERS):
    ths=k*PITCH; sdeg=wrapdeg(math.degrees(ths)); a,b=ths-SLOT_GAP/2,ths+SLOT_GAP/2
    rgx,rgy=CORE_RX+0.035,CORE_RY+0.035
    arc_surface(f"窗槽_{k+1:02d}_上段灰蓝玻璃",rgx,rgy,SLOT_SPLIT,SLOT_Z1,a,b,M["slot_upper"],COL_EXT,segs=5,ang=sdeg)
    arc_surface(f"窗槽_{k+1:02d}_下段深蓝玻璃",rgx,rgy,SLOT_Z0,SLOT_SPLIT,a,b,M["slot_lower"],COL_EXT,segs=5,ang=sdeg)
    hv,hf=[],[]; fval=[0.9,3.2,5.6,7.0,0.1,1.45,2.8,4.15,5.5,6.85,8.2,9.55,10.9,12.3]
    for offk in fval:
        zc=(SLOT_Z0+offk*K) if offk<8 else (SLOT_SPLIT+offk*K)
        if zc<SLOT_Z0+0.2 or zc>SLOT_Z1-0.2: continue
        append_arc_band(hv,hf,rgx+0.005,rgy+0.005,0.065,zc-0.032,zc+0.032,a+0.0004,b-0.0004,segs=3)
    ob=mesh_obj(f"窗槽_{k+1:02d}_横向格栅框",hv,hf,M["slot_frame"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,sdeg)
    boxes=[]
    for off in (-0.95,0.0,0.95):
        th=ths+math.radians(off); px,py,nx,ny=ellipse_point_normal(rgx,rgy,th)
        boxes.append((px+nx*0.025,py+ny*0.025,(SLOT_Z0+SLOT_Z1)/2,math.atan2(ny,nx),0.095,0.052,SLOT_Z1-SLOT_Z0))
    grouped_boxes(f"窗槽_{k+1:02d}_竖向格栅框_3根",boxes,M["slot_frame"],COL_EXT,ang=sdeg,group=EXT_OBJS)

# 基座柱廊（4段，每段独立）与白色立柱
log("exterior base colonnades, lead entrance, secondary exits")
for zidx,(a_deg,b_deg,label) in enumerate(COLONNADE_ZONES):
    a,b=math.radians(a_deg),math.radians(b_deg); zc=wrapdeg((a_deg+b_deg)/2)
    arc_surface(f"基座柱廊_{label}_深蓝灰玻璃",BASE_RX+0.028,BASE_RY+0.028,0.42*K,BASE_WALL_TOP,a,b,M["base_glass"],COL_EXT,segs=max(10,int((b_deg-a_deg)/1.8)),ang=zc)
    pboxes=[]; ncols=max(3,int(round((b_deg-a_deg)/3.05))+1)
    for j in range(ncols):
        th=a+(b-a)*j/(ncols-1); px,py,nx,ny=ellipse_point_normal(BASE_RX,BASE_RY,th)
        pboxes.append((px+nx*0.11,py+ny*0.11,(0.32*K+BASE_WALL_TOP)/2,math.atan2(ny,nx),0.46,0.40,BASE_WALL_TOP-0.32*K))
    grouped_boxes(f"基座柱廊_{label}_白色立柱_{len(pboxes)}根",pboxes,M["base_light"],COL_EXT,ang=zc,group=EXT_OBJS)

# 主入口（正常外部尺度缩放：门洞高约3.68m，门扇高2.43m）
ec=math.radians(ENT_TH_C); eh=math.radians(ENT_TH_HALF); ent_a,ent_b=ec-eh,ec+eh
erx,ery=BASE_RX+0.035,BASE_RY+0.035
arc_surface("主入口_门洞整体深色玻璃底",erx,ery,ENT_Z0,ENT_Z1,ent_a,ent_b,M["entrance_glass"],COL_EXT,segs=20,ang=ENT_TH_C)
df_boxes=[]
for frac in (0.0,1.0):
    th=ent_a+(ent_b-ent_a)*frac; px,py,nx,ny=ellipse_point_normal(erx,ery,th)
    df_boxes.append((px+nx*0.035,py+ny*0.035,(ENT_Z0+ENT_Z1)/2,math.atan2(ny,nx),0.12,0.085,ENT_Z1-ENT_Z0))
grouped_boxes("主入口_两侧深色门框",df_boxes,M["dark_frame"],COL_EXT,ang=ENT_TH_C,group=EXT_OBJS)
# 4扇可独立控制的深色玻璃门扇（z=0.18..2.43m，朝外略凸）
leaf_bounds=[-5.0,-2.45,0.0,2.45,5.0]; leaf_names=["左外","左内","右内","右外"]
for li in range(4):
    aa=ec+math.radians(leaf_bounds[li]+0.08); bb=ec+math.radians(leaf_bounds[li+1]-0.08)
    leaf=arc_surface(f"门扇_主入口_{li+1:02d}_{leaf_names[li]}",erx+0.022,ery+0.022,0.18,DOOR_TOP,aa,bb,M["door_glass"],COL_EXT,segs=6,ang=ENT_TH_C)
    leaf["unity_anim_hint"]="hinged/rotating entrance leaf; pivot at outer vertical edge (concept, not rigged)"
# 门扇竖框边界 + 门楣/中横梃
for th_deg in leaf_bounds:
    th=ec+math.radians(th_deg); px,py,nx,ny=ellipse_point_normal(erx,ery,th)
    vv=[]; ff=[]; cube_append(vv,ff,px+nx*0.035,py+ny*0.035,(0.18+DOOR_TOP)/2,math.atan2(ny,nx),0.11,0.065,DOOR_TOP-0.18)
    ob=mesh_obj(f"主入口_门扇竖框_{th_deg:+.2f}",vv,ff,M["dark_frame"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,ENT_TH_C)
vv,ff=[],[]; append_arc_band(vv,ff,erx+0.04,ery+0.04,0.10,DOOR_TOP-0.03,DOOR_TOP+0.045,ent_a,ent_b,segs=12)
ob=mesh_obj("主入口_门扇上框",vv,ff,M["dark_frame"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,ENT_TH_C)
vv,ff=[],[]; append_arc_band(vv,ff,erx+0.04,ery+0.04,0.11,ENT_Z1-0.09,ENT_Z1+0.02,ent_a,ent_b,segs=12)
ob=mesh_obj("主入口_门楣上框",vv,ff,M["dark_frame"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,ENT_TH_C)
for i,off in enumerate((-0.9,0.9)):
    th=ec+math.radians(off); px,py,nx,ny=ellipse_point_normal(erx+0.03,ery+0.03,th)
    # 使用带中心偏移的柱体：直接构造
    vv,ff=[],[]; base=len(vv)
    for z in (2.35*K,3.75*K):
        for j in range(14):
            a=2*math.pi*j/14; vv.append(W(px+nx*0.09+0.028*math.cos(a),py+ny*0.09+0.028*math.sin(a),z))
    for j in range(14):
        jj=(j+1)%14; ff.append((j,jj,14+jj,14+j))
    ff.append(tuple(range(14))); ff.append(tuple(14+j for j in reversed(range(14))))
    ob=mesh_obj(f"主入口_门拉手_{i+1}",vv,ff,M["steel"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,ENT_TH_C)
# 轻薄雨棚
annular_sector_solid("主入口_轻薄雨棚",BASE_RX+0.08,BASE_RY+0.08,BASE_RX+2.10,BASE_RY+2.10,CANOPY_Z0,CANOPY_Z1,math.radians(ENT_TH_C-6.5),math.radians(ENT_TH_C+6.5),M["canopy"],COL_EXT,segs=28,ang=ENT_TH_C)
# 入口两侧小窗（概念假设，随比例缩放）
for idx,(thc,hw,z0,z1) in enumerate([(24.0,2.1,1.0*K,5.6*K),(-4.0,1.7,1.1*K,4.9*K)]):
    a,b=math.radians(thc-hw),math.radians(thc+hw); rx,ry=BASE_RX+0.032,BASE_RY+0.032
    arc_surface(f"基座侧窗_{idx+1}_深色玻璃",rx,ry,z0,z1,a,b,M["slot_lower"],COL_EXT,segs=12,ang=thc)
    fv,ff=[],[]; fv2=[]
    for frac in (0.0,0.5,1.0):
        th=a+(b-a)*frac; px,py,nx,ny=ellipse_point_normal(rx,ry,th)
        # 用简化的切向盒代表侧窗框
        cube_append(fv,ff,px+nx*0.03,py+ny*0.03,(z0+z1)/2,math.atan2(ny,nx),0.09,0.065,z1-z0)
    ob=mesh_obj(f"基座侧窗_{idx+1}_竖框",fv,ff,M["dark_frame"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,thc)
    for zc in (z0+0.04,z1-0.04):
        vv,ff2=[],[]; append_arc_band(vv,ff2,rx+0.005,ry+0.005,0.07,zc-0.035,zc+0.035,a,b,segs=8)
        ob=mesh_obj(f"基座侧窗_{idx+1}_横框_{zc:.2f}",vv,ff2,M["dark_frame"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,thc)

# 次要疏散出入口（背面/两侧概念补全：深色双扇玻璃+小金属雨棚）
for thc,label in SEC_EXITS:
    c=math.radians(thc); hw=math.radians(2.7); a,b=c-hw,c+hw; z0=0.18; z1=3.15
    rx,ry=BASE_RX+0.034,BASE_RY+0.034
    arc_surface(f"次入口_{label}_深色玻璃",rx,ry,z0,z1,a+math.radians(0.25),b-math.radians(0.25),M["door_glass"],COL_EXT,segs=12,ang=thc)
    boxes=[]
    for frac in (0.0,0.5,1.0):
        th=a+(b-a)*frac; px,py,nx,ny=ellipse_point_normal(rx,ry,th)
        boxes.append((px+nx*0.03,py+ny*0.03,(z0+z1)/2,math.atan2(ny,nx),0.11,0.075,z1-z0))
    grouped_boxes(f"次入口_{label}_深色金属框_3根",boxes,M["dark_frame"],COL_EXT,ang=thc,group=EXT_OBJS)
    vv,ff=[],[]; append_arc_band(vv,ff,rx+0.04,ry+0.04,0.10,z1-0.05,z1+0.04,a,b,segs=10)
    ob=mesh_obj(f"次入口_{label}_上框",vv,ff,M["dark_frame"],COL_EXT); recalc(ob); tag(ob,EXT_OBJS,thc)
    annular_sector_solid(f"次入口_{label}_轻薄雨棚",BASE_RX+0.06,BASE_RY+0.06,BASE_RX+0.95,BASE_RY+0.95,z1+0.20,z1+0.31,math.radians(thc-4.0),math.radians(thc+4.0),M["canopy"],COL_EXT,segs=18,ang=thc)

log(f"exterior complete: fin slats={fin_total}")

# -----------------------------------------------------------------------------
# 2. 室内篮球馆（矩形大厅25×36m，墙顶15.2m）
# -----------------------------------------------------------------------------
log("interior hall shell, walls and windows")
# 地面结构板（蓝色外围区作为最下层可见面）
local_box("内馆_地面结构板_蓝色外围区",0,0,0.011,2*HALL_HX+0.3,2*HALL_HY+0.3,0.022,M["court_blue"],COL_INT)
# 四面白色墙体 + 顶板（实心盒子，窗为表面覆板，不真开洞以防外光漏入）
local_box("内馆_西墙_白色墙体",-HALL_HX-HALL_WT/2,0,HALL_H/2,HALL_WT,2*HALL_HY+2*HALL_WT,HALL_H,M["int_white"],COL_INT)
local_box("内馆_东墙_白色墙体",HALL_HX+HALL_WT/2,0,HALL_H/2,HALL_WT,2*HALL_HY+2*HALL_WT,HALL_H,M["int_white"],COL_INT,cut_hide=True)
local_box("内馆_南墙_白色墙体",0,-HALL_HY-HALL_WT/2,HALL_H/2,2*HALL_HX+2*HALL_WT,HALL_WT,HALL_H,M["int_white"],COL_INT)
local_box("内馆_北墙_白色墙体",0,HALL_HY+HALL_WT/2,HALL_H/2,2*HALL_HX+2*HALL_WT,HALL_WT,HALL_H,M["int_white"],COL_INT)
local_box("内馆_屋面板底_深灰",0,0,HALL_H+0.12,2*HALL_HX+0.6,2*HALL_HY+0.6,0.24,M["int_ceiling"],COL_INT)
# 东墙整组在剖切时隐藏（相机从东/东南看入）
# 墙体细部数据容器
wall_parts={}
for side in ("E","W","N","S"):
    wall_parts[side]={"pil":[],"lf":[],"lg":[],"lm":[],"hf":[],"hg":[],"hm":[],"belt":[]}

def add_wall_box(side,kind,x,y,z,sx,sy,sz):
    wall_parts[side][kind].append((x,y,z,0.0,sx,sy,sz))
# 长墙 E/W：壁柱、下层窗、上层高窄窗、白色腰梁
for side,xsign in (("E",1.0),("W",-1.0)):
    face_x=HALL_HX*xsign; inward=-xsign
    for yy in BAY_BOUND_Y:
        add_wall_box(side,"pil",face_x+inward*0.18,yy,HALL_H/2,0.36,0.52,HALL_H)
    # 腰梁/白色水平带
    add_wall_box(side,"belt",face_x+inward*0.08,0,HALL_H/2,0.16,2*HALL_HY+2*HALL_WT,BELT_Z1-BELT_Z0)
    for bi,yy in enumerate(BAY_Y):
        is_ent=(side=="E" and bi==5)  # E长墙 y=+4 这一跨作内馆主入口门洞，呼应外部主入口
        # ---- 下层大窗/门洞 ----
        if is_ent:
            fw,fh=3.25,4.52; zc=(LOW_Z0+LOW_Z1)/2
            add_wall_box(side,"lf",face_x+inward*0.025,yy,zc,0.07,fw,fh)
            add_wall_box(side,"lg",face_x+inward*0.065,yy,zc,0.025,2.95,4.26)
            for off in (-0.76,0.0,0.76):
                add_wall_box(side,"lm",face_x+inward*0.082,yy+off,zc,0.05,0.065,4.26)
            add_wall_box(side,"lm",face_x+inward*0.082,yy,zc+0.55,0.05,2.95,0.06)
            # 门拉手两条（深色，独立小长条）
            for off in (-0.20,0.20):
                add_wall_box(side,"lm",face_x+inward*0.12,yy+off,1.45,0.035,0.035,0.95)
            # 绿色出口指示牌
            add_wall_box(side,"lm",face_x+inward*0.11,yy,LOW_Z1+0.32,0.05,0.62,0.22)
        else:
            fw,fh=3.25,4.52; zc=(LOW_Z0+LOW_Z1)/2
            add_wall_box(side,"lf",face_x+inward*0.025,yy,zc,0.07,fw,fh)
            add_wall_box(side,"lg",face_x+inward*0.065,yy,zc,0.025,2.95,4.26)
            for off in (-0.75,0.0,0.75):
                add_wall_box(side,"lm",face_x+inward*0.082,yy+off,zc,0.05,0.055,4.26)
            add_wall_box(side,"lm",face_x+inward*0.082,yy,3.25,0.05,2.95,0.055)
        # ---- 上部高窄窗 ----
        fw,fh=1.72,5.56; zc=(HIGH_Z0+HIGH_Z1)/2
        add_wall_box(side,"hf",face_x+inward*0.025,yy,zc,0.07,fw,fh)
        add_wall_box(side,"hg",face_x+inward*0.065,yy,zc,0.025,1.48,5.32)
        add_wall_box(side,"hm",face_x+inward*0.082,yy,zc,0.05,1.48,0.06)
        add_wall_box(side,"hm",face_x+inward*0.082,yy,zc,0.05,0.05,5.32)
# 端墙 N/S：类似开间5m；中心跨作深色双扇出口门，其余下层窗
for side,ysign in (("N",1.0),("S",-1.0)):
    face_y=HALL_HY*ysign; inward=-ysign
    for xx in BAY_BOUND_X:
        add_wall_box(side,"pil",xx,face_y+inward*0.18,HALL_H/2,0.52,0.36,HALL_H)
    add_wall_box(side,"belt",0,face_y+inward*0.08,HALL_H/2,2*HALL_HX+2*HALL_WT,0.16,BELT_Z1-BELT_Z0)
    for bi,xx in enumerate(BAY_X):
        is_exit=(bi==2)
        fw,fh=3.95,4.52; zc=(LOW_Z0+LOW_Z1)/2
        if is_exit:
            add_wall_box(side,"lf",xx,face_y+inward*0.025,zc,2.9,0.07,4.45)
            add_wall_box(side,"lg",xx,face_y+inward*0.065,1.6,2.55,0.025,3.0)
            add_wall_box(side,"lg",xx,face_y+inward*0.065,3.9,2.55,0.025,1.55)
            for off in (-0.64,0.0,0.64):
                add_wall_box(side,"lm",xx+off,face_y+inward*0.082,1.6,0.065,0.05,3.0)
            add_wall_box(side,"lm",xx,face_y+inward*0.082,3.12,2.55,0.05,0.07)
            for off in (-0.18,0.18):
                add_wall_box(side,"lm",xx+off,face_y+inward*0.12,1.45,0.035,0.035,0.9)
            add_wall_box(side,"lm",xx,face_y+inward*0.11,LOW_Z1+0.32,0.62,0.05,0.22)
        else:
            add_wall_box(side,"lf",xx,face_y+inward*0.025,zc,3.95,0.07,4.52)
            add_wall_box(side,"lg",xx,face_y+inward*0.065,zc,3.62,0.025,4.26)
            for off in (-1.20,-0.40,0.40,1.20):
                add_wall_box(side,"lm",xx+off,face_y+inward*0.082,zc,0.05,0.055,4.26)
            add_wall_box(side,"lm",xx,face_y+inward*0.082,3.25,3.62,0.05,0.055)
        fw2,fh2=1.72,5.56; zc2=(HIGH_Z0+HIGH_Z1)/2
        add_wall_box(side,"hf",xx,face_y+inward*0.025,zc2,fw2,0.07,fh2)
        add_wall_box(side,"hg",xx,face_y+inward*0.065,zc2,1.48,0.025,5.32)
        add_wall_box(side,"hm",xx,face_y+inward*0.082,zc2,1.48,0.06,0.05)
        add_wall_box(side,"hm",xx,face_y+inward*0.082,zc2,0.05,0.05,5.32)

# 生成墙面部件（东墙全部 cutaway_hide）
mat_for_kind={"pil":M["int_trim"],"lf":M["int_frame"],"lg":M["int_lower_glass"],"lm":M["int_frame"],"hf":M["int_frame"],"hg":M["int_upper_glass"],"hm":M["int_frame"],"belt":M["int_trim"]}
kind_label={"pil":"白色壁柱","lf":"下层窗框","lg":"下层大窗玻璃","lm":"下层窗格栅","hf":"上部高窗框","hg":"上部高窗玻璃","hm":"上部高窗格栅","belt":"白色水平腰梁"}
side_cn={"E":"东墙","W":"西墙","N":"北墙","S":"南墙"}
for side in ("E","W","N","S"):
    hide_cut=(side=="E")
    for kind,boxes in wall_parts[side].items():
        if not boxes: continue
        # 出口指示牌与拉手被归在 lm，类别里混了不同材质；这里独立处理 lm 中包含的小件
        if kind=="lm":
            # 将出口指示灯/拉手单独从主框集合里拆出（简单按尺寸判断）
            main=[]; sig=[]; pulls=[]
            for b in boxes:
                sx,sy,sz=b[4],b[5],b[6]
                if (sx<=0.06 and sz>=0.8 and sz<=1.0) or (sy<=0.06 and sz>=0.8 and sz<=1.0): pulls.append(b)
                elif (sx<=0.05 and sy>=0.5) or (sy<=0.05 and sx>=0.5): sig.append(b) if sz<=0.25 else main.append(b)
                else: main.append(b)
            # 重新整理：上面判断可能不精确，改为直接生成全部主框 + 用位置/尺寸匹配
        # 为避免材质混淆：所有 lm 都按深灰框，绿牌/拉手将另外查找重生成？这里采用分类函数
        if kind!="lm":
            ob=grouped_boxes(f"内馆_{side_cn[side]}_{kind_label[kind]}",boxes,mat_for_kind[kind],COL_INT,cut_hide=hide_cut,group=INT_OBJS)
        else:
            main=[]
            for b in boxes:
                sx,sy,sz=b[4],b[5],b[6]
                # 出口指示牌：宽的平面小盒 0.62x0.05x0.22 或 0.05x0.62x0.22
                if sz>0.2 and sz<0.24 and (sy>0.55 or sx>0.55): continue
                # 拉手：截面<=0.04 的细竖条，归于深灰框也可
                main.append(b)
            if main:
                grouped_boxes(f"内馆_{side_cn[side]}_{kind_label[kind]}",main,M["int_frame"],COL_INT,cut_hide=hide_cut,group=INT_OBJS)

# 单独生成绿色出口指示牌（东、北、南墙内侧门/出口上方）
for (nm,cx,cy,zc,sx,sy) in [("内馆_东入口绿色出口指示",HALL_HX-0.11,4.0,5.35,0.05,0.62),
                             ("内馆_北端出口绿色指示",0.0,HALL_HY-0.11,5.35,0.62,0.05),
                             ("内馆_南端出口绿色指示",0.0,-HALL_HY+0.11,5.35,0.62,0.05)]:
    local_box(nm,cx,cy,zc,sx,sy,0.22,M["exit_sign"],COL_INT,cut_hide=(nm.startswith("内馆_东")))

# 地板色区、木地板条带与球场线
log("interior floor zones, maple strips, court lines")
local_box("内馆_红色宽边带_20.4x33.2",0,0,0.023,2*RED_HX,2*RED_HY,0.006,M["court_red"],COL_INT)
# 木地板：30条0.5m宽沿X交替色，长28m
wa,wb=[],[]
for i in range(30):
    x0=-COURT_HX+i*0.5; cx=x0+0.25
    box=(cx,0.0,0.029,0.0,0.498,2*COURT_HY,0.008)
    (wa if i%2==0 else wb).append(box)
grouped_boxes("内馆_木地板_浅枫木条带A",wa,M["wood_a"],COL_INT,group=INT_OBJS)
grouped_boxes("内馆_木地板_浅枫木条带B",wb,M["wood_b"],COL_INT,group=INT_OBJS)
seams=[(-COURT_HX+i*0.5,0.0,0.0332,0.0,0.012,2*COURT_HY,0.002) for i in range(31)]
grouped_boxes("内馆_木地板_细拼缝",seams,M["wood_seam"],COL_INT,group=INT_OBJS)
# 红限制区（两端）
for ysign in (1,-1):
    local_box(f"内馆_红色限制区_{'北' if ysign>0 else '南'}",0,ysign*11.1,0.0335,4.9,5.8,0.003,M["court_red"],COL_INT)
# 红色中圈
ellipse_disk_local("内馆_红色中圈",0,0,1.8,1.8,0.0340,M["court_red"],COL_INT,segs=96)
# 白色标线（略高于木/红面）
LW=0.075; LZ=0.036
# 边界及中线
grouped_boxes("内馆_白色边线_边线底线中线",[
    (-7.5,0,LZ,0,LW,28.0,0.002),(7.5,0,LZ,0,LW,28.0,0.002),
    (0,14,LZ,0,15.0,LW,0.002),(0,-14,LZ,0,15.0,LW,0.002),(0,0,LZ,0,15.0,LW,0.002)],M["court_white"],COL_INT,group=INT_OBJS)
# 限制区白线
key_lines=[]
for ys in (1,-1):
    y0=8.2*ys; y1=14.0*ys; ym=(y0+y1)/2
    key_lines += [(-2.45,ym,LZ,0,LW,abs(y1-y0),0.002),(2.45,ym,LZ,0,LW,abs(y1-y0),0.002),(0,8.2*ys,LZ,0,4.9,LW,0.002)]
grouped_boxes("内馆_白色限制区线",key_lines,M["court_white"],COL_INT,group=INT_OBJS)
# 中圈外圈 & 罚球圈
ellipse_ring_local("内馆_白色中圈线",0,0,1.875,1.875,1.80,1.80,LZ,M["court_white"],COL_INT)
for ys in (1,-1):
    ellipse_ring_local(f"内馆_白色罚球圈_{'北' if ys>0 else '南'}",0,8.2*ys,1.86,1.86,1.80,1.80,LZ,M["court_white"],COL_INT)
# 三分线弧与底角直线
for ys in (1,-1):
    cy=12.425*ys
    if ys>0: th0,th1=math.pi,2*math.pi
    else: th0,th1=0,math.pi
    arc_strip_local(f"内馆_白色三分弧_{'北' if ys>0 else '南'}",0,cy,6.75,LW,th0,th1,LZ,M["court_white"],COL_INT,segs=48)
    grouped_boxes(f"内馆_白色三分底角_{'北' if ys>0 else '南'}",[(-6.75,(12.425+14)/2*ys,LZ,0,LW,14-12.425,0.002),(6.75,(12.425+14)/2*ys,LZ,0,LW,14-12.425,0.002)],M["court_white"],COL_INT,group=INT_OBJS)
    # 合理冲撞区半圆 r=1.25 朝中场
    if ys>0: th0,th1=math.pi,2*math.pi
    else: th0,th1=0,math.pi
    arc_strip_local(f"内馆_白色合理冲撞弧_{'北' if ys>0 else '南'}",0,cy,1.25,0.065,th0,th1,LZ,M["court_white"],COL_INT,segs=28)

# 蓝色软包矮凳：沿两条长边蓝色外围区各9张
log("interior benches")
for xs,name in ((11.28,"西侧"),(-11.28,"东侧")):
    # 东侧在相机喊“东墙隐藏”时仍可保留；名字按位置准确：x>0=东侧
    pass
for xsign,name in ((1.0,"东侧"),(-1.0,"西侧")):
    seats=[]; bases=[]
    for yy in [-15,-11.25,-7.5,-3.75,0,3.75,7.5,11.25,15]:
        cx=xsign*11.30
        seats.append((cx,yy,0.42,0.0,0.58,2.7,0.12))
        bases.append((cx,yy,0.20,0.0,0.46,2.45,0.32))
        # 靠背矮条（靠墙侧）
        seats.append((cx+xsign*0.23,yy,0.64,0.0,0.10,2.7,0.32))
    grouped_boxes(f"内馆_蓝色软包矮凳_{name}_下部",bases,M["bench_blue"],COL_INT,group=INT_OBJS)
    grouped_boxes(f"内馆_蓝色软包矮凳_{name}_坐垫",seats,M["bench_blue_top"],COL_INT,group=INT_OBJS)

# 端部篮球架（南北各一）
log("interior basketball hoops")
def build_basket(tag_name,ysign):
    # 局部 y 变换：北端 +1（篮筐在 +y），南端 -1
    def P(x,y,z): return W(x,y*ysign,z)
    # 底座：深灰底 + 蓝色软包
    local_box(f"篮球架_{tag_name}_蓝色软包底座",0,ysign*15.9,0.24,1.15,1.75,0.40,M["base_pad"],COL_INT)
    local_box(f"篮球架_{tag_name}_深灰配重底",0,ysign*15.9,0.06,1.05,1.65,0.12,M["base_dark"],COL_INT)
    # 立柱+悬臂+斜撑
    bv,bf=[],[]
    append_beam_world(bv,bf,P(0,15.20,0.38),P(0,15.20,3.68),0.18,0.18)
    append_beam_world(bv,bf,P(0,15.20,3.58),P(0,12.98,3.48),0.14,0.16)
    append_beam_world(bv,bf,P(0,15.20,2.55),P(0,13.10,3.25),0.09,0.09)
    append_beam_world(bv,bf,P(-0.18,15.20,2.55),P(-0.30,13.05,3.35),0.075,0.075)
    append_beam_world(bv,bf,P(0.18,15.20,2.55),P(0.30,13.05,3.35),0.075,0.075)
    append_beam_world(bv,bf,P(0,15.20,3.50),P(0,13.00,3.35),0.10,0.10)
    ob=mesh_obj(f"篮球架_{tag_name}_立柱与悬臂",bv,bf,M["base_dark"],COL_INT); recalc(ob); tag(ob,INT_OBJS)
    # 篮板主体（右侧 y=12.80 朝场，板厚0.06，中心 y=12.83）
    local_box(f"篮球架_{tag_name}_白色篮板",0,ysign*12.83,3.45,1.80,0.06,1.05,M["board_white"],COL_INT)
    # 红色边框 + 红色目标小框（贴板前表面）
    yf12=12.80*ysign+ysign*0.012; fr=[]
    def bx(x,y,z,sx,sy,sz): return (x,y,z,0.0,sx,sy,sz)
    fr += [bx(0,yf12,3.995,1.86,0.020,0.05), bx(0,yf12,2.905,1.86,0.020,0.05),
           bx(-0.905,yf12,3.45,0.05,0.020,1.14), bx(0.905,yf12,3.45,0.05,0.020,1.14)]
    fr += [bx(0,yf12,3.51,0.59,0.024,0.045), bx(0,yf12,3.065,0.59,0.024,0.045),
           bx(-0.295,yf12,3.2875,0.045,0.024,0.49), bx(0.295,yf12,3.2875,0.045,0.024,0.49)]
    # 橙色篮筐圆环 + 连接板的小支架
    v,f=[],[]; append_torus_local(v,f,0,ysign*12.425,3.05,0.225,0.022,segs_major=28,segs_minor=8)
    append_beam_world(v,f,P(0,12.63*ysign,3.05),P(0,12.795*ysign,3.10),0.10,0.06)
    ob=mesh_obj(f"篮球架_{tag_name}_橙色篮筐",v,f,M["rim_orange"],COL_INT); recalc(ob); tag(ob,INT_OBJS)
    # 白色球网：12根斜绳 + 底部收口环 + 中环
    nv,nf=[],[]
    n_top=12
    for i in range(n_top):
        a0=2*math.pi*i/n_top; a1=2*math.pi*(i+1.4)/n_top
        p0=(0.215*math.cos(a0),ysign*(12.425+0.215*math.sin(a0)),3.035)
        p1=(0.135*math.cos(a1),ysign*(12.425+0.135*math.sin(a1)),2.61)
        append_beam_world(nv,nf,W(*p0),W(*p1),0.012,0.012)
    append_torus_local(nv,nf,0,ysign*12.425,2.61,0.135,0.009,segs_major=20,segs_minor=5)
    append_torus_local(nv,nf,0,ysign*12.425,2.83,0.178,0.007,segs_major=20,segs_minor=5)
    ob=mesh_obj(f"篮球架_{tag_name}_白色球网",nv,nf,M["net_white"],COL_INT); recalc(ob); tag(ob,INT_OBJS)
build_basket("北",1); build_basket("南",-1)

# 屋顶钢桁架（简化Warren空间桁架网格，深灰）
log("interior steel trusses")
tv,tf=[],[]
truss_ys=[-15,-10,-5,0,5,10,15]
panel_n=12; xL,xR=-HALL_HX+0.15,HALL_HX-0.15; dx=(xR-xL)/panel_n
for yj in truss_ys:
    p1=W(xL,yj,TRUSS_TOP_Z); p2=W(xR,yj,TRUSS_TOP_Z); append_beam_world(tv,tf,p1,p2,0.15,0.15)
    append_beam_world(tv,tf,W(xL+0.35,yj,TRUSS_BOT_Z),W(xR-0.35,yj,TRUSS_BOT_Z),0.11,0.11)
    for i in range(panel_n+1):
        xt=xL+dx*i
        if i<panel_n:
            xb=xL+dx*(i+0.5)
            append_beam_world(tv,tf,W(xt,yj,TRUSS_TOP_Z),W(xb,yj,TRUSS_BOT_Z),0.075,0.075)
            append_beam_world(tv,tf,W(xt+dx,yj,TRUSS_TOP_Z),W(xb,yj,TRUSS_BOT_Z),0.075,0.075)
        # 顶到底短竖腹杆（隔一个）
        if i%2==0:
            append_beam_world(tv,tf,W(xt,yj,TRUSS_TOP_Z),W(xt,yj,TRUSS_BOT_Z),0.07,0.07)
# 纵向系杆/檩条（上下弦平面）
for xj in [-11.5,-8.5,-5.5,-2.5,0,2.5,5.5,8.5,11.5]:
    append_beam_world(tv,tf,W(xj,-HALL_HY+0.35,TRUSS_TOP_Z),W(xj,HALL_HY-0.35,TRUSS_TOP_Z),0.085,0.085)
for xj in [-10.5,-5.5,0,5.5,10.5]:
    append_beam_world(tv,tf,W(xj,-HALL_HY+0.8,TRUSS_BOT_Z),W(xj,HALL_HY-0.8,TRUSS_BOT_Z),0.075,0.075)
# 屋架间斜向水平支撑（每个区间网格）
for i in range(len(truss_ys)-1):
    y0,y1=truss_ys[i],truss_ys[i+1]
    for x0,x1 in [(-11.0,-5.5),(5.5,11.0),(-5.5,0.0),(0.0,5.5)]:
        append_beam_world(tv,tf,W(x0,y0,TRUSS_TOP_Z-0.04),W(x1,y1,TRUSS_TOP_Z-0.04),0.055,0.055)
ob=mesh_obj("内馆_深灰钢网架桁架_7榀",tv,tf,M["truss"],COL_INT); recalc(ob); tag(ob,INT_OBJS)

# 圆形吊灯：5列×6排=30盏，吊线长短不同
log("interior pendant lamps")
LAMP_X=[-9.5,-4.75,0.0,4.75,9.5]; LAMP_Y=[-15,-9,-3,3,9,15]
rod_v,rod_f=[],[]; shade_v,shade_f=[],[]; emit_v,emit_f=[],[]
lamp_positions=[]
for r,yy in enumerate(LAMP_Y):
    for c,xx in enumerate(LAMP_X):
        zl=11.20+0.42*((r*2+c)%4)  # 11.20..12.46m，长短错落
        lamp_positions.append((xx,yy,round(zl,2)))
        append_vcyl_local(rod_v,rod_f,xx,yy,0.022,zl+0.14,HALL_H+0.02,segs=8)
        append_vcyl_local(shade_v,shade_f,xx,yy,0.31,zl+0.03,zl+0.16,segs=20)
        append_vcyl_local(emit_v,emit_f,xx,yy,0.235,zl,zl+0.032,segs=24)
ob=mesh_obj("内馆_吊灯_30盏_吊杆",rod_v,rod_f,M["truss"],COL_INT); recalc(ob); tag(ob,INT_OBJS)
ob=mesh_obj("内馆_吊灯_30盏_灯罩",shade_v,shade_f,M["lamp_shade"],COL_INT); recalc(ob); tag(ob,INT_OBJS)
ob=mesh_obj("内馆_吊灯_30盏_暖白发光面",emit_v,emit_f,M["lamp_emit"],COL_INT); recalc(ob); tag(ob,INT_OBJS)

# 室内人工面光（只在室内/剖切渲染时启用；不导出）
log("interior area lights")
for ix,xx in enumerate((-8.0,0.0,8.0)):
    for iy,yy in enumerate((-11.0,0.0,11.0)):
        ld=bpy.data.lights.new(f"内馆面光_{ix+1}_{iy+1}",type='AREA'); ld.shape='RECTANGLE'; ld.size=4.2; ld.size_y=5.2
        ld.energy=680.0; ld.color=(1.0,0.94,0.85)
        lo=bpy.data.objects.new(ld.name,ld); COL_ILIT.objects.link(lo); lo.location=W(xx,yy,13.05); lo.rotation_euler=(0,0,0); lo.hide_render=True
        ILIT_OBJS.append(lo)
# 两盏对端墙补光（略微向下倾斜）
for j,(xx,yy,rz) in enumerate([(0,-15.8,math.radians(180)),(0,15.8,math.radians(0))]):
    ld=bpy.data.lights.new(f"内馆端墙补光_{j+1}",type='AREA'); ld.shape='RECTANGLE'; ld.size=7.0; ld.size_y=4.0; ld.energy=260.0; ld.color=(0.93,0.97,1.0)
    lo=bpy.data.objects.new(ld.name,ld); COL_ILIT.objects.link(lo); lo.location=W(xx,yy,9.0); lo.rotation_euler=(0,0,rz); lo.hide_render=True; ILIT_OBJS.append(lo)

# -----------------------------------------------------------------------------
# 3. 场地语境（不进 GLB）：馆前铺装、红跑道、条纹绿茵
# -----------------------------------------------------------------------------
log("site context")
gv=[(-260,-260,-0.028),(360,-260,-0.028),(360,260,-0.028),(-260,260,-0.028)]
o=mesh_obj("场外大地面",gv,[(0,1,2,3)],M["ground"],COL_SITE); SITE_OBJS.append(o)
o=ellipse_disk_local("馆前浅灰铺装",2.0,-2.0,38.0,46.0,0.0,M["paving"],COL_SITE,segs=160,group=SITE_OBJS); SITE_OBJS.append(o)
TRACK_C=(82.0,-1.0); R_IN,R_OUT,LANES=32.6,43.0,8
def site_disk(name,cx,cy,rx,ry,z,m,segs=128):
    o=ellipse_disk_local(name,cx,cy,rx,ry,z,m,COL_SITE,segs=segs,group=SITE_OBJS); SITE_OBJS.append(o); return o
def site_ring(name,cx,cy,r_out,r_in,z,m,segs=192):
    o=ellipse_ring_local(name,cx,cy,r_out,r_out,r_in,r_in,z,m,COL_SITE,segs=segs,group=SITE_OBJS); SITE_OBJS.append(o); return o
site_ring("操场跑道_赭红面层",TRACK_C[0],TRACK_C[1],R_OUT,R_IN,0.012,M["track"],segs=224)
site_disk("足球场_亮绿草皮基底",TRACK_C[0],TRACK_C[1],R_IN,R_IN,0.016,M["turf_light"],segs=224)
stripe_w=5.3; x=-R_IN; idx=0
while x<R_IN-0.05:
    x0=x; x1=min(x+stripe_w,R_IN)
    if idx%2==1:
        xs=[x0+(x1-x0)*t/14.0 for t in range(15)]
        top=[(TRACK_C[0]+xx,TRACK_C[1]+math.sqrt(max(0.0,R_IN*R_IN-xx*xx))) for xx in xs if abs(xx)<=R_IN]
        bot=[(TRACK_C[0]+xx,TRACK_C[1]-math.sqrt(max(0.0,R_IN*R_IN-xx*xx))) for xx in xs if abs(xx)<=R_IN]
        poly=top+list(reversed(bot))
        if len(poly)>=3:
            vv=[W(px,py,0.021+idx*0.0002) for px,py in poly]
            o=mesh_obj(f"割草条纹_{idx:02d}_深绿",vv,[tuple(range(len(vv)))],M["turf_dark"],COL_SITE); SITE_OBJS.append(o)
    x=x1; idx+=1
lane_w=(R_OUT-R_IN)/LANES
for k in range(LANES+1):
    r=R_IN+k*lane_w; site_ring(f"跑道分道线_{k}",TRACK_C[0],TRACK_C[1],r+0.035,r-0.035,0.027,M["track_line"],segs=224)
site_ring("足球场_中圈白线",TRACK_C[0],TRACK_C[1],9.15+0.06,9.15-0.06,0.030,M["turf_line"],segs=128)
def flat_rect_line(name,x0,x1,y0,y1,z,m):
    o=mesh_obj(name,[(x0,y0,z),(x1,y0,z),(x1,y1,z),(x0,y1,z)],[(0,1,2,3)],m,COL_SITE); SITE_OBJS.append(o); return o
flat_rect_line("足球场_中线白线",TRACK_C[0]-R_IN+0.2,TRACK_C[0]+R_IN-0.2,TRACK_C[1]-0.06,TRACK_C[1]+0.06,0.031,M["turf_line"])

# -----------------------------------------------------------------------------
# 4. 世界、太阳、相机、Cycles
# -----------------------------------------------------------------------------
log("world, sun, cameras")
world=bpy.data.worlds.new("晴天天空_蔚蓝渐变"); scene.world=world; world.use_nodes=True
nt=world.node_tree; nt.nodes.clear(); out=nt.nodes.new("ShaderNodeOutputWorld")
bg_amb=nt.nodes.new("ShaderNodeBackground"); sky=nt.nodes.new("ShaderNodeTexSky")
sky.sky_type='NISHITA'; sky.sun_disc=False; sky.sun_elevation=math.radians(50.0); sky.sun_rotation=math.radians(148.0)
sky.altitude=0.05; sky.air_density=1.0; sky.dust_density=1.0; sky.ozone_density=1.2; bg_amb.inputs["Strength"].default_value=0.42
nt.links.new(sky.outputs["Color"],bg_amb.inputs["Color"])
tc=nt.nodes.new("ShaderNodeTexCoord"); sep=nt.nodes.new("ShaderNodeSeparateXYZ"); nt.links.new(tc.outputs["Generated"],sep.inputs["Vector"])
mr=nt.nodes.new("ShaderNodeMapRange"); mr.clamp=True
mr.inputs["From Min"].default_value=-0.02; mr.inputs["From Max"].default_value=0.75; mr.inputs["To Min"].default_value=0.0; mr.inputs["To Max"].default_value=1.0
nt.links.new(sep.outputs["Z"],mr.inputs["Value"])
ramp=nt.nodes.new("ShaderNodeValToRGB"); ramp.color_ramp.interpolation='EASE'
def skc(rgb): return (srgb_lin(rgb[0]),srgb_lin(rgb[1]),srgb_lin(rgb[2]),1.0)
e=ramp.color_ramp.elements; e[0].position=0.0; e[0].color=skc((170,224,255)); e[1].position=1.0; e[1].color=skc((10,108,238))
em=ramp.color_ramp.elements.new(0.30); em.color=skc((58,166,250))
nt.links.new(mr.outputs["Result"],ramp.inputs["Fac"])
bg_cam=nt.nodes.new("ShaderNodeBackground"); bg_cam.inputs["Strength"].default_value=1.80; nt.links.new(ramp.outputs["Color"],bg_cam.inputs["Color"])
mix=nt.nodes.new("ShaderNodeMixShader"); lp=nt.nodes.new("ShaderNodeLightPath"); nt.links.new(lp.outputs["Is Camera Ray"],mix.inputs[0])
nt.links.new(bg_amb.outputs["Background"],mix.inputs[1]); nt.links.new(bg_cam.outputs["Background"],mix.inputs[2]); nt.links.new(mix.outputs["Shader"],out.inputs["Surface"])
# 太阳：东南偏东，高度约50°，正面受光
sun_vec=Vector((0.62,-0.78,1.26)).normalized()
sd=bpy.data.lights.new("Sun_东南上午_高度约50度",type='SUN'); sd.energy=4.4; sd.angle=math.radians(1.0); sd.color=(1.0,0.93,0.83)
sun_ob=bpy.data.objects.new(sd.name,sd); COL_RIG.objects.link(sun_ob)
sun_ob.rotation_euler=(-sun_vec).to_track_quat('-Z','Y').to_euler(); sun_ob.location=(0,0,60)

def add_cam(name,loc,target,lens=36.0,clip_start=0.05):
    cd=bpy.data.cameras.new(name); cd.lens=lens; cd.sensor_width=36.0; cd.clip_start=clip_start; cd.clip_end=1500.0
    ob=bpy.data.objects.new(name,cd); COL_RIG.objects.link(ob); ob.location=loc
    ob.rotation_euler=(Vector(target)-Vector(loc)).to_track_quat('-Z','Y').to_euler(); return ob
# 01 操场外景（22m推定）：D=115m，38mm，低机位1.68m；宽高比接近P01
D_FIELD=115.0
cam_field=add_cam("CAM_01_操场外景_22m推定",(D_FIELD*COS_R,D_FIELD*SIN_R,1.68),(0.0,0.0,16.9),lens=38.0)
# 02 室内篮球馆：东南角偏南，15mm 广角，略仰，看全场/桁架/吊灯
cam_int=add_cam("CAM_02_室内篮球馆",W(10.2,-16.1,1.95),W(-4.4,3.4,8.7),lens=15.0,clip_start=0.05)
# 03 半剖图：东南侧外部，机位在室内顶板以下（z≈12.3m），正对剖开缺口看进内馆
CUT_D=50.0; CUT_TH=math.radians(-24.0); cut_lx,cut_ly=CUT_D*math.cos(CUT_TH),CUT_D*math.sin(CUT_TH)
cut_wx,cut_wy,_=W(cut_lx,cut_ly,0.0)
cam_cut=add_cam("CAM_03_完整半剖_外观与内馆",(cut_wx,cut_wy,13.2),W(0.0,0.0,7.5),lens=21.5)
scene.camera=cam_field

scene.render.engine='CYCLES'
prefs=bpy.context.preferences.addons['cycles'].preferences
try:
    prefs.compute_device_type='OPTIX'; prefs.get_devices()
    for d in prefs.devices: d.use=(d.type=='OPTIX')
    scene.cycles.device='GPU'; log("Cycles GPU: OPTIX")
except Exception as ex:
    log(f"OPTIX unavailable {ex}; CPU fallback"); scene.cycles.device='CPU'
scene.cycles.use_adaptive_sampling=True; scene.cycles.adaptive_threshold=0.02
scene.cycles.max_bounces=6; scene.cycles.diffuse_bounces=4; scene.cycles.glossy_bounces=3; scene.cycles.transmission_bounces=2
scene.cycles.use_denoising=True
try: scene.cycles.denoiser='OPTIX'
except Exception:
    try: scene.cycles.denoiser='OPENIMAGEDENOISE'
    except Exception: pass
scene.render.image_settings.file_format='PNG'; scene.render.image_settings.color_mode='RGB'; scene.render.image_settings.color_depth='8'
scene.render.film_transparent=False; scene.render.resolution_percentage=100
scene.view_settings.view_transform='Standard'
try: scene.view_settings.look='None'
except Exception: pass
scene.view_settings.exposure=-0.85; scene.view_settings.gamma=1.0

if MODE=="preview":
    RES=(960,540); SAMPLES=28
    OUT_FIELD,OUT_INT,OUT_CUT=WORK/"preview_field.png",WORK/"preview_interior.png",WORK/"preview_cutaway.png"
else:
    RES=(1920,1080); SAMPLES=128
    OUT_FIELD,OUT_INT,OUT_CUT=BASE/"预览_01_操场外景_22m推定.png",BASE/"预览_02_室内篮球馆.png",BASE/"预览_03_完整剖视或半剖图.png"
scene.cycles.samples=SAMPLES

# -----------------------------------------------------------------------------
# 5. 保存 & GLB 导出（完整；随后渲染时临时隐藏，不写回）
# -----------------------------------------------------------------------------
BLEND_PATH=BASE/"体育馆_完整版_v0.4.blend"
GLB_ALL=BASE/"体育馆_完整版_v0.4.glb"
GLB_EXT=BASE/"体育馆_完整版_v0.4_外观.glb"
GLB_INT=BASE/"体育馆_完整版_v0.4_内馆.glb"
summary={
 "version":"v0.4_complete_exterior_interior","mode":MODE,"units":"1 BU=1m; +X east +Y north +Z up; glTF Y-up",
 "target_height_m":TARGET_HEIGHT,"scale_from_v03":round(K,6),"not_surveyed":True,
 "height_evidence":"P01 low-wide proportion + interior official photos (double-height hall, high windows, steel trusses). 43.07m from earlier oral x2 conflicts with photos & EIA 2 floors; 22.0m is recommended design estimate, not measured. TARGET_HEIGHT parameterized.",
 "exterior":{"base_rx":BASE_RX,"base_ry":BASE_RY,"core_rx":CORE_RX,"core_ry":CORE_RY,"tilt_deg":ROOF_TILT_DEG,
   "base_wall_top":[round(BASE_CORNICE_Z0,3),round(BASE_CORNICE_Z1,3)],"fin_z":[round(FIN_Z0,3),round(FIN_Z1,3)],
   "slot_z":[round(SLOT_Z0,3),round(SLOT_SPLIT,3),round(SLOT_Z1,3)],"roof_deck_z":round(ROOF_DECK_Z,3),"parapet_coping_top":round(COPING_TOP,3),
   "clusters":N_CLUSTERS,"slats_per_cluster":len(SLAT_PX),"terracotta_slats":fin_total,"slots":N_CLUSTERS,
   "secondary_exits_local_deg":SEC_EXITS,"door_leaves":4,"white_background_tower_included":False},
 "interior":{"hall_rect_m":[2*HALL_HX,2*HALL_HY],"hall_clear_height_m":HALL_H,"court_m":[2*COURT_HX,2*COURT_HY],
   "red_apron_outer_m":[2*RED_HX,2*RED_HY],"wood_strips":30,"baskets":2,"bench_modules":18,"pendant_lamps":len(lamp_positions),
   "lamp_positions_local_xyz":lamp_positions,"truss_ys":truss_ys,"truss_panels_per_truss":panel_n,"interior_area_lights":len(ILIT_OBJS),
   "wood_strip_len_m":28,"court_lines_and_markings":"white court boundary, center line, red center circle/keys/apron, blue outer zone, 3pt arcs, FT circles"},
 "collections":{"Exterior":len(EXT_OBJS),"Interior":len(INT_OBJS),"SiteContext":len(SITE_OBJS),"Interior_Lights":len(ILIT_OBJS),"Rig":3},
 "glb_exports":{"all":"Exterior+Interior only; no SiteContext/Rig/Interior_Lights","exterior_only":"Exterior only","interior_only":"Interior only"},
}
(WORK/"scene_summary.json").write_text(json.dumps(summary,ensure_ascii=False,indent=2),encoding="utf-8")

def export_glb(path, objs, label):
    bpy.ops.object.select_all(action='DESELECT')
    for o in objs:
        try: o.select_set(True)
        except Exception: pass
    bpy.context.view_layer.objects.active=objs[0]
    bpy.ops.export_scene.gltf(filepath=str(path),export_format='GLB',use_selection=True,export_apply=True,export_yup=True,
                              export_materials='EXPORT',export_cameras=False,export_lights=False)
    log(f"exported {label}: {path.name} {path.stat().st_size/1048576:.2f}MB ({len(objs)} objs)")
if MODE=="final":
    bpy.ops.wm.save_as_mainfile(filepath=str(BLEND_PATH)); log(f"saved full blend {BLEND_PATH.stat().st_size/1048576:.2f}MB")
    export_glb(GLB_ALL, EXT_OBJS+INT_OBJS, "all(exterior+interior)")
    export_glb(GLB_EXT, EXT_OBJS, "exterior_only")
    export_glb(GLB_INT, INT_OBJS, "interior_only")

# -----------------------------------------------------------------------------
# 6. 视图切换与渲染（不写回）
# -----------------------------------------------------------------------------
def set_hidden(objs,hide):
    for o in objs:
        try: o.hide_render=hide
        except Exception: pass

def prepare_view(view):
    # 恢复所有建筑可见、内馆灯隐藏、太阳可见
    for o in EXT_OBJS+INT_OBJS: o.hide_render=False
    for o in ILIT_OBJS: o.hide_render=True
    for o in SITE_OBJS: o.hide_render=False
    sun_ob.hide_render=False
    scene.view_settings.exposure=-0.85
    if view=="field":
        scene.camera=cam_field
    elif view=="interior":
        for o in EXT_OBJS: o.hide_render=True
        for o in SITE_OBJS: o.hide_render=True
        for o in ILIT_OBJS: o.hide_render=False
        sun_ob.hide_render=True
        scene.camera=cam_int
        scene.view_settings.exposure=-0.20
    elif view=="cutaway":
        # 隐藏东南侧扇区外观壳体/格栅、屋顶东半，以及室内东墙；仅保留大地面/馆前铺装做底
        for o in EXT_OBJS+INT_OBJS:
            if o.get("cutaway_hide",0): o.hide_render=True
            elif "cut_angle_deg" in o and (-50.0 < float(o["cut_angle_deg"]) < 45.0): o.hide_render=True
        for o in SITE_OBJS:
            if not ("场外大地面" in o.name or "馆前浅灰铺装" in o.name): o.hide_render=True
        for o in ILIT_OBJS: o.hide_render=False
        sun_ob.hide_render=False
        scene.camera=cam_cut
        scene.view_settings.exposure=-0.75

def render(view,out_path):
    prepare_view(view); scene.render.resolution_x,scene.render.resolution_y=RES; scene.cycles.samples=SAMPLES; scene.render.filepath=str(out_path)
    log(f"render {view} {RES[0]}x{RES[1]} @{SAMPLES}spp -> {out_path}")
    bpy.ops.render.render(write_still=True); log(f"done {view}")

# 默认保存前：恢复外观视图状态（灯隐藏、全部可见），确保.blend是完整可编辑的
if MODE=="final":
    # 已在保存/导出前的完整状态；不再改写场景文件
    pass
if "field" in VIEWS: render("field",OUT_FIELD)
if "interior" in VIEWS: render("interior",OUT_INT)
if "cutaway" in VIEWS: render("cutaway",OUT_CUT)
log("ALL DONE")
