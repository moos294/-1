--[[
================================================================================
  玫瑰花脚本 BY-NICE · 点对点建造  v3.12.2（纯白主题）
  -----------------------------------------------------------------------------
  按用户方案：一个「建造」标签页，点对点连成线（两点一线）。

  功能：
   · 拾取坐标：点一下按钮进入拾取，之后在世界里左键点一下 = 记录一个点，
     再点一下 = 连成线；再点按钮 = 退出拾取
   · 实时预览：世界坐标处画半透明幽灵方块；改任何参数自动刷新
   · 生成：把预览的同一批方块真正建出来（位置 = 预览位置）
   · 预览移动：X / Y / Z 偏移 + 移动数值（每点一次 +的步长，默认 0）
   · 清除预览 / 清除生成
   · 边框模式 / 实心模式（实心需开「闭合」且 >=3 点才填内部）
   · 右上角：设置 / 最小化(缩成小图标, 点它还原) / 关闭 X

  几何核心移植自参考脚本 LINE：polyFrame / edgeFrames3 / miterExtents /
  addRod / fillPolygon / buildChain，miter 斜接让转角不突出、杆沿边重叠消缝。
  建造管线：Y=5000+4i 高空暂存 → 按 Y 匹配 → ScalingTool 缩放定位。
================================================================================
]]

local Players   = game:GetService("Players")
local RS        = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")
local UIS       = game:GetService("UserInputService")

local LP = Players.LocalPlayer
local PG = LP:WaitForChild("PlayerGui")
local CG = game:GetService("CoreGui")

local RUNTIME = { alive = true }
local GUI_NAME = "BAFT_P2P_v1"

local function scriptEnv()
    if type(getgenv) == "function" then
        local ok, e = pcall(getgenv)
        if ok and type(e) == "table" then return e end
    end
    return _G
end
local ENV = scriptEnv()
if type(ENV.__BAFT_P2P_CLEANUP) == "function" then pcall(ENV.__BAFT_P2P_CLEANUP) end

-- 单实例守卫
pcall(function()
    local a=PG:FindFirstChild(GUI_NAME); if a then a:Destroy() end
    local b=CG:FindFirstChild(GUI_NAME); if b then b:Destroy() end
    local p=Workspace:FindFirstChild("BAFT_P2P_Preview"); if p then p:Destroy() end
end)

local clamp = math.clamp or function(v,a,b) return math.max(a,math.min(b,v)) end
local typeof = typeof or function(x) return type(x) end

local setStatus = function() end  -- UI 建好后重定义

-- ============================================================
-- 配置 / 状态
-- ============================================================
local CFG = {
    RES_Y=5000, RES_STEP=4, PLACE_CONC=40, SCALE_CONC=40, GEN_WAIT=25,
    PREVIEW_CAP=3000,
    thickness=0.5, depth=1, taper=0, maxSeg=20,  -- 粗细默认 0.5
    closed=false, mode="hollow",                 -- hollow=边框 / solid=实心
    blockName="PlasticBlock",
    color=Color3.fromRGB(130,200,255),
    offset=Vector3.new(0,0,0),                   -- 预览移动偏移（局部，生成共用）
    moveStep=0,                                  -- 移动数值（默认 0）

    -- ===== 第二阶段：通用几何 / 优化设置 =====
    borderMaxSeg=20,        -- 边框单段最大长度（自动按总长算段数）
    fillMaxLen=200,         -- 内部填充块最大长度（分层填充用长条，默认放宽以减少零件）
    fillMinSize=1,          -- 内部填充块最小尺寸（小于此值的碎片丢弃）
    autoMerge=true,         -- 自动合并相邻填充矩形
    preferLarge=true,       -- 优先大块填充
    boundaryCheck=true,     -- 边界检测（矩形越界校验）
    cornerOpt=true,         -- 尖角优化（角部二次细分，仅 greedy 回退用）
    optimizeFill=true,      -- true=水平分层填充（活动算法）；false=旧算法
    fillAlgo="layered",     -- layered=水平分层 / greedy=旧贪心矩形（对照）
    cornerMiterCap=0.8,     -- 边框斜接延长上限（× 半宽），抑制尖角外突
    edgeAlign=true,         -- 边缘贴合：沿每条边生成与边框平行的贴合条，盖住斜边分层锯齿
    seamBridge=false,       -- v3.10.6：表面统一方向后两侧自然对接；true=启用沿公共边的接缝脊（旧补缝方案）
    lastStats={},           -- 最近一次 toBlocks 的统计
    -- 工具栏状态挂在 CFG 上，避免新增顶层 local 触发 Lua 200 变量上限
    toolkit={ui={},modules={},fn={},tab=nil,body=nil,combo=nil,
             comboTab=nil,comboBody=nil},
}

local minimized=false       -- 最小化状态（临时线预览也要用）

local LINE = {
    points = {},      -- 世界坐标点（顺序 = 连线顺序）
    picking = false,
    -- v3.10.1：本页独立的实心模式（形状工厂那套填充核心），不与其他标签页共享
    solid = CFG.mode=="solid",
    closed = CFG.closed,
    hull = false,     -- 外轮廓(乱点)重排：实心时先求凸包再填充
}

-- 标签页2：方块选定点对点
-- 点一下游戏里的方块 → 取方块中心作为一个点；再点一个方块 → 形成点对点连线。
-- 与「建造」页共用 CFG / 填充算法 / 预览 / 生成，但点位独立，互不干扰。
local BLOCK_PICK = {
    points = {},      -- 方块中心的世界坐标点（与 models 一一对应）
    models = {},      -- 对应的方块 Model
    map = {},         -- Model → 索引（快速判重 / 取消）
    active = false,   -- 是否处于「点选方块」模式
    conn = nil,       -- 输入连接
    hover = nil,      -- SelectionBox 高亮
    downPos = nil,    -- 按下位置（区分点击与拖镜头）
    downPart = nil,
    -- v3.10.1：本页独立的实心模式，与「建造」页互不干扰
    solid = CFG.mode=="solid",
    closed = CFG.closed,
    hull = false,
}
local activeTab = "build"   -- "home" = 主页；"build" = 建造页；"block" = 方块选定点对点页；"tools" = 工具栏；"combo" = 工具结合版
local BP_UI   -- 标签页2 UI 引用（在 do 块里填充）
-- 标签页3：工具栏状态见 CFG.toolkit（不新增顶层 local）
-- 标签页5：工具结合版状态见 CFG.toolkit.combo（不新增顶层 local）

-- 方块列表（Data 里的真实名字）
local BLOCK_LIST={"PlasticBlock","WoodBlock","StoneBlock","MetalBlock","GlassBlock",
                  "NeonBlock","GoldBlock","TitaniumBlock","CaneBlock","BouncyBlock"}
local BLOCK_LABEL={"塑料","木头","石头","金属","玻璃","霓虹","金子","钛金","甘蔗","弹力"}
local blockIdx=1

-- 主题（默认「靛蓝」：纯白主题下的明亮蓝紫主色）
local THEMES={
    {name="靛蓝",pri=Color3.fromRGB(79,70,229),sec=Color3.fromRGB(99,102,241),acc=Color3.fromRGB(224,231,255)},
    {name="天蓝",pri=Color3.fromRGB(14,165,233),sec=Color3.fromRGB(56,189,248),acc=Color3.fromRGB(224,242,254)},
    {name="翠绿",pri=Color3.fromRGB(16,185,129),sec=Color3.fromRGB(52,211,153),acc=Color3.fromRGB(209,250,229)},
    {name="橙金",pri=Color3.fromRGB(245,158,11),sec=Color3.fromRGB(251,191,36),acc=Color3.fromRGB(254,243,199)},
    {name="紫罗兰",pri=Color3.fromRGB(139,92,246),sec=Color3.fromRGB(167,139,250),acc=Color3.fromRGB(237,233,254)},
}
local themeIdx=1
local T=THEMES[1]

-- ============================================================
-- UI 皮肤 / 缩放（v2.9 纯白主题）
-- 白底 + 1px 浅灰描边 + 极轻阴影近似；新样式统一挂 CFG.ui
-- ============================================================
CFG.ui={}
CFG.ui.scale=0.9
CFG.ui.win=Color3.fromRGB(255,255,255)
CFG.ui.panel=Color3.fromRGB(248,249,250)
CFG.ui.card=Color3.fromRGB(255,255,255)
CFG.ui.card2=Color3.fromRGB(247,249,252)
CFG.ui.input=Color3.fromRGB(249,250,251)
CFG.ui.line=Color3.fromRGB(229,231,235)
CFG.ui.lineSoft=Color3.fromRGB(247,249,252)
CFG.ui.text=Color3.fromRGB(17,24,39)
CFG.ui.text2=Color3.fromRGB(55,65,81)
CFG.ui.muted=Color3.fromRGB(107,114,128)
CFG.ui.faint=Color3.fromRGB(156,163,175)
CFG.ui.tabBg=Color3.fromRGB(247,249,252)
CFG.ui.danger=Color3.fromRGB(239,68,68)
CFG.ui.dangerBg=Color3.fromRGB(254,242,242)
CFG.ui.ok=Color3.fromRGB(5,150,105)
CFG.ui.okBg=Color3.fromRGB(236,253,245)
CFG.ui.soft=Color3.fromRGB(238,242,255)
CFG.ui.scaleBtns={}
CFG.ui.syncFns={}
-- 按亮度自动选前景色（亮底深字 / 暗底白字）
CFG.ui.lum=function(c)
    if not c then return 1 end
    return 0.299*c.R+0.587*c.G+0.114*c.B
end
CFG.ui.fgFor=function(bg)
    if CFG.ui.lum(bg)>0.62 then return CFG.ui.text2 end
    return Color3.new(1,1,1)
end
-- 向白色混合（a 越大越浅），用于主色的浅底选中态
CFG.ui.tint=function(c,a)
    if not c then return CFG.ui.card2 end
    return Color3.new(c.R+(1-c.R)*a,c.G+(1-c.G)*a,c.B+(1-c.B)*a)
end
-- 轻微压暗（悬停用；白底也能看出变化）
CFG.ui.shade=function(c,a)
    if not c then return CFG.ui.card2 end
    local k=1-(tonumber(a) or 0.06)
    return Color3.new(c.R*k,c.G*k,c.B*k)
end
CFG.ui.tabStyle=function(tab,on)
    if not tab then return end
    tab.BackgroundColor3=on and T.pri or CFG.ui.tabBg
    tab.TextColor3=on and Color3.new(1,1,1) or CFG.ui.muted
    local st=tab:FindFirstChildOfClass("UIStroke")
    if st then
        st.Color=on and Color3.new(1,1,1) or CFG.ui.line
        st.Transparency=on and 0.55 or 0.25
    end
end
CFG.ui.setScale=function(v)
    v=tonumber(v) or 0.9
    if v<0.6 then v=0.6 end
    if v>1.5 then v=1.5 end
    CFG.ui.scale=v
    if CFG.ui.winScale then CFG.ui.winScale.Scale=v end
    if CFG.ui.miniScale then CFG.ui.miniScale.Scale=v end
    local pct=math.floor(v*100+0.5)
    if CFG.ui.scaleLbl then
        CFG.ui.scaleLbl.Text=string.format("界面缩放  %d%%",pct)
    end
    if CFG.ui.topScaleLbl then
        CFG.ui.topScaleLbl.Text=tostring(pct).."%"
    end
    for _,it in ipairs(CFG.ui.scaleBtns) do
        local on=math.abs(it.v-v)<0.001
        it.btn.BackgroundColor3=on and T.pri or CFG.ui.card2
        it.btn.TextColor3=on and Color3.new(1,1,1) or CFG.ui.text2
        local st=it.btn:FindFirstChildOfClass("UIStroke")
        if st then st.Color=on and Color3.new(1,1,1) or CFG.ui.line; st.Transparency=on and 0.5 or 0.2 end
    end
end

-- ============================================================
-- 工具函数
-- ============================================================
local function corner(p,r) local c=Instance.new("UICorner") c.CornerRadius=UDim.new(0,r) c.Parent=p return c end
local function stroke(p,col,t,tr) local s=Instance.new("UIStroke") s.Color=col s.Thickness=t s.Transparency=tr or 0 s.ApplyStrokeMode=Enum.ApplyStrokeMode.Border s.Parent=p return s end
local function grad(p,seq,rot) local g=Instance.new("UIGradient") g.Color=seq g.Rotation=rot or 0 g.Parent=p return g end
local function tw(o,t,props) pcall(function() TweenService:Create(o,TweenInfo.new(t,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),props):Play() end) end
-- VX 视觉层辅助（圆角/描边；供后置 IIFE 使用）
CFG.ui.vxCorner=function(p,r) local c=Instance.new("UICorner") c.CornerRadius=UDim.new(0,r) c.Parent=p return c end
CFG.ui.vxStroke=function(p,col,t,tr) local s=Instance.new("UIStroke") s.Color=col s.Thickness=t s.Transparency=tr or 0 s.Parent=p return s end

local function equipTool(name)
    local ch=LP.Character
    if not ch then return nil end
    local hum=ch:FindFirstChildOfClass("Humanoid")
    if not hum then return nil end
    local equipped=ch:FindFirstChild(name)
    if equipped and equipped:IsA("Tool") and equipped:FindFirstChild("RF") then return equipped end
    local bp=LP:FindFirstChild("Backpack")
    local tool=bp and bp:FindFirstChild(name)
    if not tool then return nil end
    pcall(function() hum:EquipTool(tool) end)
    task.wait(0.2)
    local now=ch:FindFirstChild(name)
    if now and now:IsA("Tool") then return now end
    return tool
end

local function getRF(name)
    local tool=equipTool(name)
    if not tool then return nil end
    local rf=tool:FindFirstChild("RF")
    if rf and rf:IsA("RemoteFunction") then return rf end
    return nil
end

-- 抹子工具（TrowelTool）的服务器接口叫 OperationRF，不叫 RF
local function getTrowelRF()
    -- 方块衔接工具 Rotate 回退需要原版 TrowelTool 的真 OperationRF。
    local function isReplica(t)
        if not t then return false end
        local ok,v=pcall(function() return t:GetAttribute("BAFT_Trowel_Replica") end)
        if ok and v==true then return true end
        local ok2,v2=pcall(function() return t:GetAttribute("BAFT_Trowel_Improved") end)
        return ok2 and v2==true
    end
    local ch=LP and LP.Character
    local bp=LP and LP:FindFirstChild("Backpack")
    local tool=ch and ch:FindFirstChild("TrowelTool")
    if not (tool and tool:IsA("Tool")) then tool=bp and bp:FindFirstChild("TrowelTool") end
    if not (tool and tool:IsA("Tool")) then return nil end
    if isReplica(tool) then return nil end
    if tool.Parent~=ch then
        local hum=ch and ch:FindFirstChildOfClass("Humanoid")
        if hum then pcall(function() hum:EquipTool(tool) end) end
    end
    local rf=tool:FindFirstChild("OperationRF")
    if rf and rf:IsA("RemoteFunction") then return rf end
    return nil
end

local function getBlockID(name)
    local ok,BD=pcall(LP.WaitForChild,LP,"Data",3)
    if not ok or not BD then return nil end
    local d=BD:FindFirstChild(name)
    if d then return d.Value end
    return nil
end

local function playerBlockFolder()
    local bf=Workspace:FindFirstChild("Blocks")
    return bf and bf:FindFirstChild(LP.Name) or nil
end

-- ============================================================
-- 方块解析（移植自 ContourFill.lua）
--   用于标签页2：把鼠标命中的零件解析成「属于玩家的方块 Model」。
--   先走游戏自己的 GetBlockInfo（会校验归属），失败再退化成结构判断。
-- ============================================================
local GetBlockInfo
do
    local ok,mod=pcall(function() return require(RS.Scripts.GetBlockInfo) end)
    if ok and type(mod)=="function" then GetBlockInfo=mod end
end

local blockRootCache=nil
local function getBlockRoot()
    if blockRootCache and blockRootCache.Parent then return blockRootCache end
    blockRootCache=Workspace:FindFirstChild("Blocks")
    return blockRootCache
end

local function inBlockTree(inst)
    local root=getBlockRoot()
    return root~=nil and inst:IsDescendantOf(root)
end

local function resolveBlock(target)
    if not target or not target.Parent then return nil end
    if GetBlockInfo then
        local ok,model,_src,mine=pcall(GetBlockInfo,target,LP)
        if ok then
            if mine and model then return model end
            if mine==false then return nil end
            if mine==nil and model and model:IsA("Model") and inBlockTree(model) then return model end
        end
    end
    local node=target
    for _=1,8 do
        if not node or node==Workspace then break end
        if node:IsA("Model") and node.PrimaryPart and inBlockTree(node) then return node end
        node=node.Parent
    end
    return nil
end

-- 方块中心点（世界坐标）= PrimaryPart 的 CFrame.Position
local function blockCenterPoint(model)
    if not model then return nil end
    local pp=model.PrimaryPart
    if not pp then return nil end
    local ok,cf=pcall(function() return pp.CFrame end)
    if ok and cf and cf.Position then return cf.Position end
    return nil
end

local function parallelFor(total,conc,fn,onProgress)
    if total<=0 then return true end
    conc=clamp(math.floor(conc),1,total)
    local idx,done=1,0
    for _=1,conc do
        task.spawn(function()
            while RUNTIME.alive do
                local i=idx; if i>total then return end; idx=idx+1
                pcall(fn,i)
                done=done+1
                if onProgress then onProgress(done) end
            end
        end)
    end
    local deadline=os.clock()+600
    while RUNTIME.alive and idx<=total and os.clock()<deadline do task.wait(0.05) end
    local settle=os.clock()+60
    while RUNTIME.alive and done<total and os.clock()<settle do task.wait(0.05) end
    return done>=total
end

-- ============================================================
-- 几何核心（移植自参考 LINE）
--   方块条目: { name, pos, size, cf, color }
-- ============================================================
local function polyFrame(pts)
    local n=#pts
    if n<3 then return nil end
    local c=Vector3.zero
    for _,p in ipairs(pts) do c=c+p end
    c=c/n
    local normal=Vector3.zero
    for i=1,n do
        local a,b=pts[i],pts[i%n+1]
        local cand=(a-c):Cross(b-c)
        if cand.Magnitude>normal.Magnitude then normal=cand end
    end
    if normal.Magnitude<1e-6 then return nil end
    normal=normal.Unit
    local up=Vector3.new(0,1,0)
    if math.abs(normal:Dot(up))>0.999 then up=Vector3.new(0,0,1) end
    local u=up:Cross(normal)
    if u.Magnitude<1e-6 then return nil end
    u=u.Unit
    local v=normal:Cross(u).Unit
    return c,normal,u,v
end

local function edgeFrames3(pts,normal)
    local n=#pts
    -- 外法线统一用 d × normal；绕向只影响整条链朝里/朝外，miter 计算自洽。
    local frames={}
    for i=1,n do
        local a,b=pts[i],pts[i%n+1]
        local d=b-a
        local len=d.Magnitude
        if len>1e-6 then
            d=d/len
            -- 外法线：统一用 d × normal（绕向只影响整条链朝里/朝外，miter 自洽）
            local out=d:Cross(normal)
            if out.Magnitude<1e-6 then out=normal:Cross(d) end
            out=out.Unit
            frames[i]={a=a,b=b,d=d,out=out,len=len}
        end
    end
    return frames
end

-- miter：算每条边两端要延长多少，外角才精确相接
local function miterExtents(frames,w,closed)
    local n=#frames
    local extStart,extEnd={},{}
    if n<2 then return extStart,extEnd end
    local first,last=1,n
    if not closed then first,last=2,n-1 end
    for i=first,last do
        local iPrev=(i==1) and n or (i-1)
        local fPrev,fNext=frames[iPrev],frames[i]
        if fPrev and fNext then
            local cr=fPrev.d:Cross(fNext.d)
            local crLen2=cr:Dot(cr)
            if crLen2>1e-8 then
                local r=(fNext.out-fPrev.out)*w
                local a=(r:Cross(fNext.d)):Dot(cr)/crLen2
                local b=((fPrev.d*a)-r):Dot(fNext.d)
                -- 限制斜接延长：尖角处 miter 外顶点会伸出轮廓很远，
                -- 用封顶值把外突压住；内部由分层填充补齐，不留空洞。
                local cap=w*math.max(0.1,tonumber(CFG.cornerMiterCap) or 0.8)
                a=clamp(a,0,cap)
                b=clamp(b,-cap,0)
                extEnd[iPrev]=a
                extStart[i]=-b
            end
        end
    end
    return extStart,extEnd
end

-- 一条边 = 一个拉长方块（两端按 miter 延长，太长切段）
local function addRod(A,B,th,color,blockName,out,extA,extB)
    local d=B-A
    local len=d.Magnitude
    if len<1e-4 then return 0 end
    local dir=d/len
    extA=extA or 0
    extB=extB or 0
    local total=len+extA+extB
    local back=-dir
    local up=Vector3.new(0,1,0)
    if math.abs(dir:Dot(up))>0.999 then up=Vector3.new(0,0,1) end
    local right=up:Cross(back)
    if right.Magnitude<1e-6 then right=Vector3.new(1,0,0) end
    right=right.Unit
    local realUp=back:Cross(right).Unit
    -- 每段长度严格不超过 borderMaxSeg；总长自动算段数（默认 20）
    local maxSeg=math.max(0.5, tonumber(CFG.borderMaxSeg) or CFG.maxSeg or 20)
    local n=math.max(1,math.ceil(total/maxSeg))
    local segLen=total/n
    for k=0,n-1 do
        local pos=A+dir*((k+0.5)*segLen-extA)
        out[#out+1]={
            name=blockName, pos=pos, size=Vector3.new(th,th,segLen),
            color=color, cf=CFrame.fromMatrix(pos,right,realUp,back),
        }
    end
    return n
end

-- 2D 多边形逐边内缩，得到核心区（实心填充用）
local function shrinkPolygon(poly,band,inwardOf)
    local out=poly
    local n=#poly
    for i=1,n do
        local a,b=poly[i],poly[i%n+1]
        local dx,dy=b.x-a.x,b.y-a.y
        local len=math.sqrt(dx*dx+dy*dy)
        if len>=1e-9 then
            dx,dy=dx/len,dy/len
            local ix,iy=inwardOf(i,dx,dy)
            local clipped={}
            local m=#out
            if m==0 then break end
            for k=1,m do
                local p,q=out[k],out[(k%m)+1]
                local dp=(p.x-a.x)*ix+(p.y-a.y)*iy-band
                local dq=(q.x-a.x)*ix+(q.y-a.y)*iy-band
                if dp>=0 then clipped[#clipped+1]=p end
                if (dp>=0)~=(dq>=0) then
                    local t=dp/(dp-dq)
                    clipped[#clipped+1]={x=p.x+(q.x-p.x)*t,y=p.y+(q.y-p.y)*t}
                end
            end
            out=clipped
            if #out<3 then break end
        end
    end
    return out
end

-- 实心填充：边缘带（带角度长方形）+ 内缩核心粗板
local function fillPolygon(pts,th,depth,taper,color,blockName,out)
    local n=#pts
    if n<3 then return 0 end
    local c,normal,u,v=polyFrame(pts)
    if not c then return 0 end
    local poly={}
    for _,p in ipairs(pts) do
        local d=p-c
        poly[#poly+1]={x=d:Dot(u),y=d:Dot(v)}
    end
    local step=th
    local count=0
    local taperRate=clamp((tonumber(taper) or 0)/100,0,1)
    local band=math.max(th*2,step*2)
    for layer=0,depth-1 do
        local scale=1-taperRate*(layer/math.max(depth-1,1))
        if scale<0 then scale=0 end
        local polyL={}
        for i,q in ipairs(poly) do polyL[i]={x=q.x*scale,y=q.y*scale} end
        local area=0
        local m=#polyL
        for i=1,m do
            local p,q=polyL[i],polyL[i%m+1]
            area=area+(p.x*q.y-q.x*p.y)
        end
        local ccw=area>=0
        local function inwardOf(_,dx,dy)
            if ccw then return -dy,dx end
            return dy,-dx
        end
        -- ① 边缘带
        for i=1,m do
            local a,b=polyL[i],polyL[i%m+1]
            local dx,dy=b.x-a.x,b.y-a.y
            local len=math.sqrt(dx*dx+dy*dy)
            if len>1e-6 then
                dx,dy=dx/len,dy/len
                local ix,iy=inwardOf(i,dx,dy)
                local cnt=math.max(1,math.floor(len/math.max(th*1.5,0.4)))
                local segL=len/cnt
                for k=0,cnt-1 do
                    local t=(k+0.5)*segL
                    local local2=c+u*(a.x+dx*t)+v*(a.y+dy*t)
                    local inward3=u*ix+v*iy
                    local pos=local2+inward3*(band*0.5)
                    local right3=u*dx+v*dy
                    out[#out+1]={
                        name=blockName, pos=pos, size=Vector3.new(segL*1.04,band,step),
                        color=color, cf=CFrame.fromMatrix(pos,right3,inward3,normal),
                    }
                    count=count+1
                end
            end
        end
        -- ② 核心粗板
        local core=shrinkPolygon(polyL,band,inwardOf)
        if #core>=3 then
            local cminY,cmaxY=math.huge,-math.huge
            for _,q in ipairs(core) do if q.y<cminY then cminY=q.y end if q.y>cmaxY then cmaxY=q.y end end
            local coreStep=step*2
            local y=cminY+coreStep*0.5
            while y<=cmaxY do
                local xs={}
                for i=1,#core do
                    local a,b=core[i],core[i%#core+1]
                    if (a.y<=y and b.y>y) or (b.y<=y and a.y>y) then
                        local t=(y-a.y)/(b.y-a.y)
                        xs[#xs+1]=a.x+t*(b.x-a.x)
                    end
                end
                table.sort(xs)
                for i=1,#xs-1,2 do
                    local x0,x1=xs[i],xs[i+1]
                    local len=x1-x0
                    if len>=coreStep*0.4 then
                        local mid=(x0+x1)*0.5
                        local pos=c+u*mid+v*y+normal*(layer*step+step*0.5)
                        out[#out+1]={
                            name=blockName, pos=pos, size=Vector3.new(len,coreStep,step),
                            color=color, cf=CFrame.fromMatrix(pos,u,v,normal),
                        }
                        count=count+1
                    end
                end
                y=y+coreStep
            end
        end
    end
    return count
end

-- ============================================================
-- 通用动态几何填充（第二阶段）
--   不依赖固定形状 / 坐标 / 角度 / 粗细：
--   Newell 最佳拟合平面 → 方向自适应基 → 自适应体素化 → 贪心最大矩形
--   → 相邻矩形贪心合并 → 尖角二次细分 → 边界校验与统计
--   旧的 fillPolygon 完整保留，仅用于「优化前」对比统计。
-- ============================================================

-- Newell 法求任意（含非平面）点集的最佳拟合法向，比单一叉积稳健
local function newellNormal(pts)
    local nx,ny,nz=0,0,0
    local n=#pts
    for i=1,n do
        local a,b=pts[i],pts[i%n+1]
        nx=nx+(a.Y-b.Y)*(a.Z+b.Z)
        ny=ny+(a.Z-b.Z)*(a.X+b.X)
        nz=nz+(a.X-b.X)*(a.Y+b.Y)
    end
    local L=math.sqrt(nx*nx+ny*ny+nz*nz)
    if L<1e-9 then return nil end
    return Vector3.new(nx/L,ny/L,nz/L)
end

-- 自适应坐标系：u 取「投影后最长边」方向（狭长图形沿长轴切大块）
local function bestFitFrame(pts)
    local n=#pts
    if n<3 then return nil end
    local c=Vector3.zero
    for _,p in ipairs(pts) do c=c+p end
    c=c/n
    local normal=newellNormal(pts)
    if not normal then local okc,okn=polyFrame(pts); normal=okn end
    if not normal then return nil end
    local bestU,bestL=nil,-1
    for i=1,n do
        local d=pts[i%n+1]-pts[i]
        d=d-normal*(d:Dot(normal))
        local L=d.Magnitude
        if L>bestL then bestL=L; bestU=d end
    end
    if not bestU or bestU.Magnitude<1e-6 then
        local up=Vector3.new(0,1,0)
        if math.abs(normal:Dot(up))>0.999 then up=Vector3.new(0,0,1) end
        bestU=up:Cross(normal)
    end
    local u=bestU.Unit
    local v=normal:Cross(u).Unit
    return c,normal,u,v
end

-- v3.10.6 统一填充方位：v=世界"上"投影到该面（分层向上），
-- u=v×normal（横条方向）。所有面/三角片共用同一世界参照方向，
-- 公共边处两侧方块朝向一致 → 自然对接。退化时回退到面内任一方向。
local function unifiedFrame(normal)
    local up=Vector3.new(0,1,0)
    local v=up-normal*(up:Dot(normal))
    if v.Magnitude<0.1 then
        local z=Vector3.new(0,0,1)
        v=z-normal*(z:Dot(normal))
    end
    if v.Magnitude<1e-6 then return nil end
    v=v.Unit
    local u=v:Cross(normal).Unit   -- u×v=normal，满足 CFrame.fromMatrix 右手系
    return u,v
end

-- 2D 点在多边形内（射线法）
local function pointInPoly(x,y,poly)
    local inside=false
    local n=#poly
    for i=1,n do
        local a=poly[i]; local b=poly[i%n+1]
        if (a.y>y)~=(b.y>y) then
            local xin=a.x+(y-a.y)*(b.x-a.x)/(b.y-a.y)
            if x<xin then inside=not inside end
        end
    end
    return inside
end

-- 点到多边形边界的最短距离（2D）
local function distToEdges(x,y,poly)
    local best=math.huge
    local n=#poly
    for i=1,n do
        local a=poly[i]; local b=poly[i%n+1]
        local dx,dy=b.x-a.x,b.y-a.y
        local L2=dx*dx+dy*dy
        local t=0
        if L2>1e-12 then t=clamp(((x-a.x)*dx+(y-a.y)*dy)/L2,0,1) end
        local px=a.x+dx*t; local py=a.y+dy*t
        local d=math.sqrt((x-px)^2+(y-py)^2)
        if d<best then best=d end
    end
    return best
end

local function pointInsideTol(x,y,poly,tol)
    if pointInPoly(x,y,poly) then return true end
    return distToEdges(x,y,poly)<=(tol or 0)
end

-- 矩形是否完全在多边形内（真实角点 + 边中点采样）
local function rectInsidePoly(r,poly,tol)
    local w=r.x1-r.x0; local h=r.y1-r.y0
    local xs={r.x0,r.x0+w*0.5,r.x1}
    local ys={r.y0,r.y0+h*0.5,r.y1}
    for _,x in ipairs(xs) do
        for _,y in ipairs(ys) do
            if not pointInsideTol(x,y,poly,tol or 0.02) then return false end
        end
    end
    return true
end

-- 两块矩形能否合并成一块更大的矩形
local function unionRect(a,b)
    local e=1e-6
    if math.abs(a.y0-b.y0)<e and math.abs(a.y1-b.y1)<e then
        if (b.x0<=a.x1+e) and (a.x0<=b.x1+e) then
            return {x0=math.min(a.x0,b.x0),x1=math.max(a.x1,b.x1),y0=a.y0,y1=a.y1}
        end
    end
    if math.abs(a.x0-b.x0)<e and math.abs(a.x1-b.x1)<e then
        if (b.y0<=a.y1+e) and (a.y0<=b.y1+e) then
            return {x0=a.x0,x1=a.x1,y0=math.min(a.y0,b.y0),y1=math.max(a.y1,b.y1)}
        end
    end
    return nil
end

-- 按最大长度拆分矩形（只沿超长轴拆，尽量少块）
local function emitSplitRect(x0,y0,x1,y1,maxLen,rects)
    local w=x1-x0; local h=y1-y0
    local nx=math.max(1,math.ceil(w/maxLen))
    local ny=math.max(1,math.ceil(h/maxLen))
    for j=0,ny-1 do
        for i=0,nx-1 do
            rects[#rects+1]={
                x0=x0+w*i/nx, x1=x0+w*(i+1)/nx,
                y0=y0+h*j/ny, y1=y0+h*(j+1)/ny,
            }
        end
    end
end

-- 贪心矩形合并（Greedy Rectangle Merging），迭代到不动点
local function mergeRects(rects,poly)
    local changed=true; local guard=0
    while changed and guard<300 do
        changed=false; guard=guard+1
        local n=#rects
        local i=1
        while i<=n do
            local j=i+1
            while j<=n do
                local uni=unionRect(rects[i],rects[j])
                if uni and rectInsidePoly(uni,poly,0.02) then
                    rects[i]=uni
                    table.remove(rects,j)
                    n=n-1; changed=true
                else
                    j=j+1
                end
            end
            i=i+1
        end
    end
end

-- 自适应体素化 → 贪心最大矩形分解
local function decompose(poly,cell,maxLen,minSize,preferLarge,doMerge,boundaryCheck)
    local minx,miny,maxx,maxy=math.huge,math.huge,-math.huge,-math.huge
    for _,p in ipairs(poly) do
        if p.x<minx then minx=p.x end; if p.x>maxx then maxx=p.x end
        if p.y<miny then miny=p.y end; if p.y>maxy then maxy=p.y end
    end
    local w=maxx-minx; local h=maxy-miny
    if w<=0 or h<=0 then return {},cell end
    local nx=math.max(1,math.ceil(w/cell))
    local ny=math.max(1,math.ceil(h/cell))
    local MAXCELLS=12000                      -- 性能上限：动态放粗体素
    if nx*ny>MAXCELLS then
        local s=math.sqrt((nx*ny)/MAXCELLS)
        nx=math.max(1,math.floor(nx/s)); ny=math.max(1,math.floor(ny/s))
        cell=math.max(w/nx,h/ny)
    end
    local grid,used={},{}
    for j=1,ny do
        grid[j]={}; used[j]={}
        for i=1,nx do
            local x=minx+(i-0.5)*cell
            local y=miny+(j-0.5)*cell
            local inside=pointInPoly(x,y,poly)
            if inside and boundaryCheck then
                -- 四角都在多边形内才算实心格：由这些格组成的矩形天然不溢出，
                -- 无需事后内缩（内缩会吞掉大量面积、制造缝隙）
                local h=cell*0.5
                inside=pointInPoly(x-h,y-h,poly) and pointInPoly(x+h,y-h,poly)
                   and pointInPoly(x-h,y+h,poly) and pointInPoly(x+h,y+h,poly)
            end
            grid[j][i]=inside; used[j][i]=false
        end
    end
    local rects={}
    while true do
        local best=nil; local bestArea=0
        for j=1,ny do
            local i=1
            while i<=nx do
                if grid[j][i] and not used[j][i] then
                    local i0=i
                    while i<=nx and grid[j][i] and not used[j][i] do i=i+1 end
                    local i1=i-1
                    local j1=j
                    while j1+1<=ny do
                        local ok=true
                        for ii=i0,i1 do
                            if not (grid[j1+1][ii] and not used[j1+1][ii]) then ok=false; break end
                        end
                        if not ok then break end
                        j1=j1+1
                    end
                    local area=(i1-i0+1)*(j1-j+1)
                    if preferLarge then
                        if area>bestArea then bestArea=area; best={i0=i0,i1=i1,j0=j,j1=j1} end
                    elseif not best then
                        best={i0=i0,i1=i1,j0=j,j1=j1}
                    end
                else
                    i=i+1
                end
            end
        end
        if not best then break end
        for jj=best.j0,best.j1 do for ii=best.i0,best.i1 do used[jj][ii]=true end end
        emitSplitRect(minx+(best.i0-1)*cell, miny+(best.j0-1)*cell,
                      minx+best.i1*cell,       miny+best.j1*cell, maxLen, rects)
    end
    if doMerge then mergeRects(rects,poly) end
    local keep={}
    local minDim=math.min(minSize*0.5,cell*0.9)   -- 小图形用细体素时保留单格矩形
    for _,r in ipairs(rects) do
        if (r.x1-r.x0)>=minDim and (r.y1-r.y0)>=minDim then keep[#keep+1]=r end
    end
    return keep,cell                              -- 返回实际使用（可能被放粗）的体素尺寸
end

-- 把矩形向内微调，直到四角都在多边形内（杜绝边界溢出）
local function clampRectInside(r,poly,cell)
    if rectInsidePoly(r,poly,0.02) then return r end
    local step=cell*0.1
    local maxInset=cell*0.65
    local inset=step
    while inset<=maxInset do
        local t={x0=r.x0+inset,x1=r.x1-inset,y0=r.y0+inset,y1=r.y1-inset}
        if t.x1>t.x0 and t.y1>t.y0 and rectInsidePoly(t,poly,0.02) then return t end
        inset=inset+step
    end
    return r
end

-- 尖角优化：只在「尖角顶点」附近，用少量细块补上未覆盖的内缩缝隙
local function addCornerDetails(poly,cell,minSize,maxLen,rects)
    local n=#poly
    local sub=cell*0.7
    local totalAdded=0
    for idx=1,n do
        -- 只处理内角 < 100° 的尖角
        local prev=poly[(idx-2)%n+1]; local cur=poly[idx]; local nxt=poly[idx%n+1]
        local ax,ay=prev.x-cur.x,prev.y-cur.y
        local bx,by=nxt.x-cur.x,nxt.y-cur.y
        local la=math.sqrt(ax*ax+ay*ay); local lb=math.sqrt(bx*bx+by*by)
        if la>1e-9 and lb>1e-9 then
            local cva=clamp((ax*bx+ay*by)/(la*lb),-1,1)
            if math.acos(cva)<math.rad(100) then
                local perVertex=0
                for dj=-1,1 do
                    for di=-1,1 do
                        local x=cur.x+(di+0.5)*sub
                        local y=cur.y+(dj+0.5)*sub
                        if pointInPoly(x,y,poly) and distToEdges(x,y,poly)>=sub*0.15 then
                            local covered=false
                            for _,r in ipairs(rects) do
                                if x>=r.x0-1e-6 and x<=r.x1+1e-6 and y>=r.y0-1e-6 and y<=r.y1+1e-6 then
                                    covered=true; break
                                end
                            end
                            if not covered and perVertex<6 and totalAdded<24 then
                                perVertex=perVertex+1; totalAdded=totalAdded+1
                                emitSplitRect(x-sub*0.5,y-sub*0.5,x+sub*0.5,y+sub*0.5,maxLen,rects)
                            end
                        end
                    end
                end
            end
        end
    end
end

-- 填充质量度量：边界溢出数 / 不合理缝隙率
-- margin：边框向内覆盖的厚度，靠边区域由边框负责，不算「不合理缝隙」
local function measureFill(poly,rects,margin)
    local minx,miny,maxx,maxy=math.huge,math.huge,-math.huge,-math.huge
    for _,p in ipairs(poly) do
        if p.x<minx then minx=p.x end; if p.x>maxx then maxx=p.x end
        if p.y<miny then miny=p.y end; if p.y>maxy then maxy=p.y end
    end
    local area=(maxx-minx)*(maxy-miny)
    local step=math.max(0.4,math.sqrt(area/10000))
    local inside,covered=0,0
    local x=minx+step*0.5
    while x<maxx do
        local y=miny+step*0.5
        while y<maxy do
            if pointInPoly(x,y,poly) and distToEdges(x,y,poly)>=(margin or 0) then
                inside=inside+1
                for _,r in ipairs(rects) do
                    if x>=r.x0 and x<=r.x1 and y>=r.y0 and y<=r.y1 then covered=covered+1; break end
                end
            end
            y=y+step
        end
        x=x+step
    end
    local overflow=0
    for _,r in ipairs(rects) do
        local cs={{r.x0,r.y0},{r.x1,r.y0},{r.x0,r.y1},{r.x1,r.y1}}
        for _,c in ipairs(cs) do
            if not pointInsideTol(c[1],c[2],poly,0.02) then overflow=overflow+1 end
        end
    end
    local gap=inside>0 and (1-covered/inside) or 0
    return overflow,gap
end

-- 旧算法的「零件计数器」：与 fillPolygon 逻辑一致但不创建 CFrame，专供对比统计
local function countLegacyFill(pts,th,depth,taper)
    local n=#pts
    if n<3 then return 0 end
    local c,normal,u,v=polyFrame(pts)
    if not c then return 0 end
    local poly={}; for _,p in ipairs(pts) do local d=p-c; poly[#poly+1]={x=d:Dot(u),y=d:Dot(v)} end
    local step=th
    local taperRate=clamp((tonumber(taper) or 0)/100,0,1)
    local band=math.max(th*2,step*2)
    local count=0
    for layer=0,depth-1 do
        local scale=1-taperRate*(layer/math.max(depth-1,1))
        if scale<0 then scale=0 end
        local polyL={}; for i,q in ipairs(poly) do polyL[i]={x=q.x*scale,y=q.y*scale} end
        local area=0; local m=#polyL
        for i=1,m do local p,q=polyL[i],polyL[i%m+1]; area=area+(p.x*q.y-q.x*p.y) end
        local ccw=area>=0
        local function inwardOf(_,dx,dy) if ccw then return -dy,dx end return dy,-dx end
        -- ① 边缘带
        for i=1,m do
            local a,b=polyL[i],polyL[i%m+1]
            local len=math.sqrt((b.x-a.x)^2+(b.y-a.y)^2)
            if len>1e-6 then count=count+math.max(1,math.floor(len/math.max(th*1.5,0.4))) end
        end
        -- ② 核心粗板
        local core=shrinkPolygon(polyL,band,inwardOf)
        if #core>=3 then
            local cminY,cmaxY=math.huge,-math.huge
            for _,q in ipairs(core) do if q.y<cminY then cminY=q.y end if q.y>cmaxY then cmaxY=q.y end end
            local coreStep=step*2
            local y=cminY+coreStep*0.5
            while y<=cmaxY do
                local xs={}
                for i=1,#core do
                    local a,b=core[i],core[i%#core+1]
                    if (a.y<=y and b.y>y) or (b.y<=y and a.y>y) then
                        local t=(y-a.y)/(b.y-a.y)
                        xs[#xs+1]=a.x+t*(b.x-a.x)
                    end
                end
                table.sort(xs)
                for i=1,#xs-1,2 do if (xs[i+1]-xs[i])>=coreStep*0.4 then count=count+1 end end
                y=y+coreStep
            end
        end
    end
    return count
end

-- 通用优化填充（当前启用）
local function fillPolygonOptimized(pts,th,depth,taper,color,blockName,out)
    local n=#pts
    local st=CFG.lastStats or {}
    if n<3 then st.fillBefore=0; st.fillAfter=0; st.overflow=0; st.gap=0; st.error=0
        CFG.lastStats=st; return 0 end
    local c,normal,u,v=bestFitFrame(pts)
    if not c then st.fillBefore=0; st.fillAfter=0; CFG.lastStats=st; return 0 end
    -- 平面度误差：拾取点偏离最佳拟合平面的最大距离（衡量空间角度）
    local planErr=0
    for _,p in ipairs(pts) do local d=math.abs((p-c):Dot(normal)); if d>planErr then planErr=d end end
    st.error=planErr

    local basePoly={}
    for _,p in ipairs(pts) do local d=p-c; basePoly[#basePoly+1]={x=d:Dot(u),y=d:Dot(v)} end
    st.fillBefore=countLegacyFill(pts,th,depth,taper)

    local tstep=math.max(0.25,th)
    local total=0
    for layer=0,depth-1 do
        local scale=1-clamp((tonumber(taper) or 0)/100,0,1)*(depth>1 and layer/(depth-1) or 0)
        if scale<0 then scale=0 end
        local poly={}
        for _,q in ipairs(basePoly) do poly[#poly+1]={x=q.x*scale,y=q.y*scale} end
        local minx,miny,maxx,maxy=math.huge,math.huge,-math.huge,-math.huge
        for _,q in ipairs(poly) do
            if q.x<minx then minx=q.x end; if q.x>maxx then maxx=q.x end
            if q.y<miny then miny=q.y end; if q.y>maxy then maxy=q.y end
        end
        local w,h=maxx-minx,maxy-miny
        local area=w*h
        local cell=math.max(0.4,math.min(math.max(0.4,CFG.fillMinSize),math.sqrt(area/12000)))
        cell=math.max(cell,tstep*0.5)   -- 边框越粗，体素越粗，进一步减少零件
        local rects,useCell=decompose(poly,cell,math.max(1,CFG.fillMaxLen),
                              math.max(0.25,CFG.fillMinSize),CFG.preferLarge,
                              CFG.autoMerge,CFG.boundaryCheck)
        if CFG.cornerOpt then addCornerDetails(poly,useCell,CFG.fillMinSize,CFG.fillMaxLen,rects) end
        if CFG.boundaryCheck then
            for i=1,#rects do rects[i]=clampRectInside(rects[i],poly,useCell) end
        end
        if CFG.autoMerge then mergeRects(rects,poly) end
        if layer==0 then
            st.overflow,st.gap=measureFill(poly,rects,tstep)
            st.fillRectCount=#rects; st.area=area
        end
        -- 法向居中：depth 层以点平面为中心对称堆叠，depth=1 时 zoff=0，
        -- 与边框杆同平面（旧写法会整体漂 tstep/2，真机看似下移 ~0.22）
        local zoff=normal*((layer+0.5-depth*0.5)*tstep)
        for _,r in ipairs(rects) do
            local pos=c+u*((r.x0+r.x1)*0.5)+v*((r.y0+r.y1)*0.5)+zoff
            out[#out+1]={
                name=blockName, pos=pos,
                size=Vector3.new(r.x1-r.x0,r.y1-r.y0,tstep),
                color=color, cf=CFrame.fromMatrix(pos,u,v,normal),
            }
            total=total+1
        end
    end
    st.fillAfter=total
    CFG.lastStats=st
    return total
end

-- ============================================================
-- 水平分层填充（活动算法）
--   在最佳拟合平面内，沿局部 Y（多边形高度方向）自底向顶逐层扫描。
--   每层求轮廓与扫描线的交点区间（偶奇规则，天然支持凹多边形多区间），
--   再取「中层 ∩ 底层 ∩ 顶层」的保守交集作为该层块宽：这样矩形始终
--   落在原始轮廓内，尖角/斜边不会外突；层与层在 y 边界严格相接，不留缝。
--   每层按 fillMaxLen 沿宽度拆成最少块，顶部自然收窄。
--   旧的贪心体素填充 fillPolygonOptimized 保留为对照/回退（fillAlgo="greedy"）。
-- ============================================================

-- 扫描线 y 与多边形边的交点区间（偶奇规则）
local function scanIntervals(y,poly)
    local xs={}
    local n=#poly
    for i=1,n do
        local a=poly[i]; local b=poly[i%n+1]
        local ay,by=a.y,b.y
        if (ay<=y and by>y) or (by<=y and ay>y) then
            local t=(y-ay)/(by-ay)
            xs[#xs+1]=a.x+t*(b.x-a.x)
        end
    end
    table.sort(xs)
    local iv={}
    for i=1,#xs-1,2 do
        if xs[i+1]-xs[i]>1e-9 then iv[#iv+1]={l=xs[i],r=xs[i+1]} end
    end
    return iv
end

-- 两组区间的保守交集：按最大重叠配对，只保留公共部分
local function intersectIntervals(A,B)
    local out={}
    for _,a in ipairs(A) do
        local best,bestOv=nil,0
        for _,b in ipairs(B) do
            local l=math.max(a.l,b.l); local r=math.min(a.r,b.r)
            local ov=r-l
            if ov>bestOv then bestOv=ov; best=b end
        end
        if best then
            local l=math.max(a.l,best.l); local r=math.min(a.r,best.r)
            if r-l>1e-9 then out[#out+1]={l=l,r=r} end
        end
    end
    return out
end

-- 覆盖检测：统计内部采样点覆盖率、未填充点、空洞行数、边界溢出
-- margin：靠边 margin 范围由边框负责，不算内部空洞
local function measureLayerCoverage(poly,rects,margin)
    local minx,miny,maxx,maxy=math.huge,math.huge,-math.huge,-math.huge
    for _,p in ipairs(poly) do
        if p.x<minx then minx=p.x end; if p.x>maxx then maxx=p.x end
        if p.y<miny then miny=p.y end; if p.y>maxy then maxy=p.y end
    end
    local area=math.max(1,(maxx-minx)*(maxy-miny))
    local step=math.max(0.4,math.sqrt(area/16000))
    local inside,covered,uncovered,holes=0,0,0,0
    local x=minx+step*0.5
    while x<maxx do
        local rowHole=false
        local y=miny+step*0.5
        while y<maxy do
            if pointInPoly(x,y,poly) and distToEdges(x,y,poly)>=(margin or 0) then
                inside=inside+1
                local hit=false
                for _,r in ipairs(rects) do
                    if x>=r.x0 and x<=r.x1 and y>=r.y0 and y<=r.y1 then hit=true; break end
                end
                if hit then covered=covered+1 else uncovered=uncovered+1; rowHole=true end
            end
            y=y+step
        end
        if rowHole then holes=holes+1 end
        x=x+step
    end
    local overflow=0
    for _,r in ipairs(rects) do
        local cs={{r.x0,r.y0},{r.x1,r.y0},{r.x0,r.y1},{r.x1,r.y1}}
        for _,c in ipairs(cs) do
            if not pointInsideTol(c[1],c[2],poly,0.02) then overflow=overflow+1 end
        end
    end
    local gap=inside>0 and (1-covered/inside) or 0
    return overflow,gap,holes,uncovered
end

-- 沿多边形每条边铺一条与边框平行的贴合条。
-- 外沿贴住轮廓线（与边框杆重叠 th/2），内沿伸入 band，压住水平分层
-- 在斜边留下的台阶；条带局部 X=边方向、Y=向内、Z=法向，且不越过轮廓。
local function emitEdgeStrips(poly,c,normal,u,v,band,thick,maxLen,minSize,zoff,color,blockName,out)
    local m=#poly
    if m<3 then return 0 end
    local area2=0
    for i=1,m do
        local a=poly[i]; local b=poly[i%m+1]
        area2=area2+(a.x*b.y-b.x*a.y)
    end
    if math.abs(area2)<1e-9 then return 0 end
    local sgn=area2>0 and 1 or -1

    -- 每个顶点的内角：凸角收进 W/tan(β/2)，凹角同样收进以免探进凹口
    local interior={}
    for i=1,m do
        local prev=poly[(i-2)%m+1]; local cur=poly[i]; local nxt=poly[i%m+1]
        local ax,ay=cur.x-prev.x,cur.y-prev.y
        local bx,by=nxt.x-cur.x,nxt.y-cur.y
        local al=math.sqrt(ax*ax+ay*ay); local bl=math.sqrt(bx*bx+by*by)
        if al>1e-9 and bl>1e-9 then
            ax=ax/al; ay=ay/al; bx=bx/bl; by=by/bl
            local turn=math.atan(ax*by-ay*bx,ax*bx+ay*by)
            local ang=math.pi-sgn*turn
            if ang<0.05 then ang=0.05 elseif ang>math.pi*2-0.05 then ang=math.pi*2-0.05 end
            interior[i]=ang
        else
            interior[i]=math.pi
        end
    end

    local function calcSetback(ang,w,len)
        local tn=math.tan(ang*0.5)
        if math.abs(tn)<1e-4 then tn=tn<0 and -1e-4 or 1e-4 end
        local s=w/math.abs(tn)
        local cap=len*0.45
        if s>cap then s=cap end
        if s<0 then s=0 end
        return s
    end

    local added=0
    local segMax=math.max(0.5,maxLen or 20)
    for i=1,m do
        local a=poly[i]; local b=poly[i%m+1]
        local dx,dy=b.x-a.x,b.y-a.y
        local len=math.sqrt(dx*dx+dy*dy)
        if len>=minSize then
            local tx,ty=dx/len,dy/len
            local nx,ny
            if sgn>0 then nx,ny=-ty,tx else nx,ny=ty,-tx end
            local width=band
            local s0=calcSetback(interior[i] or math.pi,width,len)
            local s1=calcSetback(interior[i%m+1] or math.pi,width,len)
            local usable=len-s0-s1
            -- 角点落在轮廓外时逐步收窄，宁可少铺也不越界
            while usable>=minSize do
                local x0=a.x+tx*s0; local y0=a.y+ty*s0
                local x1=b.x-tx*s1; local y1=b.y-ty*s1
                local ix=nx*width; local iy=ny*width
                local pts={
                    {x0,y0},{x1,y1},{x1+ix,y1+iy},{x0+ix,y0+iy},
                    {(x0+x1)*0.5+ix*0.5,(y0+y1)*0.5+iy*0.5},
                }
                local safe=true
                for _,p in ipairs(pts) do
                    if not pointInsideTol(p[1],p[2],poly,0.05) then safe=false; break end
                end
                if safe then break end
                width=width*0.8
                if width<minSize then break end
                s0=calcSetback(interior[i] or math.pi,width,len)
                s1=calcSetback(interior[i%m+1] or math.pi,width,len)
                usable=len-s0-s1
            end
            if usable>=minSize and width>=minSize then
                local wx=u*nx+v*ny
                local wt=u*tx+v*ty
                -- CFrame 需满足 localX × localY = localZ；必要时反向沿边
                if wt:Cross(wx):Dot(normal)<0 then wt=-wt end
                local nSeg=math.max(1,math.ceil(usable/segMax))
                local segLen=usable/nSeg
                for k=0,nSeg-1 do
                    local d=s0+(k+0.5)*segLen
                    local px=a.x+tx*d+nx*width*0.5
                    local py=a.y+ty*d+ny*width*0.5
                    local pos=c+u*px+v*py+zoff
                    out[#out+1]={
                        name=blockName, pos=pos,
                        size=Vector3.new(segLen,width,thick),
                        color=color, cf=CFrame.fromMatrix(pos,wt,wx,normal),
                        kind="edge",
                    }
                    added=added+1
                end
            end
        end
    end
    return added
end

-- 水平分层填充主函数
local function fillPolygonLayered(pts,th,depth,taper,color,blockName,out)
    local n=#pts
    local st=CFG.lastStats or {}
    if n<3 then
        st.fillBefore=0; st.fillAfter=0; st.overflow=0; st.gap=0; st.error=0
        st.holes=0; st.uncovered=0; st.coverage=1
        CFG.lastStats=st; return 0
    end
    local c,normal,bu,bv=bestFitFrame(pts)
    if not c then
        st.fillBefore=0; st.fillAfter=0; st.overflow=0; st.gap=0
        st.holes=0; st.uncovered=0; st.coverage=1
        CFG.lastStats=st; return 0
    end
    -- v3.10.6：统一填充方位（横条朝世界横向、层向上），退化时回退原最佳拟合
    local u,v=unifiedFrame(normal)
    if not u then u,v=bu,bv end
    -- 平面度误差：拾取点偏离最佳拟合平面的最大距离
    local planErr=0
    for _,p in ipairs(pts) do local d=math.abs((p-c):Dot(normal)); if d>planErr then planErr=d end end
    st.error=planErr

    local basePoly={}
    for _,p in ipairs(pts) do local d=p-c; basePoly[#basePoly+1]={x=d:Dot(u),y=d:Dot(v)} end
    st.fillBefore=countLegacyFill(pts,th,depth,taper)

    local tstep=math.max(0.25,th)              -- 层高 = 方块厚度，保证连续衔接
    local maxLen=math.max(1,CFG.fillMaxLen)
    local minSize=math.max(0.05,CFG.fillMinSize*0.5)
    local total=0
    for layer=0,depth-1 do
        local scale=1-clamp((tonumber(taper) or 0)/100,0,1)*(depth>1 and layer/(depth-1) or 0)
        if scale<0 then scale=0 end
        local poly={}
        for _,q in ipairs(basePoly) do poly[#poly+1]={x=q.x*scale,y=q.y*scale} end

        local minY,maxY=math.huge,-math.huge
        for _,q in ipairs(poly) do if q.y<minY then minY=q.y end; if q.y>maxY then maxY=q.y end end
        local span=maxY-minY
        local ny=math.max(1,math.ceil(span/tstep))
        local layerH=math.max(1e-4,span/ny)
        local eps=layerH*1e-5

        local rects={}
        for j=0,ny-1 do
            local y0=minY+j*layerH
            local y1=minY+(j+1)*layerH
            -- 用中层作为主区间（捕捉层内新出现的凹/凸区间），
            -- 再与底层、顶层的保守交集求交，确保整层矩形不越界。
            local iv=scanIntervals((y0+y1)*0.5,poly)
            if #iv>0 then
                iv=intersectIntervals(iv,scanIntervals(y0+eps,poly))
                iv=intersectIntervals(iv,scanIntervals(y1-eps,poly))
                for _,seg in ipairs(iv) do
                    if seg.r-seg.l>=minSize then
                        emitSplitRect(seg.l,y0,seg.r,y1,maxLen,rects)
                    end
                end
            end
        end

        if layer==0 then
            local ov,gap,holes,unc=measureLayerCoverage(poly,rects,tstep)
            st.overflow=ov; st.gap=gap; st.holes=holes; st.uncovered=unc
            st.coverage=1-gap; st.fillRectCount=#rects
            local ar=0; local m=#poly
            for i=1,m do local a=poly[i]; local b=poly[i%m+1]; ar=ar+(a.x*b.y-b.x*a.y) end
            st.area=math.abs(ar)*0.5
        end

        -- 法向居中：depth 层以点平面为中心对称堆叠。
        -- depth=1（默认）时 zoff=0 → 填充块与边框杆处在同一平面；
        -- 旧写法 (layer+0.5)*tstep 会让默认配置整体沿法线漂 tstep/2（0.25），
        -- 真机上表现为填充相对边框「下移 ~0.22」。
        local zoff=normal*((layer+0.5-depth*0.5)*tstep)
        for _,r in ipairs(rects) do
            local pos=c+u*((r.x0+r.x1)*0.5)+v*((r.y0+r.y1)*0.5)+zoff
            out[#out+1]={
                name=blockName, pos=pos,
                size=Vector3.new(r.x1-r.x0,r.y1-r.y0,tstep),
                color=color, cf=CFrame.fromMatrix(pos,u,v,normal),
            }
            total=total+1
        end
        -- 边缘贴合带：盖住水平分层在斜边上的台阶，方向平行于对应边框
        if CFG.edgeAlign then
            local band=math.max(tstep*1.05,th*0.5+0.05)
            total=total+emitEdgeStrips(poly,c,normal,u,v,band,tstep,
                maxLen,minSize,zoff,color,blockName,out)
        end
    end
    st.fillAfter=total
    CFG.lastStats=st
    return total
end

-- ============================================================
-- v3.10.2：非共面点实心填充（三角面片化）
-- 旧做法把 3D 点投影到「最佳拟合平面」再填充。3 点在 y=0、第 4 点在 y=10
-- 这种点集的最佳平面是斜的，整片填充都落在斜面上，而边框杆沿真实 3D 边走，
-- 两者必然错位（用户反馈：填充和边框一个都对不上）。
-- 新做法：投影后耳切三角化，每个三角形用自己的真实 3D 平面填充。
-- 三角形顶点就是原始拾取点 → 填充面片与边框杆共用同一批顶点/边，斜边能贴合。
-- 共面点仍走原来的平面填充，质量与性能不变。
-- ============================================================
do  -- 包在独立作用域，避免占用主函数 local 名额（Lua 200 local 上限）
local function pointInTri2(p,a,b,c)
    local function cr(o,x,y) return (x.x-o.x)*(y.y-o.y)-(x.y-o.y)*(y.x-o.x) end
    local d1=cr(a,b,p); local d2=cr(b,c,p); local d3=cr(c,a,p)
    return (d1>=-1e-8 and d2>=-1e-8 and d3>=-1e-8)
        or (d1<=1e-8 and d2<=1e-8 and d3<=1e-8)
end

-- 线段相交（严格相交，端点接触不算）：折返/自交投影里防止耳切线穿过已有边
local function segmentsIntersect2(a,b,c,d)
    local function orient(p,q,r)
        return (q.x-p.x)*(r.y-p.y)-(q.y-p.y)*(r.x-p.x)
    end
    local d1,d2=orient(a,b,c),orient(a,b,d)
    local d3,d4=orient(c,d,a),orient(c,d,b)
    return ((d1>1e-8 and d2<-1e-8) or (d1<-1e-8 and d2>1e-8))
       and ((d3>1e-8 and d4<-1e-8) or (d3<-1e-8 and d4>1e-8))
end

local function triangulate2D(poly)
    local n=#poly
    if n<3 then return {} end
    local area=0
    for i=1,n do local a,b=poly[i],poly[i%n+1]; area=area+a.x*b.y-b.x*a.y end
    local order={}
    if area<0 then for i=n,1,-1 do order[#order+1]=i end
    else for i=1,n do order[#order+1]=i end end
    local tris={}
    local guard=0
    while #order>3 and guard<n*n+8 do
        guard=guard+1
        local m=#order
        local clipped=false
        for i=1,m do
            local ip=((i-2+m)%m)+1
            local nx=(i%m)+1
            local a,b,c=poly[order[ip]],poly[order[i]],poly[order[nx]]
            local cross=(b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x)
            if cross>1e-8 then
                local blocked=false
                for k=1,m do
                    local q=poly[order[k]]
                    if q~=a and q~=b and q~=c and pointInTri2(q,a,b,c) then blocked=true; break end
                end
                -- 折返点投影可能自交：只靠“内部无点”不够，耳切线也不能穿过任何非相邻边
                if not blocked then
                    for k=1,m do
                        local i1,i2=order[k],order[(k%m)+1]
                        local e1,e2=poly[i1],poly[i2]
                        if e1~=a and e1~=c and e2~=a and e2~=c
                           and segmentsIntersect2(a,c,e1,e2) then
                            blocked=true; break
                        end
                    end
                end
                if not blocked then
                    tris[#tris+1]={order[ip],order[i],order[nx]}
                    table.remove(order,i)
                    clipped=true
                    break
                end
            end
        end
        if not clipped then break end
    end
    if #order==3 then tris[#tris+1]={order[1],order[2],order[3]} end
    return tris
end

-- 在给定 3D 平面坐标系内跑与 fillPolygonLayered 相同的保守扫描线填充
local function fillPolyInFrame(poly,c,normal,u,v,th,depth,taper,color,blockName,out)
    local tstep=math.max(0.25,th)
    local maxLen=math.max(1,CFG.fillMaxLen)
    local minSize=math.max(0.05,CFG.fillMinSize*0.5)
    local total=0
    for layer=0,depth-1 do
        local scale=1-clamp((tonumber(taper) or 0)/100,0,1)*(depth>1 and layer/(depth-1) or 0)
        if scale<0 then scale=0 end
        local polyL={}
        for _,q in ipairs(poly) do polyL[#polyL+1]={x=q.x*scale,y=q.y*scale} end
        local minY,maxY=math.huge,-math.huge
        for _,q in ipairs(polyL) do if q.y<minY then minY=q.y end; if q.y>maxY then maxY=q.y end end
        local span=maxY-minY
        local ny=math.max(1,math.ceil(span/tstep))
        local layerH=math.max(1e-4,span/ny)
        local eps=layerH*1e-5
        local rects={}
        for j=0,ny-1 do
            local y0=minY+j*layerH
            local y1=minY+(j+1)*layerH
            local iv=scanIntervals((y0+y1)*0.5,polyL)
            if #iv>0 then
                iv=intersectIntervals(iv,scanIntervals(y0+eps,polyL))
                iv=intersectIntervals(iv,scanIntervals(y1-eps,polyL))
                for _,seg in ipairs(iv) do
                    if seg.r-seg.l>=minSize then emitSplitRect(seg.l,y0,seg.r,y1,maxLen,rects) end
                end
            end
        end
        local zoff=normal*((layer+0.5-depth*0.5)*tstep)
        for _,r in ipairs(rects) do
            local pos=c+u*((r.x0+r.x1)*0.5)+v*((r.y0+r.y1)*0.5)+zoff
            out[#out+1]={
                name=blockName, pos=pos,
                size=Vector3.new(r.x1-r.x0,r.y1-r.y0,tstep),
                color=color, cf=CFrame.fromMatrix(pos,u,v,normal),
            }
            total=total+1
        end
        -- 和平面填充一样补边缘带：扫描线在斜边处会保守内缩，
        -- 折返点/斜边附近容易留缝。edge strip 让填充贴住真实 3D 三角边。
        local band=math.max(tstep*1.05,th*0.5+0.05)
        total=total+emitEdgeStrips(polyL,c,normal,u,v,band,tstep,
            maxLen,minSize,zoff,color,blockName,out)
    end
    return total
end

local function fillNonPlanar(pts,th,depth,taper,color,blockName,out)
    local n=#pts
    local st=CFG.lastStats or {}
    if n<3 then st.fillBefore=0; st.fillAfter=0; st.error=0; CFG.lastStats=st; return 0 end
    local c0,normal0,u0,v0=bestFitFrame(pts)
    if not c0 then st.fillBefore=0; st.fillAfter=0; st.error=0; CFG.lastStats=st; return 0 end
    local planErr=0
    for _,p in ipairs(pts) do
        local d=math.abs((p-c0):Dot(normal0)); if d>planErr then planErr=d end
    end
    st.error=planErr
    local poly2={}
    for i,p in ipairs(pts) do
        local d=p-c0
        poly2[i]={x=d:Dot(u0),y=d:Dot(v0),idx=i}
    end
    local tris=triangulate2D(poly2)
    local total=0
    -- v3.10.5：记录每个有效三角面的真实法线 + 统计三条边，供公共边补缝使用
    local triN={}
    local edgeMap={}
    for ti,tri in ipairs(tris) do
        local A,B,C=pts[tri[1]],pts[tri[2]],pts[tri[3]]
        local tc=(A+B+C)/3
        local e1,e2=B-A,C-A
        local tn=e1:Cross(e2)
        if tn.Magnitude>1e-6 then
            tn=tn.Unit
            triN[ti]=tn
            -- v3.10.6：每个三角片用统一方位（横条朝世界横向、层向上），
            -- 两侧面朝向一致 → 公共边方块自然对齐；退化回退原首边方向
            local tu,tv=unifiedFrame(tn)
            if not tu then tu=e1.Unit; tv=tn:Cross(tu).Unit end
            local tp={}
            for _,P in ipairs({A,B,C}) do
                local d=P-tc
                tp[#tp+1]={x=d:Dot(tu),y=d:Dot(tv)}
            end
            total=total+fillPolyInFrame(tp,tc,tn,tu,tv,th,depth,taper,color,blockName,out)
            for k=1,3 do
                local a,b=tri[k],tri[k%3+1]
                local lo,hi=math.min(a,b),math.max(a,b)
                local key=lo.."_"..hi
                local rec=edgeMap[key]
                if not rec then rec={lo=lo,hi=hi,ti={}}; edgeMap[key]=rec end
                rec.ti[#rec.ti+1]=ti
            end
        end
    end
    -- v3.10.6：默认关闭接缝脊——填充方向统一后两侧自然对接。
    -- 若仍有个别 V 形漏缝，把 CFG.seamBridge 设 true 启用旧补缝脊。
    local tstep=math.max(0.25,th)
    local maxLen=math.max(1,CFG.fillMaxLen)
    local seamThk=math.max(tstep*2,th*2,0.6)
    local seamW=math.max(tstep*1.5,th*1.2,0.5)
    local seams=0
    if CFG.seamBridge then
    for _,rec in pairs(edgeMap) do
        if #rec.ti>=2 and triN[rec.ti[1]] and triN[rec.ti[2]] then
            local A,B=pts[rec.lo],pts[rec.hi]
            local d=B-A
            local len=d.Magnitude
            if len>1e-4 then
                d=d/len
                local bis=triN[rec.ti[1]]+triN[rec.ti[2]]
                if bis.Magnitude<1e-6 then bis=triN[rec.ti[1]] else bis=bis.Unit end
                bis=bis-d*(bis:Dot(d))   -- 去掉沿边分量，保证与边垂直
                if bis.Magnitude<1e-6 then bis=Vector3.new(0,1,0)-d*(d.Y) end
                if bis.Magnitude<1e-6 then bis=Vector3.new(1,0,0)-d*(d.X) end
                if bis.Magnitude>1e-6 then
                    bis=bis.Unit
                    local z=d:Cross(bis).Unit
                    bis=z:Cross(d).Unit  -- 重新正交化：z × d = bis，且 bis ⊥ d
                    local nSeg=math.max(1,math.ceil(len/maxLen))
                    local seg=len/nSeg
                    for k=0,nSeg-1 do
                        local pos=A+d*((k+0.5)*seg)
                        out[#out+1]={
                            name=blockName, pos=pos,
                            size=Vector3.new(seg*1.02,seamThk,seamW),
                            color=color, cf=CFrame.fromMatrix(pos,d,bis,z),
                            kind="seam",
                        }
                        seams=seams+1
                    end
                end
            end
        end
    end
    end -- if CFG.seamBridge
    total=total+seams
    st.seams=seams
    st.fillBefore=countLegacyFill(pts,th,depth,taper)
    st.fillAfter=total
    st.triangles=#tris
    st.nonPlanar=true
    CFG.lastStats=st
    return total
end
CFG.toolkit.nonPlanarFill={
    fillNonPlanar=fillNonPlanar, triangulate2D=triangulate2D,
    pointInTri2=pointInTri2, bestFitFrame=bestFitFrame,
    segmentsIntersect2=segmentsIntersect2,
}
end

-- 点对点建链
local function buildChain(pts,closed,out,th,color)
    local n=#pts
    if n<2 then return 0,0 end
    local segs={}
    for i=1,n-1 do segs[#segs+1]={i,i+1} end
    if closed and n>=3 then segs[#segs+1]={n,1} end
    local c,normal=polyFrame(pts)
    local frames,extStart,extEnd={},{},{}
    if c then
        frames=edgeFrames3(pts,normal)
        extStart,extEnd=miterExtents(frames,th*0.5,closed)
    end
    local rods=0
    for _,seg in ipairs(segs) do
        local iA,iB=seg[1],seg[2]
        local eA,eB=0,0
        if frames[iA] then eA=extStart[iA] or 0; eB=extEnd[iA] or 0 end
        rods=rods+addRod(pts[iA],pts[iB],th,color,CFG.blockName,out,eA,eB)
    end
    local filled=0
    if CFG.mode=="solid" and closed and n>=3 then
        -- v3.10.2：先测点集离「最佳拟合平面」有多远。超过阈值就按真实 3D 三角面片填充，
        -- 让内部填充与边框杆共用原始顶点/边；小误差（含完全共面）继续走原有填充路径。
        local cf,nf=bestFitFrame(pts)
        local planErr=0
        if cf and nf then
            for _,p in ipairs(pts) do
                local d=math.abs((p-cf):Dot(nf))
                if d>planErr then planErr=d end
            end
        end
        if planErr>math.max(0.6,th*2) then
            filled=CFG.toolkit.nonPlanarFill.fillNonPlanar(pts,th,CFG.depth,CFG.taper,color,CFG.blockName,out)
            local st=CFG.lastStats or {}
            st.border=rods
            CFG.lastStats=st
        elseif CFG.optimizeFill then
            -- 活动算法 = 水平分层填充；fillAlgo="greedy" 仅作对照回退
            if CFG.fillAlgo=="greedy" then
                filled=fillPolygonOptimized(pts,th,CFG.depth,CFG.taper,color,CFG.blockName,out)
            else
                filled=fillPolygonLayered(pts,th,CFG.depth,CFG.taper,color,CFG.blockName,out)
            end
        else
            filled=fillPolygon(pts,th,CFG.depth,CFG.taper,color,CFG.blockName,out)
            local st=CFG.lastStats or {}
            st.fillBefore=filled; st.fillAfter=filled
            st.overflow=0; st.gap=0; st.error=0; st.fillRectCount=filled
            CFG.lastStats=st
        end
    else
        CFG.lastStats={border=rods,fillBefore=0,fillAfter=0,totalBefore=rods,
                       totalAfter=rods,reduction=0,overflow=0,gap=0,error=0,fillRectCount=0}
    end
    return rods,filled
end

local function applyOffset(blocks,off)
    if not off or off.Magnitude<1e-6 then return end
    for _,b in ipairs(blocks) do
        b.pos=b.pos+off
        if b.cf then b.cf=b.cf+off end
    end
end

-- 前向声明：临时线与统计面板在后面（UI / 拾取段）实现
local clearTempLine=function() end
local updateStatsUI=function() end
local statsPhase="生成前预估"   -- 全脚本唯一声明，后面 IIFE 内的赋值绑回此处

-- 当前标签页的点列表（两个标签页共用同一套填充/生成）
local function currentPoints()
    return activeTab=="block" and BLOCK_PICK.points or LINE.points
end

-- v3.10.1：乱点实心识别（与形状工厂/几何计算器同一套外轮廓算法，复制成本地函数，
-- 不读任何跨页模块状态；每个标签页自己决定开不开）
local function orderHullPoints(pts)
    if #pts<3 then return pts end
    local c,normal,u,v=bestFitFrame(pts)
    if not c then return pts end
    local arr={}
    for i,p in ipairs(pts) do
        local d=p-c
        arr[i]={x=d:Dot(u),y=d:Dot(v),idx=i}
    end
    table.sort(arr,function(a,b)
        if math.abs(a.x-b.x)<1e-6 then return a.y<b.y end
        return a.x<b.x
    end)
    local uniq={}
    for _,q in ipairs(arr) do
        local last=uniq[#uniq]
        if not last or math.abs(q.x-last.x)>1e-6 or math.abs(q.y-last.y)>1e-6 then
            uniq[#uniq+1]=q
        end
    end
    if #uniq<3 then return pts end
    local function cross(o,a,b)
        return (a.x-o.x)*(b.y-o.y)-(a.y-o.y)*(b.x-o.x)
    end
    local lower,upper={},{}
    for _,q in ipairs(uniq) do
        while #lower>=2 and cross(lower[#lower-1],lower[#lower],q)<=0 do lower[#lower]=nil end
        lower[#lower+1]=q
    end
    for i=#uniq,1,-1 do
        local q=uniq[i]
        while #upper>=2 and cross(upper[#upper-1],upper[#upper],q)<=0 do upper[#upper]=nil end
        upper[#upper+1]=q
    end
    local hull={}
    for _,q in ipairs(lower) do hull[#hull+1]=pts[q.idx] end
    for i=2,#upper-1 do hull[#hull+1]=pts[upper[i].idx] end
    if #hull<3 then return pts end
    return hull
end

-- 点列表 → 方块条目（预览与生成共用这一个结果，保证位置一致）
local function toBlocks()
    local out={}
    local th=math.max(0.25,CFG.thickness)
    local tabCfg=(activeTab=="block") and BLOCK_PICK or LINE
    local pts=currentPoints()
    if tabCfg.hull then pts=orderHullPoints(pts) end
    local closed=tabCfg.closed and #pts>=3
    -- 用本页自己的实心开关驱动同一个 buildChain；跑完恢复全局，别影响其他模块
    local oldMode=CFG.mode
    CFG.mode=tabCfg.solid and "solid" or "hollow"
    local rods,filled=buildChain(pts,closed,out,th,CFG.color)
    CFG.mode=oldMode
    -- 统计收尾：边框 / 内部填充 / 总数 / 前后对比
    local st=CFG.lastStats or {}
    st.border=rods
    st.fillAfter=filled
    st.totalAfter=rods+filled
    local before=st.fillBefore or filled
    st.totalBefore=rods+before
    st.reduction=st.totalBefore>0 and (1-st.totalAfter/st.totalBefore) or 0
    CFG.lastStats=st
    updateStatsUI()
    if rods==0 and filled==0 then
        return nil,activeTab=="block"
            and "还没有方块点：点「点选方块」后在游戏里点几个方块"
            or "还没有点：点「拾取坐标」后在世界里点几个点"
    end
    applyOffset(out,CFG.offset)
    local parts={}
    if rods>0 then parts[#parts+1]=string.format("杆 %d",rods) end
    if filled>0 then parts[#parts+1]=string.format("填充 %d",filled) end
    return out,table.concat(parts," + ")
end

-- ============================================================
-- 预览
-- ============================================================
-- 预览部件一律不参与射线拾取：否则幽灵方块/新点标记会挡住射线，
-- 导致下一次点击命中的是预览而不是真实表面 → 放置位置被改变。
local function makeNoRaycast(part)
    pcall(function() part.CanQuery=false end)   -- 真机：Raycast 忽略此部件
end

local prevFolder=nil
local prevParts={}
local function clearPreview(keepTemp)
    for _,p in ipairs(prevParts) do if p and p.Parent then p:Destroy() end end
    prevParts={}
    if prevFolder and prevFolder.Parent then prevFolder:Destroy() end
    prevFolder=nil
    if not keepTemp then clearTempLine() end
end

local function showPreview()
    clearPreview(true)   -- 幽灵预览刷新不动临时线（临时线只受拾取开关/清除预览控制）
    local blocks,msg=toBlocks()
    if not blocks then setStatus(msg or "没有可预览的方块"); return 0 end
    prevFolder=Instance.new("Folder")
    prevFolder.Name="BAFT_P2P_Preview"
    prevFolder.Parent=Workspace
    local n=0
    for _,b in ipairs(blocks) do
        if n>=CFG.PREVIEW_CAP then break end
        n=n+1
        local part=Instance.new("Part")
        part.Anchored=true part.CanCollide=false part.CastShadow=false
        makeNoRaycast(part)
        part.Size=b.size part.CFrame=b.cf part.Transparency=0.5
        part.Material=Enum.Material.SmoothPlastic
        part.Color=b.color or CFG.color
        part.Parent=prevFolder
        prevParts[#prevParts+1]=part
    end
    local capNote=(#blocks>CFG.PREVIEW_CAP)
        and string.format("（总数 %d，仅预览前 %d，生成仍为全量）",#blocks,CFG.PREVIEW_CAP) or ""
    setStatus(string.format("预览 %d 块%s · %s",n,capNote,msg or ""))
    updateStatsUI()
    return n
end

local prevScheduled=false
local function schedulePreview()
    if prevScheduled then return end
    prevScheduled=true
    task.spawn(function()
        task.wait(0.1)
        prevScheduled=false
        if RUNTIME.alive then pcall(showPreview) end
    end)
end

-- ============================================================
-- 生成 / 清除生成
-- ============================================================
local generated={}

local function clearGenerated()
    local rf=getRF("DeleteTool")
    if not rf then setStatus("找不到 DeleteTool.RF"); return 0 end
    local n=0
    for _,m in ipairs(generated) do
        if m and m.Parent then
            pcall(function() rf:InvokeServer(m) end)
            n=n+1
            if n%50==0 then task.wait(0.05) end
        end
    end
    generated={}
    setStatus("已清除 "..n.." 个生成的方块")
    return n
end

local function doBuild()
    local blocks,msg=toBlocks()
    if not blocks then setStatus(msg or "没有可生成的方块"); return end
    local kind=CFG.blockName
    local bid=getBlockID(kind)
    if not bid then setStatus(kind.." 未解锁/无库存"); return end

    local N=#blocks

    -- 权威进度：Player.Data[方块].Used = 服务端已确认放下的数量，比"数场景模型"可靠
    -- （Model 可能慢半拍才复制过来）。读不到就退回数场景里的方块。
    local function usedNow()
        local ok,u=pcall(function()
            local data=LP:FindFirstChild("Data")
            if not data then return nil end
            local v=data:FindFirstChild(kind)
            if not v then
                for _,c in ipairs(data:GetChildren()) do
                    if string.lower(tostring(c.Name))==string.lower(tostring(kind)) then v=c; break end
                end
            end
            local uu=v and v:FindFirstChild("Used")
            return uu and tonumber(uu.Value) or nil
        end)
        return ok and u or nil
    end
    local function folderCount(f)
        local n=0
        if f then for _,m in ipairs(f:GetChildren()) do if m:IsA("Model") then n=n+1 end end end
        return n
    end

    -- 暂存层 X/Z：用当前页第一个点（没有就用玩家位置）
    local sx,sz
    local firstPt=currentPoints()[1]
    if firstPt then sx,sz=firstPt.X,firstPt.Z end
    local ch=LP.Character
    local hrp=ch and ch:FindFirstChild("HumanoidRootPart")
    if not sx then sx=hrp and hrp.Position.X or 0 end
    if not sz then sz=hrp and hrp.Position.Z or 0 end

    -- 记录已有方块，识别本次新建
    local before={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") then before[m]=true end end end

    local usedBase=usedNow()
    local baseCount=folderCount(pf)

    -- ============================================================
    -- A. 放置：全程只持有 BuildingTool，期间绝不换工具
    --   （曾踩过的坑：提前装备 ScalingTool 会把 BuildingTool 顶回背包，
    --     服务端随后一律拒绝放置，表现为"提交 N 个、生成 0 块"）
    -- ============================================================
    local buildRF=getRF("BuildingTool")
    if not buildRF then setStatus("找不到 BuildingTool.RF"); return end
    task.wait(0.3)
    setStatus(string.format("阶段 1/2 · 提交放置 %d 块…",N))
    local placeFailed={}
    parallelFor(N,CFG.PLACE_CONC,function(i)
        local rY=CFG.RES_Y+i*CFG.RES_STEP
        local cf=CFrame.new(Vector3.new(sx,rY,sz))
        local ok,res=pcall(function() return buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
        if not ok or res==false then placeFailed[i]=true end
    end,function(done)
        if done%10==0 then setStatus(string.format("阶段 1/2 · 提交 %d/%d",done,N)) end
    end)

    local function landedNow()
        local now=usedNow()
        local d
        if usedBase and now then d=now-usedBase else d=folderCount(playerBlockFolder())-baseCount end
        if d<0 then d=0 end if d>N then d=N end
        return d
    end

    -- 静默丢包：先给服务端时间涨进度，再只补差额，绝不整批重发（避免双倍扣库存）。
    task.wait(1.5)
    local need=N-landedNow()
    if need>0 then
        local retry={}
        for i=1,N do if placeFailed[i] then retry[#retry+1]=i end end
        table.sort(retry)
        while #retry>need do table.remove(retry) end
        if #retry>0 then
            setStatus(string.format("阶段 1/2 · 补发 %d 块（已确认 %d/%d）",#retry,landedNow(),N))
            for n,i in ipairs(retry) do
                local rY=CFG.RES_Y+i*CFG.RES_STEP
                local cf=CFrame.new(Vector3.new(sx,rY,sz))
                local ok,res=pcall(function() return buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
                if ok and res~=false then placeFailed[i]=nil end
                if n%200==0 then
                    task.wait(0.5)
                    if landedNow()>=N then break end
                else
                    task.wait(0.05)
                end
            end
        end
    end

    -- B. 等落地：权威 Used 增量，稳定或超时才进下一阶段
    local landed,lastLanded,stable=0,-1,0
    local deadline=os.clock()+CFG.GEN_WAIT+30
    repeat
        task.wait(0.2)
        landed=landedNow()
        setStatus(string.format("阶段 1/2 · 等待落地 %d/%d",landed,N))
        if landed==lastLanded then stable=stable+1 else stable=0; lastLanded=landed end
    until landed>=N or stable>=15 or os.clock()>=deadline

    -- 暂存格核对：按每个暂存 Y 是否占用，缺哪个补哪个，最多 3 轮（抓静默丢包）。
    local function stageOccupied()
        local occ={}
        local f=playerBlockFolder()
        if not f then return occ end
        for _,m in ipairs(f:GetChildren()) do
            if m:IsA("Model") and m.PrimaryPart and not before[m] then
                local y=m.PrimaryPart.Position.Y
                local i=math.floor((y-CFG.RES_Y)/CFG.RES_STEP+0.5)
                if i>=1 and i<=N and occ[i]==nil then occ[i]=m end
            end
        end
        return occ
    end
    for round=1,3 do
        local occ=stageOccupied()
        local missing={}
        for i=1,N do if not occ[i] then missing[#missing+1]=i end end
        if #missing==0 or landedNow()>=N then break end
        setStatus(string.format("阶段 1/2 · 补暂存缺块 %d（第 %d 轮）",#missing,round))
        for _,i in ipairs(missing) do
            local rY=CFG.RES_Y+i*CFG.RES_STEP
            local cf=CFrame.new(Vector3.new(sx,rY,sz))
            pcall(function() buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
            task.wait(0.03)
        end
        task.wait(0.9)
    end

    -- 扫描新方块 + 按暂存 Y 匹配
    local seen={}
    local scanned={}
    local function scanNew()
        local folder=playerBlockFolder()
        if folder then
            for _,m in ipairs(folder:GetChildren()) do
                if m:IsA("Model") and m.PrimaryPart and not before[m] and not seen[m] then
                    seen[m]=true; scanned[#scanned+1]=m
                end
            end
        end
    end
    local lastCount,stable2=-1,0
    local t0=os.clock()
    while os.clock()-t0<CFG.GEN_WAIT do
        task.wait(0.2); scanNew()
        local got=#scanned
        if got==lastCount then stable2=stable2+1 else stable2=0; lastCount=got end
        if got>=N or stable2>=12 then break end
    end
    scanNew()

    local hash={}
    local usedM={}
    for _,m in ipairs(scanned) do
        if m and m.Parent and m.PrimaryPart then
            local key=math.floor(m.PrimaryPart.Position.Y*2+0.5)
            hash[key]=hash[key] or {}
            hash[key][#hash[key]+1]=m
        end
    end
    local matched={}
    for i=1,N do
        local targetY=CFG.RES_Y+i*CFG.RES_STEP
        local key=math.floor(targetY*2+0.5)
        for d=-4,4 do
            local bucket=hash[key+d]
            if bucket then
                for _,m in ipairs(bucket) do
                    if not usedM[m] then usedM[m]=true; matched[i]=m; break end
                end
            end
            if matched[i] then break end
        end
    end
    -- 打序号：之后按 CBIdx 认块，不用再算位置哈希（锥顶那种又小又密的地方会认错）。
    local function setIdx(m,i) pcall(function() m:SetAttribute("CBIdx",i) end) end
    local function getIdx(m)
        local ok,ai=pcall(function() return m:GetAttribute("CBIdx") end)
        if ok and type(ai)=="number" then return ai end
        return nil
    end
    for i,m in pairs(matched) do if m then setIdx(m,i) end end

    local mcount=0
    for _,m in pairs(matched) do if m then mcount=mcount+1 end end
    if mcount==0 then setStatus("匹配失败：没找到新生成的方块"); return end

    -- ============================================================
    -- C. 落位：这时才允许换工具（装备 ScalingTool）
    -- ============================================================
    setStatus(string.format("阶段 2/2 · 缩放定位 %d/%d…",mcount,N))
    task.wait(0.3)
    local scaleRF=getRF("ScalingTool")
    if not scaleRF then setStatus("找不到 ScalingTool.RF"); return end

    -- resolveAll：提交前/核对前都从文件夹重新扫、按 CBIdx 重新认领，绝不复用历史引用。
    -- 服务端缩放可能把 Model 整个换掉（旧引用 Parent 变 nil），旧引用读到的 Size
    -- 恰好是刚请求的值 → 核对永远"假通过"，场上却是一片默认尺寸的方块。
    local function resolveAll()
        local out={}
        local f=playerBlockFolder()
        if not f then return out end
        local byAttr={}
        for _,m in ipairs(f:GetChildren()) do
            if m:IsA("Model") and m.PrimaryPart and not before[m] then
                local ai=getIdx(m)
                if ai and ai>=1 and ai<=N and byAttr[ai]==nil then byAttr[ai]=m end
            end
        end
        for i=1,N do
            local m=byAttr[i]
            if not (m and m.Parent) then m=matched[i] end
            if not (m and m.Parent) then
                local want=blocks[i] and blocks[i].cf.Position
                local best,bd=nil,0.30
                if want then
                    for _,c in ipairs(f:GetChildren()) do
                        if c:IsA("Model") and c.PrimaryPart and not before[c] then
                            local d=(c.PrimaryPart.Position-want).Magnitude
                            if d<bd then best,bd=c,d end
                        end
                    end
                end
                m=best
            end
            if m then out[i]=m; setIdx(m,i) end
        end
        return out
    end

    local newGen={}
    local submitMap=resolveAll()
    parallelFor(N,CFG.SCALE_CONC,function(i)
        local b=blocks[i]
        local m=submitMap[i]
        if b and m and m.Parent then
            -- 只提交服务端，绝不在本地写 Size/CFrame：
            -- 本地改的只是客户端预览值（会被下一次同步冲掉），且自检读本地值会永远假通过。
            pcall(function() scaleRF:InvokeServer(m,b.size,b.cf) end)
            newGen[#newGen+1]=m
        end
    end,function(done)
        if done%10==0 then setStatus(string.format("阶段 2/2 · %d/%d",done,N)) end
    end)

    -- 落位核对 + 补发：用重新解析的引用读真实 Size/Position/朝向，最多 3 轮。
    -- 卷尺是服务端一次性写入，相邻板挤开几帧后可能歪，多轮把被挤开的拉回去。
    task.wait(1.2)
    local function auditSize()
        local map=resolveAll()
        local bad={}
        for i=1,N do
            local item,bm=blocks[i],map[i]
            if not (bm and bm.Parent and bm.PrimaryPart) then
                bad[#bad+1]=i
            else
                local pp=bm.PrimaryPart
                local dS=(pp.Size-item.size).Magnitude
                local dP=(pp.Position-item.cf.Position).Magnitude
                local wantCF=item.cf
                local dR=wantCF.RightVector and (pp.CFrame.RightVector-wantCF.RightVector).Magnitude or 0
                local dU=wantCF.UpVector and (pp.CFrame.UpVector-wantCF.UpVector).Magnitude or 0
                if dS>0.12 or dP>0.60 or dR>0.25 or dU>0.25 then bad[#bad+1]=i end
            end
        end
        return bad,map
    end
    local bad,finalMap=auditSize()
    for round=1,3 do
        if #bad==0 then break end
        setStatus(string.format("阶段 2/2 · 补发落位 %d（第 %d 轮）",#bad,round))
        for _,i in ipairs(bad) do
            local bm=finalMap[i]
            local b=blocks[i]
            if bm and bm.Parent and b then pcall(function() scaleRF:InvokeServer(bm,b.size,b.cf) end) end
            task.wait(0.05)
        end
        task.wait(1.5)
        bad,finalMap=auditSize()
    end

    -- 返回最终确认的模型（按序号取，缺的用提交时的引用兜底）。
    local out={}
    for i=1,N do
        local bm=finalMap[i] or submitMap[i]
        if bm then out[#out+1]=bm end
    end
    for _,m in ipairs(out) do generated[#generated+1]=m end
    statsPhase="生成后实际"
    updateStatsUI()
    setStatus(string.format("完成 · 生成 %d 块（位置同预览）· %s",#out,msg or ""))
    return out
end

-- ============================================================
-- UI
-- ============================================================
local sg=Instance.new("ScreenGui")
sg.Name=GUI_NAME
sg.ResetOnSpawn=false
sg.IgnoreGuiInset=true
local okCG=pcall(function() sg.Parent=CG end)
if not okCG then sg.Parent=PG end

local W,H=760,700
local win=Instance.new("Frame")
win.Name="Window"
win.Size=UDim2.new(0,W,0,H)
win.AnchorPoint=Vector2.new(0.5,0.5)
win.Position=UDim2.new(0.5,0,0.5,0)
win.BackgroundColor3=Color3.fromRGB(255,255,255)
win.BorderSizePixel=0
win.Active=true win.Draggable=true win.ClipsDescendants=true
win.Parent=sg
corner(win,16)
CFG.ui.winStroke=stroke(win,CFG.ui.line,1,0)
grad(CFG.ui.winStroke,ColorSequence.new({
    ColorSequenceKeypoint.new(0,Color3.fromRGB(229,231,235)),
    ColorSequenceKeypoint.new(0.5,Color3.fromRGB(247,249,252)),
    ColorSequenceKeypoint.new(1,Color3.fromRGB(229,231,235)),
}),135)
grad(win,ColorSequence.new({
    ColorSequenceKeypoint.new(0,Color3.fromRGB(255,255,255)),
    ColorSequenceKeypoint.new(0.55,Color3.fromRGB(252,252,253)),
    ColorSequenceKeypoint.new(1,Color3.fromRGB(248,249,250)),
}),120)
-- v2.8 界面缩放：整窗统一缩放（设置面板/子控件自动跟随）
CFG.ui.winScale=Instance.new("UIScale")
CFG.ui.winScale.Scale=CFG.ui.scale
CFG.ui.winScale.Parent=win

-- 顶栏（v2.8 品牌区：玫瑰 + BY-NICE）
local top=Instance.new("Frame")
top.Name="TopBar"
top.Size=UDim2.new(1,0,0,46)
top.BackgroundTransparency=1
top.ZIndex=10
top.Parent=win

do
    local topBg=Instance.new("Frame")
    topBg.Size=UDim2.new(1,0,0,46)
    topBg.BackgroundColor3=Color3.fromRGB(255,255,255)
    topBg.BackgroundTransparency=0
    topBg.BorderSizePixel=0
    topBg.ZIndex=9
    topBg.Parent=top
    corner(topBg,16)
end

local accent=Instance.new("Frame")
accent.Size=UDim2.new(1,-28,0,2)
accent.Position=UDim2.new(0,14,0,44)
accent.BackgroundColor3=T.pri
accent.BorderSizePixel=0
accent.ZIndex=10
accent.Parent=top
corner(accent,2)
CFG.ui.accentGrad=grad(accent,ColorSequence.new({
    ColorSequenceKeypoint.new(0,T.pri),
    ColorSequenceKeypoint.new(1,T.sec),
}),0)

-- 顶栏底部分隔阴影（细微）
do
    local sh=Instance.new("Frame")
    sh.Size=UDim2.new(1,0,0,3)
    sh.Position=UDim2.new(0,0,0,46)
    sh.BackgroundColor3=Color3.fromRGB(17,24,39)
    sh.BackgroundTransparency=0.96
    sh.BorderSizePixel=0
    sh.ZIndex=8
    sh.Parent=top
end

local logo=Instance.new("Frame")
logo.Size=UDim2.new(0,32,0,32)
logo.Position=UDim2.new(0,12,0,7)
logo.BackgroundColor3=T.pri
logo.BorderSizePixel=0
logo.ZIndex=11
logo.Parent=top
corner(logo,10)
CFG.ui.logoGrad=grad(logo,ColorSequence.new({ColorSequenceKeypoint.new(0,T.pri),ColorSequenceKeypoint.new(1,T.sec)}),45)
local logoTxt=Instance.new("TextLabel")
logoTxt.Size=UDim2.new(1,0,1,0)
logoTxt.BackgroundTransparency=1
logoTxt.Text="❀"
logoTxt.TextColor3=Color3.new(1,1,1)
logoTxt.TextSize=18
logoTxt.Font=Enum.Font.BuilderSansBold
logoTxt.ZIndex=12
logoTxt.Parent=logo

local ttl=Instance.new("TextLabel")
ttl.Size=UDim2.new(0,92,0,20)
ttl.Position=UDim2.new(0,54,0,5)
ttl.BackgroundTransparency=1
ttl.Text="玫瑰花脚本"
ttl.TextColor3=Color3.fromRGB(17,24,39)
ttl.TextSize=17
ttl.Font=Enum.Font.BuilderSansBold
ttl.TextXAlignment=Enum.TextXAlignment.Left
ttl.ZIndex=11
ttl.Parent=top

do
    local brand=Instance.new("Frame")
    brand.Name="BrandBy"
    brand.Size=UDim2.new(0,58,0,16)
    brand.Position=UDim2.new(0,149,0,9)
    brand.BackgroundColor3=T.pri
    brand.BackgroundTransparency=0
    brand.BorderSizePixel=0
    brand.ZIndex=11
    brand.Parent=top
    corner(brand,8)
    stroke(brand,Color3.new(1,1,1),1,0.55)
    local brandTxt=Instance.new("TextLabel")
    brandTxt.Size=UDim2.new(1,0,1,0)
    brandTxt.BackgroundTransparency=1
    brandTxt.Text="BY-NICE"
    brandTxt.TextColor3=Color3.fromRGB(255,245,250)
    brandTxt.TextSize=9
    brandTxt.Font=Enum.Font.BuilderSansBold
    brandTxt.ZIndex=12
    brandTxt.Parent=brand
end

local sub=Instance.new("TextLabel")
sub.Size=UDim2.new(1,-330,0,14)
sub.Position=UDim2.new(0,55,0,27)
sub.BackgroundTransparency=1
sub.Text="点对点建造 · 实时预览"
sub.TextColor3=CFG.ui.muted
sub.TextSize=10
sub.Font=Enum.Font.BuilderSans
sub.TextXAlignment=Enum.TextXAlignment.Left
sub.ZIndex=11
sub.Parent=top

local function mkTopBtn(name,text,pos,size,bg,fg,ts)
    local b=Instance.new("TextButton")
    b.Name=name
    b.Size=size
    b.Position=pos
    b.BackgroundColor3=bg
    b.Text=text
    b.TextColor3=fg
    b.TextSize=ts or 15
    b.Font=Enum.Font.BuilderSansBold
    b.BorderSizePixel=0
    b.Active=true
    b.AutoButtonColor=false
    b.ZIndex=12
    b.Parent=top
    corner(b,(tonumber(size.Y and size.Y.Offset) or 16)/2)
    stroke(b,CFG.ui.line,1,0.2)
    return b
end
local closeBtn=mkTopBtn("BtnClose","×",UDim2.new(1,-40,0,10),UDim2.new(0,28,0,26),CFG.ui.dangerBg,CFG.ui.danger,18)
local minBtn=mkTopBtn("BtnMin","—",UDim2.new(1,-74,0,10),UDim2.new(0,28,0,26),Color3.fromRGB(247,249,252),Color3.fromRGB(55,65,81),18)
local setBtn=mkTopBtn("BtnSettings","⚙",UDim2.new(1,-110,0,10),UDim2.new(0,28,0,26),Color3.fromRGB(247,249,252),T.pri,16)

-- 顶部缩放胶囊：- [90%] +（默认 90%）
do
    local cap=Instance.new("Frame")
    cap.Name="ScaleCapsule"
    cap.Size=UDim2.new(0,94,0,24)
    cap.Position=UDim2.new(1,-210,0,11)
    cap.BackgroundColor3=Color3.fromRGB(247,249,252)
    cap.BorderSizePixel=0
    cap.ZIndex=12
    cap.Parent=top
    corner(cap,12)
    stroke(cap,CFG.ui.line,1,0.2)

    local function capBtn(txt,x)
        local b=Instance.new("TextButton")
        b.Size=UDim2.new(0,20,0,20)
        b.Position=UDim2.new(0,x,0,2)
        b.BackgroundColor3=Color3.fromRGB(255,255,255)
        b.Text=txt
        b.TextColor3=CFG.ui.text2
        b.TextSize=14
        b.Font=Enum.Font.BuilderSansBold
        b.BorderSizePixel=0
        b.AutoButtonColor=false
        b.Active=true
        b.ZIndex=13
        b.Parent=cap
        corner(b,10)
        stroke(b,CFG.ui.line,1,0.25)
        b.MouseEnter:Connect(function() b.BackgroundColor3=CFG.ui.tint(T.pri,0.88); b.TextColor3=T.pri end)
        b.MouseLeave:Connect(function() b.BackgroundColor3=Color3.fromRGB(255,255,255); b.TextColor3=CFG.ui.text2 end)
        return b
    end
    local minusBtn=capBtn("−",3)
    local plusBtn=capBtn("+",71)
    local pctLbl=Instance.new("TextLabel")
    pctLbl.Name="ScalePct"
    pctLbl.Size=UDim2.new(0,44,1,0)
    pctLbl.Position=UDim2.new(0,25,0,0)
    pctLbl.BackgroundTransparency=1
    pctLbl.Text="90%"
    pctLbl.TextColor3=CFG.ui.text2
    pctLbl.TextSize=11
    pctLbl.Font=Enum.Font.BuilderSansBold
    pctLbl.ZIndex=13
    pctLbl.Parent=cap
    CFG.ui.topScaleLbl=pctLbl
    CFG.ui.scaleSteps={0.8,0.9,1.0,1.1,1.25}
    local function stepScale(dir)
        local cur=CFG.ui.scale or 0.9
        local bestI=2
        local bestD=9e9
        for i,v in ipairs(CFG.ui.scaleSteps) do
            local d=math.abs(v-cur)
            if d<bestD then bestD=d; bestI=i end
        end
        local ni=math.clamp(bestI+dir,1,#CFG.ui.scaleSteps)
        CFG.ui.setScale(CFG.ui.scaleSteps[ni])
    end
    minusBtn.MouseButton1Click:Connect(function() stepScale(-1) end)
    plusBtn.MouseButton1Click:Connect(function() stepScale(1) end)
end

-- 标签条（建造 / 方块选定点对点）
local tabBar=Instance.new("Frame")
tabBar.Name="TabBar"
tabBar.Size=UDim2.new(1,0,0,36)
tabBar.Position=UDim2.new(0,0,0,46)
tabBar.BackgroundColor3=Color3.fromRGB(248,249,250)
tabBar.BackgroundTransparency=0
tabBar.BorderSizePixel=0
tabBar.ZIndex=6
tabBar.Parent=win
local function mkTab(name,text,x,w)
    local b=Instance.new("TextButton")
    b.Name=name
    b.Size=UDim2.new(0,w,1,-8)
    b.Position=UDim2.new(0,x,0,4)
    b.BackgroundColor3=CFG.ui.tabBg
    b.Text=text
    b.TextColor3=CFG.ui.muted
    b.TextSize=14
    b.Font=Enum.Font.SourceSans
    b.BorderSizePixel=0
    b.Active=true
    b.AutoButtonColor=false
    b.ZIndex=7
    b.Parent=tabBar
    corner(b,10)
    stroke(b,CFG.ui.line,1,0.25)
    return b
end
local tabHome=mkTab("TabHome","主页",10,80)
local tabBuild=mkTab("TabBuild","建造",98,100)
local tabBlock=mkTab("TabBlock","方块选定点对点",206,160)
CFG.toolkit.tab=mkTab("TabTools","工具栏",374,100)
CFG.toolkit.comboTab=mkTab("TabCombo","工具结合版",482,120)
CFG.ui.tabHome=tabHome
CFG.ui.tabStyle(tabBuild,true)

-- 建造页容器
local body=Instance.new("Frame")
body.Name="BuildTab"
body.Size=UDim2.new(1,0,1,-82)
body.Position=UDim2.new(0,0,0,82)
body.BackgroundTransparency=1
body.ZIndex=5
body.Parent=win

-- 方块选定点对点页容器
local blockBody=Instance.new("Frame")
blockBody.Name="BlockPickTab"
blockBody.Size=UDim2.new(1,0,1,-82)
blockBody.Position=UDim2.new(0,0,0,82)
blockBody.BackgroundTransparency=1
blockBody.ZIndex=5
blockBody.Visible=false
blockBody.Parent=win

-- 工具栏页容器（基础框架；不改动上面两页的布局）
CFG.toolkit.body=Instance.new("Frame")
CFG.toolkit.body.Name="ToolsTab"
CFG.toolkit.body.Size=UDim2.new(1,0,1,-82)
CFG.toolkit.body.Position=UDim2.new(0,0,0,82)
CFG.toolkit.body.BackgroundTransparency=1
CFG.toolkit.body.ZIndex=5
CFG.toolkit.body.Visible=false
CFG.toolkit.body.Parent=win

-- 工具结合版页容器（核心：四周移动手柄；集成 7 个原版工具的核心数据）
CFG.toolkit.comboBody=Instance.new("Frame")
CFG.toolkit.comboBody.Name="ComboTab"
CFG.toolkit.comboBody.Size=UDim2.new(1,0,1,-82)
CFG.toolkit.comboBody.Position=UDim2.new(0,0,0,82)
CFG.toolkit.comboBody.BackgroundTransparency=1
CFG.toolkit.comboBody.ZIndex=5
CFG.toolkit.comboBody.Visible=false
CFG.toolkit.comboBody.Parent=win

-- 主页容器（信息 + 快捷入口）
CFG.ui.homeBody=Instance.new("Frame")
CFG.ui.homeBody.Name="HomeTab"
CFG.ui.homeBody.Size=UDim2.new(1,0,1,-82)
CFG.ui.homeBody.Position=UDim2.new(0,0,0,82)
CFG.ui.homeBody.BackgroundTransparency=1
CFG.ui.homeBody.ZIndex=5
CFG.ui.homeBody.Visible=false
CFG.ui.homeBody.Parent=win

local pickBtn,stopPickBtn,clearPtsBtn,delLastBtn,ptsLabel,curPtLabel,ptsBox,modeBtn,closeBtn2,segInput,stepInput,axisBoxes,resetMoveBtn,optFillBtn,previewBtn,genBtn,clearPrevBtn,clearGenBtn,blockBtn,statsBox,status,BP_UI
(function()
CFG.ui.mkAccCard=function(parent,titleText,defaultOpen,contentH)
    local card=Instance.new("Frame")
    card.BackgroundColor3=CFG.ui.card
    card.BorderSizePixel=0
    card.ClipsDescendants=true
    card.ZIndex=6
    card.Parent=parent
    corner(card,10)
    stroke(card,CFG.ui.line,1,0)
    local hdr=Instance.new("TextButton")
    hdr.Size=UDim2.new(1,0,0,30)
    hdr.BackgroundTransparency=1
    hdr.Text=""
    hdr.AutoButtonColor=false
    hdr.ZIndex=8
    hdr.Parent=card
    local htxt=Instance.new("TextLabel")
    htxt.Size=UDim2.new(1,-36,1,0)
    htxt.Position=UDim2.new(0,10,0,0)
    htxt.BackgroundTransparency=1
    htxt.Text=titleText
    htxt.TextColor3=T.pri
    htxt.TextSize=12
    htxt.Font=Enum.Font.BuilderSansBold
    htxt.TextXAlignment=Enum.TextXAlignment.Left
    htxt.ZIndex=9
    htxt.Parent=hdr
    local arrow=Instance.new("TextLabel")
    arrow.Size=UDim2.new(0,20,1,0)
    arrow.Position=UDim2.new(1,-24,0,0)
    arrow.BackgroundTransparency=1
    arrow.Text=defaultOpen and "▲" or "▼"
    arrow.TextColor3=CFG.ui.muted
    arrow.TextSize=11
    arrow.Font=Enum.Font.BuilderSansBold
    arrow.ZIndex=9
    arrow.Parent=hdr
    local content=Instance.new("Frame")
    content.Position=UDim2.new(0,0,0,30)
    content.Size=UDim2.new(1,0,0,contentH)
    content.BackgroundTransparency=1
    content.ZIndex=7
    content.Parent=card
    local st={open=defaultOpen and true or false,h=contentH}
    local function apply(anim)
        local th=st.open and (30+st.h) or 30
        arrow.Text=st.open and "▲" or "▼"
        content.Visible=st.open
        if anim then
            pcall(function()
                TweenService:Create(card,TweenInfo.new(0.25,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),{Size=UDim2.new(1,0,0,th)}):Play()
            end)
        else
            card.Size=UDim2.new(1,0,0,th)
        end
    end
    hdr.MouseButton1Click:Connect(function() st.open=not st.open; apply(true) end)
    apply(false)
    card.MouseEnter:Connect(function() htxt.TextColor3=T.pri end)
    return {card=card,content=content,header=hdr,arrow=arrow,state=st}
end

CFG.ui.mkScroll=function(parent,name,size,pos)
    local sf=Instance.new("ScrollingFrame")
    sf.Name=name
    sf.Size=size
    sf.Position=pos
    sf.BackgroundColor3=CFG.ui.card
    sf.BackgroundTransparency=0
    sf.BorderSizePixel=0
    sf.ScrollBarThickness=4
    sf.ScrollBarImageColor3=CFG.ui.faint
    sf.ScrollBarImageTransparency=0.15
    sf.CanvasSize=UDim2.new(0,0,0,0)
    sf.AutomaticCanvasSize=Enum.AutomaticSize.Y
    sf.ScrollingDirection=Enum.ScrollingDirection.Y
    sf.ZIndex=6
    sf.Parent=parent
    corner(sf,10)
    stroke(sf,CFG.ui.line,1,0)
    local lay=Instance.new("UIListLayout")
    lay.Padding=UDim.new(0,8)
    lay.SortOrder=Enum.SortOrder.LayoutOrder
    lay.Parent=sf
    local pad=Instance.new("UIPadding")
    pad.PaddingTop=UDim.new(0,8)
    pad.PaddingBottom=UDim.new(0,8)
    pad.PaddingLeft=UDim.new(0,8)
    pad.PaddingRight=UDim.new(0,8)
    pad.Parent=sf
    return sf
end


CFG.ui.bigBtn=function(parent,text,pos,size,bg,fg,ts)
    local b=Instance.new("TextButton")
    b.Size=size
    b.Position=pos
    b.BackgroundColor3=bg
    b.Text=text
    b.TextColor3=fg or ((bg==CFG.ui.dangerBg) and CFG.ui.danger or CFG.ui.fgFor(bg))
    b.TextSize=ts or 12
    b.Font=Enum.Font.SourceSans
    b.BorderSizePixel=0
    b.Active=true
    b.AutoButtonColor=false
    b.ZIndex=8
    b.Parent=parent
    corner(b,10)
    local bsc=(CFG.ui.lum(bg)>0.62) and CFG.ui.line or Color3.new(1,1,1)
    stroke(b,bsc,1,(CFG.ui.lum(bg)>0.62) and 0.2 or 0.72)
    return b
end

bigBtn=CFG.ui.bigBtn

local function _build()
-- 左栏 / 右栏（v2.9+ 紧凑布局 + 折叠卡片）
local left=CFG.ui.mkScroll(body,"LeftPanel",UDim2.new(0,320,1,-16),UDim2.new(0,8,0,8))
CFG.ui.cardStroke=left:FindFirstChildOfClass("UIStroke")
grad(CFG.ui.cardStroke,ColorSequence.new({
    ColorSequenceKeypoint.new(0,Color3.fromRGB(229,231,235)),
    ColorSequenceKeypoint.new(0.55,Color3.fromRGB(247,249,252)),
    ColorSequenceKeypoint.new(1,Color3.fromRGB(229,231,235)),
}),135)

-- [坐标识别] 默认展开
local accPick=CFG.ui.mkAccCard(left,"◆ 坐标识别（世界坐标）",true,228)
accPick.card.LayoutOrder=1
pickBtn=bigBtn(accPick.content,"识别坐标（点我开始）",UDim2.new(0,4,0,2),UDim2.new(1,-8,0,32),T.pri,nil,13)
stopPickBtn=bigBtn(accPick.content,"停止识别",UDim2.new(0,4,0,38),UDim2.new(0.5,-6,0,28),Color3.fromRGB(247,249,252),nil,12)
clearPtsBtn=bigBtn(accPick.content,"清空点",UDim2.new(0.5,2,0,38),UDim2.new(0.5,-6,0,28),CFG.ui.dangerBg,nil,12)
delLastBtn=bigBtn(accPick.content,"删最后一个点",UDim2.new(0,4,0,70),UDim2.new(1,-8,0,26),Color3.fromRGB(247,249,252),nil,11)
ptsLabel=Instance.new("TextLabel")
ptsLabel.Size=UDim2.new(1,-8,0,16)
ptsLabel.Position=UDim2.new(0,4,0,100)
ptsLabel.BackgroundTransparency=1
ptsLabel.Text="点数: 0"
ptsLabel.TextColor3=Color3.fromRGB(55,65,81)
ptsLabel.TextSize=12
ptsLabel.Font=Enum.Font.BuilderSansMedium
ptsLabel.TextXAlignment=Enum.TextXAlignment.Left
ptsLabel.ZIndex=7
ptsLabel.Parent=accPick.content
curPtLabel=Instance.new("TextLabel")
curPtLabel.Size=UDim2.new(1,-8,0,14)
curPtLabel.Position=UDim2.new(0,4,0,116)
curPtLabel.BackgroundTransparency=1
curPtLabel.Text="当前点: —"
curPtLabel.TextColor3=T.pri
curPtLabel.TextSize=11
curPtLabel.Font=Enum.Font.BuilderSansMedium
curPtLabel.TextXAlignment=Enum.TextXAlignment.Left
curPtLabel.ZIndex=7
curPtLabel.Parent=accPick.content
ptsBox=Instance.new("TextLabel")
ptsBox.Size=UDim2.new(1,-8,0,88)
ptsBox.Position=UDim2.new(0,4,0,134)
ptsBox.BackgroundColor3=Color3.fromRGB(249,250,251)
ptsBox.BorderSizePixel=0
ptsBox.Text="（还没有点）"
ptsBox.TextColor3=Color3.fromRGB(107,114,128)
ptsBox.TextSize=11
ptsBox.Font=Enum.Font.BuilderSans
ptsBox.TextXAlignment=Enum.TextXAlignment.Left
ptsBox.TextYAlignment=Enum.TextYAlignment.Top
ptsBox.TextWrapped=true
ptsBox.ZIndex=7
ptsBox.Parent=accPick.content
corner(ptsBox,8)

-- [模式] 默认展开
local accMode=CFG.ui.mkAccCard(left,"◆ 模式",true,110)
accMode.card.LayoutOrder=2
modeBtn=bigBtn(accMode.content,"边框模式",UDim2.new(0,4,0,2),UDim2.new(0.5,-6,0,28),Color3.fromRGB(247,249,252),nil,12)
closeBtn2=bigBtn(accMode.content,"闭合: 关",UDim2.new(0.5,2,0,2),UDim2.new(0.5,-6,0,28),Color3.fromRGB(247,249,252),nil,12)
hullBtn=bigBtn(accMode.content,"外轮廓(乱点): 关",UDim2.new(0,4,0,72),UDim2.new(1,-8,0,28),Color3.fromRGB(247,249,252),nil,11)
local thickBoxRow=Instance.new("Frame")
thickBoxRow.Size=UDim2.new(1,-8,0,32)
thickBoxRow.Position=UDim2.new(0,4,0,36)
thickBoxRow.BackgroundColor3=Color3.fromRGB(249,250,251)
thickBoxRow.BorderSizePixel=0
thickBoxRow.ZIndex=7
thickBoxRow.Parent=accMode.content
corner(thickBoxRow,8)
local thickLbl=Instance.new("TextLabel")
thickLbl.Size=UDim2.new(1,-110,1,0)
thickLbl.Position=UDim2.new(0,8,0,0)
thickLbl.BackgroundTransparency=1
thickLbl.Text="方块粗细 (thickness)"
thickLbl.TextColor3=Color3.fromRGB(55,65,81)
thickLbl.TextSize=11
thickLbl.Font=Enum.Font.BuilderSansMedium
thickLbl.TextXAlignment=Enum.TextXAlignment.Left
thickLbl.ZIndex=8
thickLbl.Parent=thickBoxRow
local thickInput=Instance.new("TextBox")
thickInput.Size=UDim2.new(0,86,0,24)
thickInput.Position=UDim2.new(1,-92,0,4)
thickInput.BackgroundColor3=Color3.fromRGB(249,250,251)
thickInput.TextColor3=T.pri
thickInput.Text=tostring(CFG.thickness)
thickInput.TextSize=14
thickInput.Font=Enum.Font.BuilderSansBold
thickInput.BorderSizePixel=0
thickInput.ClearTextOnFocus=false
thickInput.ZIndex=8
thickInput.Parent=thickBoxRow
corner(thickInput,8)
thickInput.FocusLost:Connect(function()
    local n=tonumber(thickInput.Text)
    if n then CFG.thickness=clamp(n,0.25,20); thickInput.Text=tostring(CFG.thickness); schedulePreview() end
end)
local segRow=Instance.new("Frame")
segRow.Size=UDim2.new(1,-8,0,32)
segRow.Position=UDim2.new(0,4,0,72)
segRow.BackgroundColor3=Color3.fromRGB(249,250,251)
segRow.BorderSizePixel=0
segRow.ZIndex=7
segRow.Parent=accMode.content
corner(segRow,8)
local segLbl=Instance.new("TextLabel")
segLbl.Size=UDim2.new(1,-110,1,0)
segLbl.Position=UDim2.new(0,8,0,0)
segLbl.BackgroundTransparency=1
segLbl.Text="边框单段最大长度"
segLbl.TextColor3=Color3.fromRGB(55,65,81)
segLbl.TextSize=11
segLbl.Font=Enum.Font.BuilderSansMedium
segLbl.TextXAlignment=Enum.TextXAlignment.Left
segLbl.ZIndex=8
segLbl.Parent=segRow
segInput=Instance.new("TextBox")
segInput.Size=UDim2.new(0,86,0,24)
segInput.Position=UDim2.new(1,-92,0,4)
segInput.BackgroundColor3=Color3.fromRGB(249,250,251)
segInput.TextColor3=T.pri
segInput.Text=tostring(CFG.borderMaxSeg)
segInput.TextSize=14
segInput.Font=Enum.Font.BuilderSansBold
segInput.BorderSizePixel=0
segInput.ClearTextOnFocus=false
segInput.ZIndex=8
segInput.Parent=segRow
corner(segInput,8)
segInput.FocusLost:Connect(function()
    local n=tonumber(segInput.Text)
    if n then CFG.borderMaxSeg=clamp(n,0.5,500); segInput.Text=tostring(CFG.borderMaxSeg); schedulePreview() end
end)

-- [预览移动] 默认收起
local accMove=CFG.ui.mkAccCard(left,"◆ 预览移动（局部偏移 X/Y/Z）",false,170)
accMove.card.LayoutOrder=3
local stepRow=Instance.new("Frame")
stepRow.Size=UDim2.new(1,-8,0,32)
stepRow.Position=UDim2.new(0,4,0,2)
stepRow.BackgroundColor3=Color3.fromRGB(249,250,251)
stepRow.BorderSizePixel=0
stepRow.ZIndex=7
stepRow.Parent=accMove.content
corner(stepRow,8)
local stepLbl=Instance.new("TextLabel")
stepLbl.Size=UDim2.new(1,-110,1,0)
stepLbl.Position=UDim2.new(0,8,0,0)
stepLbl.BackgroundTransparency=1
stepLbl.Text="移动数值（每点 + 的步长）"
stepLbl.TextColor3=Color3.fromRGB(55,65,81)
stepLbl.TextSize=11
stepLbl.Font=Enum.Font.BuilderSansMedium
stepLbl.TextXAlignment=Enum.TextXAlignment.Left
stepLbl.ZIndex=8
stepLbl.Parent=stepRow
stepInput=Instance.new("TextBox")
stepInput.Size=UDim2.new(0,86,0,24)
stepInput.Position=UDim2.new(1,-92,0,4)
stepInput.BackgroundColor3=Color3.fromRGB(249,250,251)
stepInput.TextColor3=T.pri
stepInput.Text="0"
stepInput.TextSize=14
stepInput.Font=Enum.Font.BuilderSansBold
stepInput.BorderSizePixel=0
stepInput.ClearTextOnFocus=false
stepInput.ZIndex=8
stepInput.Parent=stepRow
corner(stepInput,8)
stepInput.FocusLost:Connect(function()
    local n=tonumber(stepInput.Text)
    if n then CFG.moveStep=n; stepInput.Text=tostring(n) end
end)

axisBoxes={}
local function axisRow(axis,y)
    local row=Instance.new("Frame")
    row.Size=UDim2.new(1,-8,0,32)
    row.Position=UDim2.new(0,4,0,y)
    row.BackgroundColor3=Color3.fromRGB(249,250,251)
    row.BorderSizePixel=0
    row.ZIndex=7
    row.Parent=accMove.content
    corner(row,8)
    local al=Instance.new("TextLabel")
    al.Size=UDim2.new(0,24,1,0)
    al.Position=UDim2.new(0,8,0,0)
    al.BackgroundTransparency=1
    al.Text=axis
    al.TextColor3=T.pri
    al.TextSize=13
    al.Font=Enum.Font.BuilderSansBold
    al.ZIndex=8
    al.Parent=row
    local box=Instance.new("TextBox")
    box.Size=UDim2.new(0,110,0,24)
    box.Position=UDim2.new(0,34,0,4)
    box.BackgroundColor3=Color3.fromRGB(249,250,251)
    box.TextColor3=Color3.fromRGB(17,24,39)
    box.Text="0"
    box.TextSize=14
    box.Font=Enum.Font.BuilderSansBold
    box.BorderSizePixel=0
    box.ClearTextOnFocus=false
    box.ZIndex=8
    box.Parent=row
    corner(box,8)
    local plus=bigBtn(row,"+"..axis,UDim2.new(1,-96,0,4),UDim2.new(0,88,0,24),Color3.fromRGB(247,249,252),nil,12)
    axisBoxes[axis]=box
    local function applyOffsetFromBoxes()
        local x=tonumber(axisBoxes.X.Text) or CFG.offset.X
        local yv=tonumber(axisBoxes.Y.Text) or CFG.offset.Y
        local z=tonumber(axisBoxes.Z.Text) or CFG.offset.Z
        CFG.offset=Vector3.new(x,yv,z)
        schedulePreview()
    end
    box.FocusLost:Connect(function()
        local n=tonumber(box.Text)
        if n then box.Text=tostring(n) end
        applyOffsetFromBoxes()
    end)
    plus.MouseButton1Click:Connect(function()
        local n=(tonumber(box.Text) or 0)+CFG.moveStep
        box.Text=tostring(n)
        applyOffsetFromBoxes()
    end)
end
axisRow("X",38)
axisRow("Y",74)
axisRow("Z",110)
resetMoveBtn=bigBtn(accMove.content,"重置移动(X/Y/Z=0)",UDim2.new(0,4,0,146),UDim2.new(1,-8,0,26),Color3.fromRGB(247,249,252),nil,11)
resetMoveBtn.MouseButton1Click:Connect(function()
    axisBoxes.X.Text="0" axisBoxes.Y.Text="0" axisBoxes.Z.Text="0"
    CFG.offset=Vector3.new(0,0,0)
    schedulePreview()
end)

-- [内部填充优化] 默认收起
local accFill=CFG.ui.mkAccCard(left,"◆ 内部填充优化（通用几何）",false,166)
accFill.card.LayoutOrder=4
local function numRow(label,y,value,minv,maxv,onChange)
    local row=Instance.new("Frame")
    row.Size=UDim2.new(1,-8,0,32)
    row.Position=UDim2.new(0,4,0,y)
    row.BackgroundColor3=Color3.fromRGB(249,250,251)
    row.BorderSizePixel=0
    row.ZIndex=7
    row.Parent=accFill.content
    corner(row,8)
    local l=Instance.new("TextLabel")
    l.Size=UDim2.new(1,-110,1,0)
    l.Position=UDim2.new(0,8,0,0)
    l.BackgroundTransparency=1
    l.Text=label
    l.TextColor3=Color3.fromRGB(55,65,81)
    l.TextSize=11
    l.Font=Enum.Font.BuilderSansMedium
    l.TextXAlignment=Enum.TextXAlignment.Left
    l.ZIndex=8
    l.Parent=row
    local box=Instance.new("TextBox")
    box.Size=UDim2.new(0,86,0,24)
    box.Position=UDim2.new(1,-92,0,4)
    box.BackgroundColor3=Color3.fromRGB(249,250,251)
    box.TextColor3=T.pri
    box.Text=tostring(value)
    box.TextSize=14
    box.Font=Enum.Font.BuilderSansBold
    box.BorderSizePixel=0
    box.ClearTextOnFocus=false
    box.ZIndex=8
    box.Parent=row
    corner(box,8)
    box.FocusLost:Connect(function()
        local n=tonumber(box.Text)
        if n then n=clamp(n,minv,maxv); box.Text=tostring(n); onChange(n) end
    end)
    return box
end
numRow("内部填充块最大长度",2,CFG.fillMaxLen,1,500,function(n) CFG.fillMaxLen=n; schedulePreview() end)
numRow("内部填充块最小尺寸",38,CFG.fillMinSize,0.25,50,function(n) CFG.fillMinSize=n; schedulePreview() end)

-- v3.10.4：greedyOnly 开关在活动算法 layered 下置灰 + 标注"(贪)"，点击给出提示
CFG.ui.greedyOnlySyncs={}
local function toggleBtn2(text,pos,size,get,set,greedyOnly)
    local b=bigBtn(accFill.content,text,pos,size,Color3.fromRGB(247,249,252),nil,11)
    local function sync()
        local on=get()
        local active=(not greedyOnly) or (CFG.fillAlgo=="greedy")
        b.BackgroundColor3=(on and active) and CFG.ui.tint(T.pri,0.88) or CFG.ui.card2
        b.TextColor3=active and (on and T.pri or CFG.ui.text2) or CFG.ui.faint
        b.Text=text..(greedyOnly and "(贪)" or "")..(on and " ✓" or "")
    end
    sync()
    CFG.ui.syncFns[#CFG.ui.syncFns+1]=sync
    if greedyOnly then CFG.ui.greedyOnlySyncs[#CFG.ui.greedyOnlySyncs+1]=sync end
    local last=-1
    local function once()
        local now=os.clock()
        if last>=0 and now-last<0.2 then return end
        last=now
        if greedyOnly and CFG.fillAlgo~="greedy" then
            setStatus("「"..text.."」仅在贪心(greedy)算法下生效，请先切换填充算法"); return
        end
        set(not get()); sync()
    end
    b.MouseButton1Click:Connect(once)
    b.InputBegan:Connect(function(inp,processed)
        if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
    end)
    return b
end
toggleBtn2("自动合并",UDim2.new(0,4,0,74),UDim2.new(0.5,-6,0,28),
    function() return CFG.autoMerge end,function(v) CFG.autoMerge=v; schedulePreview() end,true)
toggleBtn2("优先大块填充",UDim2.new(0.5,2,0,74),UDim2.new(0.5,-6,0,28),
    function() return CFG.preferLarge end,function(v) CFG.preferLarge=v; schedulePreview() end,true)
toggleBtn2("边界检测",UDim2.new(0,4,0,106),UDim2.new(0.5,-6,0,28),
    function() return CFG.boundaryCheck end,function(v) CFG.boundaryCheck=v; schedulePreview() end,true)
toggleBtn2("尖角优化",UDim2.new(0.5,2,0,106),UDim2.new(0.5,-6,0,28),
    function() return CFG.cornerOpt end,function(v) CFG.cornerOpt=v; schedulePreview() end,true)
optFillBtn=toggleBtn2("通用优化填充",UDim2.new(0,4,0,138),UDim2.new(1,-8,0,28),
    function() return CFG.optimizeFill end,function(v) CFG.optimizeFill=v; schedulePreview() end)

-- v3.10.4：填充算法切换按钮。layered=活动的水平分层填充（默认），
-- greedy=旧贪心体素填充——只有切到 greedy，上面 4 个"(贪)"开关才真正生效。
local algoBtn=bigBtn(accFill.content,"填充算法：分层",UDim2.new(0,4,0,170),UDim2.new(1,-8,0,28),
    Color3.fromRGB(247,249,252),nil,11)
local function syncAlgo()
    local greedy=(CFG.fillAlgo=="greedy")
    algoBtn.BackgroundColor3=greedy and CFG.ui.tint(T.pri,0.88) or CFG.ui.card2
    algoBtn.TextColor3=greedy and T.pri or CFG.ui.text2
    algoBtn.Text="填充算法："..(greedy and "贪心(greedy)" or "分层(layered)")
    for _,fn in ipairs(CFG.ui.greedyOnlySyncs or {}) do pcall(fn) end
end
CFG.ui.syncFns[#CFG.ui.syncFns+1]=syncAlgo
syncAlgo()
local algoLast=-1
local function algoOnce()
    local now=os.clock()
    if algoLast>=0 and now-algoLast<0.2 then return end
    algoLast=now
    CFG.fillAlgo=(CFG.fillAlgo=="greedy") and "layered" or "greedy"
    setStatus("填充算法已切换为 "..CFG.fillAlgo..(CFG.fillAlgo=="greedy" and "（4 个贪心开关现可生效）" or "（贪心开关不适用）"))
    syncAlgo()
    schedulePreview()
end
algoBtn.MouseButton1Click:Connect(algoOnce)
algoBtn.InputBegan:Connect(function(inp,processed)
    if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then algoOnce() end
end)

-- 右栏（紧凑，可滚动）
local right=Instance.new("ScrollingFrame")
right.Size=UDim2.new(1,-340,1,-16)
right.Position=UDim2.new(0,332,0,8)
right.BackgroundTransparency=1
right.BorderSizePixel=0
right.ScrollBarThickness=4
right.ScrollBarImageColor3=CFG.ui.faint
right.ScrollBarImageTransparency=0.15
right.CanvasSize=UDim2.new(0,0,0,760)
right.ScrollingDirection=Enum.ScrollingDirection.Y
right.ZIndex=5
right.Parent=body
local rightTitle=Instance.new("TextLabel")
rightTitle.Size=UDim2.new(1,0,0,18)
rightTitle.Position=UDim2.new(0,0,0,2)
rightTitle.BackgroundTransparency=1
rightTitle.Text="◆ 操作"
rightTitle.TextColor3=T.pri
rightTitle.TextSize=12
rightTitle.Font=Enum.Font.BuilderSansBold
rightTitle.TextXAlignment=Enum.TextXAlignment.Left
rightTitle.ZIndex=6
rightTitle.Parent=right
previewBtn=bigBtn(right,"实时预览（刷新）",UDim2.new(0,0,0,24),UDim2.new(1,0,0,34),Color3.fromRGB(247,249,252),nil,14)
genBtn=bigBtn(right,"★ 生成",UDim2.new(0,0,0,64),UDim2.new(1,0,0,38),T.pri,nil,16)
stroke(genBtn,CFG.ui.tint(T.pri,0.7),1.5,0.3)
clearPrevBtn=bigBtn(right,"清除预览",UDim2.new(0,0,0,108),UDim2.new(1,0,0,30),CFG.ui.dangerBg,nil,12)
clearGenBtn=bigBtn(right,"清除生成",UDim2.new(0,0,0,144),UDim2.new(1,0,0,30),CFG.ui.dangerBg,nil,12)
blockBtn=bigBtn(right,"方块: 塑料 (PlasticBlock)",UDim2.new(0,0,0,182),UDim2.new(1,0,0,30),Color3.fromRGB(247,249,252),nil,11)
blockBtn.MouseButton1Click:Connect(function()
    blockIdx=blockIdx%#BLOCK_LIST+1
    CFG.blockName=BLOCK_LIST[blockIdx]
    blockBtn.Text="方块: "..BLOCK_LABEL[blockIdx].." ("..CFG.blockName..")"
end)
local statsTitle=Instance.new("TextLabel")
statsTitle.Size=UDim2.new(1,0,0,16)
statsTitle.Position=UDim2.new(0,0,0,220)
statsTitle.BackgroundTransparency=1
statsTitle.Text="◆ 生成统计（零件数量对比）"
statsTitle.TextColor3=T.pri
statsTitle.TextSize=12
statsTitle.Font=Enum.Font.BuilderSansBold
statsTitle.TextXAlignment=Enum.TextXAlignment.Left
statsTitle.ZIndex=6
statsTitle.Parent=right
statsBox=Instance.new("TextLabel")
statsBox.Size=UDim2.new(1,0,0,210)
statsBox.Position=UDim2.new(0,0,0,240)
statsBox.BackgroundColor3=Color3.fromRGB(249,250,251)
statsBox.BackgroundTransparency=0
statsBox.Text="【生成前预估】\n尚无预览"
statsBox.TextColor3=Color3.fromRGB(55,65,81)
statsBox.TextSize=12
statsBox.Font=Enum.Font.BuilderSans
statsBox.TextXAlignment=Enum.TextXAlignment.Left
statsBox.TextYAlignment=Enum.TextYAlignment.Top
statsBox.TextWrapped=true
statsBox.BorderSizePixel=0
statsBox.ZIndex=6
statsBox.Parent=right
corner(statsBox,8)

statsPhase="生成前预估"
updateStatsUI=function()
    local s=CFG.lastStats or {}
    local fb=s.fillBefore or 0; local fa=s.fillAfter or 0
    local tb=s.totalBefore or 0; local ta=s.totalAfter or 0
    local txt=string.format(
      "【%s】\n边框零件:   %d\n内部填充:   %d → %d\n总零件:     %d → %d\n零件减少:   %.1f%%\n──────────────\n边界溢出:   %d\n不合理缝隙: %.1f%%\n几何误差:   %.4f\n填充矩形数: %d",
      statsPhase, s.border or 0, fb, fa, tb, ta, (s.reduction or 0)*100,
      s.overflow or 0, (s.gap or 0)*100, s.error or 0, s.fillRectCount or 0)
    statsBox.Text=txt
    if BP_UI.statsBox then BP_UI.statsBox.Text=txt end
end

status=Instance.new("TextLabel")
status.Size=UDim2.new(1,0,0,120)
status.Position=UDim2.new(0,0,0,458)
status.BackgroundColor3=Color3.fromRGB(249,250,251)
status.BackgroundTransparency=0
status.Text="  就绪 · 点「识别坐标」开始"
status.TextColor3=Color3.fromRGB(107,114,128)
status.TextSize=12
status.Font=Enum.Font.BuilderSans
status.TextXAlignment=Enum.TextXAlignment.Left
status.TextYAlignment=Enum.TextYAlignment.Top
status.TextWrapped=true
status.BorderSizePixel=0
status.ZIndex=6
status.Parent=right
corner(status,8)
local help=Instance.new("TextLabel")
help.Size=UDim2.new(1,0,0,140)
help.Position=UDim2.new(0,0,0,586)
help.BackgroundTransparency=1
help.Text="世界坐标：鼠标拾取的点（X/Y/Z 绝对值）\n局部坐标：下方 X/Y/Z 输入 = 相对偏移，默认 0\n\n识别坐标 → 世界左键记点 → 依次连成线\n临时线（鼠标跟随）只用于预览，不参与生成。\n三点以上开「闭合」+ 实心模式可填充内部。\n生成位置 = 预览位置（同一批方块）。"
help.TextColor3=Color3.fromRGB(107,114,128)
help.TextSize=11
help.Font=Enum.Font.BuilderSans
help.TextXAlignment=Enum.TextXAlignment.Left
help.TextYAlignment=Enum.TextYAlignment.Top
help.TextWrapped=true
help.ZIndex=7
help.Parent=right
end
local function _block()
do
-- ============================================================
-- 标签页2 UI：方块选定点对点（紧凑 + 折叠卡片）
-- ============================================================
local bpLeft=CFG.ui.mkScroll(blockBody,"BlockLeft",UDim2.new(0,320,1,-16),UDim2.new(0,8,0,8))

-- [点选方块] 默认展开
local bAccPick=CFG.ui.mkAccCard(bpLeft,"◆ 点选方块（点方块 = 取中心为点）",true,228)
bAccPick.card.LayoutOrder=1
local bpPickBtn=bigBtn(bAccPick.content,"点选方块（点我开始）",UDim2.new(0,4,0,2),UDim2.new(1,-8,0,32),T.pri,nil,13)
local bpStopBtn=bigBtn(bAccPick.content,"停止点选",UDim2.new(0,4,0,38),UDim2.new(0.5,-6,0,28),Color3.fromRGB(247,249,252),nil,12)
local bpClearBtn=bigBtn(bAccPick.content,"清空方块点",UDim2.new(0.5,2,0,38),UDim2.new(0.5,-6,0,28),CFG.ui.dangerBg,nil,12)
local bpUndoBtn=bigBtn(bAccPick.content,"撤销上一个方块",UDim2.new(0,4,0,70),UDim2.new(1,-8,0,26),Color3.fromRGB(247,249,252),nil,11)
local bpPtsLabel=Instance.new("TextLabel")
bpPtsLabel.Size=UDim2.new(1,-8,0,16)
bpPtsLabel.Position=UDim2.new(0,4,0,100)
bpPtsLabel.BackgroundTransparency=1
bpPtsLabel.Text="方块点: 0"
bpPtsLabel.TextColor3=Color3.fromRGB(55,65,81)
bpPtsLabel.TextSize=12
bpPtsLabel.Font=Enum.Font.BuilderSansMedium
bpPtsLabel.TextXAlignment=Enum.TextXAlignment.Left
bpPtsLabel.ZIndex=7
bpPtsLabel.Parent=bAccPick.content
local bpCurLabel=Instance.new("TextLabel")
bpCurLabel.Size=UDim2.new(1,-8,0,14)
bpCurLabel.Position=UDim2.new(0,4,0,116)
bpCurLabel.BackgroundTransparency=1
bpCurLabel.Text="当前方块: —"
bpCurLabel.TextColor3=T.pri
bpCurLabel.TextSize=11
bpCurLabel.Font=Enum.Font.BuilderSansMedium
bpCurLabel.TextXAlignment=Enum.TextXAlignment.Left
bpCurLabel.ZIndex=7
bpCurLabel.Parent=bAccPick.content
local bpPtsBox=Instance.new("TextLabel")
bpPtsBox.Size=UDim2.new(1,-8,0,88)
bpPtsBox.Position=UDim2.new(0,4,0,134)
bpPtsBox.BackgroundColor3=Color3.fromRGB(249,250,251)
bpPtsBox.BorderSizePixel=0
bpPtsBox.Text="（还没有方块点）"
bpPtsBox.TextColor3=Color3.fromRGB(107,114,128)
bpPtsBox.TextSize=11
bpPtsBox.Font=Enum.Font.BuilderSans
bpPtsBox.TextXAlignment=Enum.TextXAlignment.Left
bpPtsBox.TextYAlignment=Enum.TextYAlignment.Top
bpPtsBox.TextWrapped=true
bpPtsBox.ZIndex=7
bpPtsBox.Parent=bAccPick.content
corner(bpPtsBox,8)

-- [模式] 默认展开（与建造页同步）
local bAccMode=CFG.ui.mkAccCard(bpLeft,"◆ 模式（本页独立）",true,110)
bAccMode.card.LayoutOrder=2
local bpModeBtn=bigBtn(bAccMode.content,"边框模式",UDim2.new(0,4,0,2),UDim2.new(0.5,-6,0,28),Color3.fromRGB(247,249,252),nil,12)
local bpCloseBtn=bigBtn(bAccMode.content,"闭合: 关",UDim2.new(0.5,2,0,2),UDim2.new(0.5,-6,0,28),Color3.fromRGB(247,249,252),nil,12)
local bpHullBtn=bigBtn(bAccMode.content,"外轮廓(乱点): 关",UDim2.new(0,4,0,72),UDim2.new(1,-8,0,28),Color3.fromRGB(247,249,252),nil,11)
local bpThickRow=Instance.new("Frame")
bpThickRow.Size=UDim2.new(1,-8,0,32)
bpThickRow.Position=UDim2.new(0,4,0,36)
bpThickRow.BackgroundColor3=Color3.fromRGB(249,250,251)
bpThickRow.BorderSizePixel=0
bpThickRow.ZIndex=7
bpThickRow.Parent=bAccMode.content
corner(bpThickRow,8)
local bpThickLbl=Instance.new("TextLabel")
bpThickLbl.Size=UDim2.new(1,-110,1,0)
bpThickLbl.Position=UDim2.new(0,8,0,0)
bpThickLbl.BackgroundTransparency=1
bpThickLbl.Text="方块粗细 (thickness)"
bpThickLbl.TextColor3=Color3.fromRGB(55,65,81)
bpThickLbl.TextSize=11
bpThickLbl.Font=Enum.Font.BuilderSansMedium
bpThickLbl.TextXAlignment=Enum.TextXAlignment.Left
bpThickLbl.ZIndex=8
bpThickLbl.Parent=bpThickRow
local bpThickInput=Instance.new("TextBox")
bpThickInput.Size=UDim2.new(0,86,0,24)
bpThickInput.Position=UDim2.new(1,-92,0,4)
bpThickInput.BackgroundColor3=Color3.fromRGB(249,250,251)
bpThickInput.TextColor3=T.pri
bpThickInput.Text=tostring(CFG.thickness)
bpThickInput.TextSize=14
bpThickInput.Font=Enum.Font.BuilderSansBold
bpThickInput.BorderSizePixel=0
bpThickInput.ClearTextOnFocus=false
bpThickInput.ZIndex=8
bpThickInput.Parent=bpThickRow
corner(bpThickInput,8)
bpThickInput.FocusLost:Connect(function()
    local n=tonumber(bpThickInput.Text)
    if n then
        CFG.thickness=clamp(n,0.25,20); bpThickInput.Text=tostring(CFG.thickness)
        if thickInput then thickInput.Text=bpThickInput.Text end
        schedulePreview()
    end
end)

-- [填充] 默认收起
local bAccFill=CFG.ui.mkAccCard(bpLeft,"◆ 填充（水平分层，与建造页共用）",false,120)
bAccFill.card.LayoutOrder=3
local bpHint=Instance.new("TextLabel")
bpHint.Size=UDim2.new(1,-8,1,-4)
bpHint.Position=UDim2.new(0,4,0,2)
bpHint.BackgroundTransparency=1
bpHint.Text="选好一圈方块后开「闭合」+「实心模式」，\n内部按水平分层法自动填充：从底到顶逐层\n取真实左右边界，层间相接，不外突、无空洞。\n填充完成后自动做覆盖检测（统计栏可见）。\n\n提示：再点同一个方块 = 取消该点。"
bpHint.TextColor3=Color3.fromRGB(107,114,128)
bpHint.TextSize=11
bpHint.Font=Enum.Font.BuilderSans
bpHint.TextXAlignment=Enum.TextXAlignment.Left
bpHint.TextYAlignment=Enum.TextYAlignment.Top
bpHint.TextWrapped=true
bpHint.ZIndex=7
bpHint.Parent=bAccFill.content

local bpRight=Instance.new("ScrollingFrame")
bpRight.Size=UDim2.new(1,-340,1,-16)
bpRight.Position=UDim2.new(0,332,0,8)
bpRight.BackgroundTransparency=1
bpRight.BorderSizePixel=0
bpRight.ScrollBarThickness=4
bpRight.ScrollBarImageColor3=CFG.ui.faint
bpRight.ScrollBarImageTransparency=0.15
bpRight.CanvasSize=UDim2.new(0,0,0,760)
bpRight.ScrollingDirection=Enum.ScrollingDirection.Y
bpRight.ZIndex=5
bpRight.Parent=blockBody
local bpRightTitle=Instance.new("TextLabel")
bpRightTitle.Size=UDim2.new(1,0,0,18)
bpRightTitle.Position=UDim2.new(0,0,0,2)
bpRightTitle.BackgroundTransparency=1
bpRightTitle.Text="◆ 操作"
bpRightTitle.TextColor3=T.pri
bpRightTitle.TextSize=12
bpRightTitle.Font=Enum.Font.BuilderSansBold
bpRightTitle.TextXAlignment=Enum.TextXAlignment.Left
bpRightTitle.ZIndex=6
bpRightTitle.Parent=bpRight
local bpPreviewBtn=bigBtn(bpRight,"预览（放一个方块刷新一次）",UDim2.new(0,0,0,24),UDim2.new(1,0,0,34),Color3.fromRGB(247,249,252),nil,13)
local bpGenBtn=bigBtn(bpRight,"★ 生成",UDim2.new(0,0,0,64),UDim2.new(1,0,0,38),T.pri,nil,16)
stroke(bpGenBtn,CFG.ui.tint(T.pri,0.7),1.5,0.3)
local bpClearPrevBtn=bigBtn(bpRight,"清除预览",UDim2.new(0,0,0,108),UDim2.new(1,0,0,30),CFG.ui.dangerBg,nil,12)
local bpClearGenBtn=bigBtn(bpRight,"清除生成",UDim2.new(0,0,0,144),UDim2.new(1,0,0,30),CFG.ui.dangerBg,nil,12)
local bpBlockBtn=bigBtn(bpRight,"方块: 塑料 (PlasticBlock)",UDim2.new(0,0,0,182),UDim2.new(1,0,0,30),Color3.fromRGB(247,249,252),nil,11)
local bpStatsBox=Instance.new("TextLabel")
bpStatsBox.Size=UDim2.new(1,0,0,210)
bpStatsBox.Position=UDim2.new(0,0,0,240)
bpStatsBox.BackgroundColor3=Color3.fromRGB(249,250,251)
bpStatsBox.BackgroundTransparency=0
bpStatsBox.Text="【生成前预估】\n尚无预览"
bpStatsBox.TextColor3=Color3.fromRGB(55,65,81)
bpStatsBox.TextSize=12
bpStatsBox.Font=Enum.Font.BuilderSans
bpStatsBox.TextXAlignment=Enum.TextXAlignment.Left
bpStatsBox.TextYAlignment=Enum.TextYAlignment.Top
bpStatsBox.TextWrapped=true
bpStatsBox.BorderSizePixel=0
bpStatsBox.ZIndex=6
bpStatsBox.Parent=bpRight
corner(bpStatsBox,8)
local bpStatus=Instance.new("TextLabel")
bpStatus.Size=UDim2.new(1,0,0,120)
bpStatus.Position=UDim2.new(0,0,0,458)
bpStatus.BackgroundColor3=Color3.fromRGB(249,250,251)
bpStatus.BackgroundTransparency=0
bpStatus.Text="  就绪 · 点「点选方块」开始"
bpStatus.TextColor3=Color3.fromRGB(107,114,128)
bpStatus.TextSize=12
bpStatus.Font=Enum.Font.BuilderSans
bpStatus.TextXAlignment=Enum.TextXAlignment.Left
bpStatus.TextYAlignment=Enum.TextYAlignment.Top
bpStatus.TextWrapped=true
bpStatus.BorderSizePixel=0
bpStatus.ZIndex=6
bpStatus.Parent=bpRight
corner(bpStatus,8)
local bpHlp=Instance.new("TextLabel")
bpHlp.Size=UDim2.new(1,0,0,120)
bpHlp.Position=UDim2.new(0,0,0,586)
bpHlp.BackgroundTransparency=1
bpHlp.Text="方块选定点对点：\n鼠标点游戏里的方块 → 取该方块中心记为一点。\n依次点多个方块 → 形成点对点连线。\n三点以上开「闭合」+「实心模式」→ 分层填充内部。\n位置 = 预览位置 = 生成位置（同一批方块）。"
bpHlp.TextColor3=Color3.fromRGB(107,114,128)
bpHlp.TextSize=11
bpHlp.Font=Enum.Font.BuilderSans
bpHlp.TextXAlignment=Enum.TextXAlignment.Left
bpHlp.TextYAlignment=Enum.TextYAlignment.Top
bpHlp.TextWrapped=true
bpHlp.ZIndex=7
bpHlp.Parent=bpRight

-- setStatus 同时更新两页状态栏
-- pcall 兜底：执行器事件回调线程缺 Instance 权限时只丢状态文字，不中断流程
setStatus=function(s)
    local t="  "..tostring(s)
    pcall(function() status.Text=t end)
    pcall(function() bpStatus.Text=t end)
end


BP_UI={
  left=bpLeft,
  pickBtn=bpPickBtn,
  stopBtn=bpStopBtn,
  clearBtn=bpClearBtn,
  undoBtn=bpUndoBtn,
  ptsLabel=bpPtsLabel,
  curLabel=bpCurLabel,
  ptsBox=bpPtsBox,
  modeBtn=bpModeBtn,
  closeBtn=bpCloseBtn,
  hullBtn=bpHullBtn,
  thickRow=bpThickRow,
  thickLbl=bpThickLbl,
  thickInput=bpThickInput,
  hint=bpHint,
  right=bpRight,
  rightTitle=bpRightTitle,
  previewBtn=bpPreviewBtn,
  genBtn=bpGenBtn,
  clearPrevBtn=bpClearPrevBtn,
  clearGenBtn=bpClearGenBtn,
  blockBtn=bpBlockBtn,
  statsBox=bpStatsBox,
  status=bpStatus,
  hlp=bpHlp,
}
end -- do block pick UI
end
_build(); _block()
end)()


do
-- ============================================================
-- 标签页3 UI：工具栏（带可展开/收起分区与滚动）
-- ============================================================
local toolBody=CFG.toolkit.body
local TOOL_MODULES=CFG.toolkit.modules
local TOOL_FN=CFG.toolkit.fn

local toolLeft=Instance.new("ScrollingFrame")
toolLeft.Name="ToolModules"
toolLeft.Size=UDim2.new(0,320,1,-20)
toolLeft.Position=UDim2.new(0,10,0,10)
toolLeft.BackgroundColor3=Color3.fromRGB(249,250,251)
toolLeft.BorderSizePixel=0
toolLeft.ScrollBarThickness=4
toolLeft.ScrollBarImageColor3=CFG.ui.faint
toolLeft.ScrollBarImageTransparency=0.15
toolLeft.CanvasSize=UDim2.new(0,0,0,0)
toolLeft.AutomaticCanvasSize=Enum.AutomaticSize.Y
toolLeft.ScrollingDirection=Enum.ScrollingDirection.Y
toolLeft.ZIndex=6
toolLeft.Parent=toolBody
corner(toolLeft,12)
stroke(toolLeft,CFG.ui.line,1,0)
local tlLay=Instance.new("UIListLayout")
tlLay.Padding=UDim.new(0,8)
tlLay.SortOrder=Enum.SortOrder.LayoutOrder
tlLay.Parent=toolLeft
local tlPad=Instance.new("UIPadding")
tlPad.PaddingTop=UDim.new(0,8); tlPad.PaddingBottom=UDim.new(0,8)
tlPad.PaddingLeft=UDim.new(0,8); tlPad.PaddingRight=UDim.new(0,8)
tlPad.Parent=toolLeft

local accMods=CFG.ui.mkAccCard(toolLeft,"◆ 工具模块",true,420)
accMods.card.LayoutOrder=1
local toolList=Instance.new("ScrollingFrame")
toolList.Name="ModuleList"
toolList.Size=UDim2.new(1,-8,0,320)
toolList.Position=UDim2.new(0,4,0,4)
toolList.BackgroundColor3=Color3.fromRGB(249,250,251)
toolList.BorderSizePixel=0
toolList.ScrollBarThickness=4
toolList.ScrollBarImageColor3=CFG.ui.faint
toolList.ScrollBarImageTransparency=0.15
toolList.CanvasSize=UDim2.new(0,0,0,0)
toolList.AutomaticCanvasSize=Enum.AutomaticSize.Y
toolList.ScrollingDirection=Enum.ScrollingDirection.Y
toolList.ZIndex=7
toolList.Parent=accMods.content
corner(toolList,8)
local toolListHint=Instance.new("TextLabel")
toolListHint.Size=UDim2.new(1,-20,0,40)
toolListHint.Position=UDim2.new(0,10,0,12)
toolListHint.BackgroundTransparency=1
toolListHint.Text="（暂无工具模块）\n后续工具将在这里注册"
toolListHint.TextColor3=Color3.fromRGB(107,114,128)
toolListHint.TextSize=12
toolListHint.Font=Enum.Font.BuilderSans
toolListHint.TextXAlignment=Enum.TextXAlignment.Left
toolListHint.TextYAlignment=Enum.TextYAlignment.Top
toolListHint.TextWrapped=true
toolListHint.ZIndex=8
toolListHint.Visible=true
toolListHint.Parent=toolList
local toolNote=Instance.new("TextLabel")
toolNote.Size=UDim2.new(1,-8,0,64)
toolNote.Position=UDim2.new(0,4,0,332)
toolNote.BackgroundTransparency=1
toolNote.Text="工具模块通过 registerToolModule 注册；\n本页只提供基础结构与工作区，不含具体工具。"
toolNote.TextColor3=Color3.fromRGB(107,114,128)
toolNote.TextSize=12
toolNote.Font=Enum.Font.BuilderSans
toolNote.TextXAlignment=Enum.TextXAlignment.Left
toolNote.TextYAlignment=Enum.TextYAlignment.Top
toolNote.TextWrapped=true
toolNote.ZIndex=7
toolNote.Parent=accMods.content

local toolRight=Instance.new("ScrollingFrame")
toolRight.Name="ToolWorkspace"
toolRight.Size=UDim2.new(1,-350,1,-20)
toolRight.Position=UDim2.new(0,340,0,10)
toolRight.BackgroundTransparency=1
toolRight.BorderSizePixel=0
toolRight.ScrollBarThickness=4
toolRight.ScrollBarImageColor3=CFG.ui.faint
toolRight.ScrollBarImageTransparency=0.15
toolRight.CanvasSize=UDim2.new(0,0,0,0)
toolRight.AutomaticCanvasSize=Enum.AutomaticSize.Y
toolRight.ScrollingDirection=Enum.ScrollingDirection.Y
toolRight.ZIndex=5
toolRight.Parent=toolBody
local trLay=Instance.new("UIListLayout")
trLay.Padding=UDim.new(0,8)
trLay.SortOrder=Enum.SortOrder.LayoutOrder
trLay.Parent=toolRight
local trPad=Instance.new("UIPadding")
trPad.PaddingTop=UDim.new(0,4); trPad.PaddingBottom=UDim.new(0,8)
trPad.PaddingLeft=UDim.new(0,0); trPad.PaddingRight=UDim.new(0,4)
trPad.Parent=toolRight

local accWork=CFG.ui.mkAccCard(toolRight,"◆ 工作区",true,520)
accWork.card.LayoutOrder=1
local toolMount=Instance.new("ScrollingFrame")
toolMount.Name="ModuleMount"
toolMount.Size=UDim2.new(1,-8,0,500)
toolMount.Position=UDim2.new(0,4,0,4)
toolMount.BackgroundColor3=Color3.fromRGB(249,250,251)
toolMount.BackgroundTransparency=0
toolMount.BorderSizePixel=0
toolMount.ScrollBarThickness=4
toolMount.ScrollBarImageColor3=CFG.ui.faint
toolMount.ScrollBarImageTransparency=0.15
toolMount.CanvasSize=UDim2.new(0,0,0,900)
toolMount.AutomaticCanvasSize=Enum.AutomaticSize.Y
toolMount.ScrollingDirection=Enum.ScrollingDirection.Y
toolMount.ZIndex=6
toolMount.Parent=accWork.content
corner(toolMount,10)
stroke(toolMount,CFG.ui.line,1,0)
local toolEmpty=Instance.new("TextLabel")
toolEmpty.Name="EmptyHint"
toolEmpty.Size=UDim2.new(1,-40,0,80)
toolEmpty.Position=UDim2.new(0,20,0,20)
toolEmpty.BackgroundTransparency=1
toolEmpty.Text="（工作区空闲）\n选择左侧模块后在这里显示"
toolEmpty.TextColor3=Color3.fromRGB(107,114,128)
toolEmpty.TextSize=14
toolEmpty.Font=Enum.Font.BuilderSans
toolEmpty.TextXAlignment=Enum.TextXAlignment.Center
toolEmpty.TextYAlignment=Enum.TextYAlignment.Center
toolEmpty.TextWrapped=true
toolEmpty.ZIndex=7
toolEmpty.Visible=true
toolEmpty.Parent=toolMount

CFG.toolkit.ui={body=toolBody,left=toolLeft,list=toolList,listHint=toolListHint,
                note=toolNote,right=toolRight,mount=toolMount,empty=toolEmpty}

TOOL_FN.show=function(id)
    for _,m in ipairs(TOOL_MODULES) do
        local on=(m.id==id)
        if m.content then m.content.Visible=on end
        if m.btn then
            m.btn.BackgroundColor3=on and T.pri or CFG.ui.card2
            m.btn.TextColor3=on and Color3.new(1,1,1) or CFG.ui.text2
        end
    end
    if toolEmpty then toolEmpty.Visible=(#TOOL_MODULES==0) end
    if toolListHint then toolListHint.Visible=(#TOOL_MODULES==0) end
end

TOOL_FN.register=function(id,title,builder)
    if type(id)~="string" or id=="" then return nil end
    if TOOL_MODULES[id] then return TOOL_MODULES[id] end
    local idx=#TOOL_MODULES+1
    local btn=bigBtn(toolList,title or id,
        UDim2.new(0,10,0,10+(idx-1)*38),UDim2.new(1,-20,0,34),
        Color3.fromRGB(247,249,252),nil,13)
    local content=Instance.new("Frame")
    content.Name="Tool_"..id
    content.Size=UDim2.new(1,0,0,0)
    content.AutomaticSize=Enum.AutomaticSize.Y
    content.Position=UDim2.new(0,0,0,0)
    content.BackgroundTransparency=1
    content.ZIndex=7
    content.Visible=false
    content.Parent=toolMount
    local mod={id=id,title=title or id,btn=btn,content=content,index=idx}
    TOOL_MODULES[id]=mod
    TOOL_MODULES[idx]=mod
    local last=-1
    local function activate()
        local now=os.clock()
        if last>=0 and now-last<0.2 then return end
        last=now
        TOOL_FN.show(id)
    end
    btn.MouseButton1Click:Connect(activate)
    btn.InputBegan:Connect(function(inp,processed)
        if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then activate() end
    end)
    if type(builder)=="function" then pcall(builder,content,mod) end
    TOOL_FN.show(id)
    return mod
end

TOOL_FN.list=function()
    local out={}
    for _,m in ipairs(TOOL_MODULES) do out[#out+1]={id=m.id,title=m.title} end
    return out
end
end -- do block tools UI

-- ============================================================
-- 共享：选中方块高亮 + 左键长按拖拽框选（v2.7）
-- 挂 CFG.toolkit.sel，独立 do 块 + IIFE；三方块选块场景共用
-- 高亮=彩色描边+轻微发光(Highlight)；框选仅在选块模式激活时生效
-- ============================================================
do
CFG.toolkit.sel={}
;(function()
local S=CFG.toolkit.sel
S.hl={}                       -- scene -> { [model]=Highlight }
S.box={active=false,scene=nil,ax=0,ay=0,bx=0,by=0,startTime=0,pressed=false}
S.frame=nil
S.color=Color3.fromRGB(99,102,241)   -- v2.8 选中高亮：玫瑰描边+发光（仍可由调用方覆盖）
S.HOLD=0.16                   -- 长按阈值（秒）：按住超过此时间才可能进入框选
S.DRAG=10                     -- 进入框选的位移阈值（像素）

local function getHl(scene)
    local t=S.hl[scene]
    if not t then t={}; S.hl[scene]=t end
    return t
end

-- 同步某场景选中高亮：Highlight（发光）+ SelectionBox（粗描边）双保险
-- 实机个别 executor 的 Highlight 后处理可能不渲染；SelectionBox 用的是脚本原有
-- hover 同款机制，确定可见，保证「彩色描边」始终生效。每项独立 pcall，互不拖累。
S.sync=function(scene,models,color)
    local t=getHl(scene)
    local want={}
    color=color or S.color
    for _,m in ipairs(models or {}) do
        if m then
            want[m]=true
            if not t[m] then
                local e={}
                pcall(function()
                    local hi=Instance.new("Highlight")
                    hi.Name="BAFT_Sel_Highlight"
                    hi.Adornee=m
                    hi.FillColor3=color
                    hi.FillTransparency=0.72
                    hi.OutlineColor3=color
                    hi.OutlineTransparency=0
                    hi.DepthMode=Enum.HighlightDepthMode.AlwaysOnTop
                    hi.Parent=m               -- 挂到方块下，Adornee 失效时仍按子对象高亮
                    e.hl=hi
                end)
                pcall(function()
                    local sb=Instance.new("SelectionBox")
                    sb.Name="BAFT_Sel_Outline"
                    sb.Adornee=m
                    sb.Color3=color
                    sb.SurfaceColor3=color
                    sb.SurfaceTransparency=1  -- 只描边不改外观
                    sb.LineThickness=0.08     -- 比 hover 更粗，显眼
                    sb.Parent=Workspace
                    e.sb=sb
                end)
                t[m]=e
            end
        end
    end
    for m,e in pairs(t) do
        if not want[m] then
            if e.hl then pcall(function() e.hl:Destroy() end) end
            if e.sb then pcall(function() e.sb:Destroy() end) end
            t[m]=nil
        end
    end
end

S.clear=function(scene)
    local t=S.hl[scene]
    if not t then return end
    for m,e in pairs(t) do
        if e.hl then pcall(function() e.hl:Destroy() end) end
        if e.sb then pcall(function() e.sb:Destroy() end) end
    end
    S.hl[scene]={}
end
S.clearAll=function() for scene,_ in pairs(S.hl) do S.clear(scene) end end

-- 纯函数：屏幕点是否在矩形内（坐标自动归一化）
S.pointInBox=function(px,py,ax,ay,bx,by)
    local x0,y0=math.min(ax,bx),math.min(ay,by)
    local x1,y1=math.max(ax,bx),math.max(ay,by)
    return px>=x0 and px<=x1 and py>=y0 and py<=y1
end

-- 世界中心 -> 屏幕坐标（x,y,visible）
S.projectCenter=function(model)
    local pp=model and model.PrimaryPart
    if not pp then return nil end
    local ok,sp=pcall(function() return Workspace.CurrentCamera:WorldToScreenPoint(pp.CFrame.Position) end)
    if ok and sp and sp.Z>0 then return sp.X,sp.Y,true end
    return nil
end

-- 框选：从候选 models 中筛出中心投影落在框内的方块
S.blocksInBox=function(models,ax,ay,bx,by)
    local out={}
    for _,m in ipairs(models or {}) do
        local x,y,vis=S.projectCenter(m)
        if vis and S.pointInBox(x,y,ax,ay,bx,by) then out[#out+1]=m end
    end
    return out
end

-- 玩家文件夹内全部可选方块 Model
S.playerModels=function()
    local out={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") and m.PrimaryPart then out[#out+1]=m end end end
    return out
end

-- 框选矩形 UI
local function ensureGui()
    if S.frame then return end
    local ok,fr=pcall(function()
        local g=Instance.new("ScreenGui"); g.Name="BAFT_SelBox"; g.ResetOnSpawn=false
        g.Parent=PG
        local f=Instance.new("Frame"); f.Name="Box"
        f.BackgroundColor3=Color3.fromRGB(99,102,241); f.BackgroundTransparency=0.78
        f.BorderSizePixel=2; f.BorderColor3=Color3.fromRGB(255,255,255)
        f.Visible=false; f.Parent=g
        return f
    end)
    if ok then S.frame=fr end
end
S.showBox=function(ax,ay,bx,by)
    ensureGui()
    if not S.frame then return end
    local x0,y0=math.min(ax,bx),math.min(ay,by)
    pcall(function()
        S.frame.Visible=true
        S.frame.Position=UDim2.new(0,x0,0,y0)
        S.frame.Size=UDim2.new(0,math.max(1,math.abs(bx-ax)),0,math.max(1,math.abs(by-ay)))
    end)
end
S.hideBox=function()
    if S.frame then pcall(function() S.frame.Visible=false end) end
    S.box.active=false; S.box.scene=nil; S.box.pressed=false
end
S.begin=function(scene,ax,ay)
    S.box.active=true; S.box.scene=scene; S.box.ax=ax; S.box.ay=ay; S.box.bx=ax; S.box.by=ay
    S.showBox(ax,ay,ax,ay)
end
S.update=function(x,y)
    if not S.box.active then return end
    S.box.bx=x; S.box.by=y
    S.showBox(S.box.ax,S.box.ay,x,y)
end
S.isActive=function() return S.box.active end

-- 左键按下：记录长按起点（尚不激活框选，短按仍走单击选块）
S.press=function(x,y)
    local b=S.box
    b.pressed=true; b.startTime=os.clock()
    b.ax=x; b.ay=y; b.bx=x; b.by=y
end

-- 鼠标移动：满足「长按 + 位移」才进入框选并返回 true；框选期间调用方应跳过 hover
S.feedMove=function(scene,x,y)
    local b=S.box
    if b.pressed and not b.active then
        local dt=os.clock()-b.startTime
        local dist=math.sqrt((x-b.ax)*(x-b.ax)+(y-b.ay)*(y-b.ay))
        if dt>=S.HOLD and dist>=S.DRAG then
            b.active=true; b.scene=scene; b.bx=x; b.by=y
            S.showBox(b.ax,b.ay,x,y)
        end
    end
    if b.active and b.scene==scene then
        b.bx=x; b.by=y
        S.showBox(b.ax,b.ay,x,y)
        return true
    end
    return false
end

-- 左键抬起：若当前 scene 处于有效框选则返回 true + 框内方块，并清理框选状态
S.feedEnd=function(scene,x,y)
    local b=S.box
    local wasActive=b.active and b.scene==scene
    local ax,ay,bx,by=b.ax,b.ay,b.bx,b.by
    local w,h=math.abs(bx-ax),math.abs(by-ay)
    b.active=false; b.scene=nil; b.startTime=0; b.pressed=false
    S.hideBox()
    if wasActive and w>=S.DRAG and h>=S.DRAG then
        return true, S.blocksInBox(S.playerModels(),ax,ay,bx,by)
    end
    return false, nil
end

S.destroy=function()
    S.clearAll(); S.hideBox()
    if S.frame then pcall(function() S.frame.Parent:Destroy() end) end
    S.frame=nil
end
end)()
end

-- ============================================================
-- 标签页3 · 工具模块：自动对齐 Auto Align（v2.5）
-- 独立 do 块；状态全部挂 CFG.toolkit.align；不改动前两页任何逻辑
-- 决策：ScalingTool.RF 执行；gap=相邻净空；先选作参考 + 手动改；
--       世界 Front=Z−/Back=Z+，局部按参考方块朝向；整批撤销
-- ============================================================
do
local A={}
CFG.toolkit.align=A
A.models={}; A.map={}; A.ref=nil
A.axis="X"; A.mode="center"; A.space="world"; A.gap=0
A.previewParts={}; A.targets={}; A.undoStack={}
A.picking=false; A.conn=nil; A.connEnd=nil; A.connMove=nil
A.hover=nil; A.downPos=nil; A.downPart=nil; A.lastHover=0
A.ui={}
local refreshUI=function() end

-- ============ 模块1：坐标系 / OBB 几何 ============
local function V(x,y,z) return Vector3.new(x,y,z) end

-- 当前对齐轴在目标空间中的正方向单位向量
local function axisVec()
    local pp=A.ref and A.ref.PrimaryPart
    local cf=pp and pp.CFrame
    if A.space=="local" and cf then
        if A.axis=="X" then return cf.RightVector or V(1,0,0) end
        if A.axis=="Y" then return cf.UpVector or V(0,1,0) end
        local f=cf.LookVector or V(0,0,-1)
        return V(-f.X,-f.Y,-f.Z)   -- 局部 Z+ = Back；Front = LookVector
    end
    if A.axis=="X" then return V(1,0,0) end
    if A.axis=="Y" then return V(0,1,0) end
    return V(0,0,1)
end

local function absDot(a,b) return math.abs(a.X*b.X+a.Y*b.Y+a.Z*b.Z) end

-- 方块 OBB 在轴 av 上的半投影跨度（尺寸 + 旋转都参与）
local function halfExtent(pp,av)
    local sz=pp.Size
    local cf=pp.CFrame
    local r=cf.RightVector or V(1,0,0)
    local u=cf.UpVector or V(0,1,0)
    local f=cf.LookVector or V(0,0,-1)
    return 0.5*(absDot(r,av)*sz.X+absDot(u,av)*sz.Y+absDot(f,av)*sz.Z)
end

local function projCF(cf,av)
    local p=cf.Position
    return p.X*av.X+p.Y*av.Y+p.Z*av.Z
end

-- 只替换位置、完整保留旋转（真机与 mock 都保留三轴方向）
local function withPosition(cf,newPos)
    local r=cf.RightVector or V(1,0,0)
    local u=cf.UpVector or V(0,1,0)
    local f=cf.LookVector or V(0,0,-1)
    local ok,ret=pcall(function() return CFrame.fromMatrix(newPos,r,u,V(-f.X,-f.Y,-f.Z)) end)
    if ok and ret then return ret end
    return cf
end

-- ============ 智能吸附：OBB 顶点 / 边中点 / 面中心 ============
-- 只算平移量，完整保留旋转；所有结果都是世界坐标点。
local function obbGeom(pp)
    local cf=pp.CFrame
    local p=cf.Position
    local r=cf.RightVector or V(1,0,0)
    local u=cf.UpVector or V(0,1,0)
    local f=cf.LookVector or V(0,0,-1)
    local b=V(-f.X,-f.Y,-f.Z)   -- 局部 Z+ = Back
    local sz=pp.Size
    local hx,hy,hz=math.abs(sz.X)/2,math.abs(sz.Y)/2,math.abs(sz.Z)/2

    local corners={}
    for sx=-1,1,2 do for sy=-1,1,2 do for sz2=-1,1,2 do
        corners[#corners+1]=p+r*(hx*sx)+u*(hy*sy)+b*(hz*sz2)
    end end end

    local edges={}
    for sy=-1,1,2 do for sz2=-1,1,2 do
        edges[#edges+1]={p=p+u*(hy*sy)+b*(hz*sz2),dir=r}
    end end
    for sx=-1,1,2 do for sz2=-1,1,2 do
        edges[#edges+1]={p=p+r*(hx*sx)+b*(hz*sz2),dir=u}
    end end
    for sx=-1,1,2 do for sy=-1,1,2 do
        edges[#edges+1]={p=p+r*(hx*sx)+u*(hy*sy),dir=b}
    end end

    local faces={
        {p=p+r*hx,n=r},{p=p-r*hx,n=-r},
        {p=p+u*hy,n=u},{p=p-u*hy,n=-u},
        {p=p+b*hz,n=b},{p=p-b*hz,n=-b},
    }
    return {center=p,right=r,up=u,back=b,corners=corners,edges=edges,faces=faces}
end

-- 统一取点：corners 是 Vector3，edges/faces 是 {p=...,n=...}
local function ptOf(x) return (type(x)=="table" and x.p) or x end

local function nearestPoints(a,b)
    local bestA,bestB=nil,nil
    for _,ia in ipairs(a) do
        local pa=ptOf(ia)
        for _,ib in ipairs(b) do
            local pb=ptOf(ib)
            if bestA then
                local d=(pa-pb).Magnitude
                if d<(bestA-bestB).Magnitude then bestA,bestB=pa,pb end
            else
                bestA,bestB=pa,pb
            end
        end
    end
    return bestA,bestB
end

local function nearestOpposingFaces(refFaces,objFaces)
    local bestA,bestB,bestN,bestScore=nil,nil,nil,nil
    for _,fa in ipairs(refFaces) do
        for _,fb in ipairs(objFaces) do
            local dot=fa.n.X*fb.n.X+fa.n.Y*fb.n.Y+fa.n.Z*fb.n.Z
            if dot<-0.5 then
                local score=(fa.p-fb.p).Magnitude
                if not bestScore or score<bestScore then
                    bestA,bestB,bestN,bestScore=fa.p,fb.p,fa.n,score
                end
            end
        end
    end
    if bestA then return bestA,bestB,bestN end
    return nearestPoints(refFaces,objFaces)
end

local function snapDelta(pp,refGeom,objGeom)
    local mode=A.mode
    local gap=tonumber(A.gap) or 0
    if mode=="vertex" then
        local a,b=nearestPoints(refGeom.corners,objGeom.corners)
        return (a or V(0,0,0))-(b or V(0,0,0))
    elseif mode=="edge" then
        local a,b=nearestPoints(refGeom.edges,objGeom.edges)
        return (a or V(0,0,0))-(b or V(0,0,0))
    elseif mode=="face" then
        local a,b=nearestPoints(refGeom.faces,objGeom.faces)
        return (a or V(0,0,0))-(b or V(0,0,0))
    end
    -- adjacent：选一对朝向相反的面，按 gap 贴到相邻位置
    local a,b,n=nearestOpposingFaces(refGeom.faces,objGeom.faces)
    if not a then return V(0,0,0) end
    return (a+n*gap)-b
end

-- 预览与执行共用同一份目标位姿，保证所见即所得
local function computeTargets()
    A.targets={}
    if not A.ref or #A.models<2 then return 0 end
    local refPP=A.ref.PrimaryPart
    if not refPP then return 0 end
    if A.mode=="vertex" or A.mode=="edge" or A.mode=="face" or A.mode=="adjacent" then
        local refGeom=obbGeom(refPP)
        for _,m in ipairs(A.models) do
            if m~=A.ref and m.Parent and m.PrimaryPart then
                local pp=m.PrimaryPart
                local d=snapDelta(pp,refGeom,obbGeom(pp))
                local cf=pp.CFrame
                local target=withPosition(cf,cf.Position+d)
                A.targets[#A.targets+1]={model=m,cf=target,size=pp.Size,origCF=cf,origSize=pp.Size}
            end
        end
        return #A.targets
    end
    local av=axisVec()
    local rp=projCF(refPP.CFrame,av)
    local rh=halfExtent(refPP,av)
    local gap=tonumber(A.gap) or 0
    for _,m in ipairs(A.models) do
        if m~=A.ref and m.Parent then
            local pp=m.PrimaryPart
            if pp then
                local cf=pp.CFrame
                local op=projCF(cf,av)
                local oh=halfExtent(pp,av)
                local d
                if A.mode=="center" then
                    d=(rp+gap)-op
                elseif A.mode=="left" or A.mode=="bottom" or A.mode=="front" then
                    d=(rp-rh-gap)-(op+oh)   -- 目标在负方向侧：obj.max = ref.min - gap
                else
                    d=(rp+rh+gap)-(op-oh)   -- 目标在正方向侧：obj.min = ref.max + gap
                end
                local p=cf.Position
                local target=withPosition(cf,V(p.X+av.X*d,p.Y+av.Y*d,p.Z+av.Z*d))
                A.targets[#A.targets+1]={model=m,cf=target,size=pp.Size,origCF=cf,origSize=pp.Size}
            end
        end
    end
    return #A.targets
end

-- ============ 模块2：预览 / 执行 / 整批撤销 ============
local function clearAlignPreview()
    for _,p in ipairs(A.previewParts) do if p and p.Parent then p:Destroy() end end
    A.previewParts={}
end

local function showAlignPreview()
    clearAlignPreview()
    local n=computeTargets()
    if n==0 then setStatus("自动对齐：至少需要 2 个方块（先选参考方块）"); return 0 end
    for _,t in ipairs(A.targets) do
        local ok,p=pcall(function()
            local part=Instance.new("Part")
            part.Name="BAFT_Align_Preview"
            part.Size=t.size
            part.CFrame=t.cf
            part.Transparency=0.55
            part.CanCollide=false
            part.CanQuery=false    -- 不参与射线拾取
            part.Anchored=true
            part.Parent=Workspace
            return part
        end)
        if ok and p then A.previewParts[#A.previewParts+1]=p end
    end
    setStatus(string.format("自动对齐预览 · %d 个目标位姿（真实方块未改动）",n))
    return n
end

local function restoreItem(it)
    -- 撤销的位姿只由 ScalingTool.RF 落地，不写本地
    local rf=getRF("ScalingTool")
    if rf then pcall(function() rf:InvokeServer(it.model,it.origSize,it.origCF) end) end
end

local function executeAlign()
    local n=computeTargets()
    if n==0 then setStatus("自动对齐：没有可执行的目标"); return 0 end
    local batch={items={},time=os.time(),mode=A.mode,axis=A.axis,space=A.space,gap=A.gap}
    for _,t in ipairs(A.targets) do
        batch.items[#batch.items+1]={model=t.model,origCF=t.origCF,origSize=t.origSize,targetCF=t.cf}
    end
    local rf=getRF("ScalingTool")
    if not rf then setStatus("找不到 ScalingTool.RF"); return 0 end
    local moved={}
    for _,it in ipairs(batch.items) do
        local ok,rs,rc=pcall(function() return rf:InvokeServer(it.model,it.origSize,it.targetCF) end)
        local pp=it.model and it.model.PrimaryPart
        if not ok or not pp then
            for _,m in ipairs(moved) do restoreItem(m) end
            setStatus("自动对齐失败 · 已恢复 "..#moved.." 个方块")
            return 0
        end
        moved[#moved+1]=it
        -- 位姿只由 ScalingTool.RF 落地，不做本地同步
    end
    A.undoStack[#A.undoStack+1]=batch
    clearAlignPreview()
    setStatus(string.format("自动对齐完成 · %d 个方块（可整批撤销）",#batch.items))
    return #batch.items
end

local function undoAlign()
    local batch=A.undoStack[#A.undoStack]
    if not batch then setStatus("没有可撤销的对齐批次"); return 0 end
    for _,it in ipairs(batch.items) do restoreItem(it) end
    table.remove(A.undoStack)
    clearAlignPreview()
    setStatus(string.format("已撤销上一批对齐 · 还原 %d 个方块",#batch.items))
    return #batch.items
end

-- ============ 模块3：独立方块选点输入（不动 BLOCK_PICK） ============
local function alignOverGui(x,y)
    if activeTab~="tools" then return true end
    local objs={CFG.toolkit.body,sg:FindFirstChild("MiniIcon"),sg:FindFirstChild("Settings")}
    for _,o in ipairs(objs) do
        if o and o.Visible then
            local ap,sz=o.AbsolutePosition,o.AbsoluteSize
            if ap and sz and x>=ap.X and x<=ap.X+sz.X and y>=ap.Y and y<=ap.Y+sz.Y then return true end
        end
    end
    return false
end

local alignRayParams=nil
local function alignGetRayParams()
    if not alignRayParams then
        local ok,p=pcall(function() return RaycastParams.new() end)
        if ok and p then
            alignRayParams=p
            local root=Workspace:FindFirstChild("Blocks")
            if root then
                pcall(function() p.FilterType=Enum.RaycastFilterType.Include end)
                pcall(function() p.FilterType=Enum.RaycastFilterType.Whitelist end)
                pcall(function() p.FilterDescendantsInstances={root} end)
            end
        end
    end
    return alignRayParams
end

local function alignPartAt(pos)
    local cam=Workspace.CurrentCamera
    if not cam or not pos then return nil end
    local ok,ray=pcall(function() return cam:ViewportPointToRay(pos.X,pos.Y) end)
    if ok and ray then
        local hit
        local ok2=pcall(function() hit=Workspace:Raycast(ray.Origin,ray.Direction*5000,alignGetRayParams()) end)
        if ok2 and hit and hit.Instance then return hit.Instance end
    end
    local ok3,mt=pcall(function() return LP:GetMouse().Target end)
    if ok3 and mt and mt.Parent then return mt end
    return nil
end

local function alignRebuildMap()
    A.map={}
    for i,m in ipairs(A.models) do A.map[m]=i end
end

local function alignToggle(model)
    if not model then setStatus("自动对齐：光标下没有你的方块"); return end
    local idx=A.map[model]
    if idx then
        table.remove(A.models,idx)
        alignRebuildMap()
        if A.ref==model then A.ref=A.models[1] or nil end
        setStatus("自动对齐：取消 "..model.Name.." · 剩 "..#A.models.." 个")
    else
        A.models[#A.models+1]=model
        A.map[model]=#A.models
        if not A.ref then A.ref=model end
        setStatus("自动对齐：加入 "..model.Name..(A.ref==model and "（参考）" or "").." · 共 "..#A.models.." 个")
    end
    clearAlignPreview()
    refreshUI()
    CFG.toolkit.sel.sync("align",A.models,CFG.toolkit.sel.color)  -- v2.7 高亮同步
end

-- v2.7 框选批量加入（已选跳过；挂表上避免主 chunk local 溢出）
A.addBlocks=function(list)
    local added=0
    for _,m in ipairs(list or {}) do
        if m and m.PrimaryPart and not A.map[m] then
            A.models[#A.models+1]=m; A.map[m]=#A.models
            if not A.ref then A.ref=m end
            added=added+1
        end
    end
    if added>0 then
        clearAlignPreview()
        setStatus(string.format("自动对齐：框选加入 %d 个 · 共 %d 个",added,#A.models))
    else
        setStatus("自动对齐：框内没有新增方块")
    end
    CFG.toolkit.sel.sync("align",A.models,CFG.toolkit.sel.color)
    refreshUI()
end

local function alignClearHover()
    if A.hover then pcall(function() A.hover.Adornee=nil end) end
end

local function alignUpdateHover(pos)
    if not A.picking then alignClearHover(); return end
    local model=resolveBlock(alignPartAt(pos))
    if model then
        if not A.hover then
            local ok,h=pcall(function()
                local b=Instance.new("SelectionBox")
                b.Name="BAFT_Align_Hover"
                b.Color3=Color3.fromRGB(255,180,60)
                b.SurfaceColor3=Color3.fromRGB(255,180,60)
                b.SurfaceTransparency=1
                b.LineThickness=0.05
                b.Parent=Workspace
                return b
            end)
            if ok then A.hover=h end
        end
        if A.hover then pcall(function() A.hover.Adornee=model end) end
    else
        alignClearHover()
    end
end

local function setAlignPicking(on)
    A.picking=on
    if on then
        if not A.conn then
            A.conn=UIS.InputBegan:Connect(function(input,gpe)
                if gpe or not A.picking or activeTab~="tools" or not RUNTIME.alive then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                local mp=UIS:GetMouseLocation()
                if alignOverGui(mp.X,mp.Y) then return end
                A.downPos=mp
                A.downPart=resolveBlock(alignPartAt(mp))
                CFG.toolkit.sel.press(mp.X,mp.Y)
            end)
            A.connEnd=UIS.InputEnded:Connect(function(input,gpe)
                if gpe or not A.picking or activeTab~="tools" or not RUNTIME.alive then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                if not A.downPos then return end
                local mp=UIS:GetMouseLocation()
                local boxed,picked=CFG.toolkit.sel.feedEnd("align",mp.X,mp.Y)
                if boxed then
                    A.downPos=nil
                    A.addBlocks(picked)
                    return
                end
                local moved=(mp-A.downPos).Magnitude>12
                A.downPos=nil
                if moved or alignOverGui(mp.X,mp.Y) then return end
                alignToggle(A.downPart or resolveBlock(alignPartAt(mp)))
            end)
            A.connMove=UIS.InputChanged:Connect(function(input,gpe)
                if gpe or not A.picking or activeTab~="tools" or not RUNTIME.alive then return end
                if input.UserInputType~=Enum.UserInputType.MouseMovement then return end
                local mp=UIS:GetMouseLocation()
                if CFG.toolkit.sel.feedMove("align",mp.X,mp.Y) then return end
                local now=os.clock()
                if now-(A.lastHover or 0)>0.04 and not alignOverGui(mp.X,mp.Y) then
                    A.lastHover=now
                    alignUpdateHover(mp)
                end
            end)
        end
        if A.ui.pickBtn then
            A.ui.pickBtn.Text="选方块 · 进行中 ●（再点停止）"
            A.ui.pickBtn.BackgroundColor3=CFG.ui.okBg; A.ui.pickBtn.TextColor3=CFG.ui.ok
        end
        setStatus("自动对齐：点方块加入；再点同方块取消")
    else
        alignClearHover()
        CFG.toolkit.sel.hideBox()
        if A.ui.pickBtn then
            A.ui.pickBtn.Text="选择方块（点我开始）"
            A.ui.pickBtn.BackgroundColor3=T.pri; A.ui.pickBtn.TextColor3=Color3.new(1,1,1)
        end
        setStatus("自动对齐：已停止选方块")
    end
    refreshUI()
end

-- ============ 模块4：UI（仅在工作区 content 内，沿用现有视觉规范） ============
local function abind(btn,fn)
    local last=-1
    local function once()
        local now=os.clock()
        if last>=0 and now-last<0.15 then return end
        last=now
        pcall(fn)
    end
    btn.MouseButton1Click:Connect(once)
    btn.InputBegan:Connect(function(inp,processed)
        if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
    end)
    return once
end

local MODE_LABEL={center="正中",left="靠左",right="靠右",top="靠上",bottom="靠下",front="靠前",back="靠后"}
local SNAP_LABEL={vertex="角对角",edge="边对边",face="面对面",adjacent="自动贴合"}

local mod=CFG.toolkit.fn.register("auto_align","智能吸附（角边面对齐）",function(content)
    local function lbl(text,pos,size,ts,col,wrap)
        local l=Instance.new("TextLabel")
        l.Size=size or UDim2.new(0,290,0,18)
        l.Position=pos
        l.BackgroundTransparency=1
        l.Text=text
        l.TextColor3=col or T.pri
        l.TextSize=ts or 11
        l.Font=Enum.Font.BuilderSansBold
        l.TextXAlignment=Enum.TextXAlignment.Left
        l.TextYAlignment=Enum.TextYAlignment.Top
        if wrap then l.TextWrapped=true end
        l.ZIndex=8
        l.Parent=content
        return l
    end
    local function abtn(text,pos,size,bg,fn,ts)
        local b=bigBtn(content,text,pos,size,bg or Color3.fromRGB(247,249,252),nil,ts or 10)
        abind(b,fn)
        return b
    end

    lbl("① 选方块",UDim2.new(0,10,0,8),UDim2.new(0,290,0,20),12)
    A.ui.pickBtn=abtn("点这里开始选方块",UDim2.new(0,10,0,32),UDim2.new(0,290,0,34),
        T.pri,function() setAlignPicking(not A.picking) end,12)
    A.ui.clearBtn=abtn("清空已选",UDim2.new(0,10,0,74),UDim2.new(0,140,0,30),
        CFG.ui.dangerBg,function()
            A.models={}; A.map={}; A.ref=nil
            CFG.toolkit.sel.clear("align")
            clearAlignPreview(); refreshUI()
            setStatus("智能吸附：已清空选择")
        end)
    A.ui.refBtn=abtn("以它为准",UDim2.new(0,160,0,74),UDim2.new(0,140,0,30),
        Color3.fromRGB(247,249,252),function()
            if #A.models==0 then setStatus("智能吸附：请先选方块"); return end
            -- 轮换参考：把当前参考移到末尾，改选第一个
            if A.ref then
                for i,m in ipairs(A.models) do
                    if m==A.ref then table.remove(A.models,i); A.models[#A.models+1]=m; break end
                end
            end
            A.ref=A.models[1]
            clearAlignPreview(); refreshUI()
            setStatus("智能吸附：现在以 "..A.ref.Name.." 为准")
        end)
    A.ui.listBox=lbl("已选 0 个 · 参考：无",UDim2.new(0,10,0,112),UDim2.new(0,290,0,70),11,
        Color3.fromRGB(55,65,81),true)

    lbl("② 对齐方向",UDim2.new(0,10,0,190),UDim2.new(0,290,0,20),12)
    A.ui.axisBtns={}
    for i,ax in ipairs({"X","Y","Z"}) do
        A.ui.axisBtns[ax]=abtn(ax,UDim2.new(0,10+(i-1)*97,0,214),UDim2.new(0,92,0,30),
            Color3.fromRGB(247,249,252),function() A.axis=ax; clearAlignPreview(); refreshUI() end,12)
    end

    lbl("③ 对齐位置",UDim2.new(0,10,0,254),UDim2.new(0,290,0,20),12)
    A.ui.modeBtns={}
    local row1={{"center","center"},{"left","left"},{"right","right"},{"top","top"}}
    for i,pair in ipairs(row1) do
        A.ui.modeBtns[pair[1]]=abtn(MODE_LABEL[pair[2]],UDim2.new(0,10+(i-1)*73,0,278),UDim2.new(0,69,0,30),
            Color3.fromRGB(247,249,252),function() A.mode=pair[1]; clearAlignPreview(); refreshUI() end,10)
    end
    local row2={{"bottom","bottom"},{"front","front"},{"back","back"}}
    for i,pair in ipairs(row2) do
        A.ui.modeBtns[pair[1]]=abtn(MODE_LABEL[pair[2]],UDim2.new(0,10+(i-1)*97,0,314),UDim2.new(0,92,0,30),
            Color3.fromRGB(247,249,252),function() A.mode=pair[1]; clearAlignPreview(); refreshUI() end,10)
    end

    lbl("④ 吸附方式（角 / 边 / 面）",UDim2.new(0,10,0,356),UDim2.new(0,290,0,20),12)
    A.ui.snapBtns={}
    local snapRow={{"vertex","vertex"},{"edge","edge"},{"face","face"},{"adjacent","adjacent"}}
    for i,pair in ipairs(snapRow) do
        A.ui.snapBtns[pair[1]]=abtn(SNAP_LABEL[pair[2]],UDim2.new(0,10+(i-1)*73,0,380),UDim2.new(0,69,0,30),
            Color3.fromRGB(247,249,252),function() A.mode=pair[1]; clearAlignPreview(); refreshUI();
                setStatus("智能吸附："..SNAP_LABEL[pair[1]].." · 先选方块，再点先看效果") end,10)
    end

    lbl("⑤ 坐标参考",UDim2.new(0,10,0,422),UDim2.new(0,290,0,20),12)
    A.ui.worldBtn=abtn("全局坐标",UDim2.new(0,10,0,446),UDim2.new(0,140,0,30),
        Color3.fromRGB(247,249,252),function() A.space="world"; clearAlignPreview(); refreshUI() end)
    A.ui.localBtn=abtn("相对自身",UDim2.new(0,160,0,446),UDim2.new(0,140,0,30),
        Color3.fromRGB(247,249,252),function() A.space="local"; clearAlignPreview(); refreshUI() end)

    lbl("⑥ 两块之间的缝隙",UDim2.new(0,10,0,488),UDim2.new(0,290,0,20),12)
    local gapBox=Instance.new("TextBox")
    gapBox.Size=UDim2.new(0,100,0,26)
    gapBox.Position=UDim2.new(0,10,0,512)
    gapBox.BackgroundColor3=Color3.fromRGB(249,250,251)
    gapBox.TextColor3=Color3.fromRGB(17,24,39)
    gapBox.Text="0"
    gapBox.TextSize=12
    gapBox.Font=Enum.Font.SourceSans
    gapBox.BorderSizePixel=0
    gapBox.ClearTextOnFocus=false
    gapBox.ZIndex=8
    gapBox.Parent=content
    corner(gapBox,10)
    gapBox.FocusLost:Connect(function()
        local n=tonumber(gapBox.Text)
        if n then A.gap=n; gapBox.Text=tostring(n) else gapBox.Text=tostring(A.gap) end
        clearAlignPreview()
    end)
    A.ui.gapBox=gapBox
    lbl("填 0 = 两块紧贴在一起",UDim2.new(0,120,0,517),UDim2.new(0,180,0,20),10,Color3.fromRGB(107,114,128))

    lbl("⑦ 开始处理",UDim2.new(0,10,0,550),UDim2.new(0,290,0,20),12)
    A.ui.previewBtn=abtn("先看效果",UDim2.new(0,10,0,574),UDim2.new(0,290,0,34),
        Color3.fromRGB(247,249,252),function() showAlignPreview() end,12)
    A.ui.executeBtn=abtn("确认对齐",UDim2.new(0,10,0,614),UDim2.new(0,290,0,36),
        T.pri,function() executeAlign() end,13)
    A.ui.cancelBtn=abtn("取消预览",UDim2.new(0,10,0,658),UDim2.new(0,140,0,30),
        CFG.ui.dangerBg,function() clearAlignPreview(); setStatus("智能吸附：预览已取消") end)
    A.ui.undoBtn=abtn("撤销这一步(0)",UDim2.new(0,160,0,658),UDim2.new(0,140,0,30),
        Color3.fromRGB(247,249,252),function() undoAlign() end)
    lbl("用法：先点选方块，第一个作为参考；选好方式后点「先看效果」，满意再确认。\n每次确认是一批，可以整批撤销；预览方块不会被选中。\n全局坐标=按世界方向，相对自身=按方块自己的方向。",
        UDim2.new(0,10,0,700),UDim2.new(0,290,0,84),10,Color3.fromRGB(107,114,128),true)
end)

refreshUI=function()
    local sel=#A.models
    local refName=A.ref and A.ref.Name or "无"
    if A.ui.listBox then
        local lines={"已选 "..sel.." 个 · 参考："..refName}
        local max=math.min(sel,3)
        for i=1,max do
            local m=A.models[i]
            lines[#lines+1]=string.format("  %s%s",m.Name,(m==A.ref and " ★" or ""))
        end
        if sel>max then lines[#lines+1]="  … 还有 "..(sel-max).." 个" end
        A.ui.listBox.Text=table.concat(lines,"\n")
    end
    if A.ui.axisBtns then
        for ax,b in pairs(A.ui.axisBtns) do
            b.BackgroundColor3=(ax==A.axis) and T.pri or CFG.ui.card2
            b.TextColor3=(ax==A.axis) and Color3.new(1,1,1) or CFG.ui.text2
        end
    end
    if A.ui.modeBtns then
        for md,b in pairs(A.ui.modeBtns) do
            b.BackgroundColor3=(md==A.mode) and T.pri or CFG.ui.card2
            b.TextColor3=(md==A.mode) and Color3.new(1,1,1) or CFG.ui.text2
        end
    end
    if A.ui.snapBtns then
        for md,b in pairs(A.ui.snapBtns) do
            b.BackgroundColor3=(md==A.mode) and T.pri or CFG.ui.card2
            b.TextColor3=(md==A.mode) and Color3.new(1,1,1) or CFG.ui.text2
        end
    end
    if A.ui.worldBtn then A.ui.worldBtn.BackgroundColor3=(A.space=="world") and T.pri or CFG.ui.card2; A.ui.worldBtn.TextColor3=(A.space=="world") and Color3.new(1,1,1) or CFG.ui.text2 end
    if A.ui.localBtn then A.ui.localBtn.BackgroundColor3=(A.space=="local") and T.pri or CFG.ui.card2; A.ui.localBtn.TextColor3=(A.space=="local") and Color3.new(1,1,1) or CFG.ui.text2 end
    if A.ui.undoBtn then A.ui.undoBtn.Text="撤销这一步("..#A.undoStack..")" end
end

-- 暴露给测试/后续工具：状态与纯函数都挂在 CFG.toolkit.align 上
A.showPreview=showAlignPreview
A.execute=executeAlign
A.undo=undoAlign
A.setPicking=setAlignPicking
A.toggle=alignToggle
A.computeTargets=computeTargets
A.clearPreview=clearAlignPreview
A.axisVec=axisVec
A.halfExtent=halfExtent
A.withPosition=withPosition
-- 智能吸附纯函数（暴露给测试/后续工具）
A.obbGeom=obbGeom
A.nearestPoints=nearestPoints
A.nearestOpposingFaces=nearestOpposingFaces
A.snapDelta=snapDelta
A.ptOf=ptOf
A.module=mod
refreshUI()
end -- do block auto align

-- ============================================================
-- 标签页3 · 工具模块：方块衔接工具 Block Join
-- 选两个方块（或只选一个，自动找最近的邻居）→ 取两者 OBB 最近点
-- → 在中间生成与选定方块同款、同尺寸、角度一致的衔接方块
-- 边数 = 生成方块数：1 = 直线 1 块；2/3 = 弧线对应 2/3 块
-- 变数 = 弧线向外凸出的距离；状态挂 CFG.toolkit.join
-- 真实生成走 BuildingTool / ScalingTool，删除走 DeleteTool
-- ============================================================
do
local J={}
CFG.toolkit.join=J
J.models={}; J.map={}; J.picking=false
J.conn=nil; J.connEnd=nil; J.connMove=nil
J.hover=nil; J.downPos=nil; J.downPart=nil; J.lastHover=0
J.edges=1; J.variable=2
J.multiMode=false      -- v3.11：false=两端衔接(原逻辑) / true=多方块自动连成框
J.crossMode=false      -- v3.12.1：末端连接模式（两杆末端中心连线 + BuildingTool 放置连接块），优先级高于 multiMode
J.crossOver=1.0        -- 末端连接：连接块长度系数（×方块粗细）
J.crossInfo=""         -- 末端连接状态文案
J.crossTemplate=nil    -- 末端连接：连接块种类模板
J.loop=true            -- 多方块模式：闭合边框（>=3 点）；2 点恒为直线
J.hull=false           -- 多方块模式：按点选顺序连(关) / 先求凸包重排(开)
J.thick=nil            -- 多方块模式边框粗细；nil=用模板方块最小边
J.multiInfo=""         -- 多方块模式状态文案
J.targets={}; J.previewParts={}; J.undoStack={}
J.ui={}
local refreshUI=function() end

local AA=CFG.toolkit.align   -- 复用「智能吸附」的 OBB / 取点纯函数
local function V(x,y,z) return Vector3.new(x,y,z) end

local function withRot(cf,pos)
    if not cf then return CFrame.new(pos) end
    local r=cf.RightVector or V(1,0,0)
    local u=cf.UpVector or V(0,1,0)
    local f=cf.LookVector or V(0,0,-1)
    local ok,ret=pcall(function() return CFrame.fromMatrix(pos,r,u,V(-f.X,-f.Y,-f.Z)) end)
    if ok and ret then return ret end
    return CFrame.new(pos)
end

-- 检测游戏里方块的实际角度（自然角度）：BuildingTool 刚放下时服务端给它的原始朝向。
-- 只有先读到它，才能算出「自然角度 → 目标角度」要转多少，再交给工具落地。
local function detectNaturalAngle(model)
    local pp=model and model.PrimaryPart
    if not pp then return nil end
    local ok,cf=pcall(function() return pp.CFrame end)
    if not ok or not cf then return nil end
    local r=cf.RightVector or V(1,0,0)
    local u=cf.UpVector or V(0,1,0)
    local f=cf.LookVector or V(0,0,-1)
    return {cf=cf,pos=cf.Position,right=r,up=u,back=V(-f.X,-f.Y,-f.Z)}
end
J.detectNaturalAngle=detectNaturalAngle

-- 角度误差：比较当前朝向与目标 CFrame 的 Right/Up 世界向量（单位向量相减比长度）
local function angleError(cur,target)
    if not cur or not target then return math.huge end
    local dR=(cur.RightVector or V(1,0,0))-(target.RightVector or V(1,0,0))
    local dU=(cur.UpVector or V(0,1,0))-(target.UpVector or V(0,1,0))
    return math.max(dR.Magnitude,dU.Magnitude)
end
J.angleError=angleError


-- 衔接方块种类：优先用被选方块的实际种类，保证与选定方块一致
local function joinKind(m)
    local name=m and m.Name
    if type(name)=="string" and name~="" then
        for _,k in ipairs(BLOCK_LIST) do
            if name==k or string.find(name,k,1,true) then return k end
        end
    end
    local C=CFG.toolkit.circle
    if C and C.kindFromModel then
        local k=C.kindFromModel(m)
        if k then return k end
    end
    return CFG.blockName
end

-- 角 / 边 / 面全部参与最近点识别
local function nearestPair(aPP,bPP)
    if not (AA and AA.obbGeom and AA.nearestPoints and AA.ptOf) then
        return aPP.CFrame.Position,bPP.CFrame.Position
    end
    local ga,gb=AA.obbGeom(aPP),AA.obbGeom(bPP)
    local la,lb={},{}
    for _,x in ipairs(ga.corners) do la[#la+1]=x end
    for _,x in ipairs(ga.edges) do la[#la+1]=AA.ptOf(x) end
    for _,x in ipairs(ga.faces) do la[#la+1]=AA.ptOf(x) end
    for _,x in ipairs(gb.corners) do lb[#lb+1]=x end
    for _,x in ipairs(gb.edges) do lb[#lb+1]=AA.ptOf(x) end
    for _,x in ipairs(gb.faces) do lb[#lb+1]=AA.ptOf(x) end
    local pa,pb=AA.nearestPoints(la,lb)
    return pa or aPP.CFrame.Position,pb or bPP.CFrame.Position
end

-- 只选一个方块时，自动找附近（40  studs 内）最近的其它方块
local function autoNeighbor(m)
    if not (m and m.PrimaryPart) then return nil end
    local p=m.PrimaryPart.CFrame.Position
    local f=playerBlockFolder()
    local best,bd=nil,40
    if f then
        for _,b in ipairs(f:GetChildren()) do
            if b~=m and b:IsA("Model") and b.PrimaryPart and not J.map[b] then
                local d=(b.PrimaryPart.CFrame.Position-p).Magnitude
                if d<bd then best,bd=b,d end
            end
        end
    end
    return best
end

local function closestPair()
    local best=nil
    for i=1,#J.models do
        local a=J.models[i]
        if a and a.Parent and a.PrimaryPart then
            for j=i+1,#J.models do
                local b=J.models[j]
                if b and b.Parent and b.PrimaryPart then
                    local d=(a.PrimaryPart.CFrame.Position-b.PrimaryPart.CFrame.Position).Magnitude
                    if not best or d<best.d then best={a=a,b=b,d=d} end
                end
            end
        end
    end
    if best then return best end
    local m=J.models[1]
    if m and m.Parent and m.PrimaryPart then
        local b=autoNeighbor(m)
        if b then
            local d=(m.PrimaryPart.CFrame.Position-b.PrimaryPart.CFrame.Position).Magnitude
            return {a=m,b=b,d=d}
        end
    end
    return nil
end

-- v3.11 多方块模式：把选中方块中心当顶点 → 复用形状工厂的 buildChain(hollow)
-- 算出边框每段杆的位姿（pos/size/cf），作为「复制模板 + 伸缩落位」的目标。
J.computeMultiTargets=function()
    J.targets={}
    local pts={}; local tmpl=nil
    for _,m in ipairs(J.models) do
        if m and m.Parent and m.PrimaryPart then
            pts[#pts+1]=m.PrimaryPart.CFrame.Position
            if not tmpl then tmpl=m end
        end
    end
    local cnt=#pts
    if cnt<2 then return 0 end
    if cnt>=3 and J.hull then
        local ok,h=pcall(orderHullPoints,pts)
        if ok and h and #h>=3 then pts=h end
    end
    local closed=(J.loop and cnt>=3)
    local th=tonumber(J.thick)
    if not th or th<=0 then
        th=tmpl and tmpl.PrimaryPart and math.min(tmpl.PrimaryPart.Size.X,tmpl.PrimaryPart.Size.Y,tmpl.PrimaryPart.Size.Z) or CFG.thickness
    end
    if th<0.25 then th=0.25 end
    local oldMode=CFG.mode
    CFG.mode="hollow"   -- 只连边框，不填内部
    local out={}
    local ok=pcall(buildChain,pts,closed,out,th,CFG.color)
    CFG.mode=oldMode
    if not ok then J.multiInfo="buildChain 计算失败"; return 0 end
    J.sourcePart=tmpl and tmpl.PrimaryPart or nil
    J.sourceAngle=tmpl and detectNaturalAngle(tmpl) or nil
    local kind=tmpl and joinKind(tmpl) or CFG.blockName
    for _,b in ipairs(out) do
        J.targets[#J.targets+1]={cf=b.cf,size=b.size,kind=kind,pos=b.pos}
    end
    J.multiInfo=string.format("%d 点 · %s · 边框 %d 块（粗细 %.2f）",
        cnt,closed and "闭合" or "折线",#J.targets,th)
    return #J.targets
end

-- v3.12.1 末端连接：选中两根杆（被拉伸的方块）→ 沿各自朝向探测杆的末端中心
-- → 在两个末端中心之间沿直线铺连接方块（全部用 BuildingTool 放置，不用拉伸/克隆）。
-- 杆末端探测：从方块中心沿"长轴"方向，找该方向上同玩家最远方块的外端，即杆末端。
local function crossRodAxis(pp)
    local cf=pp.CFrame; local sz=pp.Size
    local best,bn=nil,-1
    local cands={{v=cf.RightVector,n=sz.X},{v=cf.LookVector,n=sz.Z}}
    for _,c in ipairs(cands) do
        local h=V(c.v.X,0,c.v.Z)
        if h.Magnitude>1e-4 and c.n>bn then best=h.Unit; bn=c.n end
    end
    if not best then
        local l=cf.LookVector; local h=V(l.X,0,l.Z)
        best=(h.Magnitude>1e-4) and h.Unit or V(1,0,0)
    end
    return best
end

-- 杆末端中心 = 选中方块自身沿 dir 方向的外端（中心 + 半长）。
-- 只用它自己的真实尺寸，绝不遍历文件夹（否则会把另一根杆/无关方块算进来，端点错乱）。
local function rodEndCenter(seedPart,dir)
    local cf=seedPart.CFrame
    local c=cf.Position
    local sz=seedPart.Size
    -- OBB 在 dir 方向的半投影跨度：|dir·right|*sx/2 + |dir·look|*sz/2
    local r=cf.RightVector; local l=cf.LookVector
    local half=math.abs(dir.x*r.X+dir.z*r.Z)*sz.X*0.5
             + math.abs(dir.x*l.X+dir.z*l.Z)*sz.Z*0.5
    if half<0.01 then half=math.max(sz.X,sz.Z)*0.5 end
    local tip=c+dir*half
    return V(tip.X,c.Y,tip.Z)
end

J.computeCrossTargets=function()
    J.targets={}; J.crossInfo=""
    local a,b=nil,nil
    for _,m in ipairs(J.models) do
        if m and m.Parent and m.PrimaryPart then
            if not a then a=m elseif not b then b=m end
        end
    end
    if not (a and b) then J.crossInfo="请选中两根杆（两个方块）"; return 0 end
    local pa,pb=a.PrimaryPart,b.PrimaryPart
    local dA,dB=crossRodAxis(pa),crossRodAxis(pb)
    -- 每根杆有两个末端，取"朝向对方那一端"：比较 ±dir 两端到对方中心的距离，取近的。
    local cA,cB=pa.CFrame.Position,pb.CFrame.Position
    local function facingEnd(pp,dir,other)
        local e1=rodEndCenter(pp,dir)
        local e2=rodEndCenter(pp,-dir)
        return ((e1-other).Magnitude<=(e2-other).Magnitude) and e1 or e2
    end
    local pA=facingEnd(pa,dA,cB)
    local pB=facingEnd(pb,dB,cA)
    local L=(pB-pA).Magnitude
    if L<0.5 then J.crossInfo="两端点距离太近，无需连接"; return 0 end
    local dir=(pB-pA)/L
    local yaw=math.atan2(dir.x,dir.z)

    local tpl=J.crossTemplate or a
    if not (tpl and tpl.Parent and tpl.PrimaryPart) then tpl=a end
    J.sourcePart=tpl.PrimaryPart
    local tsz=tpl.PrimaryPart.Size
    local thick=math.max(0.25,math.min(tsz.X,tsz.Z,tsz.Y))
    local kind=tpl and joinKind(tpl) or CFG.blockName
    -- 连接块：长度=沿连线的尺寸，按固定分段铺满两端点之间（J.crossOver 作为长度系数）
    local segLen=math.max(0.5,thick*(tonumber(J.crossOver) or 1))
    local count=math.max(1,math.ceil(L/segLen))
    local actual=L/count
    local y=(pA.y+pB.y)*0.5
    for i=0,count-1 do
        local t=(i+0.5)*actual
        local pos=pA+dir*t
        pos=V(pos.x,y,pos.z)
        J.targets[#J.targets+1]={
            cf=CFrame.new(pos)*CFrame.Angles(0,yaw,0),
            size=V(thick,thick,actual*1.02),kind=kind,role="link",
        }
    end
    J.crossInfo=string.format("末端(%.1f,%.1f,%.1f)→(%.1f,%.1f,%.1f) · 距离%.1f · 连接%d块",
        pA.x,pA.y,pA.z,pB.x,pB.y,pB.z,L,count)
    return #J.targets
end

-- 预览 / 生成共用同一份位姿，保证所见即所得。
-- 注意：J.preview() 创建的 Part 只是客户端可视化，永远不参与真实生成；
-- 真实方块的放置 / 删除 / 旋转 / 拉伸 / 复制 / 染色 / 透明度，一律只走那 7 个工具的 RF。
J.computeTargets=function()
    if J.crossMode then return J.computeCrossTargets() end
    if J.multiMode then return J.computeMultiTargets() end
    J.targets={}
    local pair=closestPair()
    if not pair then return 0 end
    local aPP,bPP=pair.a.PrimaryPart,pair.b.PrimaryPart
    local pa,pb=nearestPair(aPP,bPP)
    local dvec=pb-pa
    local dist=dvec.Magnitude
    local dir=(dist>1e-6) and (dvec/dist) or V(0,0,1)
    local mid=pa+dvec*0.5
    local cm=(aPP.CFrame.Position+bPP.CFrame.Position)*0.5
    local base=mid-cm
    local up=aPP.CFrame.UpVector or V(0,1,0)
    local out=dir:Cross(base)
    if out.Magnitude<1e-4 then out=dir:Cross(up) end
    if out.Magnitude<1e-4 then out=dir:Cross(V(1,0,0)) end
    if out.Magnitude<1e-4 then out=up end
    out=out.Unit
    -- 去掉沿连线的分量，保证「向外凸出」真的垂直于 A→B
    out=out-dir*(out:Dot(dir))
    if out.Magnitude<1e-4 then out=up-dir*(up:Dot(dir)) end
    if out.Magnitude<1e-4 then out=V(1,0,0) end
    out=out.Unit
    if out:Dot(base)<0 then out=out*-1 end

    local n=math.floor(tonumber(J.edges) or 1)
    if n<1 then n=1 end if n>3 then n=3 end
    local sag=tonumber(J.variable) or 0
    local count=n   -- 边数就是生成的方块数

    -- 检测游戏里选定方块的实际角度（自然角度）：目标方块角度与它一致
    local natA=detectNaturalAngle(pair.a)
    local cfA=natA and natA.cf or aPP.CFrame
    J.sourceAngle=natA   -- 供 UI 显示「检测到的自然角度」
    J.sourcePart=aPP     -- 预览外观模板：直接沿用选定方块的真实零件
    local size=aPP.Size
    local kind=joinKind(pair.a)
    for i=1,count do
        local t,bulge
        if n==1 then
            t=0.5; bulge=0              -- 1 块：直线
        else
            t=i/(n+1)                   -- n 块均匀铺在两端之间
            bulge=sag*math.sin(math.pi*t)
        end
        local pos=pa+dir*(dist*t)+out*bulge
        -- 用检测到的自然角度 + 弧形位置，算出每块的目标完整 CFrame
        J.targets[#J.targets+1]={cf=withRot(cfA,pos),size=size,kind=kind}
    end
    return #J.targets
end

J.clearPreview=function()
    for _,p in ipairs(J.previewParts) do if p and p.Parent then p:Destroy() end end
    J.previewParts={}
end

-- 预览不能是默认灰砖：直接克隆选定方块的真实零件，连颜色/材质/网格一起带过来。
-- 克隆体只当客户端幽灵用：去掉脚本/UI/特效，不参与拾取，绝不写真实方块。
local function isRealPart(x)
    if not x then return false end
    local ok,ret=pcall(function() return x:IsA("Part") end)
    return ok and ret==true
end

local function makeVisualPreview(t)
    local src=J.sourcePart
    local p
    if src then
        local ok,c=pcall(function() return src:Clone() end)
        if ok and isRealPart(c) then p=c end
    end
    if not p then
        -- 真机拿不到 Clone 时退化成同尺寸 Part，并尽量抄外观
        p=Instance.new("Part")
        if src then
            pcall(function() p.Color3=src.Color3 end)
            pcall(function() p.BrickColor=src.BrickColor end)
            pcall(function() p.Material=src.Material end)
            pcall(function() p.Shape=src.Shape end)
            pcall(function() p.Reflectance=src.Reflectance end)
            pcall(function() p.Metalness=src.Metalness end)
        end
    end
    pcall(function()
        for _,ch in ipairs(p:GetChildren()) do
            local drop=ch:IsA("Script") or ch:IsA("LocalScript") or ch:IsA("ModuleScript")
                or ch:IsA("ParticleEmitter") or ch:IsA("Trail")
            local cls=ch.ClassName
            if type(cls)=="string" and (string.find(cls,"Gui") or string.find(cls,"Script")) then
                drop=true
            end
            if drop then ch:Destroy() end
        end
    end)
    p.Name="BAFT_Join_Preview"
    p.Size=t.size; p.CFrame=t.cf
    p.Transparency=0.55
    p.CanCollide=false; p.CanQuery=false; p.Anchored=true
    p.Parent=Workspace
    return p
end

J.preview=function()
    J.clearPreview()
    local n=J.computeTargets()
    refreshUI()
    if n==0 then setStatus("方块衔接工具：请至少选中两个方块（或只选一个让它自动找邻居）"); return 0 end
    for _,t in ipairs(J.targets) do
        local ok,p=pcall(function() return makeVisualPreview(t) end)
        if ok and p then J.previewParts[#J.previewParts+1]=p end
    end
    if J.crossMode then
        setStatus(string.format("末端连接预览 · %s",J.crossInfo))
    elseif J.multiMode then
        setStatus(string.format("多方块成框预览 · %d 块（%s · 跟随模板外观）",n,J.multiInfo))
    else
        setStatus(string.format("方块衔接预览 · %d 块（跟随选定方块外观 · 边数 %d · 变数 %s）",
            n,J.edges,tostring(J.variable)))
    end
    return n
end

local function deleteJoin(list)
    local rf=getRF("DeleteTool")
    if not rf then return 0 end
    local n=0
    for _,m in ipairs(list) do
        if m and m.Parent then pcall(function() rf:InvokeServer(m) end); n=n+1 end
    end
    return n
end

-- v3.11 多方块真实生成：抹子 Clone 复制模板 N 块 → ScalingTool 逐块落位到边框位姿
-- → 回读校验补发 → 抹子 Rotate 兜底。撤销走 DeleteTool。
J.executeMulti=function()
    local n=J.computeMultiTargets()
    if n==0 then setStatus("方块衔接(多方块)：请至少选中两个方块"); return 0 end
    local tmpl=nil
    for _,m in ipairs(J.models) do if m and m.Parent and m.PrimaryPart then tmpl=m; break end end
    if not tmpl then setStatus("方块衔接(多方块)：模板方块已失效"); return 0 end
    local opRF=getTrowelRF()
    if not opRF then setStatus("多方块连接失败：找不到 TrowelTool.OperationRF（复制/旋转）"); return 0 end
    local scaleRF=getRF("ScalingTool")
    if not scaleRF then setStatus("多方块连接失败：找不到 ScalingTool.RF"); return 0 end

    local srcCF=tmpl.PrimaryPart.CFrame
    local before={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") then before[m]=true end end end

    -- 阶段1：抹子 Clone —— 异步发起不等回包，扫描新增方块认领副本（避免卡死/多克隆）
    local seen={}; local created={}
    local function scanNew()
        local f=playerBlockFolder()
        if f then for _,m in ipairs(f:GetChildren()) do
            if m:IsA("Model") and m.PrimaryPart and not before[m] and not seen[m] and m~=tmpl then
                seen[m]=true; created[#created+1]=m
            end
        end end
    end
    setStatus(string.format("多方块连接 · 抹子复制模板 %d 块（%s）…",n,J.multiInfo))
    for i=1,n do
        task.spawn(function() pcall(function() opRF:InvokeServer({tmpl},srcCF,srcCF,"Clone") end) end)
        task.wait(0.12)
        scanNew()
    end
    for _=1,20 do
        scanNew()
        if #created>=n then break end
        task.wait(0.2)
    end
    if #created==0 then setStatus("多方块连接失败：抹子没有复制出任何方块"); return 0 end
    table.sort(created,function(x,y) return x.PrimaryPart.Position.Y<y.PrimaryPart.Position.Y end)

    -- 阶段2：ScalingTool 逐块落位（目标位姿=buildChain 算出的边框，完整 CFrame 只由 RF 落地）
    setStatus(string.format("多方块连接 · 伸缩定位 %d/%d 块…",math.min(#created,n),n))
    for i,t in ipairs(J.targets) do
        local m=created[i]
        if m then pcall(function() scaleRF:InvokeServer(m,t.size,t.cf) end) end
    end

    -- 阶段3：回读校验 + 补发（同主建造管线）
    local function audit()
        local bad={}
        for i,t in ipairs(J.targets) do
            local m=created[i]; local pp=m and m.PrimaryPart
            if not pp then bad[#bad+1]=i else
                local ok,curCF=pcall(function() return pp.CFrame end)
                local dP=(pp.Position-t.cf.Position).Magnitude
                local dS=(pp.Size-t.size).Magnitude
                local dA=ok and angleError(curCF,t.cf) or math.huge
                if dP>0.6 or dS>0.2 or dA>0.25 then bad[#bad+1]=i end
            end
        end
        return bad
    end
    task.wait(0.3)
    local bad=audit()
    for round=1,3 do
        if #bad==0 then break end
        setStatus(string.format("多方块连接 · 伸缩校正 %d 块（第 %d 轮）",#bad,round))
        for _,i in ipairs(bad) do
            local m=created[i]; local t=J.targets[i]
            if m and t then pcall(function() scaleRF:InvokeServer(m,t.size,t.cf) end) end
            task.wait(0.05)
        end
        task.wait(0.15)
        bad=audit()
    end
    -- 阶段4：卷尺拉不动的角度用抹子 Rotate 兜底
    if #bad>0 then
        setStatus(string.format("多方块连接 · 抹子旋转校正 %d 块",#bad))
        for _,i in ipairs(bad) do
            local m=created[i]; local t=J.targets[i]; local pp=m and m.PrimaryPart
            if pp and t then
                pcall(function() opRF:InvokeServer({m},pp.CFrame,t.cf,"Rotate") end)
                task.wait(0.05)
            end
        end
        bad=audit()
    end
    J.undoStack[#J.undoStack+1]={created=created,count=n,mode="multi"}
    J.clearPreview(); refreshUI()
    if #created<n then
        setStatus(string.format("多方块连接完成 · 复制 %d/%d 块（抹子漏复制），可撤销重试",#created,n))
    elseif #bad>0 then
        setStatus(string.format("多方块连接完成 · %d 块，但 %d 块角度未到位（可撤销重试）",n,#bad))
    else
        setStatus(string.format("多方块连接完成 · %d 块边框（%s，可整批撤销）",n,J.multiInfo))
    end
    return #created
end

-- v3.12.1 末端连接真实生成（照搬 J.execute 已验证的 BuildingTool 管线）：
-- BuildingTool 高空暂存 → 扫描认领 → ScalingTool 落位到两端点之间的连接块
-- → 回读校验补发 + 抹子 Rotate 兜底；撤销整批删除。
J.executeCross=function()
    local n=J.computeCrossTargets()
    if n==0 then setStatus("末端连接："..(J.crossInfo~="" and J.crossInfo or "请选中两根杆")); return 0 end
    local kind=J.targets[1] and J.targets[1].kind or CFG.blockName
    local bid=getBlockID(kind)
    if not bid then setStatus(kind.." 未解锁/无库存"); return 0 end
    -- 关键：阶段1放置期间只持有 BuildingTool，绝不提前装备 ScalingTool
    -- （踩过的坑：提前装备 ScalingTool 会把 BuildingTool 顶回背包 → 提交 N 个生成 0 块）
    local buildRF=getRF("BuildingTool")
    if not buildRF then setStatus("末端连接失败：找不到 BuildingTool.RF"); return 0 end
    task.wait(0.2)   -- 刚切到建造工具，RF 可能未就绪，多等一帧

    local before={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") then before[m]=true end end end

    local created={}
    local seen={}
    local function scanNew()
        local f=playerBlockFolder()
        if f then for _,m in ipairs(f:GetChildren()) do
            if m:IsA("Model") and m.PrimaryPart and not before[m] and not seen[m] then
                seen[m]=true; created[#created+1]=m
            end
        end end
    end
    local function placeStage1()
        parallelFor(n,CFG.PLACE_CONC,function(i)
            local rY=CFG.RES_Y+i*CFG.RES_STEP
            local cf=CFrame.new(V(0,rY,0))
            pcall(function() buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
        end)
        local lastCount,stable,tStart=-1,0,os.clock()
        while os.clock()-tStart<CFG.GEN_WAIT do
            task.wait(0.2); scanNew()
            local got=#created
            if got==lastCount then stable=stable+1 else stable=0; lastCount=got end
            if (got>=n) or stable>=12 then break end
        end
        scanNew()
    end

    -- 阶段1：BuildingTool 高空暂存放置 n 块（connection blocks 真正产生在这里）
    setStatus(string.format("末端连接 · 放置 %d 块…",n))
    placeStage1()
    if #created==0 then
        -- 实机偶发：首批放置没生效，重拿 RF 再放一次（同 executeCircle）
        task.wait(0.2); buildRF=getRF("BuildingTool")
        if buildRF then placeStage1() end
    end
    if #created==0 then
        setStatus("末端连接失败：没有生成任何方块（检查 BuildingTool 是否可用）")
        return 0
    end
    -- 按暂存 Y 认领：只保留落在 RES_Y..RES_Y+n*STEP 的新方块，数量补齐
    local byY={}
    for _,m in ipairs(created) do
        if m and m.Parent and m.PrimaryPart then
            local i=math.floor((m.PrimaryPart.Position.Y-CFG.RES_Y)/CFG.RES_STEP+0.5)
            if i>=1 and i<=n then byY[i]=m end
        end
    end
    local claimed={}
    for i=1,n do claimed[i]=byY[i] end
    local mc=0; for _,m in ipairs(claimed) do if m then mc=mc+1 end end
    if mc<n then
        deleteJoin(created)
        setStatus(string.format("末端连接失败：只认领 %d/%d 块，已删除",mc,n))
        return 0
    end

    -- 阶段2：这时才允许换工具 —— ScalingTool 逐块落位到连接位姿
    local scaleRF=getRF("ScalingTool")
    if not scaleRF then
        deleteJoin(created)
        setStatus("末端连接失败：找不到 ScalingTool.RF，已删除暂存方块")
        return 0
    end
    setStatus(string.format("末端连接 · 落位 %d 块…",n))
    for i,t in ipairs(J.targets) do
        local m=claimed[i]
        if m then pcall(function() scaleRF:InvokeServer(m,t.size,t.cf) end) end
    end
    created=claimed

    -- 阶段4：回读校验补发 + 抹子 Rotate 兜底
    local function audit()
        local bad={}
        for i,t in ipairs(J.targets) do
            local m=created[i]; local pp=m and m.PrimaryPart
            if not pp then bad[#bad+1]=i else
                local ok,curCF=pcall(function() return pp.CFrame end)
                local dP=(pp.Position-t.cf.Position).Magnitude
                local dS=(pp.Size-t.size).Magnitude
                local dA=ok and angleError(curCF,t.cf) or math.huge
                if dP>0.6 or dS>0.2 or dA>0.25 then bad[#bad+1]=i end
            end
        end
        return bad
    end
    task.wait(0.3)
    local bad=audit()
    for round=1,3 do
        if #bad==0 then break end
        setStatus(string.format("末端连接 · 落位校正 %d 块（第 %d 轮）",#bad,round))
        for _,i in ipairs(bad) do
            local m=created[i]; local t=J.targets[i]
            if m and t then pcall(function() scaleRF:InvokeServer(m,t.size,t.cf) end) end
            task.wait(0.05)
        end
        task.wait(0.15); bad=audit()
    end
    if #bad>0 then
        local opRF=getTrowelRF()
        if opRF then
            setStatus(string.format("末端连接 · 抹子旋转兜底 %d 块",#bad))
            for _,i in ipairs(bad) do
                local m=created[i]; local t=J.targets[i]; local pp=m and m.PrimaryPart
                if pp and t then pcall(function() opRF:InvokeServer({m},pp.CFrame,t.cf,"Rotate") end); task.wait(0.05) end
            end
            bad=audit()
        end
    end
    J.undoStack[#J.undoStack+1]={created=created,count=n,mode="cross"}
    J.clearPreview(); refreshUI()
    if #bad>0 then
        setStatus(string.format("末端连接完成 · %d 块，但 %d 块未到位（可撤销重试）",n,#bad))
    else
        setStatus(string.format("末端连接完成 · %d 块（%s，可整批撤销）",n,J.crossInfo))
    end
    return #created
end

-- 真实生成：BuildingTool 暂存 → 按暂存 Y 认领 → ScalingTool 落位（同圆形拼圆管线）
J.execute=function()
    if J.crossMode then return J.executeCross() end
    if J.multiMode then return J.executeMulti() end
    local n=J.computeTargets()
    if n==0 then setStatus("方块衔接工具：没有可生成的衔接方块"); return 0 end
    local kind=J.targets[1] and J.targets[1].kind or CFG.blockName
    local bid=getBlockID(kind)
    if not bid then setStatus(kind.." 未解锁/无库存"); return 0 end
    local buildRF=getRF("BuildingTool")
    if not buildRF then setStatus("找不到 BuildingTool.RF"); return 0 end
    local scaleRF=getRF("ScalingTool")
    if not scaleRF then setStatus("找不到 ScalingTool.RF"); return 0 end

    local before={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") then before[m]=true end end end

    task.wait(0.15)
    setStatus(string.format("方块衔接 · 放置 %d 块…",n))
    parallelFor(n,CFG.PLACE_CONC,function(i)
        local rY=CFG.RES_Y+i*CFG.RES_STEP
        local cf=CFrame.new(V(0,rY,0))
        pcall(function() buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
    end)

    local created={}
    local function scanNew()
        local f=playerBlockFolder()
        if f then
            for _,m in ipairs(f:GetChildren()) do
                if m:IsA("Model") and m.PrimaryPart and not before[m] then
                    local has=false
                    for _,x in ipairs(created) do if x==m then has=true; break end end
                    if not has then created[#created+1]=m end
                end
            end
        end
    end
    local t0=os.clock(); local last=-1; local stable=0
    while os.clock()-t0<CFG.GEN_WAIT do
        task.wait(0.15); scanNew()
        if #created==last then stable=stable+1 else stable=0; last=#created end
        if (#created>=n) or stable>=12 then break end
    end
    scanNew()
    if #created<n then
        deleteJoin(created)
        setStatus(string.format("方块衔接失败：只生成 %d/%d 块，已删除",#created,n))
        return 0
    end
    table.sort(created,function(x,y)
        return x.PrimaryPart.Position.Y<y.PrimaryPart.Position.Y
    end)

    -- 阶段 1.5：回读游戏里刚放下方块的实际角度（自然角度），作为计算目标角度的基准
    local natural={}
    for i,m in ipairs(created) do natural[i]=detectNaturalAngle(m) end
    local firstNat=natural[1]
    if firstNat then
        setStatus(string.format("方块衔接 · 检测到自然角度 Right(%.2f,%.2f,%.2f)",
            firstNat.right.X,firstNat.right.Y,firstNat.right.Z))
    end

    -- 阶段 2：把「检测角度 → 目标角度」算好后的完整 CFrame 交给拉伸工具落地；
    -- 不在本地写 Size/CFrame/Position，全部由 RF 落服务端。
    setStatus(string.format("方块衔接 · 计算角度并定位 %d 块…",n))
    for i,t in ipairs(J.targets) do
        local m=created[i]
        if m then
            -- 目标角度已由 J.computeTargets 从选定方块的检测角度算好；完整 CFrame 交拉伸工具落地
            pcall(function() scaleRF:InvokeServer(m,t.size,t.cf) end)
        end
    end

    -- 阶段 3：回读校验（与主建造管线同款）——服务端写入可能歪，最多补发 3 轮
    local function audit()
        local bad={}
        for i,t in ipairs(J.targets) do
            local m=created[i]; local pp=m and m.PrimaryPart
            if not pp then bad[#bad+1]=i
            else
                local ok,curCF=pcall(function() return pp.CFrame end)
                local dP=(pp.Position-t.cf.Position).Magnitude
                local dS=(pp.Size-t.size).Magnitude
                local dA=ok and angleError(curCF,t.cf) or math.huge
                if dP>0.6 or dS>0.2 or dA>0.25 then bad[#bad+1]=i end
            end
        end
        return bad
    end
    local bad=audit()
    for round=1,3 do
        if #bad==0 then break end
        setStatus(string.format("方块衔接 · 拉伸角度校正 %d 块（第 %d 轮）",#bad,round))
        for _,i in ipairs(bad) do
            local m=created[i]; local t=J.targets[i]
            if m and t then pcall(function() scaleRF:InvokeServer(m,t.size,t.cf) end) end
            task.wait(0.05)
        end
        task.wait(0.15)
        bad=audit()
    end

    -- 阶段 4：拉伸仍校正不了角度（部分特殊方块卷尺拉不动），用抹子 Rotate 兜底
    if #bad>0 then
        local opRF=getTrowelRF()
        if opRF then
            setStatus(string.format("方块衔接 · 抹子旋转校正 %d 块",#bad))
            for _,i in ipairs(bad) do
                local m=created[i]; local t=J.targets[i]
                local pp=m and m.PrimaryPart
                if pp and t then
                    local fromCF=pp.CFrame
                    pcall(function() opRF:InvokeServer({m},fromCF,t.cf,"Rotate") end)
                    task.wait(0.05)
                end
            end
            bad=audit()
        end
    end

    J.lastAngleInfo={
        natural=firstNat,
        target=J.targets[1] and J.targets[1].cf or nil,
        corrected=#bad,
        ok=(#bad==0),
    }
    J.undoStack[#J.undoStack+1]={created=created,count=n,edges=J.edges,variable=J.variable,kind=kind}
    J.clearPreview(); refreshUI()
    if #bad>0 then
        setStatus(string.format("方块衔接完成 · %d 块，但 %d 块角度未校正到位（可撤销重试）",n,#bad))
    else
        setStatus(string.format("方块衔接完成 · 生成 %d 块（%s · 边数 %d · 角度已校正，可整批撤销）",n,kind,J.edges))
    end
    return n
end

J.undo=function()
    local batch=J.undoStack[#J.undoStack]
    if not batch then setStatus("方块衔接工具：没有可撤销的批次"); return 0 end
    if batch.mode=="cross" then
        -- 末端连接：连接块整批删除（原杆不动）
        local d=deleteJoin(batch.created or {})
        table.remove(J.undoStack); refreshUI()
        setStatus(string.format("末端连接撤销 · 删除连接块 %d 个",d))
        return d
    end
    local d=deleteJoin(batch.created)
    table.remove(J.undoStack)
    refreshUI()
    setStatus(string.format("方块衔接撤销 · 删除 %d 块",d))
    return d
end

-- ============ 独立选块输入（不碰 auto_align / BLOCK_PICK） ============
local function joinOverGui(x,y)
    if activeTab~="tools" then return true end
    local objs={CFG.toolkit.body,sg:FindFirstChild("MiniIcon"),sg:FindFirstChild("Settings")}
    for _,o in ipairs(objs) do
        if o and o.Visible then
            local ap,sz=o.AbsolutePosition,o.AbsoluteSize
            if ap and sz and x>=ap.X and x<=ap.X+sz.X and y>=ap.Y and y<=ap.Y+sz.Y then return true end
        end
    end
    return false
end

local joinRayParams=nil
local function joinGetRayParams()
    if not joinRayParams then
        local ok,p=pcall(function() return RaycastParams.new() end)
        if ok and p then
            joinRayParams=p
            local root=Workspace:FindFirstChild("Blocks")
            if root then
                pcall(function() p.FilterType=Enum.RaycastFilterType.Whitelist end)
                pcall(function() p.FilterDescendantsInstances={root} end)
            end
        end
    end
    return joinRayParams
end

local function joinPartAt(pos)
    local cam=Workspace.CurrentCamera
    if not cam or not pos then return nil end
    local ok,ray=pcall(function() return cam:ViewportPointToRay(pos.X,pos.Y) end)
    if ok and ray then
        local hit
        local ok2=pcall(function() hit=Workspace:Raycast(ray.Origin,ray.Direction*5000,joinGetRayParams()) end)
        if ok2 and hit and hit.Instance then return hit.Instance end
    end
    local ok3,mt=pcall(function() return LP:GetMouse().Target end)
    if ok3 and mt and mt.Parent then return mt end
    return nil
end

J.addBlocks=function(list)
    local added=0
    for _,m in ipairs(list or {}) do
        if m and m.PrimaryPart and not J.map[m] then
            J.models[#J.models+1]=m; J.map[m]=#J.models
            added=added+1
        end
    end
    if added>0 then
        J.clearPreview()
        setStatus(string.format("方块衔接：加入 %d 个 · 共 %d 个",added,#J.models))
    else
        setStatus("方块衔接：框内没有新增方块")
    end
    CFG.toolkit.sel.sync("join",J.models,CFG.toolkit.sel.color)
    refreshUI()
end

local function joinToggle(model)
    if not model then setStatus("方块衔接：光标下没有你的方块"); return end
    local idx=J.map[model]
    if idx then
        table.remove(J.models,idx)
        J.map={}
        for i,m in ipairs(J.models) do J.map[m]=i end
        setStatus("方块衔接：取消 "..model.Name.." · 剩 "..#J.models.." 个")
    else
        J.models[#J.models+1]=model; J.map[model]=#J.models
        setStatus("方块衔接：加入 "..model.Name.." · 共 "..#J.models.." 个")
    end
    J.clearPreview(); refreshUI()
    CFG.toolkit.sel.sync("join",J.models,CFG.toolkit.sel.color)
end

local function joinClearHover()
    if J.hover then pcall(function() J.hover.Adornee=nil end) end
end

local function joinUpdateHover(pos)
    if not J.picking then joinClearHover(); return end
    local model=resolveBlock(joinPartAt(pos))
    if model then
        if not J.hover then
            local ok,h=pcall(function()
                local b=Instance.new("SelectionBox")
                b.Name="BAFT_Join_Hover"
                b.Color3=Color3.fromRGB(255,180,60)
                b.SurfaceColor3=Color3.fromRGB(255,180,60)
                b.SurfaceTransparency=1
                b.LineThickness=0.05
                b.Parent=Workspace
                return b
            end)
            if ok then J.hover=h end
        end
        if J.hover then pcall(function() J.hover.Adornee=model end) end
    else
        joinClearHover()
    end
end

J.setPicking=function(on)
    J.picking=on
    if on then
        if not J.conn then
            J.conn=UIS.InputBegan:Connect(function(input,gpe)
                if gpe or not J.picking or activeTab~="tools" or not RUNTIME.alive then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                local mp=UIS:GetMouseLocation()
                if joinOverGui(mp.X,mp.Y) then return end
                J.downPos=mp
                J.downPart=resolveBlock(joinPartAt(mp))
                CFG.toolkit.sel.press(mp.X,mp.Y)
            end)
            J.connEnd=UIS.InputEnded:Connect(function(input,gpe)
                if gpe or not J.picking or activeTab~="tools" or not RUNTIME.alive then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                if not J.downPos then return end
                local mp=UIS:GetMouseLocation()
                local boxed,picked=CFG.toolkit.sel.feedEnd("join",mp.X,mp.Y)
                if boxed then J.downPos=nil; J.addBlocks(picked); return end
                local moved=(mp-J.downPos).Magnitude>12
                J.downPos=nil
                if moved or joinOverGui(mp.X,mp.Y) then return end
                joinToggle(J.downPart or resolveBlock(joinPartAt(mp)))
            end)
            J.connMove=UIS.InputChanged:Connect(function(input,gpe)
                if gpe or not J.picking or activeTab~="tools" or not RUNTIME.alive then return end
                if input.UserInputType~=Enum.UserInputType.MouseMovement then return end
                local mp=UIS:GetMouseLocation()
                if CFG.toolkit.sel.feedMove("join",mp.X,mp.Y) then return end
                local now=os.clock()
                if now-(J.lastHover or 0)>0.04 and not joinOverGui(mp.X,mp.Y) then
                    J.lastHover=now
                    joinUpdateHover(mp)
                end
            end)
        end
        setStatus("方块衔接：点方块加入；再点同方块取消")
    else
        joinClearHover()
        CFG.toolkit.sel.hideBox()
        setStatus("方块衔接：已停止选方块")
    end
    refreshUI()
end
J.toggle=joinToggle

-- ============ UI ============
local function abind(btn,fn)
    local last=-1
    local function once()
        local now=os.clock()
        if last>=0 and now-last<0.15 then return end
        last=now; pcall(fn)
    end
    btn.MouseButton1Click:Connect(once)
    btn.InputBegan:Connect(function(inp,processed)
        if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
    end)
    return once
end

local mod=CFG.toolkit.fn.register("block_join","方块衔接工具",function(content)
    local function lbl(text,pos,size,ts,col,wrap)
        local l=Instance.new("TextLabel")
        l.Size=size or UDim2.new(0,290,0,18)
        l.Position=pos; l.BackgroundTransparency=1
        l.Text=text; l.TextColor3=col or T.pri
        l.TextSize=ts or 11; l.Font=Enum.Font.BuilderSansBold
        l.TextXAlignment=Enum.TextXAlignment.Left
        l.TextYAlignment=Enum.TextYAlignment.Top
        if wrap then l.TextWrapped=true end
        l.ZIndex=8; l.Parent=content
        return l
    end
    local function abtn(text,pos,size,bg,fn,ts)
        local b=bigBtn(content,text,pos,size,bg or Color3.fromRGB(247,249,252),nil,ts or 10)
        abind(b,fn)
        return b
    end

    lbl("① 选方块（两个，或只选一个自动找邻居）",UDim2.new(0,10,0,8),UDim2.new(0,290,0,20),12)
    J.ui.pickBtn=abtn("点这里开始选方块",UDim2.new(0,10,0,32),UDim2.new(0,290,0,34),T.pri,
        function() J.setPicking(not J.picking) end,12)
    J.ui.clearSelBtn=abtn("取消选定方块",UDim2.new(0,10,0,74),UDim2.new(0,290,0,30),
        CFG.ui.dangerBg,function()
            J.models={}; J.map={}
            CFG.toolkit.sel.clear("join")
            J.clearPreview(); refreshUI()
            setStatus("方块衔接工具：已取消选定方块")
        end)
    J.ui.listBox=lbl("已选 0 个",UDim2.new(0,10,0,112),UDim2.new(0,290,0,54),11,
        Color3.fromRGB(55,65,81),true)

    lbl("② 边数 = 生成方块数（1 直线 · 2/3 弧线）",UDim2.new(0,10,0,174),UDim2.new(0,290,0,20),12)
    J.ui.edgeBtns={}
    for i=1,3 do
        J.ui.edgeBtns[i]=abtn(tostring(i),UDim2.new(0,10+(i-1)*97,0,198),UDim2.new(0,92,0,30),
            Color3.fromRGB(247,249,252),function() J.edges=i; J.clearPreview(); refreshUI() end,12)
    end

    lbl("③ 变数数值（弧线向外凸出量）",UDim2.new(0,10,0,238),UDim2.new(0,290,0,20),12)
    local varBox=Instance.new("TextBox")
    varBox.Size=UDim2.new(0,120,0,28)
    varBox.Position=UDim2.new(0,10,0,262)
    varBox.BackgroundColor3=Color3.fromRGB(249,250,251)
    varBox.TextColor3=Color3.fromRGB(17,24,39)
    varBox.Text=tostring(J.variable)
    varBox.TextSize=12; varBox.Font=Enum.Font.SourceSans
    varBox.BorderSizePixel=0; varBox.ClearTextOnFocus=false
    varBox.ZIndex=8; varBox.Parent=content
    corner(varBox,10)
    varBox.FocusLost:Connect(function()
        local n=tonumber(varBox.Text)
        if n then J.variable=n; varBox.Text=tostring(n) else varBox.Text=tostring(J.variable) end
        J.clearPreview()
    end)
    J.ui.varBox=varBox
    lbl("直线忽略此值；弧线越大越向外鼓",UDim2.new(0,140,0,267),UDim2.new(0,160,0,20),10,
        Color3.fromRGB(107,114,128))

    lbl("④ 预览 / 生成",UDim2.new(0,10,0,302),UDim2.new(0,290,0,20),12)
    J.ui.previewBtn=abtn("预览",UDim2.new(0,10,0,326),UDim2.new(0,140,0,34),
        Color3.fromRGB(247,249,252),function() J.preview() end,12)
    J.ui.cancelBtn=abtn("取消预览",UDim2.new(0,160,0,326),UDim2.new(0,140,0,34),
        CFG.ui.dangerBg,function() J.clearPreview(); setStatus("方块衔接工具：预览已取消") end,12)
    J.ui.execBtn=abtn("生成衔接方块",UDim2.new(0,10,0,368),UDim2.new(0,290,0,36),T.pri,
        function() J.execute() end,13)
    J.ui.undoBtn=abtn("撤销这批(0)",UDim2.new(0,10,0,412),UDim2.new(0,290,0,30),
        Color3.fromRGB(247,249,252),function() J.undo() end)
    J.ui.angleBox=lbl("角度：未检测（预览后显示）",UDim2.new(0,10,0,448),UDim2.new(0,290,0,48),10,
        Color3.fromRGB(55,65,81),true)
    lbl("用法：点两个离得近的方块（或只点一个，自动找最近邻居）；\n角度从游戏里选定方块的自然角度检测计算；边数 2/3 向外凸成弧线。\n生成走 BuildingTool 放置 + 拉伸/抹子校正角度；撤销走 DeleteTool。",
        UDim2.new(0,10,0,500),UDim2.new(0,290,0,84),10,Color3.fromRGB(107,114,128),true)

    -- v3.12.1 模式切换 + 选项（三模式：两端衔接 / 多方块成框 / 末端连接）
    lbl("⑤ 模式（v3.12）",UDim2.new(0,10,0,592),UDim2.new(0,290,0,20),12)
    J.ui.modeBtns={}
    J.ui.modeBtns[1]=abtn("两端衔接",UDim2.new(0,10,0,616),UDim2.new(0,90,0,32),
        Color3.fromRGB(247,249,252),function() J.crossMode=false; J.multiMode=false; J.clearPreview(); refreshUI() end,11)
    J.ui.modeBtns[2]=abtn("多方块成框",UDim2.new(0,105,0,616),UDim2.new(0,90,0,32),
        Color3.fromRGB(247,249,252),function() J.crossMode=false; J.multiMode=true; J.clearPreview(); refreshUI() end,11)
    J.ui.modeBtns[3]=abtn("末端连接",UDim2.new(0,200,0,616),UDim2.new(0,100,0,32),
        Color3.fromRGB(247,249,252),function() J.crossMode=true; J.multiMode=false; J.clearPreview(); refreshUI() end,11)
    J.ui.multiOpts={}
    J.ui.multiOpts.hint=lbl("多方块：按选中的先后顺序把方块中心连成边框（≥3 点可闭合）。\n复制第一个方块当模板，抹子 Clone + 卷尺伸缩定位，只连边不填内部。",
        UDim2.new(0,10,0,656),UDim2.new(0,290,0,42),10,Color3.fromRGB(107,114,128),true)
    J.ui.multiOpts.loop=abtn("闭合：开",UDim2.new(0,10,0,702),UDim2.new(0,92,0,28),
        Color3.fromRGB(247,249,252),function() J.loop=not J.loop; J.clearPreview(); refreshUI() end,10)
    J.ui.multiOpts.hull=abtn("凸包重排：关",UDim2.new(0,108,0,702),UDim2.new(0,98,0,28),
        Color3.fromRGB(247,249,252),function() J.hull=not J.hull; J.clearPreview(); refreshUI() end,10)
    local thickBox=Instance.new("TextBox")
    thickBox.Size=UDim2.new(0,88,0,28)
    thickBox.Position=UDim2.new(0,212,0,702)
    thickBox.BackgroundColor3=Color3.fromRGB(249,250,251)
    thickBox.TextColor3=Color3.fromRGB(17,24,39)
    thickBox.Text=J.thick and tostring(J.thick) or "自动"
    thickBox.TextSize=11; thickBox.Font=Enum.Font.SourceSans
    thickBox.BorderSizePixel=0; thickBox.ClearTextOnFocus=false
    thickBox.ZIndex=8; thickBox.Parent=content
    corner(thickBox,10)
    thickBox.FocusLost:Connect(function()
        local v=tonumber(thickBox.Text)
        if v and v>0 then J.thick=v; thickBox.Text=tostring(v) else J.thick=nil; thickBox.Text="自动" end
        J.clearPreview()
    end)
    J.ui.multiOpts.thickBox=thickBox
    J.ui.multiOpts.info=lbl("（选好方块后点预览）",UDim2.new(0,10,0,734),UDim2.new(0,290,0,20),10,
        Color3.fromRGB(55,65,81),true)
    -- v3.12.1 末端连接选项
    J.ui.crossOpts={}
    J.ui.crossOpts.hint=lbl("末端连接：选两根杆（两个方块），自动探测各自末端中心，\n沿两端点连线用 BuildingTool 放置连接块填缝（图中红圈之间）。\n连接块尺寸/种类跟随选中的方块；撤销整批删除连接块。",
        UDim2.new(0,10,0,760),UDim2.new(0,290,0,52),10,Color3.fromRGB(107,114,128),true)
    local overBox=Instance.new("TextBox")
    overBox.Size=UDim2.new(0,88,0,28)
    overBox.Position=UDim2.new(0,10,0,818)
    overBox.BackgroundColor3=Color3.fromRGB(249,250,251)
    overBox.TextColor3=Color3.fromRGB(17,24,39)
    overBox.Text=tostring(J.crossOver)
    overBox.TextSize=11; overBox.Font=Enum.Font.SourceSans
    overBox.BorderSizePixel=0; overBox.ClearTextOnFocus=false
    overBox.ZIndex=8; overBox.Parent=content
    corner(overBox,10)
    overBox.FocusLost:Connect(function()
        local v=tonumber(overBox.Text)
        if v and v>=0 then J.crossOver=v; overBox.Text=tostring(v) else overBox.Text=tostring(J.crossOver) end
        J.clearPreview()
    end)
    J.ui.crossOpts.overBox=overBox
    J.ui.crossOpts.overLbl=lbl("连接块长度(×粗细)",UDim2.new(0,104,0,822),UDim2.new(0,196,0,20),10,Color3.fromRGB(107,114,128))
    J.ui.crossOpts.info=lbl("（选两个方块后点预览）",UDim2.new(0,10,0,850),UDim2.new(0,290,0,20),10,
        Color3.fromRGB(55,65,81),true)
end)

refreshUI=function()
    if J.ui.listBox then
        local lines={"已选 "..#J.models.." 个"}
        for i,m in ipairs(J.models) do
            lines[#lines+1]=string.format("  %d. %s  %s",i,m.Name,
                (m.PrimaryPart and tostring(m.PrimaryPart.Size) or ""))
        end
        if #J.models==0 then lines[#lines+1]="  （点上面的按钮开始选方块）" end
        J.ui.listBox.Text=table.concat(lines,"\n")
    end
    if J.ui.edgeBtns then
        for i,b in ipairs(J.ui.edgeBtns) do
            b.BackgroundColor3=(i==J.edges) and T.pri or CFG.ui.card2
            b.TextColor3=(i==J.edges) and Color3.new(1,1,1) or CFG.ui.text2
        end
    end
    if J.ui.undoBtn then J.ui.undoBtn.Text="撤销这批("..#J.undoStack..")" end
    if J.ui.angleBox then
        local nat=J.sourceAngle
        if nat then
            local r=nat.right; local u=nat.up; local b=nat.back
            J.ui.angleBox.Text=string.format(
                "角度（检测到的游戏方块自然角度）：\nRight(%.2f,%.2f,%.2f)  Up(%.2f,%.2f,%.2f)\nBack(%.2f,%.2f,%.2f)",
                r.X,r.Y,r.Z,u.X,u.Y,u.Z,b.X,b.Y,b.Z)
        else
            J.ui.angleBox.Text="角度：未检测（预览后显示）"
        end
    end
    if J.ui.pickBtn and J.picking then
        J.ui.pickBtn.Text="选方块 · 进行中 ●（再点停止）"
        J.ui.pickBtn.BackgroundColor3=CFG.ui.okBg; J.ui.pickBtn.TextColor3=CFG.ui.ok
    elseif J.ui.pickBtn then
        J.ui.pickBtn.Text="点这里开始选方块"
        J.ui.pickBtn.BackgroundColor3=T.pri; J.ui.pickBtn.TextColor3=Color3.new(1,1,1)
    end
    -- v3.12 三模式按钮高亮 + 选项显隐
    if J.ui.modeBtns then
        for i,b in ipairs(J.ui.modeBtns) do
            local on=(i==1 and not J.multiMode and not J.crossMode)
                or (i==2 and J.multiMode and not J.crossMode)
                or (i==3 and J.crossMode)
            b.BackgroundColor3=on and T.pri or CFG.ui.card2
            b.TextColor3=on and Color3.new(1,1,1) or CFG.ui.text2
        end
    end
    if J.ui.multiOpts then
        local mo=J.ui.multiOpts
        local show=J.multiMode and not J.crossMode
        for _,o in ipairs({mo.hint,mo.loop,mo.hull,mo.thickBox,mo.info}) do
            if o then pcall(function() o.Visible=show end) end
        end
        if mo.loop then mo.loop.Text="闭合："..(J.loop and "开" or "关") end
        if mo.hull then mo.hull.Text="凸包重排："..(J.hull and "开" or "关") end
        if mo.info then mo.info.Text=show and (J.multiInfo~="" and J.multiInfo or "（选好方块后点预览）") or "" end
    end
    if J.ui.crossOpts then
        local co=J.ui.crossOpts
        for _,o in ipairs({co.hint,co.overBox,co.overLbl,co.info}) do
            if o then pcall(function() o.Visible=J.crossMode end) end
        end
        if co.info then co.info.Text=J.crossMode and (J.crossInfo~="" and J.crossInfo or "（选两个方块后点预览）") or "" end
    end
    if J.ui.execBtn then
        J.ui.execBtn.Text=J.crossMode and "末端连接（放置连接块）"
            or (J.multiMode and "生成边框（复制模板）" or "生成衔接方块")
    end
end

J.module=mod
J.refreshUI=refreshUI
refreshUI()
end -- do block join tool

-- ============================================================
-- 标签页3 · 工具模块：Circle Calculator 圆形拼圆（v2.7）
-- 正 N 边形拼圆：边长 s=D·tan(π/N)，内切圆半径 D/2，旋转步长 360/N
-- 方块切向宽度从基准 2 缩到 s（单边 s-2 / 双边 (s-2)/2）
-- 计算器 + 自动生成；状态挂 CFG.toolkit.circle；不改动前两页
-- ============================================================
do
CFG.toolkit.circle={}
;(function()
local C=CFG.toolkit.circle
C.D=15; C.N=24; C.height=2; C.kind="PlasticBlock"
C.center=Vector3.new(0,0,0)
-- v2.7.1：圆直径 + 块宽 → 自动反算边数；预览移动偏移（生成共用）
C.w=C.D*math.tan(math.pi/C.N)   -- 块宽（切向）
C.offset=Vector3.new(0,0,0)
C.moveStep=0
C.centerName="世界原点"
C.picking=false
C.pendingCopy=false   -- 复制按钮触发的识别：点中方块后识别并立即执行复制旋转
C.candidate=nil
C.candLenAxis=nil
C.source=nil
C.sourceKind=nil
C.recognizedName=nil
C.recognizedKind=nil
C.recognizedSize=nil
C.pickStatus=""
C.candBox=nil
C.candHi=nil
C.hoverBox=nil
C.hoverModel=nil
C.lastHover=0
C.targets={}; C.previewParts={}; C.undoStack={}
C.ui={}
local refreshUI=function() end

local function V(x,y,z) return Vector3.new(x,y,z) end

-- 四舍五入（half away from zero），对齐用户示例 -0.0125 → -0.013
local function rhu(x,n)
    local m=10^(n or 3)
    if x>=0 then return math.floor(x*m+0.5)/m end
    return -math.floor(-x*m+0.5)/m
end
C.rhu=rhu

-- 边数强制为双数：奇数向上取到相邻偶数，范围 4..360。
-- 单数边没有对边，旋转到半圈时无法与起点对称衔接，会出现突出/错位。
local function evenN(n)
    n=tonumber(n) or 4
    if n~=n then n=4 end
    n=math.floor(n)
    if n<4 then n=4 end
    if n>360 then n=360 end
    if n%2==1 then n=n+1 end
    if n>360 then n=360 end
    return n
end
C.evenN=evenN

-- 手动输入边数的唯一入口：奇数进、偶数出，并同步重算块宽
local function setN(n)
    C.N=evenN(n)
    C.w=C.D*math.tan(math.pi/C.N)
    return C.N
end
C.setN=setN

-- 纯函数：由内径 D 与边数 N 计算全部圆参数；N 始终是双数
local function circleCalc(D,N)
    D=tonumber(D) or 15
    if D<=0 then D=15 end
    N=evenN(N)
    local apothem=D/2
    local side=D*math.tan(math.pi/N)
    return {
        D=D, N=N, apothem=apothem,
        side=side,
        one=side-2,
        two=(side-2)/2,
        rotation=360/N,
        centerDist=apothem,
    }
end
C.circleCalc=circleCalc

-- v2.7.1：由「圆直径 D + 块宽 w」反算正多边形边数 N
-- 正 N 边形边长 s = D·tan(π/N) → N = π / atan(s/D)（四舍五入，钳制并强制双数 4..360）
local function nFromWidth(D,w)
    D=tonumber(D) or 15; w=tonumber(w) or (D*math.tan(math.pi/24))
    if D<=0 then D=15 end
    if w<=0 then w=0.1 end
    local n=math.pi/math.atan(w/D)
    if n~=n then n=24 end
    n=math.floor(n+0.5)
    return evenN(n)
end
C.nFromWidth=nFromWidth

-- 格式化为面板显示文本（中文）
local function formatInfo(info)
    info=info or circleCalc(C.D,C.N)
    local dim=string.format("%d , %.3f",info.D,rhu(info.side,3))
    local one=string.format("%.3f",rhu(info.one,3))
    local two=string.format("%.3f",rhu(info.two,3))
    local rot=string.format("%g",rhu(info.rotation,1)).."°"
    local howto=string.format(
        "放置一个方块。使用缩放工具将两侧各调整 %s（如果只从单侧缩放则调整 %s）。\n"..
        "使用抹平/克隆工具复制该方块，然后将其旋转 %s。\n"..
        "持续重复“复制并旋转”的过程，直到圆形拼接完成。",
        two,one,rot)
    return {dimensions=dim,one=one,two=two,rotation=rot,howto=howto}
end
C.formatInfo=formatInfo

-- 计算 N 个方块目标位姿（正 N 边形，方块中心在内切圆上）
local function computeTargets()
    local info=circleCalc(C.D,C.N)
    C.N=info.N  -- 奇数输入在这里同步回状态，UI/角度/复制数统一用双数
    C.targets={}
    local c=C.center+(C.offset or Vector3.new(0,0,0))  -- v2.7.1 预览移动参与定位，生成同位置
    for i=0,info.N-1 do
        local ang=i*info.rotation
        local rad=math.rad(ang)
        local pos=V(c.X+info.centerDist*math.cos(rad), c.Y, c.Z+info.centerDist*math.sin(rad))
        local ok,cf=pcall(function() return CFrame.new(pos)*CFrame.Angles(0,rad,0) end)
        if not ok or not cf then cf=CFrame.new(pos) end
        local size=V(info.side,C.height,info.D)
        C.targets[#C.targets+1]={index=i+1,angle=ang,pos=pos,cf=cf,size=size,
            centerDist=info.centerDist,side=info.side,D=info.D,N=info.N}
    end
    return #C.targets
end
C.computeTargets=computeTargets

local function clearCirclePreview()
    for _,p in ipairs(C.previewParts) do if p and p.Parent then p:Destroy() end end
    C.previewParts={}
end
C.clearPreview=clearCirclePreview

local function showCirclePreview()
    clearCirclePreview()
    local n=computeTargets()
    if n==0 then setStatus("圆形拼圆：参数无效"); return 0 end
    for _,t in ipairs(C.targets) do
        local ok,p=pcall(function()
            local part=Instance.new("Part")
            part.Name="BAFT_Circle_Preview"
            part.Size=t.size
            part.CFrame=t.cf
            part.Transparency=0.55
            part.CanCollide=false
            part.CanQuery=false
            part.Anchored=true
            pcall(function() part.Color=T.pri end)
            part.Parent=Workspace
            return part
        end)
        if ok and p then C.previewParts[#C.previewParts+1]=p end
    end
    setStatus(string.format("圆形拼圆预览 · %d 块（真实方块未改动）",n))
    return n
end
C.showPreview=showCirclePreview

-- 改参数只重算数值结果，不建幽灵预览（复制并旋转流程不需要预览，
-- 之前手动调 D/W/N 会莫名冒出预览方块）
local function afterChange()
    clearCirclePreview()
    computeTargets()
    refreshUI()
end
C.afterChange=afterChange

-- 点击方块识别：拾取时鼠标悬停高亮，点击选中候选并高亮，确认后识别并自动修改方块比例
local function circleOverGui(x,y)
    local ap,sz=win.AbsolutePosition,win.AbsoluteSize
    return ap~=nil and sz~=nil and x>=ap.X and x<=ap.X+sz.X and y>=ap.Y and y<=ap.Y+sz.Y
end

local function clearCandidateHighlight()
    if C.candHi then pcall(function() C.candHi:Destroy() end); C.candHi=nil end
    if C.candBox then pcall(function() C.candBox:Destroy() end); C.candBox=nil end
end
C.clearCandidateHighlight=clearCandidateHighlight

-- 由被选中方块推断可用于 BuildingTool 放置的种类名
local function kindFromModel(model)
    if not model then return nil end
    local name=model.Name
    if type(name)=="string" and name~="" then
        for _,k in ipairs(BLOCK_LIST) do if name==k then return k end end
    end
    if GetBlockInfo then
        local pp=model.PrimaryPart
        if pp then
            local ok,_md,src=pcall(GetBlockInfo,pp,LP)
            if ok and type(src)=="string" and src~="" then return src end
        end
    end
    return nil
end
C.kindFromModel=kindFromModel

local function setCandidateHighlight(model)
    clearCandidateHighlight()
    if not model then return end
    pcall(function()
        local sb=Instance.new("SelectionBox")
        sb.Name="BAFT_Circle_Candidate"
        sb.Adornee=model
        sb.Color3=T.pri
        sb.SurfaceColor3=T.pri
        sb.SurfaceTransparency=1
        sb.LineThickness=0.03
        sb.Parent=Workspace
        C.candBox=sb
    end)
end

local function circlePickModel(mp)
    local cam=Workspace.CurrentCamera
    if not cam then return nil end
    local ok,ray=pcall(function() return cam:ViewportPointToRay(mp.X,mp.Y) end)
    if ok and ray then
        local params=nil
        pcall(function()
            params=RaycastParams.new()
            for _,p in ipairs(C.previewParts) do if p and p.Parent then params:AddToFilter(p) end end
        end)
        local hit=nil
        local okHit=pcall(function() hit=Workspace:Raycast(ray.Origin,ray.Direction*5000,params) end)
        if okHit and hit then
            if hit.Instance then
                local model=resolveBlock(hit.Instance)
                if model then return model end
            end
            return nil -- 命中但不是可识别方块
        end
    end
    local ok2,t=pcall(function() return LP:GetMouse().Target end)
    if ok2 and t and t.Parent then
        local model=resolveBlock(t)
        if model then return model end
    end
    return nil
end
C.pickPoint=circlePickModel

local function clearHoverHighlight()
    if C.hoverBox then pcall(function() C.hoverBox.Adornee=nil end) end
    C.hoverModel=nil
end

local function updateHoverHighlight(mp)
    if not C.picking or activeTab~="tools" or not RUNTIME.alive then
        clearHoverHighlight(); return
    end
    if circleOverGui(mp.X,mp.Y) then
        clearHoverHighlight(); return
    end
    local model=circlePickModel(mp)
    if not model or model==C.candidate then
        clearHoverHighlight(); return
    end
    if not C.hoverBox then
        local ok,h=pcall(function()
            local b=Instance.new("SelectionBox")
            b.Name="BAFT_Circle_Hover"
            b.Color3=Color3.fromRGB(99,102,241)
            b.SurfaceTransparency=1
            b.LineThickness=0.04
            b.Parent=Workspace
            return b
        end)
        if ok then C.hoverBox=h end
    end
    if C.hoverBox then pcall(function() C.hoverBox.Adornee=model end) end
    C.hoverModel=model
end

local function confirmCirclePick(keepHighlight)
    local model=C.candidate
    if model and model.Parent then
        C.source=model
        C.sourceKind=kindFromModel(model) or C.kind
    end
    if not (model and model.Parent) then
        C.pickStatus="未找到方块"
        clearCandidateHighlight()
        C.candidate=nil; C.candLenAxis=nil
        refreshUI()
        setStatus("圆形拼圆：未找到方块")
        return false
    end
    local pp=model.PrimaryPart
    if not pp then
        C.pickStatus="未找到方块"
        clearCandidateHighlight(); C.candidate=nil; C.candLenAxis=nil
        refreshUI(); setStatus("圆形拼圆：未找到方块"); return false
    end
    local okS,sz=pcall(function() return pp.Size end)
    if not okS or typeof(sz)~="Vector3" then
        C.pickStatus="未找到方块"
        clearCandidateHighlight(); C.candidate=nil; C.candLenAxis=nil
        refreshUI(); setStatus("圆形拼圆：未找到方块"); return false
    end
    local sx,sy,szd=math.abs(sz.X),math.abs(sz.Y),math.abs(sz.Z)
    local lenD,widthW=sx,szd
    local lenAxis="X"
    if szd>sx then lenD,widthW=szd,sx; lenAxis="Z" end
    if lenD<=0 then lenD=15 end
    if widthW<=0 then widthW=lenD*math.tan(math.pi/24) end
    C.D=lenD; C.w=widthW; C.height=sy
    C.N=nFromWidth(C.D,C.w)
    local info=circleCalc(C.D,C.N)
    local side=info.side
    local cp=blockCenterPoint(model)
    if cp then C.center=cp; C.centerName=model.Name end
    C.recognizedName=model.Name or "方块"
    C.recognizedKind=C.sourceKind or C.kind
    C.recognizedSize=string.format("%.3f × %.3f × %.3f",lenD,sy,widthW)

    -- 识别后自动修改被识别方块的长宽比例（尽力而为）
    local scaled=false
    pcall(function()
        local curCF=pp.CFrame
        local tSize
        if (C.candLenAxis or lenAxis)=="Z" then
            tSize=Vector3.new(side,sy,lenD)
        else
            tSize=Vector3.new(lenD,sy,side)
        end
        local rf=getRF("ScalingTool")
        if rf then
            local ok,rs,rc=pcall(function() return rf:InvokeServer(model,tSize,curCF) end)
            if ok then
                -- 尺寸/位姿只由 ScalingTool.RF 落地，不做本地同步
                scaled=true
            end
        end
    end)

    clearHoverHighlight()
    if not keepHighlight then
        clearCandidateHighlight()
        C.candidate=nil; C.candLenAxis=nil
    end
    C.pickStatus="识别成功"
    C.picking=false
    if C.ui.dBox then C.ui.dBox.Text=string.format("%.3f",C.D) end
    if C.ui.wBox then C.ui.wBox.Text=string.format("%.3f",C.w) end
    if C.ui.nBox then C.ui.nBox.Text=tostring(C.N) end
    clearCirclePreview()
    refreshUI()
    local msg=scaled
        and string.format("圆形拼圆：识别并修改成功 %s · 长%.3f 宽%.3f → %d 边(%.3f°)", model.Name or "方块", C.D, side, C.N, 360/math.max(C.N,1))
        or  string.format("圆形拼圆：识别成功 %s · 长%.3f 宽%.3f → %d 边(%.3f°)", model.Name or "方块", C.D, C.w, C.N, 360/math.max(C.N,1))
    setStatus(msg)
    return true
end
C.confirmPick=confirmCirclePick

local function setCirclePicking(on)
    C.picking=on
    if on then
        C.candidate=nil; C.candLenAxis=nil
        C.pickStatus=""
        clearCandidateHighlight()
        clearHoverHighlight()
        if not C.conn then
            C.conn=UIS.InputBegan:Connect(function(input,gpe)
                if gpe or not C.picking or activeTab~="tools" or not RUNTIME.alive then return end
                local ut=input.UserInputType
                local mp=UIS:GetMouseLocation()
                -- 拾取模式下鼠标移动：临时高亮悬停方块
                if ut==Enum.UserInputType.MouseMovement then
                    local now=os.clock()
                    if now-(C.lastHover or 0)>0.04 then
                        C.lastHover=now
                        updateHoverHighlight(mp)
                    end
                    return
                end
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                if circleOverGui(mp.X,mp.Y) then return end
                local model=circlePickModel(mp)
                if not model then
                    C.candidate=nil; C.candLenAxis=nil
                    clearCandidateHighlight()
                    C.pickStatus="未找到方块"
                    refreshUI()
                    setStatus("圆形拼圆：未找到方块")
                    return
                end
                C.candidate=model
                C.source=model
                C.sourceKind=kindFromModel(model) or C.kind
                local pp=model.PrimaryPart
                local lenAxis="X"
                if pp then
                    local okS,sz=pcall(function() return pp.Size end)
                    if okS and typeof(sz)=="Vector3" and math.abs(sz.Z)>math.abs(sz.X) then lenAxis="Z" end
                end
                C.candLenAxis=lenAxis
                C.pickStatus=""
                clearHoverHighlight()
                setCandidateHighlight(model)
                -- 点击即高亮 + 识别（保留候选高亮，方便看清识别的是哪个方块）
                pcall(function() confirmCirclePick(true) end)
                -- 若是从「复制并旋转」按钮进入的识别：识别后立即执行复制旋转
                if C.pendingCopy then
                    C.pendingCopy=false
                    task.wait(0.3)  -- 让识别时的 ScalingTool 操作完成，避免与建造工具切换冲突
                    pcall(function() if C.executeFromSelected then C.executeFromSelected() end end)
                end
            end)
        end
        setStatus("圆形拼圆：请点击一个方块（悬停高亮，点击即高亮并识别）")
    else
        C.pendingCopy=false
        clearHoverHighlight()
        clearCandidateHighlight()
        C.candidate=nil; C.candLenAxis=nil
        setStatus("圆形拼圆：已停止识别")
    end
    refreshUI()
end
C.setPicking=setCirclePicking

local function deleteCreated(list)
    local rf=getRF("DeleteTool")
    if not rf then return 0 end
    local n=0
    for _,m in ipairs(list) do
        if m and m.Parent then pcall(function() rf:InvokeServer(m) end); n=n+1 end
    end
    return n
end

-- 两阶段生成：BuildingTool 暂存 → 扫描 → ScalingTool 定位（点对点建造独立管线）
-- kindOverride：由「按选中方块复制一圈」传入被选中方块的实际种类
local function executeCircle(kindOverride)
    local n=computeTargets()
    if n==0 then setStatus("圆形拼圆：参数无效"); return 0 end
    local kind=kindOverride or C.kind
    local bid=getBlockID(kind)
    if not bid then setStatus(kind.." 未解锁/无库存"); return 0 end
    local buildRF=getRF("BuildingTool")
    if not buildRF then setStatus("找不到 BuildingTool.RF"); return 0 end
    task.wait(0.2)  -- 实机偶尔刚切到建造工具，RF 尚未就绪；多等一帧再放置

    local before={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") then before[m]=true end end end

    local seen={}; local scanned={}
    local function scanNew()
        local folder=playerBlockFolder()
        if folder then
            for _,m in ipairs(folder:GetChildren()) do
                if m:IsA("Model") and m.PrimaryPart and not before[m] and not seen[m] then
                    seen[m]=true; scanned[#scanned+1]=m
                end
            end
        end
    end
    local function placeStage1()
        parallelFor(n,CFG.PLACE_CONC,function(i)
            local rY=CFG.RES_Y+i*CFG.RES_STEP
            local cf=CFrame.new(V(0,rY,0))
            pcall(function() buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
        end)
        local lastCount,stable=-1,0
        local t0=os.clock()
        while os.clock()-t0<CFG.GEN_WAIT do
            task.wait(0.2)
            scanNew()
            local got=#scanned
            if got==lastCount then stable=stable+1 else stable=0; lastCount=got end
            if (got>=n) or (stable>=12) then break end
        end
        scanNew()
        return #scanned
    end

    setStatus(string.format("圆形拼圆 阶段1/2 · 放置 %d 块…",n))
    placeStage1()
    if #scanned==0 then
        -- 实机偶发：刚切到 BuildingTool 时首批放置未生效（只切工具没建造），重新拿 RF 再放一次
        task.wait(0.2)
        buildRF=getRF("BuildingTool")
        if buildRF then placeStage1() end
    end
    if #scanned==0 then setStatus("圆形拼圆失败：没有生成任何方块"); return 0 end

    local hash={}; local used={}
    for _,m in ipairs(scanned) do
        if m and m.Parent and m.PrimaryPart then
            local key=math.floor(m.PrimaryPart.Position.Y*2+0.5)
            hash[key]=hash[key] or {}
            hash[key][#hash[key]+1]=m
        end
    end
    local matched={}
    for i=1,n do
        local key=math.floor((CFG.RES_Y+i*CFG.RES_STEP)*2+0.5)
        for dd=-4,4 do
            local bucket=hash[key+dd]
            if bucket then
                for _,m in ipairs(bucket) do
                    if not used[m] then used[m]=true; matched[i]=m; break end
                end
            end
            if matched[i] then break end
        end
    end
    local mcount=0
    for _,m in ipairs(matched) do if m then mcount=mcount+1 end end
    if mcount<n then
        local d=deleteCreated(scanned)
        setStatus(string.format("圆形拼圆失败：只生成 %d/%d 块，已删除 %d 块",mcount,n,d))
        return 0
    end

    setStatus(string.format("圆形拼圆 阶段2/2 · 定位 %d 块…",n))
    local scaleRF=getRF("ScalingTool")
    if not scaleRF then
        deleteCreated(scanned)
        setStatus("圆形拼圆失败 · 找不到 ScalingTool.RF，已删除本次方块")
        return 0
    end
    for i,t in ipairs(C.targets) do
        local m=matched[i]
        local ok,rs,rc
        if m then ok,rs,rc=pcall(function() return scaleRF:InvokeServer(m,t.size,t.cf) end) end
        if not ok then
            deleteCreated(scanned)
            setStatus("圆形拼圆失败 · 已删除本次全部方块")
            return 0
        end
        -- 位姿只由 ScalingTool.RF 落地，不做本地同步
    end
    C.undoStack[#C.undoStack+1]={created=scanned,count=n,D=C.D,N=C.N,kind=kind}
    clearCirclePreview()
    refreshUI()
    setStatus(string.format("圆形拼圆完成 · 生成 %d 块（%s，可整批撤销）",n,kind))
    return n
end
C.execute=executeCircle

-- 用被选中/已识别方块作为模板：用抹子的 Clone 在源方块中间位置复制边数(N)块，
-- 再用抹子的 Rotate 按计算结果角度逐块旋转（每块 stepDeg=360/N）形成圆。
-- 管线：TrowelTool.OperationRF "Clone" ×N（中间复制） → "Rotate" ×N（逐块旋转）。
local function executeFromSelected()
    -- 先退出识别模式，避免按钮点击被拾取连接当成场景点击（识别/建造冲突）
    if C.picking then setCirclePicking(false) end
    local src=C.source or C.candidate
    if not (src and src.Parent and src.PrimaryPart) then
        setStatus("圆形拼圆：请先点击方块识别，再用抹子复制并旋转一圈")
        return 0
    end
    local kind=C.sourceKind or kindFromModel(src) or C.kind
    local bid=getBlockID(kind)
    if not bid then
        setStatus("圆形拼圆：识别种类 "..tostring(kind).." 未解锁/无库存，无法复制")
        return 0
    end
    local calc=circleCalc(C.D,C.N)
    local n=calc.N               -- 计算出的边数（已强制双数）：UI 与旋转角度都用它
    C.N=n
    local stepDeg=calc.rotation  -- 360/N：每块旋转步长不变
    local stepRad=math.rad(stepDeg)
    local copyN=math.floor(n/2)+1  -- 实际复制数量 = 边数一半 + 1（省方块/省资源）
    C.lastCopyStepDeg=stepDeg
    local srcCF=src.PrimaryPart.CFrame
    local srcPos=srcCF.Position

    -- 抹子服务器接口 OperationRF：InvokeServer(模型表, 起点CFrame, 终点CFrame, 模式)
    local opRF=getTrowelRF()
    if not opRF then
        setStatus("圆形拼圆失败：找不到 TrowelTool.OperationRF（抹子）")
        if C.setProgress then C.setProgress(0,0,"失败：找不到抹子工具") end
        return 0
    end

    local totalSteps=copyN*2
    local function progress(done,label)
        if C.setProgress then C.setProgress(done,totalSteps,label) end
    end

    -- 阶段1：抹子 Clone —— 在源方块同一位置（中间）复制 copyN 块，长宽与源完全一致
    -- InvokeServer 会等服务器回包，一旦抹子服务端不返回就会永久卡在「正在克隆」。
    -- 所以异步发起、不等返回值，用 before 快照扫描本次新增的块定位副本；
    -- 只发起 copyN 次、不重试，避免多克隆出一整圈。
    local before={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") then before[m]=true end end end
    local seen={}; local scanned={}
    local function scanClones()
        local folder=playerBlockFolder()
        if folder then
            for _,m in ipairs(folder:GetChildren()) do
                if m:IsA("Model") and m.PrimaryPart and not before[m] and not seen[m] and m~=src then
                    seen[m]=true; scanned[#scanned+1]=m
                end
            end
        end
    end
    setStatus(string.format("圆形拼圆 · 抹子复制 %d 块（边数 %d 的一半+1，每块 %.1f°）阶段1/2：中间克隆…",copyN,n,stepDeg))
    progress(0,"准备克隆…")
    for i=1,copyN do
        task.spawn(function()
            pcall(function() opRF:InvokeServer({src},srcCF,srcCF,"Clone") end)
        end)
        task.wait(0.15)
        scanClones()
        progress(i,string.format("克隆 %d/%d",i,copyN))
    end
    -- 短暂等待尚未同步到客户端的副本（最多约 3 秒，不用 GEN_WAIT=25 以免看似卡死）
    for _=1,15 do
        scanClones()
        if #scanned>=copyN then break end
        task.wait(0.2)
    end
    if #scanned==0 then
        setStatus("圆形拼圆失败：抹子复制没有生成任何方块")
        progress(0,"失败：没有生成方块")
        return 0
    end

    -- 阶段2：抹子 Rotate —— 第 1 块 0°，之后每块差一个 stepDeg（360/边数）
    setStatus(string.format("圆形拼圆 · 阶段2/2：抹子旋转 %d 块（每块 %.1f°）…",#scanned,stepDeg))
    for i,m in ipairs(scanned) do
        local ang=stepRad*(i-1)   -- 0°, stepDeg, 2*stepDeg ...
        local pp=m and m.PrimaryPart
        if pp then
            local fromCF=pp.CFrame
            -- 在源位置原地绕 Y 轴旋转 ang（CFrame.new(位置)*CFrame.Angles(角度)）
            local toCF=CFrame.new(srcPos)*CFrame.Angles(0,ang,0)
            -- 旋转只由 TrowelTool.RF(OperationRF) 落地，不做本地同步
            pcall(function() opRF:InvokeServer({m},fromCF,toCF,"Rotate") end)
            progress(copyN+i,string.format("旋转 %d/%d",i,copyN))
            task.wait(0.05)
        end
    end

    C.undoStack[#C.undoStack+1]={created=scanned,count=#scanned,N=n,copyN=copyN,stepDeg=stepDeg,kind=kind}
    clearCirclePreview()
    refreshUI()
    setStatus(string.format("圆形拼圆完成 · 复制 %d 块（边数 %d，每块 %.1f°，旋转成圆，可整批撤销）",#scanned,n,stepDeg))
    progress(totalSteps,string.format("完成 · 复制 %d 块",#scanned))
    return #scanned
end
C.executeFromSelected=executeFromSelected

local function undoCircle()
    local batch=C.undoStack[#C.undoStack]
    if not batch then setStatus("没有可撤销的圆形拼圆批次"); return 0 end
    local d=deleteCreated(batch.created)
    table.remove(C.undoStack)
    clearCirclePreview()
    refreshUI()
    setStatus(string.format("已撤销上一批圆形拼圆 · 删除 %d 块",d))
    return d
end
C.undo=undoCircle

local function abind(btn,fn)
    local last=-1
    local function once()
        local now=os.clock()
        if last>=0 and now-last<0.12 then return end
        last=now
        pcall(fn)
    end
    btn.MouseButton1Click:Connect(once)
    btn.InputBegan:Connect(function(inp,processed)
        if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
    end)
end

local mod=CFG.toolkit.fn.register("circle_calc","圆形拼圆",function(content)
    local function lbl(text,pos,size,ts,col,wrap)
        local l=Instance.new("TextLabel")
        l.Size=size or UDim2.new(0,290,0,18)
        l.Position=pos
        l.BackgroundTransparency=1
        l.Text=text or ""
        l.TextColor3=col or T.pri
        l.TextSize=ts or 11
        l.Font=(ts and ts<=10) and "BuilderSans" or "BuilderSansBold"
        l.TextXAlignment=Enum.TextXAlignment.Left
        l.TextYAlignment=Enum.TextYAlignment.Top
        l.TextWrapped=(wrap==true)
        l.ZIndex=8
        l.Parent=content
        return l
    end
    local function abtn(text,pos,size,bg,fn,ts)
        local b=bigBtn(content,text,pos,size,bg or Color3.fromRGB(247,249,252),nil,ts or 10)
        if fn then abind(b,fn) end
        return b
    end
    local function numbox(pos,size,text,onCommit)
        local box=Instance.new("TextBox")
        box.Size=size or UDim2.new(0,120,0,26)
        box.Position=pos
        box.BackgroundColor3=Color3.fromRGB(249,250,251)
        box.TextColor3=Color3.fromRGB(17,24,39)
        box.Text=text or ""
        box.TextSize=12
        box.Font="BuilderSans"
        box.ClearTextOnFocus=false
        box.ZIndex=8
        box.Parent=content
        corner(box,8)
        box.FocusLost:Connect(function() onCommit(box) end)
        return box
    end
    -- 圆直径/块宽/边数三者联动，任一改动都自动重算预览
    local function applySizing()
        if C.ui.dBox then C.ui.dBox.Text=string.format("%.3f",C.D) end
        if C.ui.wBox then C.ui.wBox.Text=string.format("%.3f",C.w) end
        if C.ui.nBox then C.ui.nBox.Text=tostring(C.N) end
        afterChange()
    end

    lbl("◎ 计算圆形数值",UDim2.new(0,10,0,8),UDim2.new(0,290,0,22),14)
    lbl("简介：点选方块即高亮并识别长宽，自动算出一圈的角度；复制按钮会保留原长宽、在原地按角度逐块旋转复制。",
        UDim2.new(0,10,0,32),UDim2.new(1,-20,0,36),10,Color3.fromRGB(107,114,128),true)

    lbl("◆ 点击方块识别尺寸",UDim2.new(0,10,0,74),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    C.ui.pickBtn=abtn("点击方块识别",UDim2.new(0,10,0,94),UDim2.new(0,150,0,30),
        T.pri,function() setCirclePicking(not C.picking) end,11)
    C.ui.confirmBtn=abtn("确认识别修改",UDim2.new(0,166,0,94),UDim2.new(0,134,0,30),
        Color3.fromRGB(247,249,252),function() confirmCirclePick() end,10)
    C.ui.statusLbl=lbl("",UDim2.new(0,10,0,128),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    C.ui.recognizedLbl=lbl("已识别方块：—",UDim2.new(0,10,0,146),UDim2.new(0,290,0,16),10,Color3.fromRGB(55,65,81))

    lbl("◆ 尺寸：圆直径 + 块宽 → 自动算边数",UDim2.new(0,10,0,168),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    lbl("圆直径 Length",UDim2.new(0,10,0,188),UDim2.new(0,90,0,16),9,Color3.fromRGB(107,114,128))
    lbl("块宽 Width",UDim2.new(0,110,0,188),UDim2.new(0,90,0,16),9,Color3.fromRGB(107,114,128))
    lbl("边数 N（双数）",UDim2.new(0,210,0,188),UDim2.new(0,80,0,16),9,Color3.fromRGB(107,114,128))
    C.ui.dBox=numbox(UDim2.new(0,10,0,206),UDim2.new(0,90,0,24),string.format("%.3f",C.D),function(box)
        local v=tonumber(box.Text); if v and v>0 then C.D=v; C.N=nFromWidth(C.D,C.w) end
        applySizing()
    end)
    C.ui.wBox=numbox(UDim2.new(0,110,0,206),UDim2.new(0,90,0,24),string.format("%.3f",C.w),function(box)
        local v=tonumber(box.Text); if v and v>0 then C.w=v; C.N=nFromWidth(C.D,C.w) end
        applySizing()
    end)
    C.ui.nBox=numbox(UDim2.new(0,210,0,206),UDim2.new(0,80,0,24),tostring(C.N),function(box)
        local v=tonumber(box.Text); if v and v>0 then setN(v) end
        applySizing()
    end)

    -- 复制按钮自带识别：没有已识别方块时先进入拾取，点中方块即识别并立即复制旋转
    C.ui.copyBtn=abtn("复制选中方块并旋转一圈（边数一半+1 块）",UDim2.new(0,10,0,236),UDim2.new(0,290,0,28),
        CFG.ui.card2,function()
            if C.source and C.source.Parent and C.source.PrimaryPart then
                executeFromSelected()
            else
                C.pendingCopy=true
                if not C.picking then setCirclePicking(true) end
                setStatus("圆形拼圆：请点击一个方块，识别后自动复制并旋转")
                refreshUI()
            end
        end,10)

    -- 建造/修改进度条：克隆 + 旋转两阶段实时进度
    C.ui.progLbl=lbl("准备就绪（点复制按钮后显示进度）",UDim2.new(0,10,0,268),UDim2.new(0,290,0,14),9,Color3.fromRGB(107,114,128))
    local progBg=Instance.new("Frame")
    progBg.Size=UDim2.new(0,290,0,10)
    progBg.Position=UDim2.new(0,10,0,284)
    progBg.BackgroundColor3=Color3.fromRGB(229,231,235)
    progBg.BorderSizePixel=0
    progBg.ZIndex=8
    progBg.Parent=content
    corner(progBg,5)
    local progFill=Instance.new("Frame")
    progFill.Size=UDim2.new(0,0,0,10)
    progFill.Position=UDim2.new(0,0,0,0)
    progFill.BackgroundColor3=T.pri
    progFill.BorderSizePixel=0
    progFill.ZIndex=9
    progFill.Parent=progBg
    corner(progFill,5)
    C.ui.progBg=progBg
    C.ui.progFill=progFill
    C.setProgress=function(done,total,text)
        local ratio=0
        if tonumber(total) and total>0 then ratio=math.min(1,math.max(0,(done or 0)/total)) end
        C.progressRatio=ratio
        if C.ui.progFill then C.ui.progFill.Size=UDim2.new(ratio,0,0,10) end
        if C.ui.progLbl then C.ui.progLbl.Text=text or string.format("进度 %d / %d",done or 0,total or 0) end
    end

    lbl("── 计算结果 ──",UDim2.new(0,10,0,302),UDim2.new(0,290,0,18),12)
    C.ui.dimLbl=lbl("",UDim2.new(0,10,0,324),UDim2.new(0,290,0,20),12)
    C.ui.oneLbl=lbl("",UDim2.new(0,10,0,346),UDim2.new(0,290,0,20),12)
    C.ui.twoLbl=lbl("",UDim2.new(0,10,0,368),UDim2.new(0,290,0,20),12)
    C.ui.rotLbl=lbl("",UDim2.new(0,10,0,390),UDim2.new(0,290,0,20),12)
    lbl("搭建方法：",UDim2.new(0,10,0,418),UDim2.new(0,290,0,18),12,Color3.fromRGB(107,114,128))
    C.ui.howto=lbl("",UDim2.new(0,10,0,438),UDim2.new(1,-20,0,140),10,Color3.fromRGB(55,65,81),true)
end)

refreshUI=function()
    local info=circleCalc(C.D,C.N)
    C.N=info.N  -- 任何刷新都保证状态里的边数是双数
    local f=formatInfo(info)
    if C.ui.nBox and C.ui.nBox.Text~=tostring(C.N) then C.ui.nBox.Text=tostring(C.N) end
    if C.ui.dimLbl then C.ui.dimLbl.Text="尺寸 = "..f.dimensions end
    if C.ui.oneLbl then C.ui.oneLbl.Text="单边 = "..f.one end
    if C.ui.twoLbl then C.ui.twoLbl.Text="两边 = "..f.two end
    if C.ui.rotLbl then C.ui.rotLbl.Text="旋转角度 = "..f.rotation end
    if C.ui.howto then C.ui.howto.Text=f.howto end
    if C.ui.pickBtn then
        C.ui.pickBtn.Text=C.picking and "识别中（点方块）" or "点击方块识别"
        C.ui.pickBtn.BackgroundColor3=C.picking and CFG.ui.okBg or T.pri; C.ui.pickBtn.TextColor3=C.picking and CFG.ui.ok or Color3.new(1,1,1)
    end
    if C.ui.confirmBtn then
        local hasCand=(C.candidate~=nil)
        C.ui.confirmBtn.BackgroundColor3=hasCand and T.pri or Color3.fromRGB(247,249,252)
        C.ui.confirmBtn.TextColor3=hasCand and Color3.new(1,1,1) or Color3.fromRGB(107,114,128)
    end
    if C.ui.recognizedLbl then
        local nm=C.recognizedName
        local txt
        if nm then
            txt=string.format("已识别方块：%s（%s）· 长宽高 %s",
                tostring(nm),tostring(C.recognizedKind or C.kind),tostring(C.recognizedSize or "—"))
        else
            txt="已识别方块：—"
        end
        C.ui.recognizedLbl.Text=txt
    end
    if C.ui.copyBtn then
        local hasSrc=(C.source~=nil and C.source.Parent~=nil)
        local copyN=math.floor(C.N/2)+1
        if C.pendingCopy and C.picking then
            C.ui.copyBtn.Text="点击方块后识别并复制（"..copyN.." 块）"
        else
            C.ui.copyBtn.Text=string.format("复制选中方块并旋转一圈（%d 块）",copyN)
        end
        local active=hasSrc or (C.pendingCopy and C.picking)
        C.ui.copyBtn.BackgroundColor3=active and T.pri or CFG.ui.card2
        C.ui.copyBtn.TextColor3=active and Color3.new(1,1,1) or CFG.ui.text2
    end
    if C.ui.statusLbl then
        local st=C.pickStatus or ""
        C.ui.statusLbl.Text=st
        if st=="识别成功" then
            C.ui.statusLbl.TextColor3=CFG.ui.ok or T.pri
        elseif st=="未找到方块" then
            C.ui.statusLbl.TextColor3=CFG.ui.danger or Color3.fromRGB(220,38,38)
        else
            C.ui.statusLbl.TextColor3=Color3.fromRGB(107,114,128)
        end
    end
end
C.module=mod
refreshUI()
end)()
end -- do block circle calculator

-- ============================================================
-- 标签页3 · 工具模块：三角计算（v3.3 整体重改）
-- 保留可用的「四参数联动 + 圆锥计算器 + 计算结果」；重做识别/预览/生成：
--   识别方块：照圆形拼圆 circlePickModel（ViewportPointToRay + Mouse.Target 双通道 + 悬停/候选高亮）
--   幽灵预览：照点对点 showPreview（Folder + Part: Anchored/CanCollide=false/CastShadow=false/CanQuery=false/Transparency=0.5/SmoothPlastic）
--   真实生成：照圆形拼圆的可用管线 BuildingTool.RF 高空暂存 → 按 Y 认领 → ScalingTool.RF 落位
--             （不再用 TrowelTool.OperationRF "Clone"——那个只会切工具、不真正放置）
--   删除/撤销：DeleteTool.RF(model)
--   新增：进度条（阶段1 放置 / 阶段2 定位 / 完成）+ 停止生成（可中途安全中止并清理）
-- 状态挂 CFG.toolkit.tri；独立 do 块 + IIFE，不新增顶层 local。
-- ============================================================
do
CFG.toolkit.tri={}
;(function()
local R=CFG.toolkit.tri
R.count=24             -- Block Count（块数，强制偶数）
R.angle=15             -- Angle（每块圆心角 = 360/count）
R.length=15            -- Block Length（径向长度；半径 = length/2）
R.width=0              -- Block Width（由 length + angle 推出）
R.height=2             -- 方块高度
R.coneH=10             -- 圆锥高度
R.error=""             -- 角度非法提示
R.source=nil           -- 识别到的模板方块
R.sourceKind=nil       -- 由模板方块识别出的可放置种类（BuildingTool 用）
R.picking=false
R.previewParts={}; R.previewFolder=nil; R.targets={}; R.undoStack={}
R.busy=false           -- 正在生成（防重复点击）
R.stopFlag=false       -- 停止生成请求
R.progress=0; R.progressText="就绪"
R.ui={}
-- 照 BABFT_Build 导入版：预览基点 = 玩家身前，预览与建造共用同一套偏移/旋转
R.previewDist=12
R.adjust={x=0,y=0,z=0,rx=0,ry=0,rz=0}
R.previewOrigin=nil

-- 执行器修复（v3.5）：Roblox 输入回调线程的 capability 与脚本主线程不同，
-- 直接写主线程创建的 UI / Instance 会报 "lacking capability Plugin"。
-- BindableEvent:Fire 仍在原回调线程里执行连接函数，不能提升 capability；
-- 改为「回调只入队、主线程泵统一出队」：队列驱动循环从脚本主线程启动，
-- 所有 Instance 写入（UI、幽灵预览、高亮）都在该循环线程内完成。
R._queue={}
R._actions={}
R._actionFns={}
R._actionSeq=0
R._pumpStarted=false
R.enqueue=function(cmd,...)
    local q=R._queue
    q[#q+1]={cmd,{...}}
    return true
end
R.fire=R.enqueue
R.fireAction=function(fn)
    if type(fn)~="function" then return end
    R._actionSeq=R._actionSeq+1
    local id=R._actionSeq
    R._actionFns[id]=fn
    R.enqueue("action",id)
end
-- 主线程泵：只在初始化末尾启动一次；本地测试用 __BAFT_NO_TRIPUMP 关闭
R.flush=function()
    local q=R._queue
    local count=#q
    if count==0 then return 0 end
    R._queue={}   -- 执行期间新入队的动作留到下一帧，避免递归
    for i=1,count do
        local item=q[i]
        local h=item and R._actions[item[1]]
        if h then pcall(h,table.unpack(item[2])) end
    end
    return count
end
-- 三角模块内所有状态提示都进队列；全局 setStatus 不受影响
local globalSetStatus=setStatus
local setStatus=function(msg)
    R.enqueue("status",msg)
    if R._extraStatus then pcall(R._extraStatus,msg) end
end
R._extraStatus=nil
R._globalStatus=globalSetStatus

local function V(x,y,z) return Vector3.new(x,y,z) end
local function rad(d) return (tonumber(d) or 0)*math.pi/180 end

-- 照 BABFT_Build 导入版：origin = HRP 身前 BOARD_DIST，预览与建造每次都现取，
-- 重生 / 换队 / 传送后不会把幽灵留在老地方。
local function triAdjustCF()
    local a=R.adjust
    local ok,cf=pcall(function()
        return CFrame.new(a.x,a.y,a.z)*CFrame.Angles(rad(a.rx),rad(a.ry),rad(a.rz))
    end)
    if ok and cf then return cf end
    return CFrame.new()
end
local function triOrigin()
    local ch=LP and LP.Character
    local hrp=ch and ch:FindFirstChild("HumanoidRootPart")
    if hrp and not hrp.Parent then hrp=nil end
    if not hrp and ch then hrp=ch:FindFirstChild("HumanoidRootPart") end
    if not hrp then return V(0,0,0) end
    local ok,p=pcall(function()
        return (hrp.CFrame*CFrame.new(0,0,-(tonumber(R.previewDist) or 12))).Position
    end)
    if not ok or not p then p=hrp.Position end
    R.previewOrigin=p
    return p
end
R.previewCenter=triOrigin

-- 与幽灵预览、真实生成共用同一份目标位姿（含 origin + 微调 + 自身旋转）
local function targetList()
    local list={}
    if R.error~="" then return list end
    local center=triOrigin()
    local base=CFrame.new(center)*triAdjustCF()
    local radius=(tonumber(R.length) or 0)/2
    for i=0,R.count-1 do
        local ang=i*(360/R.count)
        local rr=rad(ang)
        local lp=V(radius*math.cos(rr),0,radius*math.sin(rr))
        local ok,cf=pcall(function() return base*CFrame.new(lp)*CFrame.Angles(0,rr,0) end)
        if not ok or not cf then cf=CFrame.new(center+lp) end
        -- v3.7.1：块长沿本地 X（径向）、块宽沿本地 Z（切向）；这样相邻块外端角点
        -- 在 w = 2L·tan(θ/2) 时正好重合，幽灵预览与真实生成都显示外端边相接。
        list[#list+1]={index=i+1,angle=ang,pos=cf.Position,cf=cf,size=V(R.length,R.height,R.width)}
    end
    return list
end
R.targetList=targetList

-- 块数强制偶数，钳制 4..360（单数边没有对边，无法对称闭合）
local function evenN(n)
    n=tonumber(n) or 24
    if n~=n then n=24 end
    n=math.floor(n)
    if n<4 then n=4 end
    if n>360 then n=360 end
    if n%2==1 then n=n+1 end
    if n>360 then n=360 end
    return n
end
R.evenN=evenN

-- blockWidth = 2 × blockLength × tan(angle/2)
-- 推导：相邻块外端角点相接时 w/2 = L·(1-cosθ)/sinθ = L·tan(θ/2)，故 w = 2L·tan(θ/2)。
-- 旧公式少了 2 倍，所以外端边会分开一圈缝隙。
local function widthFrom(length,angle)
    local t=math.tan(rad(angle)/2)
    if not t or t~=t or math.abs(t)<1e-9 then return 0 end
    return (tonumber(length) or 0)*2*t
end
R.widthFrom=widthFrom

-- blockLength = blockWidth / (2 × tan(angle/2))
local function lengthFrom(width,angle)
    local t=math.tan(rad(angle)/2)
    if not t or t~=t or math.abs(t)<1e-9 then return 0 end
    return (tonumber(width) or 0)/(2*t)
end
R.lengthFrom=lengthFrom

-- 角度校验：360/(angle*2) 必须为整数（等价于块数为偶整数）
local function checkAngle(a)
    a=tonumber(a) or 0
    if a<=0 or a>180 then return false,nil end
    local seg=360/(a*2)
    if seg~=seg or math.abs(seg-math.floor(seg+0.5))>1e-6 then return false,nil end
    local c=360/a
    if c~=c or math.abs(c-math.floor(c+0.5))>1e-6 then return false,nil end
    c=math.floor(c+0.5)
    if c%2~=0 then return false,nil end
    return true,c
end
R.checkAngle=checkAngle

-- 圆锥半顶角 = 180 * atan(高 / (块长/2)) / pi
local function coneAngle(h,length)
    local r=(tonumber(length) or 0)/2
    if r<=0 then return 0 end
    return 180*math.atan((tonumber(h) or 0)/r)/math.pi
end
R.coneAngle=coneAngle

-- ---------- 预览清理（照点对点：整文件夹销毁） ----------
local function clearPreview()
    for _,p in ipairs(R.previewParts) do if p and p.Parent then p:Destroy() end end
    R.previewParts={}
    if R.previewFolder and R.previewFolder.Parent then pcall(function() R.previewFolder:Destroy() end) end
    R.previewFolder=nil
    R.previewTargets=nil
    -- 几何模型预览/生成期间目标由外部模块托管，清预览不能把它换成空表
    if not R._externalTargets then R.targets={} end
end
R.clearPreview=clearPreview

-- 照 BABFT_Build：预览打开时持续跟踪 HRP，人移动/重生后幽灵整体跟着走
local followConn=nil
local function ensurePreviewFollow()
    if followConn then return end
    local ok,conn=pcall(function()
        return game:GetService("RunService").Heartbeat:Connect(function()
            pcall(function()
                if not RUNTIME.alive or not R.previewFolder or #R.previewParts==0 then return end
                -- 几何模型预览写入 R.previewTargets；普通三角环形预览仍用 targetList()
                local list=R.previewTargets or targetList()
                for i,p in ipairs(R.previewParts) do
                    local t=list[i]
                    if p and p.Parent and t then pcall(function() p.CFrame=t.cf end) end
                end
            end)
        end)
    end)
    if ok and conn then followConn=conn end
end
R.stopPreviewFollow=function()
    if followConn then pcall(function() followConn:Disconnect() end); followConn=nil end
end

-- 真正写 UI 的函数只在主线程泵 flush 时调用
local function applyRefresh()
    local f=R.ui
    if f.nBox then f.nBox.Text=tostring(R.count) end
    if f.aBox then f.aBox.Text=string.format("%.3f",R.angle) end
    if f.lBox then f.lBox.Text=string.format("%.3f",R.length) end
    if f.wBox then f.wBox.Text=string.format("%.3f",R.width) end
    if f.hBox then f.hBox.Text=string.format("%.3f",R.coneH) end
    if f.err then
        f.err.Text=R.error~="" and ("⚠ "..R.error.."（无法形成闭合圆）") or "✓ 角度合法 · 可形成闭合圆"
        f.err.TextColor3=R.error~="" and (CFG.ui.danger or Color3.fromRGB(220,38,38)) or (CFG.ui.ok or Color3.fromRGB(22,163,74))
    end
    local ca=coneAngle(R.coneH,R.length)
    if f.coneLbl then f.coneLbl.Text=string.format("圆锥半顶角 = %.3f°（高 %.3f / 半径 %.3f）",ca,R.coneH,R.length/2) end
    if f.segLbl then f.segLbl.Text=string.format("段数 blockSegments = %d（块数 ×2）",R.count*2) end
    if f.wLbl then f.wLbl.Text=string.format("块宽 = 2 × 块长 × tan(角度/2) = 2 × %.3f × tan(%.3f°/2) = %.3f",R.length,R.angle,R.width) end
    if f.rLbl then f.rLbl.Text=string.format("半径 = 块长/2 = %.3f；每块角 = 360/%d = %.3f°",R.length/2,R.count,360/R.count) end
    if f.pickBtn then
        f.pickBtn.Text=R.picking and "点选中（点方块作模板）" or (R.source and ("已选："..tostring(R.source.Name)) or "点选方块作为模板")
        f.pickBtn.BackgroundColor3=R.picking and (CFG.ui.okBg or Color3.fromRGB(220,252,231)) or CFG.ui.card2
    end
    if f.mountLbl then
        f.mountLbl.Text=R.source and ("模板："..tostring(R.source.Name)..(R.sourceKind and (" · 种类："..tostring(R.sourceKind)) or "")) or "模板：无（生成前先点选一个方块）"
    end
    if f.stopBtn then
        f.stopBtn.BackgroundColor3=R.busy and (CFG.ui.danger or Color3.fromRGB(220,38,38)) or CFG.ui.card2
        f.stopBtn.Text=R.busy and "■ 停止生成" or "■ 停止生成（未运行）"
    end
end
local function applyProgress()
    if R.ui.pFill then pcall(function() R.ui.pFill.Size=UDim2.new(R.progress,0,1,0) end) end
    if R.ui.pLbl then pcall(function() R.ui.pLbl.Text=R.progressText end) end
end
local function refresh() R.fire("refresh") end
R.refresh=refresh
R.applyRefresh=applyRefresh
R.applyProgress=applyProgress

-- ---------- 四参数联动入口 ----------
local function setCount(n)
    R.count=evenN(n)
    R.angle=360/R.count
    R.error=""
    R.width=widthFrom(R.length,R.angle)
    clearPreview(); refresh()
end
R.setCount=setCount

local function setAngle(a)
    local ok,c=checkAngle(a)
    if not ok then
        R.error="Can't create Circle With this Angle."
        refresh()
        return false
    end
    R.error=""
    R.count=c; R.angle=tonumber(a)
    R.width=widthFrom(R.length,R.angle)
    clearPreview(); refresh()
    return true
end
R.setAngle=setAngle

local function setLength(v)
    v=tonumber(v) or 0
    if v<=0 then refresh(); return end
    R.length=v
    R.width=widthFrom(R.length,R.angle)
    clearPreview(); refresh()
end
R.setLength=setLength

local function setWidth(v)
    v=tonumber(v) or 0
    if v<=0 then refresh(); return end
    R.width=v
    R.length=lengthFrom(R.width,R.angle)
    clearPreview(); refresh()
end
R.setWidth=setWidth

local function setConeH(v)
    v=tonumber(v) or 0
    if v<0 then v=0 end
    R.coneH=v
    refresh()
end
R.setConeH=setConeH

-- ---------- 预览与生成 ----------
local function computeTargets()
    -- 几何计算器等外部模块写入 R.targets 后直接复用，不再用三角环形覆盖
    if R._externalTargets and R.targets and #R.targets>0 then return #R.targets end
    R.targets=targetList()
    return #R.targets
end
R.computeTargets=computeTargets

-- ---------- 进度条 / 停止生成 ----------
local function setProgress(frac,text)
    R.progress=math.max(0,math.min(1,tonumber(frac) or 0))
    R.progressText=text or ""
    R.fire("progress")
    if R._extraProgress then pcall(R._extraProgress,R.progress,R.progressText) end
end
R.setProgress=setProgress

local function stopGenerate()
    if not R.busy then setStatus("三角计算：当前没有正在进行的生成"); return false end
    R.stopFlag=true
    setProgress(R.progress,"停止中…")
    setStatus("三角计算：正在停止，会在安全点清理本次方块")
    return true
end
R.stopGenerate=stopGenerate

-- 用 DeleteTool.RF 删除一批方块（撤销 / 中途清理共用）
local function deleteList(list)
    local rf=getRF("DeleteTool")
    if not rf then return 0 end
    local n=0
    for _,m in ipairs(list) do
        if m and m.Parent then
            local ok=pcall(function() rf:InvokeServer(m) end)
            if ok then n=n+1 end
        end
    end
    return n
end
R.deleteList=deleteList

local function showPreview()
    clearPreview()
    if R.error~="" then setStatus("三角计算："..R.error); return 0 end
    local n=computeTargets()
    if n==0 then setStatus("三角计算：参数无效"); return 0 end
    R.previewTargets=R.targets
    -- 照 BABFT_Build 幽灵：统一 Folder + 真实模板外观 + 关闭查询/碰撞/阴影
    local ghostColor,ghostMat=T.pri,Enum.Material.SmoothPlastic
    local srcPart=R.source and R.source.PrimaryPart
    if srcPart then
        pcall(function()
            if srcPart.Color then ghostColor=srcPart.Color end
            if srcPart.Material then ghostMat=srcPart.Material end
        end)
    end
    R.previewFolder=Instance.new("Folder")
    R.previewFolder.Name="BAFT_Tri_Preview"
    R.previewFolder.Parent=Workspace
    for _,t in ipairs(R.targets) do
        local ok,p=pcall(function()
            local part=Instance.new("Part")
            part.Name="BAFT_Tri_Ghost"
            part.Anchored=true
            part.CanCollide=false
            part.CastShadow=false
            pcall(function() part.CanQuery=false end)   -- 幽灵不挡拾取射线
            pcall(function() part.CanTouch=false end)
            part.Size=t.size
            part.CFrame=t.cf
            part.Transparency=0.7
            part.Material=ghostMat
            part.Color=ghostColor
            part.Parent=R.previewFolder
            return part
        end)
        if ok and p then R.previewParts[#R.previewParts+1]=p end
    end
    ensurePreviewFollow()
    setStatus(string.format("三角计算预览 · %d 块（玩家身前，跟随角色；幽灵不参与拾取，真实方块未改动）",n))
    return n
end
R.showPreview=showPreview

-- 点选方块作为生成模板：照「圆形拼圆 / 工具结合版」已实机验证的拾取实现
--   ViewportPointToRay + LP:GetMouse().Target 双通道；悬停高亮；点 UI 不误触
local pickConn=nil
local hoverBox=nil
local lastHover=0
local function triOverGui(x,y)
    local ap,sz=win.AbsolutePosition,win.AbsoluteSize
    return ap~=nil and sz~=nil and x>=ap.X and x<=ap.X+sz.X and y>=ap.Y and y<=ap.Y+sz.Y
end
local function clearTriHover()
    if hoverBox then pcall(function() hoverBox:Destroy() end); hoverBox=nil end
end
local function triPickModel(mp)
    local cam=Workspace.CurrentCamera
    if cam then
        local ok,ray=pcall(function() return cam:ViewportPointToRay(mp.X,mp.Y) end)
        if ok and ray then
            local params=nil
            pcall(function()
                params=RaycastParams.new()
                for _,p in ipairs(R.previewParts) do if p and p.Parent then params:AddToFilter(p) end end
            end)
            local hit=nil
            local okHit=pcall(function() hit=Workspace:Raycast(ray.Origin,ray.Direction*5000,params) end)
            if okHit and hit and hit.Instance then
                local model=resolveBlock(hit.Instance)
                if model then return model end
            end
        end
    end
    -- 回退：鼠标 Target（执行器里最稳的通道）
    local okT,t=pcall(function() return LP:GetMouse().Target end)
    if okT and t and t.Parent then
        local model=resolveBlock(t)
        if model then return model end
    end
    return nil
end
R.pickPoint=triPickModel
local function updateTriHover(mp)
    if not R.picking or activeTab~="tools" or not RUNTIME.alive then clearTriHover(); return end
    if triOverGui(mp.X,mp.Y) then clearTriHover(); return end
    local m=triPickModel(mp)
    if not m or m==R.source then clearTriHover(); return end
    if not hoverBox then
        local ok,b=pcall(function()
            local b=Instance.new("SelectionBox")
            b.Name="BAFT_Tri_Hover"
            b.Color3=Color3.fromRGB(99,102,241)
            b.SurfaceColor3=Color3.fromRGB(99,102,241)
            b.SurfaceTransparency=1
            b.LineThickness=0.03
            b.Parent=Workspace
            return b
        end)
        if ok then hoverBox=b end
    end
    if hoverBox then pcall(function() hoverBox.Adornee=m end) end
end
-- 候选高亮：识别成功后给选中的模板套一个 SelectionBox（照圆形拼圆 setCandidateHighlight）
local candBox=nil
local function clearTriCand()
    if candBox then pcall(function() candBox:Destroy() end); candBox=nil end
end
local function setTriCand(model)
    clearTriCand()
    if not model then return end
    pcall(function()
        local sb=Instance.new("SelectionBox")
        sb.Name="BAFT_Tri_Candidate"
        sb.Adornee=model
        sb.Color3=T.pri
        sb.SurfaceColor3=T.pri
        sb.SurfaceTransparency=1
        sb.LineThickness=0.03
        sb.Parent=Workspace
        candBox=sb
    end)
end
local function stopPick()
    R.picking=false
    if pickConn then pcall(function() pickConn:Disconnect() end); pickConn=nil end
    clearTriHover()
    refresh()
end
local function startPick(on)
    if on then
        if R.picking then return end
        clearTriCand()
        R.picking=true
        if not pickConn then
            pickConn=UIS.InputBegan:Connect(function(input,gpe)
                -- 关键修复：回调线程绝不能直接读写主线程创建的 Instance（UI / SelectionBox），
                -- 否则会报 "lacking capability Plugin"。这里只取输入类型和鼠标坐标，
                -- 真正的拾取、高亮、状态更新全部入队，由主线程泵转回脚本主线程执行。
                if gpe or not R.picking or activeTab~="tools" or not RUNTIME.alive then return end
                local ok,ut=pcall(function() return input.UserInputType end)
                if not ok then return end
                local mp=UIS:GetMouseLocation()
                if ut==Enum.UserInputType.MouseMovement then
                    R.fire("tri_hover",mp.X,mp.Y)
                elseif ut==Enum.UserInputType.MouseButton1 or ut==Enum.UserInputType.Touch then
                    R.fire("tri_click",mp.X,mp.Y)
                end
            end)
        end
        setStatus("三角计算：点场景中的方块作为模板（悬停会高亮）")
        refresh()
    else
        stopPick()
    end
end
R.setPicking=startPick
R.stopPick=stopPick

-- 真实生成（v3.3）：BuildingTool 高空暂存 → 按 Y 认领 → ScalingTool 落位
-- 与圆形拼圆同一条已验证管线；弃用 TrowelTool.OperationRF "Clone"（只切工具、不放置）。
local function generate()
    if R.busy then setStatus("三角计算：正在生成中，请等待或点「停止生成」"); return 0 end
    if R.error~="" then setStatus("三角计算："..R.error); return 0 end
    if R.picking then stopPick() end
    local src=R.source
    if not (src and src.Parent and src.PrimaryPart) then
        setStatus("三角计算：请先点选方块作为模板"); return 0
    end
    local kind=R.sourceKind
    if not kind or kind=="" then
        if CFG.toolkit.circle and CFG.toolkit.circle.kindFromModel then
            local okK,k=pcall(CFG.toolkit.circle.kindFromModel,src)
            if okK then kind=k end
        end
        if not kind or kind=="" then kind=src.Name end
    end
    local bid=getBlockID(kind)
    if not bid then setStatus("三角计算："..tostring(kind).." 未解锁/无库存"); return 0 end
    local buildRF=getRF("BuildingTool")
    if not buildRF then
        setStatus("三角计算：找不到 BuildingTool.RF"); return 0
    end
    task.wait(0.2)  -- 刚切到建造工具，RF 可能尚未就绪
    local n=computeTargets()
    if n==0 then setStatus("三角计算：参数无效"); return 0 end

    R.busy=true; R.stopFlag=false
    setProgress(0,"准备中…")

    local before={}
    local pf=playerBlockFolder()
    if pf then for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") then before[m]=true end end end
    local seen={}; local scanned={}
    local function scanNew()
        local folder=playerBlockFolder()
        if folder then
            for _,m in ipairs(folder:GetChildren()) do
                if m:IsA("Model") and m.PrimaryPart and not before[m] and not seen[m] then
                    seen[m]=true; scanned[#scanned+1]=m
                end
            end
        end
    end
    local function folderCount(f)
        local c=0
        if f then for _,m in ipairs(f:GetChildren()) do if m:IsA("Model") then c=c+1 end end end
        return c
    end
    local function usedNow()
        local ok,u=pcall(function()
            local d=LP and LP:FindFirstChild("Data")
            local v=d and d:FindFirstChild(kind)
            local uu=v and v:FindFirstChild("Used")
            return uu and tonumber(uu.Value) or nil
        end)
        return ok and u or nil
    end
    local usedBase=usedNow()
    local baseCount=folderCount(pf)
    local origin=triOrigin()   -- 与幽灵预览同一基点
    local function landedNow()
        local now=usedNow()
        local d
        if usedBase and now then d=now-usedBase else d=folderCount(playerBlockFolder())-baseCount end
        if d<0 then d=0 end
        if d>n then d=n end
        return d
    end
    local function setIdx(m,i) pcall(function() m:SetAttribute("BAFT_TriIdx",i) end) end
    local function getIdx(m)
        local ok,ai=pcall(function() return m:GetAttribute("BAFT_TriIdx") end)
        if ok and type(ai)=="number" then return ai end
        return nil
    end

    -- 阶段1：高空暂存（可停止）——照 BABFT_Build：并发灌请求 + 检查返回值 + 低并发补发 + 稳定等待
    local submitted=0
    local placeFailed={}
    setProgress(0.03,string.format("阶段1/2 · 提交 %d 块…",n))
    local placeCompleted=parallelFor(n,CFG.PLACE_CONC or 40,function(i)
        if R.stopFlag or not RUNTIME.alive then return end
        local rY=CFG.RES_Y+i*CFG.RES_STEP
        local cf=CFrame.new(V(origin.X,rY,origin.Z))  -- X/Z 与预览基点一致，Y 是认领键
        local ok,res=pcall(function() return buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
        -- 服务端拒绝时 pcall 成功但返回 false；掉线/限流时 pcall 失败，二者都要补发
        if not ok or res==false then placeFailed[i]=true end
        submitted=submitted+1
        if submitted%10==0 or submitted==n then
            setProgress(0.03+0.30*(submitted/n),string.format("阶段1/2 · 提交 %d/%d",submitted,n))
        end
    end)
    if not placeCompleted then
        setStatus(string.format("三角计算警告[阶段1]：%d/%d 个放置请求未确认，继续处理已提交部分",submitted,n))
    end
    -- 低并发补发被丢弃/拒绝的索引，避免整批重发导致双倍扣库存
    local retry={}
    for i=1,n do if placeFailed[i] then retry[#retry+1]=i end end
    for _,i in ipairs(retry) do
        if R.stopFlag or not RUNTIME.alive then break end
        local cf=CFrame.new(V(origin.X,CFG.RES_Y+i*CFG.RES_STEP,origin.Z))
        local ok,res=pcall(function() return buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
        if ok and res~=false then placeFailed[i]=nil end
        task.wait(0.05)
    end
    for _=1,20 do
        if R.stopFlag or not RUNTIME.alive then break end
        task.wait(0.15)
        local landed=landedNow()
        setProgress(0.34+0.05*(landed/n),string.format("阶段1/2 · 等待落地 %d/%d",landed,n))
        if landed>=n then break end
    end
    -- 暂存格核对：按 Y 找空位，最多 3 轮补发（抓静默丢包）
    local function stageOccupied()
        local occ={}
        local f=playerBlockFolder()
        if f then
            for _,m in ipairs(f:GetChildren()) do
                if m:IsA("Model") and m.PrimaryPart and not before[m] then
                    local i=math.floor((m.PrimaryPart.Position.Y-CFG.RES_Y)/CFG.RES_STEP+0.5)
                    if i>=1 and i<=n and occ[i]==nil then occ[i]=m end
                end
            end
        end
        return occ
    end
    for round=1,3 do
        if R.stopFlag or not RUNTIME.alive then break end
        local occ=stageOccupied()
        local missing={}
        for i=1,n do if not occ[i] then missing[#missing+1]=i end end
        if #missing==0 or landedNow()>=n then break end
        setStatus(string.format("三角计算阶段1 · 补暂存缺块 %d（第 %d 轮）",#missing,round))
        for _,i in ipairs(missing) do
            if R.stopFlag or not RUNTIME.alive then break end
            local cf=CFrame.new(V(origin.X,CFG.RES_Y+i*CFG.RES_STEP,origin.Z))
            pcall(function() buildRF:InvokeServer(kind,bid,nil,nil,true,cf,nil,false) end)
            task.wait(0.03)
        end
        task.wait(0.5)
    end
    -- 等场景生成：数量连续稳定才进阶段2，最多约 12 秒
    local lastCount,stable=-1,0
    for _=1,60 do
        if R.stopFlag or not RUNTIME.alive then break end
        task.wait(0.2); scanNew()
        local got=#scanned
        if got==lastCount then stable=stable+1 else stable=0; lastCount=got end
        if got>=n or stable>=15 then break end
    end
    scanNew()
    if R.stopFlag or not RUNTIME.alive then
        local d=deleteList(scanned)
        R.busy=false; setProgress(0,"已停止")
        setStatus(string.format("三角计算已停止 · 清理 %d 块",d))
        refresh(); return 0
    end
    if #scanned==0 then
        R.busy=false; setProgress(0,"失败 · 阶段1→2")
        setStatus(string.format("三角计算失败[阶段1→阶段2]：暂存后没有认领到方块（BuildingTool.RF 提交 %d 次，kind=%s，bid=%s，玩家方块夹=%s）",
            submitted,tostring(kind),tostring(bid),playerBlockFolder() and "存在" or "不存在")); return 0
    end

    -- 按暂存 Y 认领：每块对应一个目标（照 BABFT_Build：floor(Y*2+0.5) 量化 + ±4 桶，逐块认领不整体错位）
    local hash={}; local used={}
    for _,m in ipairs(scanned) do
        if m and m.Parent and m.PrimaryPart then
            local key=math.floor(m.PrimaryPart.Position.Y*2+0.5)
            hash[key]=hash[key] or {}
            hash[key][#hash[key]+1]=m
        end
    end
    local matched={}
    for i=1,n do
        local key=math.floor((CFG.RES_Y+i*CFG.RES_STEP)*2+0.5)
        for dd=-4,4 do
            local bucket=hash[key+dd]
            if bucket then
                for _,m in ipairs(bucket) do
                    if not used[m] then used[m]=true; matched[i]=m; setIdx(m,i); break end
                end
            end
            if matched[i] then break end
        end
    end
    local mcount=0; for _,m in ipairs(matched) do if m then mcount=mcount+1 end end
    if mcount<n then
        local d=deleteList(scanned)
        R.busy=false; setProgress(0,"失败 · 阶段1→2")
        setStatus(string.format("三角计算失败[阶段1→阶段2]：只认领 %d/%d 块（扫到 %d 块，暂存 Y=%d~%d），已删除 %d 块",
            mcount,n,#scanned,CFG.RES_Y+CFG.RES_STEP,CFG.RES_Y+n*CFG.RES_STEP,d)); return 0
    end

    -- 阶段2：ScalingTool 落位到预览位姿（可停止）
    -- 与圆形拼圆一致：暂存完成后才切缩放工具，避免提前切换导致 BuildingTool 失效
    local scaleRF=getRF("ScalingTool")
    if not scaleRF then
        task.wait(0.25)  -- 刚从 BuildingTool 切走，ScalingTool 可能还没装备完成
        scaleRF=getRF("ScalingTool")
    end
    if not scaleRF then
        local d=deleteList(scanned)
        R.busy=false; setProgress(0,"失败 · 阶段2启动")
        setStatus(string.format("三角计算失败[阶段2启动]：找不到 ScalingTool.RF（已删除 %d 块，暂存 %d 块）",d,#scanned)); return 0
    end

    -- resolveAll：提交前/核对前都从文件夹重新扫、按 BAFT_TriIdx 重新认领，绝不复用历史引用。
    -- 服务端缩放可能把 Model 整个换掉（旧引用 Parent 变 nil），旧引用读到的 Size
    -- 恰好是刚请求的值 → 核对永远"假通过"，场上却是一片默认尺寸的方块。
    local function resolveAll()
        local out={}
        local f=playerBlockFolder()
        if not f then return out end
        local byAttr={}
        for _,m in ipairs(f:GetChildren()) do
            if m:IsA("Model") and m.PrimaryPart and not before[m] then
                local ai=getIdx(m)
                if ai and ai>=1 and ai<=n and byAttr[ai]==nil then byAttr[ai]=m end
            end
        end
        for i=1,n do
            local m=byAttr[i]
            if not (m and m.Parent) then m=matched[i] end
            if not (m and m.Parent) then
                local want=R.targets[i] and R.targets[i].cf.Position
                local best,bd=nil,0.30
                if want then
                    for _,c in ipairs(f:GetChildren()) do
                        if c:IsA("Model") and c.PrimaryPart and not before[c] then
                            local d=(c.PrimaryPart.Position-want).Magnitude
                            if d<bd then best,bd=c,d end
                        end
                    end
                end
                m=best
            end
            if m then out[i]=m; setIdx(m,i) end
        end
        return out
    end

    local done2=0
    local scaleFailed={}
    local submitMap=resolveAll()
    parallelFor(n,CFG.SCALE_CONC or 40,function(i)
        if R.stopFlag or not RUNTIME.alive then return end
        local t=R.targets[i]
        local m=submitMap[i]
        if t and m and m.Parent then
            -- 只提交服务端，绝不在本地写 Size/CFrame（本地值会被同步冲掉且会假通过）
            local ok,res=pcall(function() return scaleRF:InvokeServer(m,t.size,t.cf) end)
            if not ok or res==false then scaleFailed[i]=true end
            done2=done2+1
            if done2%10==0 or done2==n then
                setProgress(0.42+0.20*(done2/n),string.format("阶段2/2 · 提交 %d/%d",done2,n))
            end
        end
    end)
    -- 低并发补发被丢弃/拒绝的定位请求（pcall 失败或服务端返回 false）
    local retry2={}
    for i=1,n do if scaleFailed[i] then retry2[#retry2+1]=i end end
    for _,i in ipairs(retry2) do
        if R.stopFlag or not RUNTIME.alive then break end
        local t=R.targets[i]
        local m=resolveAll()[i]
        if t and m and m.Parent then
            local ok,res=pcall(function() return scaleRF:InvokeServer(m,t.size,t.cf) end)
            if ok and res~=false then scaleFailed[i]=nil end
        end
        task.wait(0.05)
    end
    if R.stopFlag or not RUNTIME.alive then
        local d=deleteList(scanned)
        R.busy=false; setProgress(0,"已停止")
        setStatus(string.format("三角计算已停止 · 清理 %d 块",d))
        refresh(); return 0
    end

    -- 落位核对 + 补发：从文件夹重新解析真实引用读回 Size/Position/朝向，最多 3 轮把被挤开的拉回目标位姿。
    task.wait(0.4)
    local function audit()
        local map=resolveAll()
        local bad={}
        for i=1,n do
            local t,bm=R.targets[i],map[i]
            if not (bm and bm.Parent and bm.PrimaryPart) then
                bad[#bad+1]=i
            else
                local pp=bm.PrimaryPart
                local dS=(pp.Size-t.size).Magnitude
                local dP=(pp.Position-t.cf.Position).Magnitude
                local dR,dU=0,0
                if pp.CFrame.RightVector and t.cf.RightVector then dR=(pp.CFrame.RightVector-t.cf.RightVector).Magnitude end
                if pp.CFrame.UpVector and t.cf.UpVector then dU=(pp.CFrame.UpVector-t.cf.UpVector).Magnitude end
                if dS>0.12 or dP>0.60 or dR>0.25 or dU>0.25 then bad[#bad+1]=i end
            end
        end
        return bad,map
    end
    local bad,finalMap=audit()
    for round=1,3 do
        if R.stopFlag or not RUNTIME.alive then break end
        if #bad==0 then break end
        setStatus(string.format("阶段2/2 · 补发落位 %d（第 %d 轮）",#bad,round))
        for _,i in ipairs(bad) do
            if R.stopFlag or not RUNTIME.alive then break end
            local bm=finalMap[i]
            local t=R.targets[i]
            if bm and bm.Parent and t then pcall(function() scaleRF:InvokeServer(bm,t.size,t.cf) end) end
            task.wait(0.05)
        end
        task.wait(0.6)
        bad,finalMap=audit()
    end
    if R.stopFlag or not RUNTIME.alive then
        local d=deleteList(scanned)
        R.busy=false; setProgress(0,"已停止")
        setStatus(string.format("三角计算已停止 · 清理 %d 块",d))
        refresh(); return 0
    end

    -- 返回最终确认的模型（按序号取，缺的用提交时的引用兜底）用于撤销
    local created={}
    for i=1,n do
        local bm=finalMap[i] or submitMap[i] or matched[i]
        if bm and bm.Parent then created[#created+1]=bm end
    end
    R.undoStack[#R.undoStack+1]={created=created,count=n,kind=kind}
    clearPreview()
    R.busy=false
    setProgress(1,string.format("完成 · %d 块",n))
    setStatus(string.format("三角计算完成 · 生成 %d 块（位置同预览，落位核对 %d/%d 正常，可整批撤销）",n,n-#bad,n))
    refresh()
    return #created
end
R.generate=generate

local function undo()
    if R.busy then setStatus("三角计算：生成进行中，不能撤销"); return 0 end
    local batch=R.undoStack[#R.undoStack]
    if not batch then setStatus("三角计算：没有可撤销的生成批次"); return 0 end
    local n=deleteList(batch.created)
    table.remove(R.undoStack)
    setStatus(string.format("三角计算：已撤销，删除 %d 块",n))
    refresh()
    return n
end
R.undo=undo

-- ---------- UI（照圆形拼圆样式） ----------
local function abind(btn,fn)
    local last=-1
    local function once()
        local now=os.clock()
        if last>=0 and now-last<0.12 then return end
        last=now
        -- 按钮回调只入队，由主线程泵执行，避免 lacking capability Plugin
        R.fireAction(fn)
    end
    btn.MouseButton1Click:Connect(once)
    btn.InputBegan:Connect(function(inp,processed)
        if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
    end)
end

local mod=CFG.toolkit.fn.register("tri_calc","三角计算",function(content)
    local function lbl(text,pos,size,ts,col,wrap)
        local l=Instance.new("TextLabel")
        l.Size=size or UDim2.new(0,290,0,18)
        l.Position=pos; l.BackgroundTransparency=1
        l.Text=text or ""; l.TextColor3=col or T.pri; l.TextSize=ts or 11
        l.Font=(ts and ts<=10) and "BuilderSans" or "BuilderSansBold"
        l.TextXAlignment=Enum.TextXAlignment.Left; l.TextYAlignment=Enum.TextYAlignment.Top
        l.TextWrapped=(wrap==true); l.ZIndex=8; l.Parent=content
        return l
    end
    local function abtn(text,pos,size,bg,fn,ts)
        local b=bigBtn(content,text,pos,size,bg or CFG.ui.card2,nil,ts or 10)
        if fn then abind(b,fn) end
        return b
    end
    local function numbox(pos,size,text,onCommit)
        local box=Instance.new("TextBox")
        box.Size=size or UDim2.new(0,90,0,24)
        box.Position=pos; box.BackgroundColor3=Color3.fromRGB(249,250,251)
        box.TextColor3=Color3.fromRGB(17,24,39); box.Text=text or ""
        box.TextSize=12; box.Font="BuilderSans"; box.ClearTextOnFocus=false
        box.ZIndex=8; box.Parent=content
        corner(box,8)
        box.FocusLost:Connect(function() R.fireAction(function() onCommit(box) end) end)
        return box
    end

    R.width=widthFrom(R.length,R.angle)
    lbl("◎ 三角计算（四参数联动）",UDim2.new(0,10,0,8),UDim2.new(0,290,0,22),14)
    lbl("简介：块数、角度、块长、块宽由三角函数联动，改一个其余自动重算。角度若不能整除 360° 会报错。底部附圆锥半顶角计算器。",
        UDim2.new(0,10,0,32),UDim2.new(1,-20,0,40),10,Color3.fromRGB(107,114,128),true)

    lbl("◆ 四参数（改一个，其余自动联动）",UDim2.new(0,10,0,78),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    lbl("块数 N（偶数）",UDim2.new(0,10,0,98),UDim2.new(0,90,0,16),9,Color3.fromRGB(107,114,128))
    lbl("角度 °",UDim2.new(0,108,0,98),UDim2.new(0,90,0,16),9,Color3.fromRGB(107,114,128))
    lbl("块长 Length",UDim2.new(0,206,0,98),UDim2.new(0,84,0,16),9,Color3.fromRGB(107,114,128))
    R.ui.nBox=numbox(UDim2.new(0,10,0,116),UDim2.new(0,90,0,24),tostring(R.count),function(b) setCount(b.Text) end)
    R.ui.aBox=numbox(UDim2.new(0,108,0,116),UDim2.new(0,90,0,24),string.format("%.3f",R.angle),function(b) setAngle(b.Text) end)
    R.ui.lBox=numbox(UDim2.new(0,206,0,116),UDim2.new(0,84,0,24),string.format("%.3f",R.length),function(b) setLength(b.Text) end)
    lbl("块宽 Width",UDim2.new(0,10,0,148),UDim2.new(0,90,0,16),9,Color3.fromRGB(107,114,128))
    lbl("圆锥高度 H",UDim2.new(0,108,0,148),UDim2.new(0,90,0,16),9,Color3.fromRGB(107,114,128))
    R.ui.wBox=numbox(UDim2.new(0,10,0,166),UDim2.new(0,90,0,24),string.format("%.3f",R.width),function(b) setWidth(b.Text) end)
    R.ui.hBox=numbox(UDim2.new(0,108,0,166),UDim2.new(0,90,0,24),string.format("%.3f",R.coneH),function(b) setConeH(b.Text) end)
    R.ui.err=lbl("",UDim2.new(0,10,0,196),UDim2.new(0,290,0,16),10,CFG.ui.ok or Color3.fromRGB(22,163,74))

    R.ui.pickBtn=abtn("点选方块作为模板",UDim2.new(0,10,0,218),UDim2.new(0,140,0,28),CFG.ui.card2,function() startPick(not R.picking) end,10)
    abtn("清除模板",UDim2.new(0,158,0,218),UDim2.new(0,132,0,28),CFG.ui.card2,function()
        R.source=nil; R.sourceKind=nil; stopPick(); clearTriCand(); setStatus("三角计算：已清除模板"); refresh()
    end,10)
    R.ui.mountLbl=lbl("模板：无（生成前先点选一个方块）",UDim2.new(0,10,0,250),UDim2.new(0,290,0,16),9,Color3.fromRGB(107,114,128))

    abtn("👁 预览阵列",UDim2.new(0,10,0,272),UDim2.new(0,140,0,28),T.pri,function() showPreview() end,11)
    abtn("清除预览",UDim2.new(0,158,0,272),UDim2.new(0,132,0,28),CFG.ui.card2,function() clearPreview(); setStatus("三角计算：预览已清除") end,11)
    abtn("★ 开始生成",UDim2.new(0,10,0,306),UDim2.new(0,290,0,28),T.pri,function() generate() end,11)
    abtn("↩ 撤销生成",UDim2.new(0,10,0,340),UDim2.new(0,140,0,28),CFG.ui.card2,function() undo() end,11)
    R.ui.stopBtn=abtn("■ 停止生成（未运行）",UDim2.new(0,158,0,340),UDim2.new(0,132,0,28),CFG.ui.card2,function() stopGenerate() end,11)

    lbl("生成进度（阶段1 放置 → 阶段2 定位）",UDim2.new(0,10,0,376),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    local barBg=Instance.new("Frame")
    barBg.Size=UDim2.new(1,-20,0,20)
    barBg.Position=UDim2.new(0,10,0,394)
    barBg.BackgroundColor3=Color3.fromRGB(229,231,235)
    barBg.BorderSizePixel=0
    barBg.ZIndex=8
    barBg.Parent=content
    corner(barBg,10)
    local barFill=Instance.new("Frame")
    barFill.Size=UDim2.new(0,0,1,0)
    barFill.BackgroundColor3=T.pri
    barFill.BorderSizePixel=0
    barFill.ZIndex=9
    barFill.Parent=barBg
    corner(barFill,10)
    R.ui.pFill=barFill
    local barLbl=Instance.new("TextLabel")
    barLbl.Size=UDim2.new(1,0,1,0)
    barLbl.BackgroundTransparency=1
    barLbl.Text="就绪"
    barLbl.TextColor3=Color3.fromRGB(17,24,39)
    barLbl.TextSize=10
    barLbl.Font="BuilderSansBold"
    barLbl.ZIndex=10
    barLbl.Parent=barBg
    R.ui.pLbl=barLbl

    lbl("── 圆锥计算器 ──",UDim2.new(0,10,0,424),UDim2.new(0,290,0,18),12)
    R.ui.coneLbl=lbl("",UDim2.new(0,10,0,446),UDim2.new(0,290,0,20),11)
    lbl("公式：半顶角 = 180 × atan(高 ÷ (块长/2)) ÷ π",UDim2.new(0,10,0,468),UDim2.new(0,290,0,16),9,Color3.fromRGB(107,114,128))

    lbl("── 计算结果 ──",UDim2.new(0,10,0,492),UDim2.new(0,290,0,18),12)
    R.ui.segLbl=lbl("",UDim2.new(0,10,0,514),UDim2.new(0,290,0,20),11)
    R.ui.wLbl=lbl("",UDim2.new(0,10,0,536),UDim2.new(1,-20,0,20),10,Color3.fromRGB(55,65,81))
    R.ui.rLbl=lbl("",UDim2.new(0,10,0,558),UDim2.new(1,-20,0,20),10,Color3.fromRGB(55,65,81))
    lbl("搭建方法：",UDim2.new(0,10,0,584),UDim2.new(0,290,0,18),12,Color3.fromRGB(107,114,128))
    lbl("1) 点选方块识别模板（悬停高亮，点中后有框）；2) 调参数、看「计算结果」与圆锥角；3) 预览确认排布；4) 点「开始生成」，进度条显示阶段1/2；5) 可随时「停止生成」或「撤销生成」。\\n生成走真实的 BuildingTool 暂存 + ScalingTool 落位（不再是切工具）。块数必须是偶整数；角度除不尽会报错。",
        UDim2.new(0,10,0,606),UDim2.new(1,-20,0,80),10,Color3.fromRGB(55,65,81),true)

    -- 照 BABFT_Build 导入版：预览与建造共用同一套身前距离 / 高度 / 水平角微调
    lbl("── 预览 / 建造微调（原点 = 玩家身前）──",UDim2.new(0,10,0,694),UDim2.new(0,290,0,18),12)
    lbl("身前格数",UDim2.new(0,10,0,716),UDim2.new(0,88,0,16),9,Color3.fromRGB(107,114,128))
    lbl("高度 Y ±",UDim2.new(0,106,0,716),UDim2.new(0,88,0,16),9,Color3.fromRGB(107,114,128))
    lbl("水平角 °",UDim2.new(0,202,0,716),UDim2.new(0,88,0,16),9,Color3.fromRGB(107,114,128))
    numbox(UDim2.new(0,10,0,734),UDim2.new(0,88,0,24),tostring(R.previewDist),function(b)
        local d=tonumber(b.Text); if d then R.previewDist=math.clamp(d,2,60) end
        b.Text=tostring(R.previewDist)
        if #R.previewParts>0 then showPreview() end
    end)
    numbox(UDim2.new(0,106,0,734),UDim2.new(0,88,0,24),string.format("%.2f",R.adjust.y),function(b)
        local d=tonumber(b.Text); if d then R.adjust.y=d end
        b.Text=string.format("%.2f",R.adjust.y)
        if #R.previewParts>0 then showPreview() end
    end)
    numbox(UDim2.new(0,202,0,734),UDim2.new(0,88,0,24),string.format("%.2f",R.adjust.ry),function(b)
        local d=tonumber(b.Text); if d then R.adjust.ry=d end
        b.Text=string.format("%.2f",R.adjust.ry)
        if #R.previewParts>0 then showPreview() end
    end)
    abtn("↺ 身前复位（距离12 / Y0 / 角度0）",UDim2.new(0,10,0,766),UDim2.new(0,290,0,26),CFG.ui.card2,function()
        R.previewDist=12
        R.adjust.x,R.adjust.y,R.adjust.z,R.adjust.rx,R.adjust.ry,R.adjust.rz=0,0,0,0,0,0
        if #R.previewParts>0 then showPreview() end
        setStatus("三角计算：预览偏移已复位（玩家身前 12 格）")
    end,10)
end)
-- 主线程泵动作表：所有回调只入队，这里由脚本主线程驱动，
-- 这样写 UI / 建高亮 / 调工具都保留脚本自身 capability，不再报 Plugin 权限错误。
R._actions.refresh=function() applyRefresh() end
R._actions.progress=function() applyProgress() end
R._actions.status=function(msg) if R._globalStatus then pcall(R._globalStatus,msg) end end
R._actions.action=function(id)
    local fn=R._actionFns[id]
    R._actionFns[id]=nil
    if fn then pcall(fn) end
end
R._actions.tri_hover=function(x,y)
    if not R.picking or activeTab~="tools" or not RUNTIME.alive then clearTriHover(); return end
    local mp={X=x,Y=y}
    if triOverGui(x,y) then clearTriHover(); return end
    updateTriHover(mp)
end
R._actions.tri_click=function(x,y)
    if not R.picking or activeTab~="tools" or not RUNTIME.alive then return end
    if triOverGui(x,y) then return end
    local mp={X=x,Y=y}
    local ok,m=pcall(triPickModel,mp)
    if not ok or not m then
        setStatus("三角计算：未找到方块，请点玩家建造的方块（悬停会高亮）")
        return
    end
    R.source=m
    R.sourceKind=nil
    if CFG.toolkit.circle and CFG.toolkit.circle.kindFromModel then
        local okK,k=pcall(CFG.toolkit.circle.kindFromModel,m)
        if okK then R.sourceKind=k end
    end
    stopPick()
    setTriCand(m)
    setStatus("三角计算：已选模板 "..tostring(m.Name).."，可预览/生成")
end
-- 主脚本上下文启动队列泵（不在事件回调里启动，避免继承受限线程 capability）
if not ENV.__BAFT_NO_TRIPUMP and not R._pumpStarted then
    R._pumpStarted=true
    pcall(function()
        task.spawn(function()
            while RUNTIME.alive do
                pcall(R.flush)
                task.wait(0.02)
            end
        end)
    end)
end

R.module=mod
refresh()
R.flush()  -- 初始状态立即落 UI，不等下一帧泵
end)()
end -- do block triangle calculator

-- ============================================================
-- v3.7 几何计算器（Mathos AI 风格：即时计算 + 分步解答）
-- 独立 do 块 + IIFE，状态挂 CFG.toolkit.geometry，不新增顶层 local
-- ============================================================
do
CFG.toolkit.geometry={}
;(function()
local G=CFG.toolkit.geometry
CFG.toolkit.pathApi=CFG.toolkit.pathApi or {}
local PI=math.pi

local function fmt(v)
    if v~=v then return "—" end
    if v==math.huge then return "∞" end
    if v==-math.huge then return "-∞" end
    local a=math.abs(v)
    if a>0 and (a>=1e6 or a<1e-4) then return string.format("%.4e",v) end
    return string.format("%.6g",v)
end

-- Luau / Lua 5.1 兼容：部分执行器没有 math.atan2，退化成单参数 atan 手工判象限
local function atan2(y,x)
    if math.atan2 then return math.atan2(y,x) end
    if x>0 then return math.atan(y/x) end
    if x<0 then
        if y>=0 then return math.atan(y/x)+PI end
        return math.atan(y/x)-PI
    end
    if y>0 then return PI/2 end
    if y<0 then return -PI/2 end
    return 0
end

-- 纯 UI 写入也走「直接写 → 失败则借用三角模块主线程泵」的双保险，
-- 避免个别执行器在 InputBegan/FocusLost 回调线程里拒绝写 Instance。
local function setUI(obj,prop,value)
    if not obj then return end
    local ok=pcall(function() obj[prop]=value end)
    if ok then return end
    local TR=CFG.toolkit.tri
    if TR and TR.fireAction then
        TR.fireAction(function() pcall(function() obj[prop]=value end) end)
    end
end

G.mode="rect"
G.unit="m"
G.vals={a=3,b=4,c=5,h=5,l=10,w=4,r=2,x1=0,y1=0,z1=0,x2=3,y2=4,z2=0,ang=30}
G.ui={}
G.btns={}

local DEFS={
    square={t="正方形",inputs={{k="a",l="边长 a",d=3}},note="S = a²，P = 4a"},
    rect={t="矩形",inputs={{k="l",l="长 l",d=10},{k="w",l="宽 w",d=4}},note="S = l×w，P = 2(l+w)"},
    tri={t="三角形（底×高）",inputs={{k="b",l="底 b",d=8},{k="h",l="高 h",d=5}},note="S = ½×b×h"},
    tri3={t="三角形（三边·海伦）",inputs={{k="a",l="边 a",d=3},{k="b",l="边 b",d=4},{k="c",l="边 c",d=5}},note="s=(a+b+c)/2，S=√(s(s−a)(s−b)(s−c))"},
    circle={t="圆形",inputs={{k="r",l="半径 r",d=2}},note="S = πr²，C = 2πr"},
    cube={t="立方体",inputs={{k="a",l="边长 a",d=3}},note="V = a³，A = 6a²"},
    cuboid={t="长方体",inputs={{k="l",l="长 l",d=4},{k="w",l="宽 w",d=3},{k="h",l="高 h",d=2}},note="V = lwh，A = 2(lw+lh+wh)"},
    cylinder={t="圆柱体",inputs={{k="r",l="半径 r",d=2},{k="h",l="高 h",d=5}},note="V = πr²h，A = 2πr(r+h)"},
    sphere={t="球体",inputs={{k="r",l="半径 r",d=3}},note="V = ⁴⁄₃πr³，A = 4πr²"},
    cone={t="圆锥体",inputs={{k="r",l="半径 r",d=2},{k="h",l="高 h",d=4}},note="V = ⅓πr²h，A = πr(r+√(r²+h²))"},
    dist2={t="两点距离 2D",inputs={{k="x1",l="x₁",d=0},{k="y1",l="y₁",d=0},{k="x2",l="x₂",d=3},{k="y2",l="y₂",d=4}},note="d = √((x₂−x₁)²+(y₂−y₁)²)"},
    dist3={t="两点距离 3D",inputs={{k="x1",l="x₁",d=0},{k="y1",l="y₁",d=0},{k="z1",l="z₁",d=0},{k="x2",l="x₂",d=1},{k="y2",l="y₂",d=2},{k="z2",l="z₂",d=2}},note="d = √(Δx²+Δy²+Δz²)"},
    mid={t="中点坐标",inputs={{k="x1",l="x₁",d=0},{k="y1",l="y₁",d=0},{k="x2",l="x₂",d=10},{k="y2",l="y₂",d=4}},note="M = ((x₁+x₂)/2, (y₁+y₂)/2)"},
    pyth={t="勾股定理",inputs={{k="a",l="直角边 a",d=3},{k="b",l="直角边 b",d=4}},note="c = √(a²+b²)"},
    trig={t="三角比 SOH CAH TOA",inputs={{k="ang",l="角度 θ°",d=30},{k="h",l="斜边 h",d=10}},note="sin=对/斜，cos=邻/斜，tan=对/邻"},
}
local ORDER={"square","rect","tri","tri3","circle","cube","cuboid","cylinder","sphere","cone","dist2","dist3","mid","pyth","trig"}
G.defs=DEFS
G.order=ORDER

-- 计算核心：返回答案字符串，并把完整步骤按 Mathos AI 的「已知→求→公式→代入→计算→答案」写进 G.steps
local function compute()
    local d=DEFS[G.mode]
    if not d then return nil end
    local v=G.vals
    local u=G.unit
    local u2=u.."²"
    local u3=u.."³"
    local L={}
    local function add(s) L[#L+1]=s end
    local function num(k) return tonumber(v[k]) or 0 end
    local mode=G.mode
    add("【形状】"..d.t)
    local known={}
    for _,it in ipairs(d.inputs) do
        local suffix=(mode=="mid" or mode=="dist2" or mode=="dist3" or it.k=="ang") and "" or u
        known[#known+1]=it.l.." = "..fmt(num(it.k))..suffix
    end
    add("【已知】"..table.concat(known,"，"))
    add("【求】"..d.note)
    local ans=""
    if mode=="square" then
        local a=num("a")
        add("【公式】面积 S = a²；周长 P = 4a")
        add("【代入】S = "..fmt(a).."²；P = 4×"..fmt(a))
        add("【计算】S = "..fmt(a*a).."；P = "..fmt(4*a))
        ans="面积 = "..fmt(a*a)..u2.."；周长 = "..fmt(4*a)..u
    elseif mode=="rect" then
        local l,w=num("l"),num("w")
        add("【公式】面积 S = l×w；周长 P = 2×(l+w)")
        add("【代入】S = "..fmt(l).."×"..fmt(w).."；P = 2×("..fmt(l).."+"..fmt(w)..")")
        add("【计算】S = "..fmt(l*w).."；P = 2×"..fmt(l+w).." = "..fmt(2*(l+w)))
        ans="面积 = "..fmt(l*w)..u2.."；周长 = "..fmt(2*(l+w))..u
    elseif mode=="tri" then
        local b,h=num("b"),num("h")
        add("【公式】面积 S = ½×底×高 = b×h÷2")
        add("【代入】S = "..fmt(b).."×"..fmt(h).."÷2")
        add("【计算】S = "..fmt(b*h/2))
        ans="面积 = "..fmt(b*h/2)..u2
    elseif mode=="tri3" then
        local a,b,c=num("a"),num("b"),num("c")
        if a+b<=c or a+c<=b or b+c<=a then
            add("【错误】三边不满足三角形不等式（任意两边之和须大于第三边）")
            ans="无效三角形"
        else
            local s=(a+b+c)/2
            local area=math.sqrt(math.max(0,s*(s-a)*(s-b)*(s-c)))
            add("【公式】s = (a+b+c)/2；S = √(s(s−a)(s−b)(s−c))")
            add("【代入】s = ("..fmt(a).."+"..fmt(b).."+"..fmt(c)..")÷2 = "..fmt(s))
            add("【计算】S = √("..fmt(s).."×"..fmt(s-a).."×"..fmt(s-b).."×"..fmt(s-c)..") = "..fmt(area))
            add("【补充】周长 P = a+b+c = "..fmt(a+b+c))
            ans="面积 = "..fmt(area)..u2.."；周长 = "..fmt(a+b+c)..u
        end
    elseif mode=="circle" then
        local r=num("r")
        add("【公式】面积 S = πr²；周长 C = 2πr")
        add("【代入】S = "..fmt(PI).."×"..fmt(r).."²；C = 2×"..fmt(PI).."×"..fmt(r))
        add("【计算】S = "..fmt(PI*r*r).."；C = "..fmt(2*PI*r))
        ans="面积 = "..fmt(PI*r*r)..u2.."；周长 = "..fmt(2*PI*r)..u
    elseif mode=="cube" then
        local a=num("a")
        add("【公式】体积 V = a³；表面积 A = 6a²")
        add("【代入】V = "..fmt(a).."³；A = 6×"..fmt(a).."²")
        add("【计算】V = "..fmt(a*a*a).."；A = "..fmt(6*a*a))
        ans="体积 = "..fmt(a*a*a)..u3.."；表面积 = "..fmt(6*a*a)..u2
    elseif mode=="cuboid" then
        local l,w,h=num("l"),num("w"),num("h")
        add("【公式】体积 V = l×w×h；表面积 A = 2(lw+lh+wh)")
        add("【代入】V = "..fmt(l).."×"..fmt(w).."×"..fmt(h).."；A = 2×("..fmt(l*w).."+"..fmt(l*h).."+"..fmt(w*h)..")")
        add("【计算】V = "..fmt(l*w*h).."；A = 2×"..fmt(l*w+l*h+w*h).." = "..fmt(2*(l*w+l*h+w*h)))
        ans="体积 = "..fmt(l*w*h)..u3.."；表面积 = "..fmt(2*(l*w+l*h+w*h))..u2
    elseif mode=="cylinder" then
        local r,h=num("r"),num("h")
        add("【公式】体积 V = πr²h；表面积 A = 2πr(r+h)")
        add("【代入】V = "..fmt(PI).."×"..fmt(r).."²×"..fmt(h).."；A = 2×"..fmt(PI).."×"..fmt(r).."×("..fmt(r).."+"..fmt(h)..")")
        add("【计算】V = "..fmt(PI*r*r*h).."；A = "..fmt(2*PI*r*(r+h)))
        ans="体积 = "..fmt(PI*r*r*h)..u3.."；表面积 = "..fmt(2*PI*r*(r+h))..u2
    elseif mode=="sphere" then
        local r=num("r")
        add("【公式】体积 V = ⁴⁄₃πr³；表面积 A = 4πr²")
        add("【代入】V = (4÷3)×"..fmt(PI).."×"..fmt(r).."³；A = 4×"..fmt(PI).."×"..fmt(r).."²")
        add("【计算】V = "..fmt(4*PI*r*r*r/3).."；A = "..fmt(4*PI*r*r))
        ans="体积 = "..fmt(4*PI*r*r*r/3)..u3.."；表面积 = "..fmt(4*PI*r*r)..u2
    elseif mode=="cone" then
        local r,h=num("r"),num("h")
        local slant=math.sqrt(r*r+h*h)
        add("【公式】母线 l = √(r²+h²)；体积 V = ⅓πr²h；表面积 A = πr(r+l)")
        add("【代入】l = √("..fmt(r).."²+"..fmt(h).."²) = "..fmt(slant))
        add("【计算】V = "..fmt(PI*r*r*h/3).."；A = "..fmt(PI*r*(r+slant)))
        ans="体积 = "..fmt(PI*r*r*h/3)..u3.."；表面积 = "..fmt(PI*r*(r+slant))..u2
    elseif mode=="dist2" or mode=="dist3" then
        local dx=num("x2")-num("x1")
        local dy=num("y2")-num("y1")
        local dz=mode=="dist3" and (num("z2")-num("z1")) or 0
        local sum=dx*dx+dy*dy+dz*dz
        local dist=math.sqrt(sum)
        add("【公式】d = √(Δx²+Δy²"..(mode=="dist3" and "+Δz²" or "")..")")
        add("【代入】Δx = "..fmt(dx).."，Δy = "..fmt(dy)..(mode=="dist3" and ("，Δz = "..fmt(dz)) or ""))
        add("【计算】d = √("..fmt(sum)..") = "..fmt(dist))
        ans="距离 = "..fmt(dist)..u
    elseif mode=="mid" then
        local mx=(num("x1")+num("x2"))/2
        local my=(num("y1")+num("y2"))/2
        add("【公式】M = ((x₁+x₂)/2, (y₁+y₂)/2)")
        add("【代入】M = (("..fmt(num("x1")).."+"..fmt(num("x2"))..")/2, ("..fmt(num("y1")).."+"..fmt(num("y2"))..")/2)")
        add("【计算】M = ("..fmt(mx)..", "..fmt(my)..")")
        ans="中点 = ("..fmt(mx)..", "..fmt(my)..")"
    elseif mode=="pyth" then
        local a,b=num("a"),num("b")
        local c=math.sqrt(a*a+b*b)
        local ang=math.deg(atan2(a,b))
        add("【公式】勾股定理 c² = a²+b² → c = √(a²+b²)")
        add("【代入】c = √("..fmt(a).."²+"..fmt(b).."²) = √("..fmt(a*a+b*b)..")")
        add("【计算】c = "..fmt(c))
        add("【补充】夹角 θ = atan(a/b) = "..fmt(ang).."°")
        ans="斜边 c = "..fmt(c)..u.."；角 θ = "..fmt(ang).."°"
    elseif mode=="trig" then
        local ang=num("ang")
        local rad=ang*PI/180
        local h=num("h")
        local s,c,t=math.sin(rad),math.cos(rad),math.tan(rad)
        add("【公式】SOH：sinθ=对/斜；CAH：cosθ=邻/斜；TOA：tanθ=对/邻")
        add("【代入】θ = "..fmt(ang).."° → sin="..fmt(s).."，cos="..fmt(c).."，tan="..fmt(t))
        add("【计算】对边 = 斜边×sinθ = "..fmt(h).."×"..fmt(s).." = "..fmt(h*s))
        add("【计算】邻边 = 斜边×cosθ = "..fmt(h).."×"..fmt(c).." = "..fmt(h*c))
        ans="对边 = "..fmt(h*s)..u.."；邻边 = "..fmt(h*c)..u.."；tanθ = "..fmt(t)
    end
    add("【答案】"..ans)
    G.answer=ans
    G.steps=table.concat(L,"\n")
    setUI(G.ui.result,"Text",G.steps)
    setUI(G.ui.answer,"Text","✓ "..ans)
    return G.answer
end
G.compute=compute

local function applyInputs()
    local d=DEFS[G.mode]
    for i=1,6 do
        local lab=G.ui.labs and G.ui.labs[i]
        local box=G.ui.boxes and G.ui.boxes[i]
        local it=d and d.inputs[i]
        if lab then setUI(lab,"Visible",it~=nil); setUI(lab,"Text",it and it.l or "") end
        if box then
            setUI(box,"Visible",it~=nil)
            if it then setUI(box,"Text",tostring(G.vals[it.k] or it.d)) end
        end
    end
    setUI(G.ui.note,"Text",d and d.note or "")
    setUI(G.ui.cur,"Text","当前图形："..(d and d.t or "—"))
end
G.applyInputs=applyInputs

local function setMode(mode)
    if not DEFS[mode] then return false end
    G.mode=mode
    for _,b in ipairs(G.btns) do
        local on=(b.key==mode)
        if b.btn then
            setUI(b.btn,"BackgroundColor3",on and T.pri or CFG.ui.card2)
            setUI(b.btn,"TextColor3",on and Color3.new(1,1,1) or CFG.ui.text2)
        end
    end
    applyInputs()
    compute()
    return true
end
G.setMode=setMode

-- ============================================================
-- v3.8：几何计算器 → 3D 方块模型
-- 复用三角模块已验证的「幽灵预览 + BuildingTool.RF 高空暂存 → ScalingTool.RF 落位」管线，
-- 只把目标位姿换成由几何参数生成的体素网格。填充方式可选实心 / 空心外壳。
-- ============================================================
local function V(x,y,z) return Vector3.new(x,y,z) end
local MODEL_MODES={cube=true,cuboid=true,cylinder=true,sphere=true,cone=true}
G._MODEL_MODES=MODEL_MODES
G.fill="solid"       -- solid / hollow
G.block=2            -- 单块边长（与几何输入同单位，默认 2）
G.modelMax=1500      -- 单次最多块数，防止参数过大刷爆
G.undoStack={}

local function modelDims()
    local v=G.vals; local m=G.mode
    if m=="cube" then return v.a,v.a,v.a end
    if m=="cuboid" then return v.l,v.w,v.h end
    if m=="cylinder" then return 2*v.r,2*v.r,v.h end
    if m=="sphere" then return 2*v.r,2*v.r,2*v.r end
    if m=="cone" then return 2*v.r,2*v.r,v.h end
    return nil
end
G.modelDims=modelDims

local function buildModelTargets()
    if not MODEL_MODES[G.mode] then return {} end
    local bx=tonumber(G.block) or 2
    if bx<0.5 then bx=0.5 end
    if bx>20 then bx=20 end
    local dx,dy,dz=modelDims()
    if not dx or dx<=0 or dy<=0 or dz<=0 then return {} end
    local nx=math.floor(dx/bx+0.5); if nx<1 then nx=1 end; if nx>40 then nx=40 end
    local ny=math.floor(dy/bx+0.5); if ny<1 then ny=1 end; if ny>40 then ny=40 end
    local nz=math.floor(dz/bx+0.5); if nz<1 then nz=1 end; if nz>40 then nz=40 end
    local TR=CFG.toolkit.tri
    local center=TR and TR.previewCenter and TR.previewCenter() or V(0,0,0)
    local cx,cy,cz=center.X,center.Y,center.Z
    local function cell(i,j,k)
        return (i-(nx-1)/2)*bx,(j-(ny-1)/2)*bx,(k-(nz-1)/2)*bx
    end
    local function inside(i,j,k)
        if i<0 or j<0 or k<0 or i>=nx or j>=ny or k>=nz then return false end
        local x,y,z=cell(i,j,k)
        local m=G.mode
        if m=="cube" or m=="cuboid" then return true end
        if m=="cylinder" then return x*x+z*z <= (dx/2)*(dx/2)+1e-6 end
        if m=="sphere" then return x*x+y*y+z*z <= (dx/2)*(dx/2)+1e-6 end
        if m=="cone" then
            local t=(ny>1) and (j/(ny-1)) or 0   -- 0=底面，1=顶点
            local rr=(dx/2)*(1-t)
            return x*x+z*z <= rr*rr+1e-6
        end
        return false
    end
    local out={}
    for i=0,nx-1 do
        for j=0,ny-1 do
            for k=0,nz-1 do
                if inside(i,j,k) then
                    local keep=true
                    if G.fill=="hollow" then
                        keep = (not inside(i+1,j,k)) or (not inside(i-1,j,k))
                            or (not inside(i,j+1,k)) or (not inside(i,j-1,k))
                            or (not inside(i,j,k+1)) or (not inside(i,j,k-1))
                    end
                    if keep then
                        local x,y,z=cell(i,j,k)
                        local cf=CFrame.new(V(cx+x,cy+y,cz+z))
                        out[#out+1]={index=#out+1,angle=0,pos=cf.Position,cf=cf,size=V(bx,bx,bx)}
                        if #out>=G.modelMax then return out end
                    end
                end
            end
        end
    end
    return out
end
G.buildModelTargets=buildModelTargets

-- 把目标临时交给三角模块的管线；跑完恢复原状态，避免影响环形三角计算
local function withModelTargets(fn)
    local TR=CFG.toolkit.tri
    if not TR then return 0 end
    local targets=(G.modelSource=="path") and G.buildPathTargets() or buildModelTargets()
    if #targets==0 then
        setUI(G.ui.modelStatus,"Text",G.modelSource=="path"
            and "状态：点位不足（实心需 ≥3 点并开闭合）或识别失败"
            or "状态：当前图形不是 3D 实体，或参数无效")
        return 0
    end
    if G.modelSource~="path" then
        setUI(G.ui.modelInfo,"Text",string.format("模型：%d 块 · %s · 块边长 %s",
            #targets,G.fill=="hollow" and "空心外壳" or "实心填充",tostring(G.block)))
    end
    local saved,savedExt=TR.targets,TR._externalTargets
    TR.targets=targets; TR._externalTargets=true
    local ok,n=pcall(fn)
    TR.targets=saved; TR._externalTargets=savedExt
    G.lastTargets=targets
    if not ok then
        setUI(G.ui.modelStatus,"Text","状态：生成失败 "..tostring(n))
        return 0
    end
    return n or 0
end

G.previewModel=function()
    if G.modelSource~="path" and not MODEL_MODES[G.mode] then
        setUI(G.ui.modelStatus,"Text","状态：请先选择立方体/长方体/圆柱/球/圆锥，或切到点对点任意体")
        return 0
    end
    if G.modelSource=="path" and #G.pathPoints()<2 then
        setUI(G.ui.modelStatus,"Text","状态：还没有点位 · 先点「开始取点」")
        return 0
    end
    if G.modelSource=="path" and G.fill=="solid" and G.pathClosed and #G.pathPoints()<3 then
        setUI(G.ui.modelStatus,"Text","状态：实心需要至少 3 个点并开闭合；当前只画边框")
        return 0
    end
    return withModelTargets(function()
        local TR=CFG.toolkit.tri
        return TR.showPreview and TR.showPreview() or 0
    end)
end

G.generateModel=function()
    if G.modelSource~="path" and not MODEL_MODES[G.mode] then
        setUI(G.ui.modelStatus,"Text","状态：请先选择立方体/长方体/圆柱/球/圆锥，或切到点对点任意体")
        return 0
    end
    if G.modelSource=="path" and #G.pathPoints()<2 then
        setUI(G.ui.modelStatus,"Text","状态：还没有点位 · 先点「开始取点」")
        return 0
    end
    if G.modelSource=="path" and G.fill=="solid" and G.pathClosed and #G.pathPoints()<3 then
        setUI(G.ui.modelStatus,"Text","状态：实心需要至少 3 个点并开闭合；当前只画边框")
        return 0
    end
    local TR=CFG.toolkit.tri
    if not (TR and TR.source and TR.source.Parent and TR.source.PrimaryPart) then
        setUI(G.ui.modelStatus,"Text","状态：请先点选一个玩家方块作为模板")
        return 0
    end
    return withModelTargets(function() return TR.generate and TR.generate() or 0 end)
end

G.undoModel=function()
    local TR=CFG.toolkit.tri
    if not (TR and TR.undo) then return 0 end
    return TR.undo()
end

-- ============================================================
-- v3.9：几何计算器 → 点对点任意实体
-- 不再只按固定图形堆方块：直接读取「建造」世界点 / 「方块选定点对点」方块点，
-- 闭合 + 实心时用脚本已有的 best-fit 平面 + 偶奇扫描线分层填充，
-- 输出可变尺寸长方体（不是 uniform cube），再交给三角模块同一条 RF 管线生成。
-- ============================================================
G.modelSource="shape"   -- shape=固定图形参数 / path=点对点任意体
G.pathSource="world"    -- world=LINE.points / block=BLOCK_PICK.points
G.pathOrder="sequence"  -- sequence=按点击顺序 / hull=自动外轮廓（乱点推荐）
G.pathClosed=true       -- 闭合：实心填充的必要条件
G.pathDepth=1           -- 沿最佳拟合平面法线的层数
G.pathPicking=false

local function pathPoints()
    local src=(G.pathSource=="block") and BLOCK_PICK.points or LINE.points
    local out={}
    for _,p in ipairs(src or {}) do
        if p and p.X and p.Y and p.Z then out[#out+1]=p end
    end
    return out
end
G.pathPoints=pathPoints

-- 乱点兜底：投影到最佳拟合平面后求凸包，再映射回原始 3D 点（保留高度差）
local function orderPathPoints(pts)
    if G.pathOrder~="hull" or #pts<3 then return pts end
    local c,normal,u,v=bestFitFrame(pts)
    if not c then return pts end
    local arr={}
    for i,p in ipairs(pts) do
        local d=p-c
        arr[i]={x=d:Dot(u),y=d:Dot(v),idx=i}
    end
    table.sort(arr,function(a,b)
        if math.abs(a.x-b.x)<1e-6 then return a.y<b.y end
        return a.x<b.x
    end)
    local uniq={}
    for _,q in ipairs(arr) do
        local last=uniq[#uniq]
        if not last or math.abs(q.x-last.x)>1e-6 or math.abs(q.y-last.y)>1e-6 then
            uniq[#uniq+1]=q
        end
    end
    if #uniq<3 then return pts end
    local function cross(o,a,b)
        return (a.x-o.x)*(b.y-o.y)-(a.y-o.y)*(b.x-o.x)
    end
    local lower,upper={},{}
    for _,q in ipairs(uniq) do
        while #lower>=2 and cross(lower[#lower-1],lower[#lower],q)<=0 do lower[#lower]=nil end
        lower[#lower+1]=q
    end
    for i=#uniq,1,-1 do
        local q=uniq[i]
        while #upper>=2 and cross(upper[#upper-1],upper[#upper],q)<=0 do upper[#upper]=nil end
        upper[#upper+1]=q
    end
    local hull={}
    for _,q in ipairs(lower) do hull[#hull+1]=pts[q.idx] end
    for i=2,#upper-1 do hull[#hull+1]=pts[upper[i].idx] end
    if #hull<3 then return pts end
    return hull
end
G.orderPathPoints=orderPathPoints

local function pathStats(pts)
    local st={count=#pts,area=0,perimeter=0,error=0,hull=0}
    if #pts<2 then return st end
    local c,normal,u,v=bestFitFrame(pts)
    if not c then
        for i=1,#pts-1 do st.perimeter=st.perimeter+(pts[i+1]-pts[i]).Magnitude end
        return st
    end
    local coords={}
    for _,p in ipairs(pts) do
        local d=p-c
        local ae=math.abs(d:Dot(normal))
        if ae>st.error then st.error=ae end
        coords[#coords+1]={x=d:Dot(u),y=d:Dot(v)}
    end
    local area,perim=0,0
    for i=1,#coords do
        local a,b=coords[i],coords[i%#coords+1]
        area=area+(a.x*b.y-b.x*a.y)
        perim=perim+math.sqrt((b.x-a.x)^2+(b.y-a.y)^2)
    end
    st.area=math.abs(area)*0.5
    st.perimeter=perim
    return st
end
G.pathStats=pathStats

local function refreshPathInfo()
    if not G.ui.pathInfo then return nil end
    local raw=pathPoints()
    local pts=orderPathPoints(raw)
    local st=pathStats(pts)
    st.raw=#raw
    st.ordered=#pts
    st.mode=G.fill=="solid" and "实心" or "边框"
    st.closed=G.pathClosed and "开" or "关"
    G.lastPathStats=st
    setUI(G.ui.pathInfo,"Text",string.format(
        "点 %d → %s · 闭合:%s · %s · 面积 %.2f%s² · 周长 %.2f · 平面误差 %.3f",
        st.raw,G.pathOrder=="hull" and "外轮廓"..st.ordered or "点序",
        st.closed,st.mode,st.area,tostring(G.unit),st.perimeter,st.error))
    if G.ui.pathPickBtn then
        setUI(G.ui.pathPickBtn,"Text",G.pathPicking and "■ 停止取点" or "◎ 开始取点")
    end
    if G.ui.pathCloseBtn then
        setUI(G.ui.pathCloseBtn,"Text","闭合: "..(G.pathClosed and "开" or "关"))
    end
    return st
end
G.refreshPathInfo=refreshPathInfo

local function buildPathTargets()
    local pts=orderPathPoints(pathPoints())
    if #pts<2 then return {} end
    local bx=tonumber(G.block) or 2
    if bx<0.5 then bx=0.5 end
    if bx>20 then bx=20 end
    local closed=(G.pathClosed and #pts>=3)
    local doFill=(G.fill=="solid" and closed)
    local oldMode,oldDepth=CFG.mode,CFG.depth
    CFG.mode=doFill and "solid" or "hollow"
    CFG.depth=math.max(1,math.floor(tonumber(G.pathDepth) or 1))
    local out={}
    local ok,rods,filled=pcall(buildChain,pts,closed,out,bx,T.pri)
    CFG.mode=oldMode; CFG.depth=oldDepth
    if not ok then
        setUI(G.ui.modelStatus,"Text","状态：点位识别失败 "..tostring(rods))
        return {}
    end
    local targets={}
    for _,b in ipairs(out) do
        if b.cf and b.size and b.size.X>0 and b.size.Y>0 and b.size.Z>0 then
            targets[#targets+1]={index=#targets+1,angle=0,pos=b.pos or b.cf.Position,cf=b.cf,size=b.size}
            if #targets>=G.modelMax then break end
        end
    end
    G.lastPathBuild={rods=rods or 0,filled=filled or 0,total=#targets,closed=closed,doFill=doFill}
    refreshPathInfo()
    setUI(G.ui.modelInfo,"Text",string.format("点型：%d 块 · %s · 闭合:%s · 厚 %d 层",
        #targets,G.fill=="solid" and "实心填充" or "仅边框",closed and "开" or "关",CFG.depth))
    return targets
end
G.buildPathTargets=buildPathTargets

G.startPathPicking=function(on)
    local api=CFG.toolkit.pathApi or {}
    local fn=(G.pathSource=="block") and api.setBlockPicking or api.setWorldPicking
    if not fn then setStatus("几何模型：拾取接口尚未就绪"); return end
    G.pathPicking=on and true or false
    pcall(fn,G.pathPicking)
    setStatus(G.pathPicking
        and "几何模型：点选进行中 · 在世界里依次点平行/斜线点，闭合实心会按外轮廓识别"
        or "几何模型：已停止点选 · 点位保留")
end

G.clearPathPoints=function()
    if G.pathPicking then G.startPathPicking(false) end
    if G.pathSource=="block" then
        BLOCK_PICK.points={}; BLOCK_PICK.models={}; BLOCK_PICK.map={}
    else
        LINE.points={}
    end
    local api=CFG.toolkit.pathApi or {}
    if api.refresh then pcall(api.refresh) end
    refreshPathInfo()
    setStatus("几何模型：已清空点位")
end

local function abind(btn,fn)
    local last=-1
    local function once()
        local now=os.clock()
        if last>=0 and now-last<0.12 then return end
        last=now
        pcall(fn)
    end
    btn.MouseButton1Click:Connect(once)
    btn.InputBegan:Connect(function(inp,processed)
        if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
    end)
end

local mod=CFG.toolkit.fn.register("geometry","几何计算器",function(content)
    local function lbl(text,pos,size,ts,col,wrap)
        local l=Instance.new("TextLabel")
        l.Size=size or UDim2.new(0,290,0,18)
        l.Position=pos; l.BackgroundTransparency=1
        l.Text=text or ""; l.TextColor3=col or T.pri; l.TextSize=ts or 11
        l.Font=(ts and ts<=10) and "BuilderSans" or "BuilderSansBold"
        l.TextXAlignment=Enum.TextXAlignment.Left; l.TextYAlignment=Enum.TextYAlignment.Top
        l.TextWrapped=(wrap==true); l.ZIndex=8; l.Parent=content
        return l
    end
    local function numbox(pos,size,text,onCommit)
        local box=Instance.new("TextBox")
        box.Size=size or UDim2.new(0,178,0,24)
        box.Position=pos; box.BackgroundColor3=Color3.fromRGB(249,250,251)
        box.TextColor3=Color3.fromRGB(17,24,39); box.Text=text or ""
        box.TextSize=12; box.Font="BuilderSans"; box.ClearTextOnFocus=false
        box.ZIndex=8; box.Parent=content
        corner(box,8)
        box.FocusLost:Connect(function() pcall(onCommit,box) end)
        return box
    end

    lbl("◎ 几何计算器（即时计算 · 分步解答）",UDim2.new(0,10,0,8),UDim2.new(0,290,0,22),14)
    lbl("照 Mathos AI 的几何计算流程：识别图形 → 填已知量 → 选公式 → 代入 → 计算 → 带单位给答案。支持 2D 面积/周长、3D 体积/表面积、坐标距离/中点、勾股与三角比。",
        UDim2.new(0,10,0,32),UDim2.new(1,-20,0,40),10,Color3.fromRGB(107,114,128),true)

    lbl("◆ 选择图形 / 计算类型",UDim2.new(0,10,0,76),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    for i,key in ipairs(ORDER) do
        local row=math.floor((i-1)/3)
        local col=(i-1)%3
        local def=DEFS[key]
        local b=bigBtn(content,def.t,
            UDim2.new(0,10+col*98,0,96+row*28),UDim2.new(0,92,0,24),
            CFG.ui.card2,nil,9)
        local item={key=key,btn=b}
        G.btns[#G.btns+1]=item
        abind(b,function() setMode(key) end)
    end
    G.ui.cur=lbl("当前图形：—",UDim2.new(0,10,0,244),UDim2.new(0,290,0,16),10,T.pri)

    lbl("◆ 输入参数（最多 6 项，随图形自动切换）",UDim2.new(0,10,0,264),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    G.ui.labs={}; G.ui.boxes={}
    for i=1,6 do
        local y=284+(i-1)*26
        G.ui.labs[i]=lbl("",UDim2.new(0,10,0,y),UDim2.new(0,96,0,22),10,Color3.fromRGB(55,65,81))
        local key=DEFS[G.mode].inputs[i] and DEFS[G.mode].inputs[i].k or ""
        G.ui.boxes[i]=numbox(UDim2.new(0,112,0,y),UDim2.new(0,178,0,24),tostring(G.vals[key] or ""),function(box)
            local def=DEFS[G.mode]
            local it=def and def.inputs[i]
            local val=tonumber(box.Text)
            if it and val then G.vals[it.k]=val else setUI(box,"Text",tostring(it and (G.vals[it.k] or it.d) or "")) end
            compute()
        end)
    end

    lbl("单位",UDim2.new(0,10,0,446),UDim2.new(0,96,0,16),9,Color3.fromRGB(107,114,128))
    local unitBox=numbox(UDim2.new(0,112,0,442),UDim2.new(0,70,0,24),G.unit,function(box)
        G.unit=box.Text~="" and box.Text or "m"
        setUI(box,"Text",G.unit)
        compute()
    end)
    G.ui.unitBox=unitBox
    local calcBtn=bigBtn(content,"⌘ 立即计算",UDim2.new(0,190,0,442),UDim2.new(0,100,0,24),T.pri,nil,11)
    abind(calcBtn,function() compute() end)

    G.ui.answer=lbl("✓ 答案：—",UDim2.new(0,10,0,476),UDim2.new(1,-20,0,22),12,CFG.ui.ok or Color3.fromRGB(22,163,74))
    G.ui.note=lbl("",UDim2.new(0,10,0,500),UDim2.new(1,-20,0,16),9,Color3.fromRGB(107,114,128))
    lbl("◆ 分步解答",UDim2.new(0,10,0,522),UDim2.new(0,290,0,16),10,Color3.fromRGB(107,114,128))
    G.ui.result=lbl("",UDim2.new(0,10,0,542),UDim2.new(1,-20,0,260),10,Color3.fromRGB(55,65,81),true)

    -- ---------- v3.8：3D 模型生成面板 ----------
    lbl("◆ 3D 几何模型（把上面的图形变成真实方块）",UDim2.new(0,10,0,812),UDim2.new(0,290,0,18),11)
    lbl("仅立方体 / 长方体 / 圆柱 / 球 / 圆锥可生成。先点选一个玩家方块作模板，再预览或生成；预览与生成共用同一套位姿，落在玩家身前。",
        UDim2.new(0,10,0,834),UDim2.new(1,-20,0,32),9,Color3.fromRGB(107,114,128),true)

    lbl("填充方式",UDim2.new(0,10,0,874),UDim2.new(0,76,0,16),9,Color3.fromRGB(107,114,128))
    G.ui.fillBtns={}
    for _,f in ipairs({{k="solid",t="实心填充"},{k="hollow",t="空心外壳"}}) do
        local idx=(f.k=="solid") and 0 or 1
        local b=bigBtn(content,f.t,UDim2.new(0,86+idx*96,0,870),UDim2.new(0,90,0,24),
            G.fill==f.k and T.pri or CFG.ui.card2,nil,9)
        G.ui.fillBtns[f.k]=b
        abind(b,function()
            G.fill=f.k
            for k,btn in pairs(G.ui.fillBtns) do
                pcall(function()
                    btn.BackgroundColor3=(k==G.fill) and T.pri or CFG.ui.card2
                    btn.TextColor3=(k==G.fill) and Color3.new(1,1,1) or CFG.ui.text2
                end)
            end
        end)
    end
    lbl("块边长",UDim2.new(0,10,0,902),UDim2.new(0,76,0,16),9,Color3.fromRGB(107,114,128))
    local blockBox=numbox(UDim2.new(0,86,0,900),UDim2.new(0,90,0,24),tostring(G.block),function(box)
        local v=tonumber(box.Text)
        if v and v>=0.5 then G.block=v else setUI(box,"Text",tostring(G.block)) end
    end)
    G.ui.blockBox=blockBox
    G.ui.modelInfo=lbl("模型：—",UDim2.new(0,186,0,900),UDim2.new(0,114,0,24),9,Color3.fromRGB(107,114,128),true)
    G.ui.tmplBtn=bigBtn(content,"点选模板方块",UDim2.new(0,10,0,932),UDim2.new(0,140,0,26),CFG.ui.card2,nil,10)
    abind(G.ui.tmplBtn,function()
        local TR=CFG.toolkit.tri
        if TR and TR.setPicking then TR.setPicking(true) end
    end)
    G.ui.tmplLbl=lbl("模板：无",UDim2.new(0,158,0,934),UDim2.new(0,150,0,24),9,Color3.fromRGB(107,114,128),true)
    abind(bigBtn(content,"👁 预览模型",UDim2.new(0,10,0,966),UDim2.new(0,140,0,28),T.pri,nil,11),function() G.previewModel() end)
    abind(bigBtn(content,"★ 生成模型",UDim2.new(0,158,0,966),UDim2.new(0,140,0,28),T.pri,nil,11),function() G.generateModel() end)
    abind(bigBtn(content,"↩ 撤销生成",UDim2.new(0,10,0,1000),UDim2.new(0,140,0,26),CFG.ui.card2,nil,10),function() G.undoModel() end)
    abind(bigBtn(content,"■ 停止生成",UDim2.new(0,158,0,1000),UDim2.new(0,140,0,26),CFG.ui.card2,nil,10),function()
        local TR=CFG.toolkit.tri
        if TR and TR.stopGenerate then TR.stopGenerate() end
    end)
    G.ui.modelStatus=lbl("状态：就绪",UDim2.new(0,10,0,1034),UDim2.new(1,-20,0,22),9,Color3.fromRGB(107,114,128),true)
    local pBg=Instance.new("Frame")
    pBg.Size=UDim2.new(1,-20,0,8); pBg.Position=UDim2.new(0,10,0,1060)
    pBg.BackgroundColor3=Color3.fromRGB(229,231,235); pBg.BorderSizePixel=0
    pBg.ZIndex=8; pBg.Parent=content
    G.ui.pFill=Instance.new("Frame")
    G.ui.pFill.Size=UDim2.new(0,0,1,0); G.ui.pFill.BackgroundColor3=T.pri
    G.ui.pFill.BorderSizePixel=0; G.ui.pFill.ZIndex=9; G.ui.pFill.Parent=pBg

    -- ---------- v3.9：点对点任意体（乱点也能识别实心） ----------
    lbl("◆ 点对点任意体（不用固定图形）",UDim2.new(0,10,0,1076),UDim2.new(0,300,0,18),11)
    lbl("取点后闭合 + 实心：自动投影到最佳拟合平面，用偶奇扫描线分层填充，输出可变尺寸长方体（不是一格一格的方块）。乱点请先切「外轮廓」。",
        UDim2.new(0,10,0,1098),UDim2.new(1,-20,0,32),9,Color3.fromRGB(107,114,128),true)

    local function paintSeg(tbl,key)
        for k,b in pairs(tbl) do
            pcall(function()
                b.BackgroundColor3=(k==key) and T.pri or CFG.ui.card2
                b.TextColor3=(k==key) and Color3.new(1,1,1) or CFG.ui.text2
            end)
        end
    end

    lbl("生成来源",UDim2.new(0,10,0,1134),UDim2.new(0,70,0,16),9,Color3.fromRGB(107,114,128))
    G.ui.modelSourceBtns={}
    for _,s in ipairs({{k="shape",t="固定图形参数"},{k="path",t="点对点任意体"}}) do
        local idx=(s.k=="shape") and 0 or 1
        local b=bigBtn(content,s.t,UDim2.new(0,82+idx*112,0,1130),UDim2.new(0,106,0,24),
            G.modelSource==s.k and T.pri or CFG.ui.card2,nil,9)
        G.ui.modelSourceBtns[s.k]=b
        abind(b,function()
            G.modelSource=s.k
            paintSeg(G.ui.modelSourceBtns,G.modelSource)
            if G.modelSource=="path" then refreshPathInfo() end
            setUI(G.ui.modelStatus,"Text",G.modelSource=="path"
                and "状态：点对点任意体 · 先取点再预览/生成"
                or "状态：固定图形参数 · 选立方体/长方体等")
        end)
    end

    lbl("点位来源",UDim2.new(0,10,0,1164),UDim2.new(0,70,0,16),9,Color3.fromRGB(107,114,128))
    G.ui.pathSourceBtns={}
    for _,s in ipairs({{k="world",t="世界点"},{k="block",t="方块点"}}) do
        local idx=(s.k=="world") and 0 or 1
        local b=bigBtn(content,s.t,UDim2.new(0,82+idx*112,0,1160),UDim2.new(0,106,0,24),
            G.pathSource==s.k and T.pri or CFG.ui.card2,nil,9)
        G.ui.pathSourceBtns[s.k]=b
        abind(b,function()
            if G.pathPicking then G.startPathPicking(false) end
            G.pathSource=s.k
            paintSeg(G.ui.pathSourceBtns,G.pathSource)
            refreshPathInfo()
        end)
    end

    lbl("点序",UDim2.new(0,10,0,1194),UDim2.new(0,70,0,16),9,Color3.fromRGB(107,114,128))
    G.ui.pathOrderBtns={}
    for _,s in ipairs({{k="sequence",t="按点击顺序"},{k="hull",t="外轮廓(乱点)"}}) do
        local idx=(s.k=="sequence") and 0 or 1
        local b=bigBtn(content,s.t,UDim2.new(0,82+idx*112,0,1190),UDim2.new(0,106,0,24),
            G.pathOrder==s.k and T.pri or CFG.ui.card2,nil,9)
        G.ui.pathOrderBtns[s.k]=b
        abind(b,function()
            G.pathOrder=s.k
            paintSeg(G.ui.pathOrderBtns,G.pathOrder)
            refreshPathInfo()
        end)
    end

    G.ui.pathCloseBtn=bigBtn(content,"闭合: "..(G.pathClosed and "开" or "关"),
        UDim2.new(0,10,0,1220),UDim2.new(0,100,0,26),
        G.pathClosed and CFG.ui.okBg or CFG.ui.card2,nil,10)
    abind(G.ui.pathCloseBtn,function()
        G.pathClosed=not G.pathClosed
        setUI(G.ui.pathCloseBtn,"Text","闭合: "..(G.pathClosed and "开" or "关"))
        setUI(G.ui.pathCloseBtn,"BackgroundColor3",G.pathClosed and CFG.ui.okBg or CFG.ui.card2)
        refreshPathInfo()
    end)
    lbl("厚度层数",UDim2.new(0,118,0,1224),UDim2.new(0,62,0,16),9,Color3.fromRGB(107,114,128))
    local depthBox=numbox(UDim2.new(0,184,0,1220),UDim2.new(0,60,0,26),tostring(G.pathDepth),function(box)
        local v=math.floor(tonumber(box.Text) or 1)
        if v>=1 and v<=40 then G.pathDepth=v else setUI(box,"Text",tostring(G.pathDepth)) end
    end)
    G.ui.depthBox=depthBox

    G.ui.pathPickBtn=bigBtn(content,"◎ 开始取点",UDim2.new(0,10,0,1252),UDim2.new(0,104,0,26),T.pri,nil,10)
    abind(G.ui.pathPickBtn,function()
        G.startPathPicking(not G.pathPicking)
        setUI(G.ui.pathPickBtn,"Text",G.pathPicking and "■ 停止取点" or "◎ 开始取点")
    end)
    G.ui.pathRefreshBtn=bigBtn(content,"↻ 重新识别",UDim2.new(0,122,0,1252),UDim2.new(0,104,0,26),CFG.ui.card2,nil,10)
    abind(G.ui.pathRefreshBtn,function() refreshPathInfo() end)
    G.ui.pathClearBtn=bigBtn(content,"× 清空点位",UDim2.new(0,234,0,1252),UDim2.new(0,104,0,26),CFG.ui.card2,nil,10)
    abind(G.ui.pathClearBtn,function()
        G.clearPathPoints()
        setUI(G.ui.pathPickBtn,"Text","◎ 开始取点")
    end)
    G.ui.pathInfo=lbl("点 0 · 闭合:开 · 实心 · 面积 0.00m² · 周长 0.00 · 平面误差 0.000",
        UDim2.new(0,10,0,1286),UDim2.new(1,-20,0,34),9,Color3.fromRGB(55,65,81),true)
    refreshPathInfo()

    -- 三角模块的进度 / 状态同步到几何面板（「三角计算」前缀替换成「几何模型」）
    local TR=CFG.toolkit.tri
    if TR then
        TR._extraStatus=function(msg)
            local s=tostring(msg):gsub("^三角计算","几何模型")
            setUI(G.ui.modelStatus,"Text","状态："..s)
            if s:find("已选模板") then setUI(G.ui.tmplLbl,"Text",s) end
        end
        TR._extraProgress=function(frac,text)
            pcall(function() G.ui.pFill.Size=UDim2.new(frac,0,1,0) end)
            setUI(G.ui.modelStatus,"Text","状态："..tostring(text):gsub("^三角计算","几何模型"))
        end
    end

    applyInputs()
    setMode(G.mode)
end)
G.module=mod
end)()
end -- do block geometry calculator

-- ============================================================
-- v3.10 工具栏新增「形状工厂」：参数化生成圆系/多边形系/3D 体素形状
-- 复用三角模块同一条 BuildingTool.RF → ScalingTool.RF → DeleteTool.RF 管线
-- 独立 do 块 + IIFE，状态挂 CFG.toolkit.shapeFactory，不新增顶层 local
-- ============================================================
do
CFG.toolkit.shapeFactory={}
;(function()
local S=CFG.toolkit.shapeFactory
local TR=CFG.toolkit.tri
local G=CFG.toolkit.geometry
-- geometry 的 setUI 是它 do 块内的 local，这里必须自带一份，否则面板一建好就 nil
local function setUI(obj,prop,value)
  if not obj then return end
  local ok=pcall(function() obj[prop]=value end)
  if ok then return end
  local T2=CFG.toolkit.tri
  if T2 and T2.fireAction then
    T2.fireAction(function() pcall(function() obj[prop]=value end) end)
  end
end
local V=function(x,y,z) return Vector3.new(x,y,z) end
local function rad(d) return (tonumber(d) or 0)*math.pi/180 end
local function clamp(v,a,b) if v<a then return a end if v>b then return b end return v end

local DEFS={
  polygon ={title="正多边形",inputs={{k="poly_r",l="半径 R",d=6},{k="poly_n",l="边数 N",d=6},{k="poly_rot",l="旋转角°",d=0}}},
  ellipse ={title="椭圆/椭圆环",inputs={{k="ell_a",l="长轴 a",d=8},{k="ell_b",l="短轴 b",d=5},{k="ell_seg",l="采样段",d=32}}},
  sector  ={title="扇形/扇环",inputs={{k="sec_ri",l="内半径",d=2},{k="sec_ro",l="外半径",d=8},{k="sec_start",l="起始角°",d=0},{k="sec_sweep",l="扫过角°",d=90}}},
  torus   ={title="圆环/甜甜圈",inputs={{k="tor_R",l="主半径 R",d=8},{k="tor_r",l="管半径 r",d=2},{k="tor_ring",l="环向段",d=32},{k="tor_tube",l="截面段",d=12}}},
  frustum ={title="圆台/棱台",inputs={{k="fr_rb",l="底半径",d=6},{k="fr_rt",l="顶半径",d=3},{k="fr_h",l="高度 H",d=6},{k="fr_n",l="边数 N",d=12}}},
  pyramid ={title="金字塔/棱锥",inputs={{k="py_r",l="底半径",d=6},{k="py_h",l="高度 H",d=6},{k="py_n",l="边数 N",d=4}}},
  ramp    ={title="斜坡/楔形",inputs={{k="rp_l",l="长度 L",d=10},{k="rp_w",l="宽度 W",d=6},{k="rp_h",l="高度 H",d=4}}},
  arch    ={title="拱门/抛物线",inputs={{k="ar_span",l="跨度",d=10},{k="ar_rise",l="拱高",d=5},{k="ar_wall",l="墙厚",d=2}}},
  helix   ={title="螺旋/旋转楼梯",inputs={{k="hl_r",l="半径 R",d=6},{k="hl_turns",l="圈数",d=3},{k="hl_pitch",l="每圈升高",d=4},{k="hl_tube",l="轨道粗细",d=1}}},
  tube    ={title="空心管/井壁",inputs={{k="tu_ro",l="外半径",d=4},{k="tu_ri",l="内半径",d=2},{k="tu_h",l="高度 H",d=8}}},
  dome    ={title="穹顶/半球壳",inputs={{k="do_r",l="半径 R",d=6},{k="do_shell",l="壳厚",d=1}}},
  path2d  ={title="点对点拉伸(v3.9)",inputs={}},
}
S.DEFS=DEFS
S.shape="polygon"; S.fill="solid"; S.block=2; S.depth=1
S.offset={x=0,y=0,z=0}; S.yaw=0; S.maxBlocks=1500
S.ui={}   -- 测试/未打开面板时也可能调用 buildTargets，避免索引 nil
S.vals={}
for _,def in pairs(DEFS) do
  for _,it in ipairs(def.inputs) do
    if S.vals[it.k]==nil then S.vals[it.k]=it.d end
  end
end

local function center()
  local p=TR and TR.previewCenter and TR.previewCenter() or V(0,0,0)
  return p+V(S.offset.x,S.offset.y,S.offset.z)
end

local function toWorld(x,y,z)
  local a=rad(S.yaw); local c,s=math.cos(a),math.sin(a)
  return center()+V(x*c+z*s,y,-x*s+z*c)
end

local function box(x,y,z,sx,sy,sz)
  local p=toWorld(x,y,z)
  local cf=CFrame.new(p)*CFrame.Angles(0,rad(S.yaw),0)
  return {pos=p,cf=cf,size=V(sx,sy,sz)}
end

local function normTargets(list)
  local out={}
  for _,t in ipairs(list or {}) do
    if t and t.cf and t.size and t.size.X>0 and t.size.Y>0 and t.size.Z>0 then
      out[#out+1]={index=#out+1,angle=t.angle or 0,pos=t.pos or t.cf.Position,cf=t.cf,size=t.size}
      if #out>=S.maxBlocks then return out end
    end
  end
  return out
end

local function circlePts(r,n,rotDeg)
  local num=clamp(math.floor(tonumber(n) or 6),3,64)
  local pts={}
  local step=2*math.pi/num
  local base=rad(rotDeg)
  for i=0,num-1 do
    local a=base+i*step
    pts[#pts+1]={r*math.cos(a),r*math.sin(a)}
  end
  return pts
end

local function ellipsePts(a,b,seg)
  local num=clamp(math.floor(tonumber(seg) or 32),8,96)
  local pts={}
  for i=0,num-1 do
    local t=2*math.pi*i/num
    pts[#pts+1]={a*math.cos(t),b*math.sin(t)}
  end
  return pts
end

local function annularPts(ri,ro,startDeg,sweepDeg,seg)
  local num=clamp(math.floor(tonumber(seg) or 48),8,96)
  local sweep=clamp(tonumber(sweepDeg) or 360,1,360)
  local base=rad(startDeg); local span=rad(sweep)
  local pts={}
  for i=0,num do
    local a=base+span*i/num
    pts[#pts+1]={ro*math.cos(a),ro*math.sin(a)}
  end
  if ri>0.01 then
    for i=num,0,-1 do
      local a=base+span*i/num
      pts[#pts+1]={ri*math.cos(a),ri*math.sin(a)}
    end
  end
  return pts
end

-- 2D 闭合多边形 → 可变尺寸长方体（直接复用点对点分层填充）
local function polyTargets(pts2D,y0,depth,fillMode)
  local pts3={}
  for _,p in ipairs(pts2D) do pts3[#pts3+1]=toWorld(p[1],y0,p[2]) end
  local oldMode,oldDepth=CFG.mode,CFG.depth
  CFG.mode=(fillMode=="solid") and "solid" or "hollow"
  CFG.depth=clamp(math.floor(tonumber(depth) or 1),1,40)
  local out={}
  local ok=pcall(buildChain,pts3,true,out,math.max(0.25,S.block),T.pri)
  CFG.mode=oldMode; CFG.depth=oldDepth
  if not ok then return {} end
  return out
end

local BUILDERS={}

BUILDERS.polygon=function()
  return polyTargets(circlePts(S.vals.poly_r,S.vals.poly_n,S.vals.poly_rot),0,S.depth,S.fill)
end

BUILDERS.ellipse=function()
  return polyTargets(ellipsePts(S.vals.ell_a,S.vals.ell_b,S.vals.ell_seg),0,S.depth,S.fill)
end

BUILDERS.sector=function()
  return polyTargets(annularPts(S.vals.sec_ri,S.vals.sec_ro,S.vals.sec_start,S.vals.sec_sweep,48),0,S.depth,S.fill)
end

BUILDERS.torus=function()
  local R=math.max(0.5,S.vals.tor_R or 8)
  local r=math.max(0.4,S.vals.tor_r or 2)
  local ringSeg=clamp(math.floor(S.vals.tor_ring or 32),8,64)
  local tubeSeg=clamp(math.floor(S.vals.tor_tube or 12),4,24)
  local out={}
  for i=0,ringSeg-1 do
    local a=2*math.pi*i/ringSeg
    local ca,sa=math.cos(a),math.sin(a)
    for j=0,tubeSeg-1 do
      local b=2*math.pi*j/tubeSeg
      local rr=R+r*math.cos(b)
      out[#out+1]=box(rr*ca,r*math.sin(b),rr*sa,S.block,S.block,S.block)
      if #out>=S.maxBlocks then return out end
    end
  end
  return out
end

BUILDERS.frustum=function()
  local rb=math.max(0.25,S.vals.fr_rb or 6)
  local rt=math.max(0,S.vals.fr_rt or 3)
  local h=math.max(S.block,S.vals.fr_h or 6)
  local n=clamp(math.floor(S.vals.fr_n or 12),3,64)
  local layers=clamp(math.ceil(h/S.block),1,40)
  local out={}
  for k=0,layers-1 do
    local y=(k-layers*0.5+0.5)*S.block
    local t=(layers>1) and k/(layers-1) or 0
    local radius=rb+(rt-rb)*t
    if radius<S.block*0.4 then
      out[#out+1]=box(0,y,0,S.block,S.block,S.block)
    else
      local part=polyTargets(circlePts(radius,n,0),y,1,S.fill)
      for _,b in ipairs(part) do out[#out+1]=b; if #out>=S.maxBlocks then return out end end
    end
  end
  return out
end

BUILDERS.pyramid=function()
  return BUILDERS.frustum()
end

BUILDERS.ramp=function()
  local l=math.max(S.block*2,S.vals.rp_l or 10)
  local w=math.max(S.block,S.vals.rp_w or 6)
  local h=math.max(S.block,S.vals.rp_h or 4)
  local nx=clamp(math.ceil(l/S.block),1,40)
  local ny=clamp(math.ceil(h/S.block),1,40)
  local nz=clamp(math.ceil(w/S.block),1,40)
  local function inside(i,j,k)
    if i<0 or j<0 or k<0 or i>=nx or j>=ny or k>=nz then return false end
    local fx=(i+0.5)/nx
    local top=h*(1-fx)
    return (j+0.5)*S.block<=top+1e-6
  end
  local out={}
  for i=0,nx-1 do
    for j=0,ny-1 do
      for k=0,nz-1 do
        if inside(i,j,k) then
          local keep=true
          if S.fill~="solid" then
            keep=(not inside(i,j+1,k)) or (not inside(i-1,j,k)) or (not inside(i+1,j,k))
              or (not inside(i,j,k-1)) or (not inside(i,j,k+1))
          end
          if keep then
            out[#out+1]=box((i+0.5)*S.block-l*0.5,(j+0.5)*S.block-h*0.5,
              (k+0.5)*S.block-w*0.5,S.block,S.block,S.block)
            if #out>=S.maxBlocks then return out end
          end
        end
      end
    end
  end
  return out
end

BUILDERS.arch=function()
  local span=math.max(S.block*2,S.vals.ar_span or 10)
  local rise=math.max(S.block,S.vals.ar_rise or 5)
  local wall=math.max(S.block,S.vals.ar_wall or 2)
  local nx=clamp(math.ceil(span/S.block),1,40)
  local ny=clamp(math.ceil(rise/S.block),1,40)
  local nz=clamp(math.ceil(wall/S.block),1,16)
  local function inside(i,j,k)
    if i<0 or j<0 or k<0 or i>=nx or j>=ny or k>=nz then return false end
    local x=(i+0.5)*S.block-span*0.5
    local lim=rise*(1-(2*x/span)*(2*x/span))
    return lim>=0 and (j+0.5)*S.block<=lim+1e-6
  end
  local out={}
  for i=0,nx-1 do
    for j=0,ny-1 do
      for k=0,nz-1 do
        if inside(i,j,k) then
          local keep=true
          if S.fill~="solid" then
            keep=(not inside(i,j+1,k)) or (not inside(i-1,j,k)) or (not inside(i+1,j,k))
              or (not inside(i,j,k-1)) or (not inside(i,j,k+1))
          end
          if keep then
            out[#out+1]=box((i+0.5)*S.block-span*0.5,(j+0.5)*S.block-rise*0.5,
              (k+0.5)*S.block-wall*0.5,S.block,S.block,S.block)
            if #out>=S.maxBlocks then return out end
          end
        end
      end
    end
  end
  return out
end

BUILDERS.helix=function()
  local R=math.max(1,S.vals.hl_r or 6)
  local turns=clamp(S.vals.hl_turns or 3,0.25,12)
  local pitch=math.max(0.5,S.vals.hl_pitch or 4)
  local tube=math.max(0.4,S.vals.hl_tube or 1)
  local steps=clamp(math.ceil(turns*24),8,240)
  local cross=8
  local out={}
  for i=0,steps-1 do
    local t=i/steps
    local a=2*math.pi*turns*t
    local ca,sa=math.cos(a),math.sin(a)
    local y=pitch*turns*t
    for j=0,cross-1 do
      local b=2*math.pi*j/cross
      local rr=R+tube*math.cos(b)
      out[#out+1]=box(rr*ca,y+tube*math.sin(b),rr*sa,S.block,S.block,S.block)
      if #out>=S.maxBlocks then return out end
    end
    if S.fill=="solid" then
      out[#out+1]=box(R*ca,y,R*sa,S.block,S.block,S.block)
      if #out>=S.maxBlocks then return out end
    end
  end
  return out
end

BUILDERS.tube=function()
  local ro=math.max(1,S.vals.tu_ro or 4)
  local ri=clamp(S.vals.tu_ri or 2,0,ro-0.5)
  local h=math.max(S.block,S.vals.tu_h or 8)
  local nx=clamp(math.ceil(2*ro/S.block),1,40)
  local ny=clamp(math.ceil(h/S.block),1,40)
  local nz=nx
  local function inside(i,j,k)
    if i<0 or j<0 or k<0 or i>=nx or j>=ny or k>=nz then return false end
    local x=((i+0.5)/nx*2-1)*ro
    local z=((k+0.5)/nz*2-1)*ro
    local d=math.sqrt(x*x+z*z)
    return d>=ri and d<=ro
  end
  local out={}
  for i=0,nx-1 do
    for j=0,ny-1 do
      for k=0,nz-1 do
        if inside(i,j,k) then
          local keep=true
          if S.fill~="solid" then
            local x=((i+0.5)/nx*2-1)*ro
            local z=((k+0.5)/nz*2-1)*ro
            local d=math.sqrt(x*x+z*z)
            keep=(d-ri<=S.block) or (ro-d<=S.block) or j==0 or j==ny-1
          end
          if keep then
            local x=((i+0.5)/nx*2-1)*ro
            local z=((k+0.5)/nz*2-1)*ro
            out[#out+1]=box(x,(j+0.5)*S.block-h*0.5,z,S.block,S.block,S.block)
            if #out>=S.maxBlocks then return out end
          end
        end
      end
    end
  end
  return out
end

BUILDERS.dome=function()
  local R=math.max(1,S.vals.do_r or 6)
  local shell=math.max(0.5,S.vals.do_shell or 1)
  local nx=clamp(math.ceil(2*R/S.block),1,40)
  local ny=nx
  local nz=nx
  local function surf(x,z)
    local q=R*R-x*x-z*z
    if q<0 then return -1 end
    return math.sqrt(q)
  end
  local function inside(i,j,k)
    if i<0 or j<0 or k<0 or i>=nx or j>=ny or k>=nz then return false end
    local x=((i+0.5)/nx*2-1)*R
    local z=((k+0.5)/nz*2-1)*R
    local top=surf(x,z)
    if top<0 then return false end
    return (j+0.5)/ny*R<=top+1e-6
  end
  local out={}
  for i=0,nx-1 do
    for j=0,ny-1 do
      for k=0,nz-1 do
        if inside(i,j,k) then
          local keep=true
          if S.fill~="solid" then
            local x=((i+0.5)/nx*2-1)*R
            local z=((k+0.5)/nz*2-1)*R
            local y=(j+0.5)/ny*R
            keep=(surf(x,z)-y<=shell) or j==0
              or (not inside(i-1,j,k)) or (not inside(i+1,j,k))
              or (not inside(i,j,k-1)) or (not inside(i,j,k+1))
          end
          if keep then
            local x=((i+0.5)/nx*2-1)*R
            local z=((k+0.5)/nz*2-1)*R
            out[#out+1]=box(x,(j+0.5)/ny*R-R*0.5,z,S.block,S.block,S.block)
            if #out>=S.maxBlocks then return out end
          end
        end
      end
    end
  end
  return out
end

BUILDERS.path2d=function()
  if not G then return {} end
  G.modelSource="path"
  return G.buildPathTargets and G.buildPathTargets() or {}
end
S.BUILDERS=BUILDERS

local function buildTargets()
  local fn=BUILDERS[S.shape]
  if not fn then return {} end
  local ok,res=pcall(fn)
  if not ok then
    setUI(S.ui.status,"Text","状态：形状计算失败 "..tostring(res))
    return {}
  end
  local list=normTargets(res)
  if S.ui.info then
    setUI(S.ui.info,"Text",string.format("%s · %d 块 · %s · 块边长 %s",
      DEFS[S.shape] and DEFS[S.shape].title or S.shape,#list,
      S.fill=="solid" and "实心" or "空心/边框",tostring(S.block)))
  end
  S.lastTargets=list
  return list
end
S.buildTargets=buildTargets

local function withTargets(fn)
  if not TR then return 0 end
  local targets=buildTargets()
  if #targets==0 then
    setUI(S.ui.status,"Text","状态：参数无效或点不足")
    return 0
  end
  local saved,savedExt=TR.targets,TR._externalTargets
  TR.targets=targets; TR._externalTargets=true
  local ok,n=pcall(fn)
  TR.targets=saved; TR._externalTargets=savedExt
  if not ok then
    setUI(S.ui.status,"Text","状态：生成失败 "..tostring(n))
    return 0
  end
  return n or 0
end

S.preview=function()
  return withTargets(function()
    return TR.showPreview and TR.showPreview() or 0
  end)
end

S.generate=function()
  if not (TR and TR.source and TR.source.Parent and TR.source.PrimaryPart) then
    setUI(S.ui.status,"Text","状态：请先点选一个玩家方块作为模板")
    return 0
  end
  return withTargets(function() return TR.generate and TR.generate() or 0 end)
end

S.undo=function()
  if not (TR and TR.undo) then return 0 end
  return TR.undo()
end

local function abind(btn,fn)
  local last=-1
  local function once()
    local now=os.clock()
    if last>=0 and now-last<0.12 then return end
    last=now
    pcall(fn)
  end
  btn.MouseButton1Click:Connect(once)
  btn.InputBegan:Connect(function(inp,processed)
    if not processed and inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
  end)
end

local mod=CFG.toolkit.fn.register("shape_factory","形状工厂",function(content)
  -- 必须自带 UI 辅助函数：几何模块的 lbl/numbox 是它自己 IIFE 里的 local，
  -- 这里直接调用会 nil，register 里的 pcall 会把错误吞掉 → 面板一片空白
  local function lbl(text,pos,size,ts,col,wrap)
    local l=Instance.new("TextLabel")
    l.Size=size or UDim2.new(0,290,0,18)
    l.Position=pos; l.BackgroundTransparency=1
    l.Text=text or ""; l.TextColor3=col or T.pri; l.TextSize=ts or 11
    l.Font=(ts and ts<=10) and "BuilderSans" or "BuilderSansBold"
    l.TextXAlignment=Enum.TextXAlignment.Left; l.TextYAlignment=Enum.TextYAlignment.Top
    l.TextWrapped=(wrap==true); l.ZIndex=8; l.Parent=content
    return l
  end
  local function numbox(pos,size,text,onCommit)
    local box=Instance.new("TextBox")
    box.Size=size or UDim2.new(0,178,0,24)
    box.Position=pos; box.BackgroundColor3=Color3.fromRGB(249,250,251)
    box.TextColor3=Color3.fromRGB(17,24,39); box.Text=text or ""
    box.TextSize=12; box.Font="BuilderSans"; box.ClearTextOnFocus=false
    box.ZIndex=8; box.Parent=content
    corner(box,8)
    box.FocusLost:Connect(function() pcall(onCommit,box) end)
    return box
  end

  lbl("◎ 形状工厂（中心原点 · 参数化生成）",UDim2.new(0,10,0,8),UDim2.new(0,300,0,22),14)
  lbl("选形状 → 填参数 → 模板 → 预览 → 生成。所有形状以玩家身前中心为原点，可偏移/旋转；生成复用真实 RF 管线。",
    UDim2.new(0,10,0,32),UDim2.new(1,-20,0,30),9,Color3.fromRGB(107,114,128),true)

  local shapeOrder={"polygon","ellipse","sector","torus","frustum","pyramid",
                    "ramp","arch","helix","tube","dome","path2d"}
  S.ui.shapeBtns={}
  for idx,key in ipairs(shapeOrder) do
    local col=(idx-1)%3; local row=math.floor((idx-1)/3)
    local b=bigBtn(content,DEFS[key].title,
      UDim2.new(0,10+col*102,0,66+row*30),UDim2.new(0,98,0,26),
      S.shape==key and T.pri or CFG.ui.card2,nil,9)
    S.ui.shapeBtns[key]=b
    abind(b,function()
      S.shape=key
      for k,btn in pairs(S.ui.shapeBtns) do
        pcall(function()
          btn.BackgroundColor3=(k==key) and T.pri or CFG.ui.card2
          btn.TextColor3=(k==key) and Color3.new(1,1,1) or CFG.ui.text2
        end)
      end
      if S.applyInputs then S.applyInputs() end
      setUI(S.ui.status,"Text","状态："..DEFS[key].title.." · 已选")
    end)
  end

  lbl("参数",UDim2.new(0,10,0,194),UDim2.new(0,60,0,16),9,Color3.fromRGB(107,114,128))
  S.ui.labs={}; S.ui.boxes={}
  for i=1,4 do
    local y=214+(i-1)*26
    S.ui.labs[i]=lbl("",UDim2.new(0,10,0,y),UDim2.new(0,92,0,22),10,Color3.fromRGB(55,65,81))
    S.ui.boxes[i]=numbox(UDim2.new(0,104,0,y-2),UDim2.new(0,92,0,24),"",function(box)
      local it=DEFS[S.shape].inputs[i]
      local v=tonumber(box.Text)
      if it and v then S.vals[it.k]=v else setUI(box,"Text",tostring(it and (S.vals[it.k] or it.d) or "")) end
    end)
  end

  lbl("填充",UDim2.new(0,10,0,328),UDim2.new(0,60,0,16),9,Color3.fromRGB(107,114,128))
  S.ui.fillBtns={}
  for _,f in ipairs({{k="solid",t="实心"},{k="hollow",t="空心/边框"}}) do
    local idx=(f.k=="solid") and 0 or 1
    local b=bigBtn(content,f.t,UDim2.new(0,72+idx*96,0,324),UDim2.new(0,90,0,24),
      S.fill==f.k and T.pri or CFG.ui.card2,nil,9)
    S.ui.fillBtns[f.k]=b
    abind(b,function()
      S.fill=f.k
      for k,btn in pairs(S.ui.fillBtns) do
        pcall(function()
          btn.BackgroundColor3=(k==S.fill) and T.pri or CFG.ui.card2
          btn.TextColor3=(k==S.fill) and Color3.new(1,1,1) or CFG.ui.text2
        end)
      end
    end)
  end

  lbl("块边长",UDim2.new(0,10,0,360),UDim2.new(0,62,0,16),9,Color3.fromRGB(107,114,128))
  local blockBox=numbox(UDim2.new(0,72,0,358),UDim2.new(0,64,0,24),tostring(S.block),function(box)
    local v=tonumber(box.Text)
    if v and v>=0.5 and v<=20 then S.block=v else setUI(box,"Text",tostring(S.block)) end
  end)
  lbl("厚度层数",UDim2.new(0,146,0,360),UDim2.new(0,68,0,16),9,Color3.fromRGB(107,114,128))
  local depthBox=numbox(UDim2.new(0,216,0,358),UDim2.new(0,64,0,24),tostring(S.depth),function(box)
    local v=math.floor(tonumber(box.Text) or 1)
    if v>=1 and v<=40 then S.depth=v else setUI(box,"Text",tostring(S.depth)) end
  end)
  lbl("偏移 X/Y/Z",UDim2.new(0,10,0,392),UDim2.new(0,76,0,16),9,Color3.fromRGB(107,114,128))
  for i,key in ipairs({"x","y","z"}) do
    numbox(UDim2.new(0,88+(i-1)*66,0,390),UDim2.new(0,60,0,24),tostring(S.offset[key]),function(box)
      local v=tonumber(box.Text); if v then S.offset[key]=v end
    end)
  end
  lbl("旋转°",UDim2.new(0,10,0,420),UDim2.new(0,60,0,16),9,Color3.fromRGB(107,114,128))
  numbox(UDim2.new(0,72,0,418),UDim2.new(0,64,0,24),tostring(S.yaw),function(box)
    local v=tonumber(box.Text); if v then S.yaw=v end
  end)

  S.ui.tmplBtn=bigBtn(content,"点选模板方块",UDim2.new(0,10,0,452),UDim2.new(0,140,0,26),CFG.ui.card2,nil,10)
  abind(S.ui.tmplBtn,function()
    if TR and TR.setPicking then TR.setPicking(true) end
  end)
  S.ui.tmplLbl=lbl("模板：无",UDim2.new(0,158,0,454),UDim2.new(0,150,0,24),9,Color3.fromRGB(107,114,128),true)
  abind(bigBtn(content,"👁 预览形状",UDim2.new(0,10,0,486),UDim2.new(0,140,0,28),T.pri,nil,11),function() S.preview() end)
  abind(bigBtn(content,"★ 生成形状",UDim2.new(0,158,0,486),UDim2.new(0,140,0,28),T.pri,nil,11),function() S.generate() end)
  abind(bigBtn(content,"↩ 撤销生成",UDim2.new(0,10,0,520),UDim2.new(0,140,0,26),CFG.ui.card2,nil,10),function() S.undo() end)
  abind(bigBtn(content,"■ 停止生成",UDim2.new(0,158,0,520),UDim2.new(0,140,0,26),CFG.ui.card2,nil,10),function()
    if TR and TR.stopGenerate then TR.stopGenerate() end
  end)
  S.ui.info=lbl("形状：—",UDim2.new(0,10,0,554),UDim2.new(1,-20,0,22),9,Color3.fromRGB(107,114,128),true)
  S.ui.status=lbl("状态：就绪",UDim2.new(0,10,0,580),UDim2.new(1,-20,0,22),9,Color3.fromRGB(107,114,128),true)
  local pBg=Instance.new("Frame")
  pBg.Size=UDim2.new(1,-20,0,8); pBg.Position=UDim2.new(0,10,0,606)
  pBg.BackgroundColor3=Color3.fromRGB(229,231,235); pBg.BorderSizePixel=0
  pBg.ZIndex=8; pBg.Parent=content
  S.ui.pFill=Instance.new("Frame")
  S.ui.pFill.Size=UDim2.new(0,0,1,0); S.ui.pFill.BackgroundColor3=T.pri
  S.ui.pFill.BorderSizePixel=0; S.ui.pFill.ZIndex=9; S.ui.pFill.Parent=pBg

  local function applyInputs()
    local inputs=DEFS[S.shape].inputs
    for i=1,4 do
      local it=inputs[i]
      setUI(S.ui.labs[i],"Text",it and it.l or "")
      if it then setUI(S.ui.boxes[i],"Text",tostring(S.vals[it.k] or it.d))
      else setUI(S.ui.boxes[i],"Text","") end
      S.ui.boxes[i].Visible=(it~=nil)
    end
  end
  S.applyInputs=applyInputs
  applyInputs()

  -- 保留几何计算器已有同步，再追加形状工厂自己的状态/进度显示
  local oldStatus=TR and TR._extraStatus
  TR._extraStatus=function(msg)
    if oldStatus then pcall(oldStatus,msg) end
    setUI(S.ui.status,"Text","状态："..tostring(msg):gsub("^三角计算","形状工厂"))
    if tostring(msg):find("已选模板") then setUI(S.ui.tmplLbl,"Text",tostring(msg)) end
  end
  local oldProg=TR and TR._extraProgress
  TR._extraProgress=function(frac,text)
    if oldProg then pcall(oldProg,frac,text) end
    pcall(function() S.ui.pFill.Size=UDim2.new(frac,0,1,0) end)
    setUI(S.ui.status,"Text","状态："..tostring(text):gsub("^三角计算","形状工厂"))
  end
end)
S.module=mod
end)()
end -- do block shape factory

-- ============================================================
-- 点位列表刷新
-- ============================================================
local function refreshPoints()
    ptsLabel.Text="点数: "..#LINE.points.."  模式: "..(LINE.solid and "实心" or "边框").."  闭合: "..(LINE.closed and "开" or "关")
        .."  外轮廓: "..(LINE.hull and "开" or "关")
    local last=LINE.points[#LINE.points]
    curPtLabel.Text=last and string.format("当前选中点: X %.2f  Y %.2f  Z %.2f",last.X,last.Y,last.Z)
                          or "当前选中点: —（世界坐标）"
    if #LINE.points==0 then
        ptsBox.Text="（还没有点）"
    else
        local lines={}
        local max=math.min(#LINE.points,9)
        for i=1,max do
            local p=LINE.points[i]
            lines[#lines+1]=string.format("%d) %.1f, %.1f, %.1f",i,p.X,p.Y,p.Z)
        end
        if #LINE.points>max then lines[#lines+1]="… 还有 "..(#LINE.points-max).." 个点" end
        ptsBox.Text=table.concat(lines,"\n")
    end
    -- 方块选定点对点页
    BP_UI.ptsLabel.Text="方块点: "..#BLOCK_PICK.points.."  模式: "..(BLOCK_PICK.solid and "实心" or "边框").."  闭合: "..(BLOCK_PICK.closed and "开" or "关")
        .."  外轮廓: "..(BLOCK_PICK.hull and "开" or "关")
    local blast=BLOCK_PICK.points[#BLOCK_PICK.points]
    BP_UI.curLabel.Text=blast and string.format("当前方块点: X %.2f  Y %.2f  Z %.2f",blast.X,blast.Y,blast.Z)
                           or "当前方块点: —"
    if #BLOCK_PICK.points==0 then
        BP_UI.ptsBox.Text="（还没有方块点）"
    else
        local lines={}
        local max=math.min(#BLOCK_PICK.points,9)
        for i=1,max do
            local p=BLOCK_PICK.points[i]
            local m=BLOCK_PICK.models[i]
            lines[#lines+1]=string.format("%d) %s  %.1f, %.1f, %.1f",i,m and m.Name or "方块",p.X,p.Y,p.Z)
        end
        if #BLOCK_PICK.points>max then lines[#lines+1]="… 还有 "..(#BLOCK_PICK.points-max).." 个方块点" end
        BP_UI.ptsBox.Text=table.concat(lines,"\n")
    end
    -- 两页各自独立同步模式/闭合/外轮廓按钮（不再共用一个 CFG 开关）
    local function syncBtn(btn,txt,on,onBg,onFg)
        if not btn then return end
        btn.Text=txt
        btn.BackgroundColor3=on and onBg or CFG.ui.card2
        btn.TextColor3=on and onFg or CFG.ui.text2
    end
    for _,cfg in ipairs({
        {btn=modeBtn,close=closeBtn2,hull=hullBtn,st=LINE},
        {btn=BP_UI.modeBtn,close=BP_UI.closeBtn,hull=BP_UI.hullBtn,st=BLOCK_PICK},
    }) do
        syncBtn(cfg.btn,cfg.st.solid and "实心模式" or "边框模式",cfg.st.solid,
            CFG.ui.tint(T.pri,0.9),T.pri)
        syncBtn(cfg.close,"闭合: "..(cfg.st.closed and "开" or "关"),cfg.st.closed,
            CFG.ui.okBg,CFG.ui.ok)
        syncBtn(cfg.hull,"外轮廓(乱点): "..(cfg.st.hull and "开" or "关"),cfg.st.hull,
            CFG.ui.okBg,CFG.ui.ok)
    end
end

-- ============================================================
-- 拾取坐标（点按钮开关；世界里左键记点）
-- ============================================================
local pickConn=nil
local function gui_has_selection()
    local ok,sel=pcall(function() return game:GetService("GuiService").SelectedObject end)
    return ok and sel~=nil
end
local function mouseOverGui(x,y)
    local objs={win,sg:FindFirstChild("MiniIcon"),sg:FindFirstChild("Settings")}
    for _,o in ipairs(objs) do
        if o and o.Visible then
            local ap,sz=o.AbsolutePosition,o.AbsoluteSize
            if ap and sz and x>=ap.X and x<=ap.X+sz.X and y>=ap.Y and y<=ap.Y+sz.Y then return true end
        end
    end
    return false
end
-- 射线参数：显式过滤掉本工具的两个预览文件夹（双保险）
local function previewRayParams()
    local ok,params=pcall(function()
        local p=RaycastParams.new()
        for _,name in ipairs({"BAFT_P2P_Preview","BAFT_P2P_Temp"}) do
            local f=Workspace:FindFirstChild(name)
            if f then p:AddToFilter(f) end
        end
        return p
    end)
    return ok and params or nil
end

-- 当前鼠标在世界中的命中点（只拾取真实表面，绝不命中预览）
local function mouseWorldPoint()
    local cam=Workspace.CurrentCamera
    if not cam then return nil end
    local mp=UIS:GetMouseLocation()
    local inset=game:GetService("GuiService"):GetGuiInset()
    local ray=cam:ScreenPointToRay(mp.X,mp.Y-inset.Y)
    local result=Workspace:Raycast(ray.Origin,ray.Direction*5000,previewRayParams())
    return result and result.Position or nil
end

-- ===== 放点预览：每放一个点刷新一次，显示「上一个点 → 刚放的点」的连线 + 新点标记 =====
-- 不做逐帧/鼠标移动跟随：避免一直预览，也避免预览部件干扰下一次拾取。
-- 只做视觉预览，不进入 toBlocks / 统计 / 填充；两个 Part 反复复用，不产生大量临时零件。
local tempFolder=nil
local tempPart=nil        -- 点到点连线（上一个确认点 → 刚放的点）
local tempPointPart=nil   -- 新点标记（刚放的点）
local function hideTemp()
    if tempPart then tempPart.Transparency=1 end
    if tempPointPart then tempPointPart.Transparency=1 end
end
clearTempLine=function()
    if tempPart and tempPart.Parent then tempPart:Destroy() end
    tempPart=nil
    if tempPointPart and tempPointPart.Parent then tempPointPart:Destroy() end
    tempPointPart=nil
    if tempFolder and tempFolder.Parent then tempFolder:Destroy() end
    tempFolder=nil
end

-- picked=刚放下的点，from=上一个点；都传入时只刷新一次，不再读鼠标射线
local function updateTempLine(picked,from)
    if not RUNTIME.alive or minimized or not LINE.picking or #LINE.points<1 then
        hideTemp(); return
    end
    local P=picked
    if not P then
        local mp=UIS:GetMouseLocation()
        if mouseOverGui(mp.X,mp.Y) then hideTemp(); return end
        P=mouseWorldPoint()
    end
    if not P then hideTemp(); return end
    if not tempFolder then
        tempFolder=Instance.new("Folder")
        tempFolder.Name="BAFT_P2P_Temp"
        tempFolder.Parent=Workspace
    end
    if not tempPart or not tempPart.Parent then
        tempPart=Instance.new("Part")
        tempPart.Anchored=true tempPart.CanCollide=false tempPart.CastShadow=false
        makeNoRaycast(tempPart)
        tempPart.Material=Enum.Material.SmoothPlastic
        tempPart.Parent=tempFolder
    end
    if not tempPointPart or not tempPointPart.Parent then
        tempPointPart=Instance.new("Part")
        tempPointPart.Anchored=true tempPointPart.CanCollide=false tempPointPart.CastShadow=false
        makeNoRaycast(tempPointPart)
        tempPointPart.Material=Enum.Material.SmoothPlastic
        tempPointPart.Parent=tempFolder
    end
    local A=(from or LINE.points[#LINE.points])+CFG.offset
    local Q=P+CFG.offset
    local th=math.max(0.25,CFG.thickness)
    -- 新点标记：始终显示在鼠标命中处，表示「再点一下就添加这个点」
    local ptsz=math.max(0.8,th*1.5)
    tempPointPart.Size=Vector3.new(ptsz,ptsz,ptsz)
    tempPointPart.CFrame=CFrame.new(Q)
    tempPointPart.Color=CFG.color
    tempPointPart.Transparency=0.35
    local d=Q-A; local len=d.Magnitude
    if len<0.05 then if tempPart then tempPart.Transparency=1 end; return end
    local dir=d/len
    local back=-dir
    local up=Vector3.new(0,1,0)
    if math.abs(dir:Dot(up))>0.999 then up=Vector3.new(0,0,1) end
    local right=up:Cross(back)
    if right.Magnitude<1e-6 then right=Vector3.new(1,0,0) end
    right=right.Unit
    local realUp=back:Cross(right).Unit
    tempPart.Transparency=0.62
    tempPart.Color=CFG.color
    tempPart.Size=Vector3.new(th,th,len)
    tempPart.CFrame=CFrame.fromMatrix(A+dir*(len*0.5),right,realUp,back)
end

-- 不再逐帧 / 鼠标移动刷新预览：只在 pickAtMouse 放点后调用一次 updateTempLine
local function pickAtMouse()
    local p=mouseWorldPoint()
    if not p then setStatus("没点到任何东西"); return end
    local prev=LINE.points[#LINE.points]   -- 上一个点（第一个点时为空）
    LINE.points[#LINE.points+1]=p
    refreshPoints()
    schedulePreview()              -- 放一个点 → 幽灵预览刷新一次
    updateTempLine(p,prev)         -- 放一个点 → 点→点 预览刷新一次
    setStatus(string.format("已记录第 %d 个点 (%.1f, %.1f, %.1f)",#LINE.points,p.X,p.Y,p.Z))
end
local function setPicking(on)
    LINE.picking=on
    if on then
        if not pickConn then
            pickConn=UIS.InputBegan:Connect(function(input,gpe)
                if gpe or not LINE.picking then return end
                if gui_has_selection() then return end
                local ut=input.UserInputType
                if ut==Enum.UserInputType.MouseButton1 or ut==Enum.UserInputType.Touch then
                    local mp=UIS:GetMouseLocation()
                    if mouseOverGui(mp.X,mp.Y) then return end
                    pickAtMouse()
                end
            end)
        end
        pickBtn.Text="识别坐标 · 拾取中 ●（再点停止）"
        pickBtn.BackgroundColor3=CFG.ui.okBg; pickBtn.TextColor3=CFG.ui.ok
        setStatus("识别中：世界左键点一下记一个点（点「停止识别」退出）")
    else
        clearTempLine()
        pickBtn.Text="识别坐标（点我开始）"
        pickBtn.BackgroundColor3=T.pri; pickBtn.TextColor3=Color3.new(1,1,1)
        setStatus("已停止识别 · 已记录的点保留")
    end
end

-- ============================================================
-- 标签页2：点选方块 → 中心点（移植自 ContourFill.lua 的输入层）
-- 用 do 块限定局部变量数量（Lua 单函数 200 local 上限）
-- ============================================================
local BP_FN
do
local function bpOverGui(x,y)
    local objs={win,blockBody,sg:FindFirstChild("MiniIcon"),sg:FindFirstChild("Settings")}
    for _,o in ipairs(objs) do
        if o and o.Visible then
            local ap,szo=o.AbsolutePosition,o.AbsoluteSize
            if ap and szo and x>=ap.X and x<=ap.X+szo.X and y>=ap.Y and y<=ap.Y+szo.Y then return true end
        end
    end
    return false
end

-- 方块白名单射线参数：只命中 workspace.Blocks 里的零件，预览/水面/特效自动排除
local bpRayParams=nil
local function bpGetRayParams()
    if not bpRayParams then
        local ok,p=pcall(function() return RaycastParams.new() end)
        if ok and p then
            bpRayParams=p
            local root=getBlockRoot()
            if root then
                pcall(function() bpRayParams.FilterType=Enum.RaycastFilterType.Include end)
                pcall(function() bpRayParams.FilterType=Enum.RaycastFilterType.Whitelist end)
                pcall(function() bpRayParams.FilterDescendantsInstances={root} end)
            end
        end
    end
    return bpRayParams
end

local function blockPartAt(pos)
    local cam=Workspace.CurrentCamera
    if not cam or not pos then return nil end
    local ok,ray=pcall(function() return cam:ViewportPointToRay(pos.X,pos.Y) end)
    if ok and ray then
        local hit
        local ok2=pcall(function() hit=Workspace:Raycast(ray.Origin,ray.Direction*5000,bpGetRayParams()) end)
        if ok2 and hit and hit.Instance then return hit.Instance end
    end
    local ok3,mouseTarget=pcall(function() return LP:GetMouse().Target end)
    if ok3 and mouseTarget and mouseTarget.Parent then return mouseTarget end
    return nil
end

local function bpRebuildMap()
    BLOCK_PICK.map={}
    for i,m in ipairs(BLOCK_PICK.models) do BLOCK_PICK.map[m]=i end
end

-- 点一个方块：已选则取消，未选则取中心记为一点
local function bpToggleBlock(model)
    if not model then setStatus("光标下没有你的方块"); return end
    local idx=BLOCK_PICK.map[model]
    if idx then
        table.remove(BLOCK_PICK.points,idx)
        table.remove(BLOCK_PICK.models,idx)
        bpRebuildMap()
        setStatus(string.format("取消方块 %s → 剩 %d 个方块点",model.Name,#BLOCK_PICK.points))
    else
        local p=blockCenterPoint(model)
        if not p then setStatus("这个方块没有中心点"); return end
        BLOCK_PICK.points[#BLOCK_PICK.points+1]=p
        BLOCK_PICK.models[#BLOCK_PICK.models+1]=model
        BLOCK_PICK.map[model]=#BLOCK_PICK.models
        setStatus(string.format("方块 %s → 点 (%0.1f, %0.1f, %0.1f) · 共 %d 点",
            model.Name,p.X,p.Y,p.Z,#BLOCK_PICK.points))
    end
    refreshPoints()
    schedulePreview()               -- 放一个方块 → 幽灵预览刷新一次
    CFG.toolkit.sel.sync("block",BLOCK_PICK.models,CFG.toolkit.sel.color)  -- v2.7 高亮同步
end

-- v2.7 框选批量加入：框内方块取中心记为点，已选的跳过（挂表上，避免主 chunk local 溢出）
BLOCK_PICK.addBlocks=function(list)
    local added=0
    for _,m in ipairs(list or {}) do
        if m and not BLOCK_PICK.map[m] then
            local p=blockCenterPoint(m)
            if p then
                BLOCK_PICK.points[#BLOCK_PICK.points+1]=p
                BLOCK_PICK.models[#BLOCK_PICK.models+1]=m
                BLOCK_PICK.map[m]=#BLOCK_PICK.models
                added=added+1
            end
        end
    end
    if added>0 then
        refreshPoints(); schedulePreview()
        setStatus(string.format("框选加入 %d 个方块 → 共 %d 点",added,#BLOCK_PICK.points))
    else
        setStatus("框选：框内没有新增方块")
    end
    CFG.toolkit.sel.sync("block",BLOCK_PICK.models,CFG.toolkit.sel.color)
end

local function bpClearHover()
    if BLOCK_PICK.hover then
        pcall(function() BLOCK_PICK.hover.Adornee=nil end)
    end
end

local function bpUpdateHover(pos)
    if not BLOCK_PICK.active then bpClearHover(); return end
    local model=resolveBlock(blockPartAt(pos))
    if model and not BLOCK_PICK.map[model] then
        if not BLOCK_PICK.hover then
            local ok,h=pcall(function()
                local b=Instance.new("SelectionBox")
                b.Name="BAFT_P2P_BlockHover"
                b.Color3=CFG.color
                b.SurfaceColor3=CFG.color
                b.SurfaceTransparency=1
                b.LineThickness=0.05
                b.Parent=Workspace
                return b
            end)
            if ok then BLOCK_PICK.hover=h end
        end
        if BLOCK_PICK.hover then pcall(function() BLOCK_PICK.hover.Adornee=model end) end
    else
        bpClearHover()
    end
end

local function setBlockPicking(on)
    BLOCK_PICK.active=on
    if on then
        if not BLOCK_PICK.conn then
            BLOCK_PICK.conn=UIS.InputBegan:Connect(function(input,gpe)
                if gpe or not BLOCK_PICK.active then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                local mp=UIS:GetMouseLocation()
                if bpOverGui(mp.X,mp.Y) then return end
                BLOCK_PICK.downPos=mp
                BLOCK_PICK.downPart=resolveBlock(blockPartAt(mp))
                CFG.toolkit.sel.press(mp.X,mp.Y)   -- v2.7 长按框选起点
            end)
            BLOCK_PICK.connEnd=UIS.InputEnded:Connect(function(input,gpe)
                if gpe or not BLOCK_PICK.active then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                if not BLOCK_PICK.downPos then return end
                local mp=UIS:GetMouseLocation()
                local boxed,picked=CFG.toolkit.sel.feedEnd("block",mp.X,mp.Y)  -- v2.7 框选提交
                if boxed then
                    BLOCK_PICK.downPos=nil
                    BLOCK_PICK.addBlocks(picked)
                    return
                end
                local moved=(mp-BLOCK_PICK.downPos).Magnitude>12
                BLOCK_PICK.downPos=nil
                if moved or bpOverGui(mp.X,mp.Y) then return end  -- 拖镜头 / 点面板：不算选方块
                local model=BLOCK_PICK.downPart or resolveBlock(blockPartAt(mp))
                bpToggleBlock(model)
            end)
            BLOCK_PICK.connMove=UIS.InputChanged:Connect(function(input,gpe)
                if gpe or not BLOCK_PICK.active then return end
                if input.UserInputType~=Enum.UserInputType.MouseMovement then return end
                local mp=UIS:GetMouseLocation()
                if CFG.toolkit.sel.feedMove("block",mp.X,mp.Y) then return end  -- v2.7 框选更新
                local now=os.clock()
                if now-(BLOCK_PICK.lastHover or 0)>0.04 and not bpOverGui(mp.X,mp.Y) then
                    BLOCK_PICK.lastHover=now
                    bpUpdateHover(mp)
                end
            end)
        end
        BP_UI.pickBtn.Text="点选方块 · 进行中 ●（再点停止）"
        BP_UI.pickBtn.BackgroundColor3=CFG.ui.okBg; BP_UI.pickBtn.TextColor3=CFG.ui.ok
        setStatus("点方块取中心为点；再点同一个方块取消；点「停止点选」退出")
    else
        bpClearHover()
        CFG.toolkit.sel.hideBox()   -- v2.7 关闭选块模式 → 框选同步关闭（已选高亮保留）
        BP_UI.pickBtn.Text="点选方块（点我开始）"
        BP_UI.pickBtn.BackgroundColor3=T.pri; BP_UI.pickBtn.TextColor3=Color3.new(1,1,1)
        setStatus("已停止点选 · 方块点保留")
    end
end

-- v3.9：几何计算器「点对点任意体」直接复用两套拾取与刷新，不新增射线通道
CFG.toolkit.pathApi.setWorldPicking=setPicking
CFG.toolkit.pathApi.setBlockPicking=setBlockPicking
CFG.toolkit.pathApi.refresh=refreshPoints

-- 切换标签页（切走时自动停掉拾取，避免两个页的射线打架）
local function switchTab(which)
    local tabTools=CFG.toolkit.tab
    local toolBody=CFG.toolkit.body
    activeTab=which
    local isHome=(which=="home")
    local isBlock=(which=="block")
    local isTools=(which=="tools")
    local isCombo=(which=="combo")
    CFG.ui.homeBody.Visible=isHome
    body.Visible=(which=="build")
    blockBody.Visible=isBlock
    toolBody.Visible=isTools
    if CFG.toolkit.comboBody then CFG.toolkit.comboBody.Visible=isCombo end
    CFG.ui.tabStyle(tabHome,isHome)
    CFG.ui.tabStyle(tabBuild,which=="build")
    CFG.ui.tabStyle(tabBlock,isBlock)
    CFG.ui.tabStyle(tabTools,isTools)
    if CFG.toolkit.comboTab then CFG.ui.tabStyle(CFG.toolkit.comboTab,isCombo) end
    -- 离开建造页停坐标拾取；离开方块页停方块点选；离开工具结合版收起手柄
    if which~="build" and LINE.picking then setPicking(false) end
    if which~="block" and BLOCK_PICK.active then setBlockPicking(false) end
    if CFG.toolkit.geometry then
        CFG.toolkit.geometry.pathPicking=false
        if CFG.toolkit.geometry.refreshPathInfo then pcall(CFG.toolkit.geometry.refreshPathInfo) end
    end
    if which~="combo" and CFG.toolkit.combo and CFG.toolkit.combo.onLeave then
        pcall(CFG.toolkit.combo.onLeave)
    end
    local msg=(isHome and "主页 · 选择功能页或快捷入口")
        or (isTools and "工具栏 · 基础页面（暂无具体工具）")
        or (isCombo and "工具结合版 · 点「点选方块」→ 四周移动手柄")
        or (isBlock and "方块选定点对点 · 点「点选方块」开始")
        or "建造 · 点「识别坐标」开始记点"
    setStatus(msg)
    schedulePreview()
end
BP_FN={setBlockPicking=setBlockPicking,switchTab=switchTab,bpToggleBlock=bpToggleBlock}
end -- do

-- ============================================================
-- 按钮绑定（MouseButton1Click + InputBegan 双保险）
-- ============================================================
local function bind(btn,fn)
    local last=-1
    local function once()
        local now=os.clock()
        if last>=0 and now-last<0.2 then return end
        last=now
        pcall(fn)
    end
    btn.MouseButton1Click:Connect(once)
    btn.InputBegan:Connect(function(inp,processed)
        if processed then return end
        if inp.UserInputType==Enum.UserInputType.MouseButton1 then once() end
    end)
    return once
end

-- ============================================================
-- 标签页5 · 工具结合版（v3.0 新增）
-- 核心：点击方块 → 四周移动手柄（移植 TrowelTool 的「隐形代理 Part + Handles」架构）
-- 集成 7 个原版工具的核心数据：
--   TrowelTool  → OperationRF(models, startCF, endCF, Mode)  Move/Clone/Mirror
--   ScalingTool → RF(model, Size, CFrame)
--   PaintingTool→ RF({{Model, Color3}, ...})
--   DeleteTool  → RF(model)
--   PropertiesTool → SetPropertieRF(Name, models)
--   BindTool    → ControllerId / 标签 读取（数据速览）
--   BuildingTool → 网格吸附 roundVectorToBase / 法线方向
-- 全部状态挂 CFG.toolkit.combo；独立 do 块，不新增顶层 local。
-- ============================================================
do
CFG.toolkit.combo={}
;(function()
local K=CFG.toolkit.combo
local body=CFG.toolkit.comboBody
local CS=game:GetService("CollectionService")

-- ---------- 前置声明（避免 Lua 200 顶层 local 限制） ----------
local destroyHandles,clearHover,refreshUI,rebuildProxy,updateHandles,commitOperation

-- ---------- 状态 ----------
K.models={}          -- 选中的方块 Model 列表
K.map={}             -- Model -> ComboSB 标记（含 Created 属性，供 Clone 排序）
K.active=false       -- 点选模式
K.mode="Move"        -- Move / Clone / Mirror
K.grid=1             -- 网格步长
K.snap=true          -- 是否吸附
K.fourDir=true       -- 四周(4向) / 六向(6向)
K.handles=nil        -- Handles 实例
K.proxy=nil          -- 隐形代理 Part
K.hover=nil          -- 悬停 SelectionBox
K.startCF=nil
K.startSize=nil
K.drag=false
K.lastOp=nil
K.undoStack={}
K.logLines={}

local PRESETS={
    {name="白",c=Color3.fromRGB(255,255,255)},
    {name="红",c=Color3.fromRGB(239,68,68)},
    {name="橙",c=Color3.fromRGB(251,146,60)},
    {name="黄",c=Color3.fromRGB(250,204,21)},
    {name="绿",c=Color3.fromRGB(34,197,94)},
    {name="青",c=Color3.fromRGB(34,211,238)},
    {name="蓝",c=Color3.fromRGB(59,130,246)},
    {name="紫",c=Color3.fromRGB(168,85,247)},
    {name="粉",c=Color3.fromRGB(236,72,153)},
    {name="黑",c=Color3.fromRGB(17,24,39)},
}

-- ---------- 通用小工具 ----------
local function log(msg,kind)
    K.logLines[#K.logLines+1]=string.format("[%s] %s%s",os.date("%H:%M:%S"),msg,kind and (" · "..kind) or "")
    while #K.logLines>50 do table.remove(K.logLines,1) end
    if K.logBox then K.logBox.Text=table.concat(K.logLines,"\n") end
end
K.log=log

-- Roblox 的 CFrame 没有 .R00 成员，必须用 :components() 取旋转矩阵
local function cfComp(c)
    if c then
        local ok,x,y,z,r00,r01,r02,r10,r11,r12,r20,r21,r22=pcall(function() return c:components() end)
        if ok and type(r00)=="number" then return r00,r01,r02,r10,r11,r12,r20,r21,r22 end
    end
    return 1,0,0,0,1,0,0,0,1
end
K.cfComp=cfComp

local function overGui(x,y)
    if activeTab~="combo" then return true end
    local objs={body,win,sg:FindFirstChild("MiniIcon"),sg:FindFirstChild("Settings")}
    for _,o in ipairs(objs) do
        if o and o.Visible then
            local ap,sz=o.AbsolutePosition,o.AbsoluteSize
            if ap and sz and x>=ap.X and x<=ap.X+sz.X and y>=ap.Y and y<=ap.Y+sz.Y then return true end
        end
    end
    return false
end
K.overGui=overGui

local function getToolRF(toolName,rfName)
    local tool=equipTool(toolName)
    if not tool then return nil end
    local rf=tool:FindFirstChild(rfName or "RF")
    if rf and rf:IsA("RemoteFunction") then return rf end
    return nil
end

local rayParams=nil
local function getRayParams()
    if not rayParams then
        local ok,p=pcall(RaycastParams.new)
        if ok and p then
            rayParams=p
            local root=getBlockRoot()
            if root then
                pcall(function() p.FilterType=Enum.RaycastFilterType.Include end)
                pcall(function() p.FilterType=Enum.RaycastFilterType.Whitelist end)
                pcall(function() p.FilterDescendantsInstances={root} end)
            end
        end
    end
    return rayParams
end

local function partAt(pos)
    local cam=Workspace.CurrentCamera
    if not cam or not pos then return nil end
    local ok,ray=pcall(function() return cam:ViewportPointToRay(pos.X,pos.Y) end)
    if ok and ray then
        local hit
        local ok2=pcall(function() hit=Workspace:Raycast(ray.Origin,ray.Direction*5000,getRayParams()) end)
        if ok2 and hit and hit.Instance then return hit.Instance end
    end
    local ok3,mt=pcall(function() return LP:GetMouse().Target end)
    if ok3 and mt and mt.Parent then return mt end
    return nil
end

-- ---------- 选择管理 ----------
local function isSelected(m) return m and K.map[m]~=nil end

local function addSelection(m)
    if not m or isSelected(m) or not m.PrimaryPart then return false end
    local ok,sb=pcall(function()
        local b=Instance.new("SelectionBox")
        b.Name="ComboSB"
        b.SurfaceTransparency=0.5
        b.Color3=Color3.fromRGB(13,105,172)
        b.LineThickness=0.06
        b.Parent=m
        b.Adornee=m
        b:SetAttribute("Created",tick())
        return b
    end)
    if ok and sb then
        K.map[m]=sb
        K.models[#K.models+1]=m
        return true
    end
    return false
end
K.addSelection=addSelection

local function removeSelection(m)
    local sb=K.map[m]
    if sb then pcall(function() sb:Destroy() end); K.map[m]=nil end
    for i,v in ipairs(K.models) do if v==m then table.remove(K.models,i); break end end
end

clearHover=function()
    if K.hover then pcall(function() K.hover.Adornee=nil end) end
end

local function updateHover(pos)
    if not K.active then clearHover(); return end
    local m=resolveBlock(partAt(pos))
    if m and not isSelected(m) then
        if not K.hover then
            local ok,h=pcall(function()
                local b=Instance.new("SelectionBox")
                b.Name="BAFT_Combo_Hover"
                b.Color3=CFG.color
                b.SurfaceColor3=CFG.color
                b.SurfaceTransparency=1
                b.LineThickness=0.05
                b.Parent=Workspace
                return b
            end)
            if ok then K.hover=h end
        end
        if K.hover then pcall(function() K.hover.Adornee=m end) end
    else
        clearHover()
    end
end

-- ---------- 包围盒 / 代理 Part / Handles（TrowelTool 核心） ----------
local function computeBounds(models)
    if #models==0 then return nil end
    local anchor=models[#models]
    local pp=anchor and anchor.PrimaryPart
    if not pp then return nil end
    local rot=pp.CFrame-pp.Position
    local minx,miny,minz=math.huge,math.huge,math.huge
    local maxx,maxy,maxz=-math.huge,-math.huge,-math.huge
    for _,m in ipairs(models) do
        local p=m.PrimaryPart
        if p and p.Parent then
            local c=rot:toObjectSpace(p.CFrame)
            local sx,sy,sz=p.Size.X,p.Size.Y,p.Size.Z
            local x,y,z,r00,r01,r02,r10,r11,r12,r20,r21,r22=c:components()
            local ex=0.5*(math.abs(r00)*sx+math.abs(r01)*sy+math.abs(r02)*sz)
            local ey=0.5*(math.abs(r10)*sx+math.abs(r11)*sy+math.abs(r12)*sz)
            local ez=0.5*(math.abs(r20)*sx+math.abs(r21)*sy+math.abs(r22)*sz)
            minx=math.min(minx,x-ex); maxx=math.max(maxx,x+ex)
            miny=math.min(miny,y-ey); maxy=math.max(maxy,y+ey)
            minz=math.min(minz,z-ez); maxz=math.max(maxz,z+ez)
        end
    end
    if minx==math.huge then return nil end
    local center=rot*CFrame.new((minx+maxx)/2,(miny+maxy)/2,(minz+maxz)/2)
    local size=Vector3.new(maxx-minx,maxy-miny,maxz-minz)
    return center,size
end
K.computeBounds=computeBounds

rebuildProxy=function()
    local cf,size=computeBounds(K.models)
    if not cf then return false end
    if not K.proxy or not K.proxy.Parent then
        local ok,p=pcall(function()
            local p=Instance.new("Part")
            p.Name="BAFT_Combo_BoundingBox"
            p.Anchored=true
            p.CanCollide=false
            p.CanTouch=false
            p.CanQuery=false
            p.Transparency=1
            p.Size=Vector3.new()
            p.Parent=Workspace
            local sb=Instance.new("SelectionBox")
            sb.Name="Outline"
            sb.LineThickness=0.002
            sb.Adornee=p
            sb.Parent=p
            return p
        end)
        if ok and p then K.proxy=p else return false end
    end
    K.proxy.Size=size
    K.proxy.CFrame=cf
    local sb=K.proxy:FindFirstChild("Outline")
    if sb then
        local col=K.mode=="Clone" and Color3.fromRGB(20,255,169)
            or (K.mode=="Mirror" and Color3.fromRGB(248,37,255) or Color3.fromRGB(13,105,172))
        pcall(function() sb.Color3=col end)
    end
    pcall(function() LP:GetMouse().TargetFilter=K.proxy end)
    return true
end
K.rebuildProxy=rebuildProxy

local function faceSet()
    if K.fourDir then
        return Faces.new(Enum.NormalId.Right,Enum.NormalId.Left,Enum.NormalId.Front,Enum.NormalId.Back)
    end
    return Faces.new(Enum.NormalId.Right,Enum.NormalId.Left,Enum.NormalId.Front,
                     Enum.NormalId.Back,Enum.NormalId.Top,Enum.NormalId.Bottom)
end

updateHandles=function()
    if #K.models==0 then destroyHandles(); return end
    if not K.proxy and not rebuildProxy() then return end
    if not K.handles then
        local ok,h=pcall(function()
            local h=Instance.new("Handles")
            h.Name="BAFT_Combo_MoveHandle"
            h.Adornee=K.proxy
            h.Style=Enum.HandlesStyle.Movement
            h.Faces=faceSet()
            h.Color3=K.mode=="Clone" and Color3.fromRGB(20,255,169)
                or (K.mode=="Mirror" and Color3.fromRGB(248,37,255) or Color3.fromRGB(13,105,172))
            h.Parent=LP:FindFirstChild("PlayerGui") or PG
            return h
        end)
        if not (ok and h) then return end
        K.handles=h
        pcall(function()
            h.MouseButton1Down:Connect(function(face)
                if not K.proxy then return end
                K.drag=true
                K.startCF=K.proxy.CFrame
                K.startSize=K.proxy.Size
                K.dragFace=face
                pcall(function() h.Faces=Faces.new(face) end)  -- 只保留点中的那一个方向
                CFG.toolkit.sel.clear("combo")
                log("拖拽手柄 · "..tostring(face))
            end)
            h.MouseDrag:Connect(function(face,d)
                if not K.drag or not K.proxy or not K.startCF then return end
                local s=tonumber(K.grid) or 1
                if K.snap and s>0 then d=math.floor(d/s+0.5)*s end  -- 网格吸附（最近值）
                local o=Vector3.zero
                if face==Enum.NormalId.Right then o=Vector3.new(d,0,0)
                elseif face==Enum.NormalId.Left then o=Vector3.new(-d,0,0)
                elseif face==Enum.NormalId.Top then o=Vector3.new(0,d,0)
                elseif face==Enum.NormalId.Bottom then o=Vector3.new(0,-d,0)
                elseif face==Enum.NormalId.Back then o=Vector3.new(0,0,d)
                elseif face==Enum.NormalId.Front then o=Vector3.new(0,0,-d) end
                local cf=K.startCF*CFrame.new(o)
                -- v3.1 增强钩子：智能吸附 / 镜像平面预览（返回覆盖后的 CFrame）
                if K.onDrag then local ncf=K.onDrag(cf,face,d); if ncf then cf=ncf end end
                if K.mode=="Mirror" then return end  -- 镜像只预览平面，不移动代理
                K.proxy.CFrame=cf
                if K.posLbl then
                    local dt=cf.Position-K.startCF.Position
                    local dist=math.sqrt(dt.X*dt.X+dt.Y*dt.Y+dt.Z*dt.Z)
                    local st=math.abs(tonumber(K.grid) or 1); if st<=0 then st=1 end
                    K.posLbl.Text=string.format("目标 (%.1f,%.1f,%.1f) · Δ(%.1f,%.1f,%.1f) · %.1f格",
                        cf.Position.X,cf.Position.Y,cf.Position.Z,dt.X,dt.Y,dt.Z,dist/st)
                end
            end)
            h.MouseButton1Up:Connect(function(face)
                if not K.drag then return end
                K.drag=false
                pcall(function() h.Faces=faceSet() end)
                local startCF=K.startCF or (K.proxy and K.proxy.CFrame)
                local endCF=K.proxy and K.proxy.CFrame or startCF
                if startCF==endCF and K.mode~="Mirror" then
                    log("无位移，已忽略"); return
                end
                if K.mode=="Mirror" then
                    local sz=K.startSize or Vector3.new(1,1,1)
                    local half=Vector3.new(0,0,sz.Z/2)
                    if face==Enum.NormalId.Right or face==Enum.NormalId.Left then half=Vector3.new(sz.X/2,0,0)
                    elseif face==Enum.NormalId.Top or face==Enum.NormalId.Bottom then half=Vector3.new(0,sz.Y/2,0) end
                    endCF=CFrame.new((startCF*CFrame.new(half)).p,startCF.p)
                end
                -- v3.1 拖拽结束钩子（可修正最终 CFrame）
                if K.onDragEnd then local a,b=K.onDragEnd(startCF,endCF,face); if a then startCF=a end; if b then endCF=b end end
                commitOperation(startCF,endCF,K.mode)
            end)
        end)
    end
    pcall(function()
        K.handles.Adornee=K.proxy
        K.handles.Visible=true
        K.handles.Style=Enum.HandlesStyle.Movement
        K.handles.Faces=faceSet()
        K.handles.Color3=K.mode=="Clone" and Color3.fromRGB(20,255,169)
            or (K.mode=="Mirror" and Color3.fromRGB(248,37,255) or Color3.fromRGB(13,105,172))
    end)
end
K.updateHandles=updateHandles

destroyHandles=function()
    if K.handles then pcall(function() K.handles:Destroy() end); K.handles=nil end
    if K.proxy then pcall(function() K.proxy:Destroy() end); K.proxy=nil end
    pcall(function() LP:GetMouse().TargetFilter=nil end)
end
K.destroyHandles=destroyHandles

local function clearSelection()
    for m,sb in pairs(K.map) do pcall(function() sb:Destroy() end) end
    K.map={}
    K.models={}
    CFG.toolkit.sel.clear("combo")
    destroyHandles()
    clearHover()
    refreshUI()
end
K.clearSelection=clearSelection

-- ---------- 服务端提交（TrowelTool.OperationRF） ----------
commitOperation=function(startCF,endCF,mode)
    local models={}
    for _,m in ipairs(K.models) do if m and m.Parent then models[#models+1]=m end end
    if #models==0 then setStatus("没有可操作的方块"); return end
    local rf=getTrowelRF()
    if not rf then
        setStatus("找不到 TrowelTool.OperationRF（请先装备抹子）")
        log("OperationRF 缺失","失败")
        return
    end
    if mode=="Clone" then  -- 与原版一致：Clone 按选中时间倒序
        table.sort(models,function(a,b)
            local sa=a:FindFirstChild("ComboSB"); local sb=b:FindFirstChild("ComboSB")
            return (sa and sa:GetAttribute("Created") or 0)>(sb and sb:GetAttribute("Created") or 0)
        end)
    end
    destroyHandles()  -- 原版：调用服务端前销毁手柄
    local ok,res=pcall(function() return rf:InvokeServer(models,startCF,endCF,mode) end)
    if not ok then
        log("OperationRF 失败: "..tostring(res),"失败")
        setStatus("操作失败："..tostring(res))
        task.spawn(function() task.wait(0.3); if RUNTIME.alive and activeTab=="combo" then rebuildProxy(); updateHandles() end end)
        return
    end
    K.lastOp={models=models,startCF=startCF,endCF=endCF,mode=mode}
    if type(res)=="table" then K.lastOp.created=res end  -- v3.1: Clone 副本用于增强撤销
    K.undoStack[#K.undoStack+1]=K.lastOp
    local dx=endCF.Position.X-startCF.Position.X
    local dy=endCF.Position.Y-startCF.Position.Y
    local dz=endCF.Position.Z-startCF.Position.Z
    log(string.format("%s 完成 · %d 块 · Δ(%.1f,%.1f,%.1f)",mode,#models,dx,dy,dz),"成功")
    setStatus(string.format("工具结合版 · %s 完成（%d 块）",mode,#models))
    if mode=="Clone" and type(res)=="table" then
        clearSelection()
        for _,m in ipairs(res) do
            local valid=false
            pcall(function() local _,_,v=GetBlockInfo(m,LP); valid=v end)
            if valid then addSelection(m) end
        end
        CFG.toolkit.sel.sync("combo",K.models,Color3.fromRGB(13,105,172))
    end
    task.spawn(function()
        task.wait(0.35)
        if RUNTIME.alive and activeTab=="combo" then
            rebuildProxy(); updateHandles(); refreshUI()
        end
    end)
    refreshUI()
end
K.commitOperation=commitOperation

-- ---------- 快捷微移（网格步长） ----------
K.nudge=function(axis,sign)
    local m=K.models[#K.models]
    if not m or not m.PrimaryPart then setStatus("请先点选方块"); return end
    local step=math.abs(tonumber(K.grid) or 1)
    if step<=0 then step=1 end
    local d=Vector3.new(0,0,0)
    if axis=="X" then d=Vector3.new(step*sign,0,0)
    elseif axis=="Y" then d=Vector3.new(0,step*sign,0)
    else d=Vector3.new(0,0,step*sign) end
    local cf=m.PrimaryPart.CFrame
    commitOperation(cf,cf+d,"Move")
end

-- ---------- 撤销上一批（v3.1：Move/Rotate/Mirror 反向；Clone 删除副本） ----------
K.undo=function()
    local op=K.undoStack[#K.undoStack]
    if not op then setStatus("没有可撤销的操作"); return end
    table.remove(K.undoStack)
    if op.mode=="Clone" and op.created and #op.created>0 then
        local drf=getToolRF("DeleteTool")
        if not drf then setStatus("找不到 DeleteTool.RF，无法撤销克隆"); return end
        local n=0
        for _,m in ipairs(op.created) do
            if m and m.Parent then
                local ok=pcall(function() drf:InvokeServer(m) end)
                if ok then pcall(function() m:Destroy() end); n=n+1 end
            end
        end
        for _,m in ipairs(op.created) do if m then removeSelection(m) end end
        log("已撤销克隆 · 删除 "..n.." 个副本","成功")
        setStatus("已撤销克隆 · 删除 "..n.." 个副本")
    else
        local rf=getTrowelRF()
        if not rf then setStatus("找不到 OperationRF"); return end
        local ok,res=pcall(function() return rf:InvokeServer(op.models,op.endCF,op.startCF,"Move") end)
        if ok then
            log("已撤销上一批 "..op.mode.." · "..#op.models.." 块","成功")
            setStatus("已撤销上一批 "..op.mode.." 操作")
        else
            log("撤销失败: "..tostring(res),"失败")
        end
    end
    task.spawn(function() task.wait(0.35); if RUNTIME.alive and activeTab=="combo" then rebuildProxy(); updateHandles(); refreshUI() end end)
end

-- ---------- 缩放 / 上色 / 删除 / 属性（其余 4 个工具） ----------
K.applyScale=function()
    local m=K.models[#K.models]
    if not m or not m.PrimaryPart then setStatus("请先点选一个方块"); return end
    local pp=m.PrimaryPart
    local x=tonumber(K.szX and K.szX.Text) or pp.Size.X
    local y=tonumber(K.szY and K.szY.Text) or pp.Size.Y
    local z=tonumber(K.szZ and K.szZ.Text) or pp.Size.Z
    local size=Vector3.new(math.max(0.05,x),math.max(0.05,y),math.max(0.05,z))
    local cf=pp.CFrame
    local rf=getRF("ScalingTool")
    if not rf then setStatus("找不到 ScalingTool.RF"); return end
    local ok,a,b=pcall(function() return rf:InvokeServer(m,size,cf) end)
    if ok and a and b then
        pcall(function() pp.Size=a; pp.CFrame=b end)
        log(string.format("缩放完成 · %.2f × %.2f × %.2f",a.X,a.Y,a.Z),"成功")
        setStatus("缩放已提交 ScalingTool.RF")
    else
        log("缩放失败: "..tostring(ok and b or a),"失败")
    end
    task.spawn(function() task.wait(0.35); if RUNTIME.alive and activeTab=="combo" then rebuildProxy(); updateHandles(); refreshUI() end end)
end

K.applyColor=function(color)
    if #K.models==0 then setStatus("请先点选方块"); return end
    local rf=getRF("PaintingTool")
    if not rf then setStatus("找不到 PaintingTool.RF"); return end
    local payload={}
    for _,m in ipairs(K.models) do if m and m.Parent then payload[#payload+1]={m,color} end end
    if #payload==0 then return end
    local ok,res=pcall(function() return rf:InvokeServer(payload) end)
    if ok then
        log(string.format("上色完成 · %d 块 · RGB(%d,%d,%d)",#payload,
            math.floor(color.R*255),math.floor(color.G*255),math.floor(color.B*255)),"成功")
        setStatus("颜色已提交 PaintingTool.RF")
    else
        log("上色失败: "..tostring(res),"失败")
    end
end

K.deleteSelected=function()
    if #K.models==0 then setStatus("请先点选方块"); return end
    local rf=getRF("DeleteTool")
    if not rf then setStatus("找不到 DeleteTool.RF"); return end
    local n=0
    for _,m in ipairs(K.models) do
        if m and m.Parent then
            local ok=pcall(function() rf:InvokeServer(m) end)
            if ok then pcall(function() m:Destroy() end); n=n+1 end
        end
    end
    clearSelection()
    log("已删除 "..n.." 块","成功")
    setStatus("已删除 "..n.." 个方块")
end

K.applyProperty=function()
    local name=K.propName and K.propName.Text or ""
    name=name:gsub("%s+","")
    if name=="" then setStatus("请输入属性名"); return end
    local rf=getToolRF("PropertiesTool","SetPropertieRF")
    if not rf then setStatus("找不到 PropertiesTool.SetPropertieRF"); return end
    local models={}
    for _,m in ipairs(K.models) do if m and m.Parent then models[#models+1]=m end end
    if #models==0 then setStatus("请先点选方块"); return end
    local ok,res=pcall(function() return rf:InvokeServer(name,models) end)
    if ok then
        log("属性 ["..name.."] 已切换 · "..#models.." 块","成功")
        setStatus("已提交属性："..name)
    else
        log("属性设置失败: "..tostring(res),"失败")
    end
end

K.refreshProps=function()
    if not K.propList then return end
    local ok,mod=pcall(function() return require(RS.Scripts.GetAllSelectedProperties) end)
    if not ok or type(mod)~="function" then
        K.propList.Text="（GetAllSelectedProperties 不可用）"
        return
    end
    local models={}
    for _,m in ipairs(K.models) do if m and m.Parent then models[#models+1]=m end end
    local ok2,props=pcall(function() return mod(models) end)
    if not ok2 or type(props)~="table" then
        K.propList.Text="（读取属性失败）"
        return
    end
    local lines={}
    for _,p in pairs(props) do
        if type(p)=="table" then lines[#lines+1]=tostring(p.Name or p.name or "?").." : "..tostring(p.ValueType or p.Value or "")
        else lines[#lines+1]=tostring(p) end
    end
    table.sort(lines)
    K.propList.Text=#lines>0 and table.concat(lines,"\n") or "（无属性）"
end

-- ---------- 点选输入 ----------
local setActive
setActive=function(on)
    K.active=on
    if on then
        if not K.connBegan then
            K.connBegan=UIS.InputBegan:Connect(function(input,gpe)
                if gpe or not K.active or activeTab~="combo" then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                local mp=UIS:GetMouseLocation()
                if overGui(mp.X,mp.Y) then return end
                K.downPos=mp
                K.downModel=resolveBlock(partAt(mp))
                CFG.toolkit.sel.press(mp.X,mp.Y)
            end)
            K.connEnded=UIS.InputEnded:Connect(function(input,gpe)
                if gpe or not K.active or activeTab~="combo" then return end
                local ut=input.UserInputType
                if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
                if not K.downPos then return end
                local mp=UIS:GetMouseLocation()
                local boxed,picked=CFG.toolkit.sel.feedEnd("combo",mp.X,mp.Y)
                if boxed then
                    K.downPos=nil
                    for _,m in ipairs(picked or {}) do addSelection(m) end
                    CFG.toolkit.sel.sync("combo",K.models,Color3.fromRGB(13,105,172))
                    rebuildProxy(); updateHandles(); refreshUI()
                    log("框选加入 · 共 "..#K.models.." 块")
                    return
                end
                local moved=(mp-K.downPos).Magnitude>12
                K.downPos=nil
                if moved or overGui(mp.X,mp.Y) then return end
                local m=K.downModel or resolveBlock(partAt(mp))
                if not m then return end
                -- v3.1 点选钩子：路径取点等增强可先消费这次点击
                if K.onPick and K.onPick(m,mp) then return end
                local shift=UIS:IsKeyDown(Enum.KeyCode.LeftShift) or UIS:IsKeyDown(Enum.KeyCode.RightShift)
                if shift then
                    if isSelected(m) then removeSelection(m) else addSelection(m) end
                else
                    local only=(isSelected(m) and #K.models==1)
                    clearSelection()
                    if not only then addSelection(m) end
                end
                CFG.toolkit.sel.sync("combo",K.models,Color3.fromRGB(13,105,172))
                rebuildProxy(); updateHandles(); refreshUI()
                log("选中 "..m.Name.." · 共 "..#K.models.." 块")
            end)
            K.connMoved=UIS.InputChanged:Connect(function(input,gpe)
                if gpe or not K.active or activeTab~="combo" then return end
                if input.UserInputType~=Enum.UserInputType.MouseMovement then return end
                local mp=UIS:GetMouseLocation()
                if CFG.toolkit.sel.feedMove("combo",mp.X,mp.Y) then return end
                local now=os.clock()
                if now-(K.lastHover or 0)>0.04 and not overGui(mp.X,mp.Y) then
                    K.lastHover=now; updateHover(mp)
                end
            end)
        end
        K.pickBtn.Text="点选方块 · 进行中 ●（再点停止）"
        K.pickBtn.BackgroundColor3=CFG.ui.okBg
        K.pickBtn.TextColor3=CFG.ui.ok
        setStatus("点方块选中 → 四周出现移动手柄；Shift 多选 / 拖拽框选")
    else
        clearHover()
        CFG.toolkit.sel.hideBox()
        K.pickBtn.Text="① 点选方块（开始）"
        K.pickBtn.BackgroundColor3=T.pri
        K.pickBtn.TextColor3=Color3.new(1,1,1)
        setStatus("已停止点选 · 选中方块与手柄保留")
    end
end
K.setActive=setActive
K.stop=function() if K.active then setActive(false) end end
K.onLeave=function()
    if K.active then setActive(false) end
    destroyHandles()
    clearHover()
    CFG.toolkit.sel.hideBox()
end

-- ---------- UI 刷新（核心数据速览 / Payload 预览） ----------
refreshUI=function()
    if K.selLbl then
        local m=K.models[#K.models]
        K.selLbl.Text=string.format("已选 %d 块 · 主: %s",#K.models,m and m.Name or "—")
    end
    if K.showBtn then K.showBtn.Text=K.handles and "隐藏手柄" or "显示手柄" end
    if K.posLbl then
        local p=K.proxy and K.proxy.CFrame.Position
            or (K.models[#K.models] and K.models[#K.models].PrimaryPart and K.models[#K.models].PrimaryPart.CFrame.Position)
        K.posLbl.Text=p and string.format("中心: (%.1f, %.1f, %.1f)",p.X,p.Y,p.Z) or "中心: —"
    end
    if K.dataBox then
        local m=K.models[#K.models]
        local L={}
        L[1]="【1·空间与几何 Spatial】"
        if m and m.PrimaryPart then
            local pp=m.PrimaryPart; local cf=pp.CFrame
            L[2]=string.format("  CFrame  P(%.1f, %.1f, %.1f)",cf.Position.X,cf.Position.Y,cf.Position.Z)
            local r00,_,_,_,r11,_,_,_,r22=cfComp(cf)
            L[3]=string.format("  Rot     (%.2f, %.2f, %.2f)",r00,r11,r22)
            L[4]=string.format("  Size    (%.2f, %.2f, %.2f)",pp.Size.X,pp.Size.Y,pp.Size.Z)
        else
            L[2]="  （未选中方块）"
            L[3]="  CFrame  —"
            L[4]="  Size    —"
        end
        L[5]="【2·实体与属性 Entity】"
        if m then
            L[6]="  Name    "..m.Name
            local ok,tags=pcall(function() return CS:GetTags(m) end)
            L[7]="  Tags    "..(ok and #tags>0 and table.concat(tags,",") or "无")
            local ok2,attrs=pcall(function() return m:GetAttributes() end)
            local al={}
            if ok2 then for k,v in pairs(attrs) do al[#al+1]=k.."="..tostring(v) end end
            table.sort(al)
            L[8]="  Attrs   "..(#al>0 and table.concat(al,",") or "无")
        else
            L[6]="  —"
            L[7]="  Tags    —"
            L[8]="  Attrs   —"
        end
        L[9]="【3·目标与交互 Interaction】"
        L[10]="  Adornee "..(K.proxy and "隐形代理 Part" or "无")
        L[11]=string.format("  Selection %d 块 · 手柄 %s",#K.models,K.handles and "显示" or "隐藏")
        L[12]="【4·网络同步 Network】"
        L[13]="  Trowel.OperationRF(Models, startCF, endCF, Mode)"
        L[14]="  Scaling.RF(Model, Size, CFrame) · Paint.RF({{Model,Color3}})"
        K.dataBox.Text=table.concat(L,"\n")
    end
    if K.payloadBox then
        K.payloadBox.Text=string.format(
            "TrowelTool.OperationRF:InvokeServer(\n"..
            "  { Model × %d },        -- 选中方块列表\n"..
            "  startCF,               -- 拖拽开始 CFrame\n"..
            "  endCF,                 -- 手柄结束 CFrame\n"..
            "  \"%s\"               -- 操作模式\n"..
            ")\n\n"..
            "网格吸附: %s (步长 %s)  ·  手柄: %s",
            #K.models,K.mode,K.snap and "开" or "关",tostring(K.grid),
            K.fourDir and "四周4向" or "六向6向")
    end
    if #K.models>0 then pcall(K.refreshProps) end
end
K.refreshUI=refreshUI

-- ============================================================
-- UI 构建
-- ============================================================
local left=Instance.new("ScrollingFrame")
left.Name="ComboLeft"
left.Size=UDim2.new(0,320,1,-20)
left.Position=UDim2.new(0,10,0,10)
left.BackgroundColor3=Color3.fromRGB(249,250,251)
left.BorderSizePixel=0
left.ScrollBarThickness=4
left.ScrollBarImageColor3=CFG.ui.faint
left.ScrollBarImageTransparency=0.15
left.CanvasSize=UDim2.new(0,0,0,0)
left.AutomaticCanvasSize=Enum.AutomaticSize.Y
left.ScrollingDirection=Enum.ScrollingDirection.Y
left.ZIndex=6
left.Parent=body
corner(left,12); stroke(left,CFG.ui.line,1,0)
local ll=Instance.new("UIListLayout"); ll.Padding=UDim.new(0,8); ll.SortOrder=Enum.SortOrder.LayoutOrder; ll.Parent=left
local lp=Instance.new("UIPadding"); lp.PaddingTop=UDim.new(0,8); lp.PaddingBottom=UDim.new(0,8)
lp.PaddingLeft=UDim.new(0,8); lp.PaddingRight=UDim.new(0,8); lp.Parent=left

local right=Instance.new("ScrollingFrame")
right.Name="ComboRight"
right.Size=UDim2.new(1,-350,1,-20)
right.Position=UDim2.new(0,340,0,10)
right.BackgroundTransparency=1
right.BorderSizePixel=0
right.ScrollBarThickness=4
right.ScrollBarImageColor3=CFG.ui.faint
right.ScrollBarImageTransparency=0.15
right.CanvasSize=UDim2.new(0,0,0,0)
right.AutomaticCanvasSize=Enum.AutomaticSize.Y
right.ScrollingDirection=Enum.ScrollingDirection.Y
right.ZIndex=5
right.Parent=body
local rl=Instance.new("UIListLayout"); rl.Padding=UDim.new(0,8); rl.SortOrder=Enum.SortOrder.LayoutOrder; rl.Parent=right
local rp=Instance.new("UIPadding"); rp.PaddingTop=UDim.new(0,4); rp.PaddingBottom=UDim.new(0,8); rp.Parent=right

local function lbl(parent,text,pos,size,col,ts)
    local l=Instance.new("TextLabel")
    l.Size=size; l.Position=pos; l.BackgroundTransparency=1
    l.Text=text; l.TextColor3=col or CFG.ui.text2; l.TextSize=ts or 11
    l.Font=Enum.Font.BuilderSans; l.TextXAlignment=Enum.TextXAlignment.Left
    l.TextYAlignment=Enum.TextYAlignment.Top; l.TextWrapped=true
    l.ZIndex=8; l.Parent=parent
    return l
end

-- ① 目标选择
local c1=CFG.ui.mkAccCard(left,"① 目标选择（点方块 / Shift 多选 / 拖拽框选）",true,148)
c1.card.LayoutOrder=1
K.pickBtn=bigBtn(c1.content,"① 点选方块（开始）",UDim2.new(0,4,0,2),UDim2.new(1,-8,0,32),T.pri,nil,13)
local c1a=bigBtn(c1.content,"清空选择",UDim2.new(0,4,0,40),UDim2.new(0.5,-6,0,28),CFG.ui.dangerBg,nil,12)
local c1b=bigBtn(c1.content,"撤销选择",UDim2.new(0.5,2,0,40),UDim2.new(0.5,-6,0,28),CFG.ui.card2,nil,12)
local c1c=bigBtn(c1.content,"全选我的方块",UDim2.new(0,4,0,74),UDim2.new(1,-8,0,26),CFG.ui.card2,nil,11)
K.selLbl=lbl(c1.content,"已选 0 块 · 主: —",UDim2.new(0,6,0,106),UDim2.new(1,-12,0,16),T.pri,12)
lbl(c1.content,"单击=单选/取消 · Shift=多选 · 按住左键拖动=框选",UDim2.new(0,6,0,124),UDim2.new(1,-12,0,20),CFG.ui.muted,10)

-- ② 四周移动手柄（核心）
local c2=CFG.ui.mkAccCard(left,"② 四周移动手柄（核心 · TrowelTool 架构）",true,320)
c2.card.LayoutOrder=2
K.showBtn=bigBtn(c2.content,"显示手柄",UDim2.new(0,4,0,2),UDim2.new(0.5,-6,0,28),T.pri,nil,12)
K.modeBtn=bigBtn(c2.content,"模式：移动",UDim2.new(0.5,2,0,2),UDim2.new(0.5,-6,0,28),CFG.ui.card2,nil,12)
K.dirBtn=bigBtn(c2.content,"手柄：四周 4 向",UDim2.new(0,4,0,36),UDim2.new(0.5,-6,0,26),CFG.ui.card2,nil,11)
K.snapBtn=bigBtn(c2.content,"网格吸附：开",UDim2.new(0.5,2,0,36),UDim2.new(0.5,-6,0,26),CFG.ui.okBg,nil,11)
local grow=Instance.new("Frame")
grow.Size=UDim2.new(1,-8,0,30); grow.Position=UDim2.new(0,4,0,68)
grow.BackgroundColor3=CFG.ui.input; grow.BorderSizePixel=0; grow.ZIndex=7; grow.Parent=c2.content
corner(grow,8)
lbl(grow,"步长",UDim2.new(0,8,0,0),UDim2.new(0,40,1,0),CFG.ui.text2,11)
K.gridBox=Instance.new("TextBox")
K.gridBox.Size=UDim2.new(0,70,0,22); K.gridBox.Position=UDim2.new(1,-78,0,4)
K.gridBox.BackgroundColor3=CFG.ui.card; K.gridBox.Text=tostring(K.grid)
K.gridBox.TextColor3=T.pri; K.gridBox.TextSize=13; K.gridBox.Font=Enum.Font.BuilderSansBold
K.gridBox.BorderSizePixel=0; K.gridBox.ClearTextOnFocus=false; K.gridBox.ZIndex=8; K.gridBox.Parent=grow
corner(K.gridBox,6)
K.gridBox.FocusLost:Connect(function()
    local n=tonumber(K.gridBox.Text)
    if n and n>0 then K.grid=n else K.gridBox.Text=tostring(K.grid) end
    refreshUI()
end)
lbl(c2.content,"精确微移（每点一次 = 一个步长）：",UDim2.new(0,6,0,104),UDim2.new(1,-12,0,16),CFG.ui.muted,10)
local nx1=bigBtn(c2.content,"X −",UDim2.new(0,4,0,124),UDim2.new(0.32,-4,0,28),CFG.ui.card2,nil,12)
local nx2=bigBtn(c2.content,"X +",UDim2.new(0.34,0,0,124),UDim2.new(0.32,-4,0,28),CFG.ui.card2,nil,12)
local ny1=bigBtn(c2.content,"Y −",UDim2.new(0.66,0,0,124),UDim2.new(0.32,-4,0,28),CFG.ui.card2,nil,12)
local ny2=bigBtn(c2.content,"Y +",UDim2.new(0,4,0,158),UDim2.new(0.32,-4,0,28),CFG.ui.card2,nil,12)
local nz1=bigBtn(c2.content,"Z −",UDim2.new(0.34,0,0,158),UDim2.new(0.32,-4,0,28),CFG.ui.card2,nil,12)
local nz2=bigBtn(c2.content,"Z +",UDim2.new(0.66,0,0,158),UDim2.new(0.32,-4,0,28),CFG.ui.card2,nil,12)
K.posLbl=lbl(c2.content,"中心: —",UDim2.new(0,6,0,194),UDim2.new(1,-12,0,16),T.pri,11)
local c2u=bigBtn(c2.content,"↶ 撤销上次移动",UDim2.new(0,4,0,214),UDim2.new(1,-8,0,28),CFG.ui.card2,nil,12)
lbl(c2.content,"模式: Move=移动 / Clone=克隆 / Mirror=镜像\n克隆会复制选中方块；镜像按点击面翻到对面",UDim2.new(0,6,0,250),UDim2.new(1,-12,0,58),CFG.ui.muted,10)

-- ③ 缩放
local c3=CFG.ui.mkAccCard(left,"③ 缩放（ScalingTool.RF）",true,104)
c3.card.LayoutOrder=3
local function szInput(parent,x,ph)
    local t=Instance.new("TextBox")
    t.Size=UDim2.new(0,90,0,28); t.Position=UDim2.new(0,x,0,2)
    t.BackgroundColor3=CFG.ui.input; t.Text=ph; t.TextColor3=T.pri
    t.TextSize=13; t.Font=Enum.Font.BuilderSansBold; t.BorderSizePixel=0
    t.ClearTextOnFocus=false; t.ZIndex=8; t.Parent=parent
    corner(t,8)
    return t
end
K.szX=szInput(c3.content,4,"X")
K.szY=szInput(c3.content,106,"Y")
K.szZ=szInput(c3.content,208,"Z")
local c3a=bigBtn(c3.content,"应用尺寸",UDim2.new(0,4,0,38),UDim2.new(0.5,-6,0,28),T.pri,nil,12)
local c3b=bigBtn(c3.content,"填入当前尺寸",UDim2.new(0.5,2,0,38),UDim2.new(0.5,-6,0,28),CFG.ui.card2,nil,12)

-- ④ 上色
local c4=CFG.ui.mkAccCard(left,"④ 上色（PaintingTool.RF）",true,150)
c4.card.LayoutOrder=4
for i,p in ipairs(PRESETS) do
    local row=math.floor((i-1)/5); local col=(i-1)%5
    local pc=p.c
    local b=bigBtn(c4.content,p.name,UDim2.new(0,4+col*60,0,2+row*32),UDim2.new(0,56,0,28),pc,CFG.ui.fgFor(pc),11)
    bind(b,function() K.applyColor(pc) end)
end
lbl(c4.content,"自定义 RGB（0-255，逗号分隔，如 130,200,255）：",UDim2.new(0,6,0,72),UDim2.new(1,-12,0,16),CFG.ui.muted,10)
local crow=Instance.new("Frame")
crow.Size=UDim2.new(1,-8,0,30); crow.Position=UDim2.new(0,4,0,90)
crow.BackgroundColor3=CFG.ui.input; crow.BorderSizePixel=0; crow.ZIndex=7; crow.Parent=c4.content
corner(crow,8)
K.rgbBox=Instance.new("TextBox")
K.rgbBox.Size=UDim2.new(1,-100,0,22); K.rgbBox.Position=UDim2.new(0,8,0,4)
K.rgbBox.BackgroundColor3=CFG.ui.card; K.rgbBox.Text="130,200,255"
K.rgbBox.TextColor3=T.pri; K.rgbBox.TextSize=12; K.rgbBox.Font=Enum.Font.BuilderSans
K.rgbBox.BorderSizePixel=0; K.rgbBox.ClearTextOnFocus=false; K.rgbBox.ZIndex=8; K.rgbBox.Parent=crow
corner(K.rgbBox,6)
local c4a=bigBtn(crow,"应用",UDim2.new(1,-88,0,4),UDim2.new(0,80,0,22),T.pri,nil,11)
bind(c4a,function()
    local nums={}; for n in tostring(K.rgbBox.Text):gmatch("[%d%.]+") do nums[#nums+1]=tonumber(n) end
    if #nums>=3 then
        K.applyColor(Color3.fromRGB(clamp(nums[1],0,255),clamp(nums[2],0,255),clamp(nums[3],0,255)))
    else setStatus("RGB 格式不正确") end
end)

-- ⑤ 快捷操作（右栏）
local c5=CFG.ui.mkAccCard(right,"⑤ 快捷操作（删除 / 属性 / 绑定信息）",true,150)
c5.card.LayoutOrder=1
local c5a=bigBtn(c5.content,"✕ 删除选中（DeleteTool.RF）",UDim2.new(0,4,0,2),UDim2.new(1,-8,0,30),CFG.ui.dangerBg,CFG.ui.danger,12)
local prow=Instance.new("Frame")
prow.Size=UDim2.new(1,-8,0,30); prow.Position=UDim2.new(0,4,0,38)
prow.BackgroundColor3=CFG.ui.input; prow.BorderSizePixel=0; prow.ZIndex=7; prow.Parent=c5.content
corner(prow,8)
K.propName=Instance.new("TextBox")
K.propName.Size=UDim2.new(1,-100,0,22); K.propName.Position=UDim2.new(0,8,0,4)
K.propName.BackgroundColor3=CFG.ui.card; K.propName.Text=""
K.propName.PlaceholderText="属性名，如 Seat/Level"
K.propName.TextColor3=T.pri; K.propName.TextSize=12; K.propName.Font=Enum.Font.BuilderSans
K.propName.BorderSizePixel=0; K.propName.ClearTextOnFocus=false; K.propName.ZIndex=8; K.propName.Parent=prow
corner(K.propName,6)
local c5b=bigBtn(prow,"切换属性",UDim2.new(1,-88,0,4),UDim2.new(0,80,0,22),T.pri,nil,11)
K.propList=lbl(c5.content,"（选中方块后显示属性列表）",UDim2.new(0,6,0,74),UDim2.new(1,-12,0,70),CFG.ui.muted,11)

-- ⑥ 核心数据速览
local c6=CFG.ui.mkAccCard(right,"⑥ 核心数据速览（空间 / 实体 / 交互 / 网络）",true,220)
c6.card.LayoutOrder=2
K.dataBox=lbl(c6.content,"（点选方块后实时显示四大类核心数据）",UDim2.new(0,6,0,2),UDim2.new(1,-12,0,214),CFG.ui.text2,11)
K.dataBox.Font=Enum.Font.BuilderSans
K.dataBox.BackgroundColor3=CFG.ui.input
K.dataBox.BackgroundTransparency=0
corner(K.dataBox,8)

-- ⑦ 网络 Payload 预览
local c7=CFG.ui.mkAccCard(right,"⑦ 网络同步 Payload 预览（客户端算 / 服务端信）",true,190)
c7.card.LayoutOrder=3
K.payloadBox=lbl(c7.content,"（选中方块后显示 RF 参数）",UDim2.new(0,6,0,2),UDim2.new(1,-12,0,184),T.pri,11)
K.payloadBox.Font=Enum.Font.BuilderSans
K.payloadBox.BackgroundColor3=CFG.ui.input
K.payloadBox.BackgroundTransparency=0
corner(K.payloadBox,8)

-- ⑧ 操作日志
local c8=CFG.ui.mkAccCard(right,"⑧ 操作日志",true,180)
c8.card.LayoutOrder=4
K.logBox=lbl(c8.content,"（暂无操作）",UDim2.new(0,6,0,2),UDim2.new(1,-12,0,174),CFG.ui.text2,11)
K.logBox.Font=Enum.Font.BuilderSans
K.logBox.BackgroundColor3=CFG.ui.input
K.logBox.BackgroundTransparency=0
corner(K.logBox,8)

-- ---------- 绑定 ----------
bind(K.pickBtn,function() setActive(not K.active) end)
bind(c1a,function() clearSelection(); setStatus("选择已清空"); log("清空选择") end)
bind(c1b,function()
    if #K.models>0 then removeSelection(K.models[#K.models]); destroyHandles()
        if #K.models>0 then rebuildProxy(); updateHandles() end
        refreshUI() end
end)
bind(c1c,function()
    local pf=playerBlockFolder()
    if not pf then setStatus("找不到 Blocks/"..LP.Name); return end
    local n=0
    for _,m in ipairs(pf:GetChildren()) do if m:IsA("Model") and m.PrimaryPart then if addSelection(m) then n=n+1 end end end
    CFG.toolkit.sel.sync("combo",K.models,Color3.fromRGB(13,105,172))
    rebuildProxy(); updateHandles(); refreshUI()
    setStatus("全选 "..n.." 个方块"); log("全选我的方块 · "..n.." 块")
end)
bind(K.showBtn,function()
    if K.handles then
        destroyHandles(); K.showBtn.Text="显示手柄"; log("手柄已隐藏")
    else
        if #K.models==0 then setStatus("请先点选方块"); return end
        rebuildProxy(); updateHandles(); K.showBtn.Text="隐藏手柄"; log("手柄已显示")
    end
    refreshUI()
end)
bind(K.modeBtn,function()
    K.mode=K.mode=="Move" and "Clone" or (K.mode=="Clone" and "Mirror" or "Move")
    K.modeBtn.Text="模式："..(K.mode=="Move" and "移动" or (K.mode=="Clone" and "克隆" or "镜像"))
    rebuildProxy(); updateHandles(); refreshUI()
    log("操作模式 → "..K.mode)
end)
bind(K.dirBtn,function()
    K.fourDir=not K.fourDir
    K.dirBtn.Text=K.fourDir and "手柄：四周 4 向" or "手柄：六向 6 向"
    pcall(function() if K.handles then K.handles.Faces=faceSet() end end)
    refreshUI()
end)
bind(K.snapBtn,function()
    K.snap=not K.snap
    K.snapBtn.Text="网格吸附："..(K.snap and "开" or "关")
    K.snapBtn.BackgroundColor3=K.snap and CFG.ui.okBg or CFG.ui.card2
    K.snapBtn.TextColor3=K.snap and CFG.ui.ok or CFG.ui.text2
    refreshUI()
end)
bind(nx1,function() K.nudge("X",-1) end)
bind(nx2,function() K.nudge("X",1) end)
bind(ny1,function() K.nudge("Y",-1) end)
bind(ny2,function() K.nudge("Y",1) end)
bind(nz1,function() K.nudge("Z",-1) end)
bind(nz2,function() K.nudge("Z",1) end)
bind(c2u,function() K.undo() end)
bind(c3a,function() K.applyScale() end)
bind(c3b,function()
    local m=K.models[#K.models]
    if m and m.PrimaryPart then
        local s=m.PrimaryPart.Size
        K.szX.Text=string.format("%.2f",s.X); K.szY.Text=string.format("%.2f",s.Y); K.szZ.Text=string.format("%.2f",s.Z)
        setStatus("已填入当前尺寸")
    end
end)
bind(c5a,function() K.deleteSelected() end)
bind(c5b,function() K.applyProperty() end)

-- 切标签时同步手柄显示（离开本页自动收起）
K.syncVisibility=function()
    if activeTab=="combo" then
        if #K.models>0 and not K.handles then rebuildProxy(); updateHandles() end
    else
        K.onLeave()
    end
end

-- v3.1 增强模块需要的内部引用（不新增顶层 local）
K.left=left; K.right=right; K.lbl=lbl
K.removeSelection=removeSelection; K.faceSet=faceSet
K.isSelected=isSelected

log("工具结合版已就绪 · 点「点选方块」开始")

-- 关闭时清理
K.destroy=function()
    K.stop()
    destroyHandles()
    clearHover()
    if K.connBegan then pcall(function() K.connBegan:Disconnect() end); K.connBegan=nil end
    if K.connEnded then pcall(function() K.connEnded:Disconnect() end); K.connEnded=nil end
    if K.connMoved then pcall(function() K.connMoved:Disconnect() end); K.connMoved=nil end
    CFG.toolkit.sel.clear("combo")
end

refreshUI()
end)()
end

-- ============================================================
-- 标签页5 增强模块 · v3.1
--   ① 智能吸附：面贴面 / 边界齐平 / 分轴开关 / 阈值
--   ② 智能选择：同类全选 / 连通区域 / 反选
--   ③ 自动阵列：弧线 ARC / 螺旋 SPIRAL / 路径 PATH（Catmull-Rom）
--      幽灵预览 + 批量 Clone + 渐变上色 + 增强撤销
--   ④ 镜像平面预览、拖拽 Δ/格数显示（钩子已在主模块）
-- 独立 IIFE，全部状态挂 CFG.toolkit.combo，不新增顶层 local。
-- ============================================================
;(function()
local K=CFG.toolkit.combo
if not K or not K.left or not K.right then return end
local A=K.arc or {}
K.arc=A
local lbl=K.lbl

-- ---------- 状态 ----------
K.snapMode="Face"                       -- Off / Face / Flush
K.snapThresh=0.6
K.snapAxes={X=true,Y=true,Z=true}
K.snapStatus="—"
A.kind="Arc"                            -- Arc / Spiral / Path
A.centerMode="Group"                    -- Group / World / Manual
A.cx,A.cy,A.cz=0,0,0
A.radius=10; A.radiusManual=false
A.totalAngle=360; A.count=8; A.stepDeg=30; A.growth=2
A.axis="Y"; A.followRot=true
A.path={}; A.pathPick=false
A.gradA=Color3.fromRGB(59,130,246)
A.gradB=Color3.fromRGB(236,72,153)
A.useGrad=false
A.targets={}; A.ghosts={}

local function logE(msg,kind) if K.log then K.log("[v3.1] "..msg,kind) end end
local function st(msg) setStatus(msg) end
local function mainBlock() return K.models[#K.models] end

local function syncSnapLbl()
    if K.snapLbl then
        K.snapLbl.Text="吸附状态："..(K.snapStatus or "—")..
            "\n模式："..K.snapMode.." · 阈值 "..tostring(K.snapThresh)
    end
end
K.syncSnapLbl=syncSnapLbl

local function afterSelect()
    CFG.toolkit.sel.sync("combo",K.models,Color3.fromRGB(13,105,172))
    K.rebuildProxy(); K.updateHandles(); K.refreshUI()
end

-- ---------- 几何工具 ----------
local function halfExtents(pp)
    local sx,sy,sz=pp.Size.X,pp.Size.Y,pp.Size.Z
    local r00,r01,r02,r10,r11,r12,r20,r21,r22=K.cfComp(pp.CFrame)
    return 0.5*(math.abs(r00)*sx+math.abs(r01)*sy+math.abs(r02)*sz),
           0.5*(math.abs(r10)*sx+math.abs(r11)*sy+math.abs(r12)*sz),
           0.5*(math.abs(r20)*sx+math.abs(r21)*sy+math.abs(r22)*sz)
end

local function candidateBlocks()
    local out={}
    local pf=playerBlockFolder()
    if not pf then return out end
    for _,m in ipairs(pf:GetChildren()) do
        if m:IsA("Model") and m.PrimaryPart and m.PrimaryPart.Parent and not K.isSelected(m) then
            out[#out+1]=m
        end
    end
    return out
end

local AXES={"X","Y","Z"}
local function axisVal(v,a) return a=="X" and v.X or (a=="Y" and v.Y or v.Z) end
local function setAxisVal(v,a,n)
    if a=="X" then return Vector3.new(n,v.Y,v.Z) end
    if a=="Y" then return Vector3.new(v.X,n,v.Z) end
    return Vector3.new(v.X,v.Y,n)
end

-- ---------- ① 智能吸附 ----------
local function smartSnap(cf)
    if K.snapMode=="Off" or not K.proxy then return nil end
    local sz=K.proxy.Size
    local mh={X=sz.X/2,Y=sz.Y/2,Z=sz.Z/2}
    local p=cf.Position
    local best,bestD=nil,K.snapThresh
    for _,m in ipairs(candidateBlocks()) do
        local pp=m.PrimaryPart
        local c2=pp.CFrame.Position
        if math.abs(c2.X-p.X)<40 and math.abs(c2.Y-p.Y)<40 and math.abs(c2.Z-p.Z)<40 then
            local ax,ay,az=halfExtents(pp)
            local oh={X=ax,Y=ay,Z=az}
            for _,a in ipairs(AXES) do
                if K.snapAxes[a] then
                    local overlap=true
                    for _,b in ipairs(AXES) do
                        if b~=a then
                            if math.abs(axisVal(p,b)-axisVal(c2,b))>mh[b]+oh[b]+K.snapThresh then overlap=false end
                        end
                    end
                    if overlap then
                        local mine=axisVal(p,a); local other=axisVal(c2,a)
                        local targets
                        if K.snapMode=="Face" then
                            targets={other-(oh[a]+mh[a]),other+(oh[a]+mh[a])}
                        else
                            targets={other-oh[a]+mh[a],other+oh[a]-mh[a]}
                        end
                        for _,tv in ipairs(targets) do
                            local d=math.abs(tv-mine)
                            if d<bestD then bestD=d; best={axis=a,val=tv,name=m.Name} end
                        end
                    end
                end
            end
        end
    end
    if best then
        K.snapStatus=K.snapMode.." → "..best.name.."."..best.axis
        syncSnapLbl()
        local np=setAxisVal(p,best.axis,best.val)
        return cf*CFrame.new(np.X-p.X,np.Y-p.Y,np.Z-p.Z)
    end
    K.snapStatus="—"
    syncSnapLbl()
    return nil
end

-- 镜像平面预览
local mirrorPlane=nil
local function updateMirror(cf)
    if K.mode~="Mirror" then
        if mirrorPlane then pcall(function() mirrorPlane:Destroy() end); mirrorPlane=nil end
        return
    end
    if not mirrorPlane then
        local ok,p=pcall(function()
            local p=Instance.new("Part")
            p.Name="BAFT_Combo_MirrorPlane"
            p.Anchored=true; p.CanCollide=false; p.CanQuery=false
            p.Transparency=0.72; p.Color=Color3.fromRGB(248,37,255)
            p.Size=Vector3.new(24,0.12,24)
            p.Parent=Workspace
            return p
        end)
        if ok then mirrorPlane=p end
    end
    if mirrorPlane then pcall(function() mirrorPlane.CFrame=K.startCF or cf end) end
end

K.onDrag=function(cf,face,d)
    updateMirror(cf)
    if K.mode=="Mirror" then return nil end  -- 镜像模式只显示平面，不做位移吸附
    return smartSnap(cf)
end
K.onDragEnd=function()
    if mirrorPlane then pcall(function() mirrorPlane:Destroy() end); mirrorPlane=nil end
    K.snapStatus="—"; syncSnapLbl()
    return nil,nil
end

-- ---------- ② 智能选择 ----------
K.selectSameType=function()
    local m=mainBlock()
    if not m then st("请先点选一个方块"); return end
    local n=0
    for _,o in ipairs(candidateBlocks()) do
        if o.Name==m.Name then if K.addSelection(o) then n=n+1 end end
    end
    afterSelect()
    logE("同类全选 ["..m.Name.."] +"..n.." 块","成功")
    st("同类全选 +"..n.." 块")
end

K.selectConnected=function()
    local start=mainBlock()
    if not start or not start.PrimaryPart then st("请先点选一个方块"); return end
    local all=candidateBlocks()
    local queue={start}; local seen={[start]=true}; local n=0
    local th2=math.max(0.05,K.snapThresh)^2
    while #queue>0 do
        local cur=table.remove(queue,1)
        if cur.PrimaryPart then
            local cp=cur.PrimaryPart.CFrame.Position
            local ex,ey,ez=halfExtents(cur.PrimaryPart)
            for _,o in ipairs(all) do
                if not seen[o] and o.PrimaryPart then
                    local op=o.PrimaryPart.CFrame.Position
                    local ox,oy,oz=halfExtents(o.PrimaryPart)
                    local dx=math.max(0,math.abs(cp.X-op.X)-(ex+ox))
                    local dy=math.max(0,math.abs(cp.Y-op.Y)-(ey+oy))
                    local dz=math.max(0,math.abs(cp.Z-op.Z)-(ez+oz))
                    if dx*dx+dy*dy+dz*dz<=th2 then
                        seen[o]=true; queue[#queue+1]=o
                        if K.addSelection(o) then n=n+1 end
                    end
                end
            end
        end
    end
    afterSelect()
    logE("连通区域选择 +"..n.." 块","成功")
    st("连通选择 +"..n.." 块")
end

K.invertSelection=function()
    local n=0
    for _,o in ipairs(candidateBlocks()) do if K.addSelection(o) then n=n+1 end end
    afterSelect()
    logE("反选 +"..n.." 块","成功")
    st("反选 +"..n.." 块")
end

-- ---------- ③ 自动弧线 / 螺旋 / 路径 ----------
local function arcCenter()
    if A.centerMode=="World" then return Vector3.new(0,0,0) end
    if A.centerMode=="Manual" then
        return Vector3.new(tonumber(A.cx) or 0,tonumber(A.cy) or 0,tonumber(A.cz) or 0)
    end
    if K.proxy then return K.proxy.CFrame.Position end
    local m=mainBlock()
    if m and m.PrimaryPart then return m.PrimaryPart.CFrame.Position end
    return Vector3.new(0,0,0)
end

local function arcRadius()
    if A.radiusManual then return math.max(0.1,tonumber(A.radius) or 10) end
    local c=arcCenter(); local m=mainBlock()
    if m and m.PrimaryPart then
        local p=m.PrimaryPart.CFrame.Position
        local dx,dy,dz=p.X-c.X,p.Y-c.Y,p.Z-c.Z
        local r=math.sqrt(dx*dx+dy*dy+dz*dz)
        if r>0.1 then return r end
    end
    return 10
end
K.arcRadius=arcRadius  -- 供 UI 显示实际半径

local function rotateOffset(r,deg)
    local a=math.rad(deg); local ca,sa=math.cos(a),math.sin(a)
    if A.axis=="X" then return Vector3.new(0,r*ca,r*sa) end
    if A.axis=="Z" then return Vector3.new(r*ca,r*sa,0) end
    return Vector3.new(r*ca,0,r*sa)
end

local function baseRotation()
    local m=mainBlock()
    if m and m.PrimaryPart then
        local r00,r01,r02,r10,r11,r12,r20,r21,r22=K.cfComp(m.PrimaryPart.CFrame)
        return CFrame.new(0,0,0,r00,r01,r02,r10,r11,r12,r20,r21,r22)
    end
    return CFrame.new(0,0,0)
end

local function angleRotation(deg)
    local a=math.rad(deg)
    if A.axis=="X" then return CFrame.Angles(a,0,0) end
    if A.axis=="Z" then return CFrame.Angles(0,0,a) end
    return CFrame.Angles(0,a,0)
end

local function catmull(p0,p1,p2,p3,t)
    local t2,t3=t*t,t*t*t
    local function c(k)
        return 0.5*((2*p1[k])+(-p0[k]+p2[k])*t+(2*p0[k]-5*p1[k]+4*p2[k]-p3[k])*t2+(-p0[k]+3*p1[k]-3*p2[k]+p3[k])*t3)
    end
    return Vector3.new(c("X"),c("Y"),c("Z"))
end

local function buildTargets()
    local out={}
    local n=math.max(1,math.floor(tonumber(A.count) or 8))
    local rot=baseRotation()
    if A.kind=="Path" then
        local pts=A.path
        if #pts<2 then st("路径模式至少需要 2 个路径点"); return out end
        for i=1,n do
            local t=(i-1)/math.max(1,n-1)
            local seg=t*(#pts-1)
            local idx=math.min(#pts-1,math.floor(seg)+1)
            local lt=seg-(idx-1)
            local p0=pts[math.max(1,idx-1)]; local p1=pts[idx]
            local p2=pts[idx+1]; local p3=pts[math.min(#pts,idx+2)]
            local pos=catmull(p0,p1,p2,p3,lt)
            local cf
            if A.followRot then
                local tx,ty,tz=p2.X-p1.X,p2.Y-p1.Y,p2.Z-p1.Z
                local len=math.sqrt(tx*tx+ty*ty+tz*tz)
                if len>0.0001 then
                    local yaw=math.atan(tx,tz)
                    cf=CFrame.new(pos)*CFrame.Angles(0,yaw,0)
                else
                    cf=CFrame.new(pos)*rot
                end
            else
                cf=CFrame.new(pos)*rot
            end
            out[#out+1]={cf=cf,i=i}
        end
        return out
    end
    local center=arcCenter()
    local r0=arcRadius()
    local total=tonumber(A.totalAngle) or 360
    local step=A.kind=="Spiral" and (tonumber(A.stepDeg) or 30) or (n>1 and total/(n-1) or total)
    for i=1,n do
        local deg=(i-1)*step
        local r=A.kind=="Spiral" and math.max(0.1,r0+(i-1)*(tonumber(A.growth) or 2)) or r0
        local pos=center+rotateOffset(r,deg)
        local cf
        if A.followRot then
            cf=CFrame.new(pos)*rot*angleRotation(deg)
        else
            cf=CFrame.new(pos)*rot
        end
        out[#out+1]={cf=cf,i=i,deg=deg,r=r}
    end
    return out
end

local function gradColor(t)
    t=math.max(0,math.min(1,t))
    local a,b=A.gradA,A.gradB
    return Color3.new(a.R+(b.R-a.R)*t,a.G+(b.G-a.G)*t,a.B+(b.B-a.B)*t)
end

local prevFolder=nil
local function clearGhosts()
    if prevFolder then pcall(function() prevFolder:Destroy() end); prevFolder=nil end
    A.ghosts={}; A.targets={}
end

K.previewArc=function()
    clearGhosts()
    A.targets=buildTargets()
    if #A.targets==0 then return end
    local m=mainBlock()
    local sz=K.proxy and K.proxy.Size or (m and m.PrimaryPart and m.PrimaryPart.Size) or Vector3.new(2,1,2)
    local ok,f=pcall(function()
        local f=Instance.new("Folder"); f.Name="BAFT_Combo_ArcPreview"; f.Parent=Workspace; return f
    end)
    if not ok then return end
    prevFolder=f
    for _,t in ipairs(A.targets) do
        local okp,p=pcall(function()
            local p=Instance.new("Part")
            p.Name="ArcGhost_"..t.i
            p.Size=sz; p.CFrame=t.cf; p.Anchored=true
            p.CanCollide=false; p.CanQuery=false; p.Transparency=0.55
            p.Color=(m and m.PrimaryPart and m.PrimaryPart.Color) or gradColor((t.i-1)/math.max(1,#A.targets-1))
            p.Parent=f
            return p
        end)
        if okp and p then A.ghosts[#A.ghosts+1]=p end
    end
    logE("阵列预览 "..#A.targets.." 个目标 ("..A.kind..")","提示")
    st("阵列预览 "..#A.targets.." 个幽灵目标")
end

K.clearArcPreview=function()
    clearGhosts()
    logE("阵列预览已清除","提示")
    st("阵列预览已清除")
end

K.executeArc=function()
    local targets=A.targets
    if #targets==0 then targets=buildTargets() end
    if #targets==0 then return end
    local models={}
    for _,m in ipairs(K.models) do if m and m.Parent then models[#models+1]=m end end
    if #models==0 then st("请先点选方块"); return end
    local rf=getTrowelRF()
    if not rf then st("找不到 TrowelTool.OperationRF"); return end
    local startCF=K.proxy and K.proxy.CFrame or models[1].PrimaryPart.CFrame
    local created={}
    for _,t in ipairs(targets) do
        local ok,res=pcall(function() return rf:InvokeServer(models,startCF,t.cf,"Clone") end)
        if ok and type(res)=="table" then
            if res.PrimaryPart then
                created[#created+1]=res
            else
                for _,x in ipairs(res) do created[#created+1]=x end
            end
        elseif not ok then
            logE("Clone 失败 @"..t.i..": "..tostring(res),"失败")
        end
    end
    K.lastOp={models=models,startCF=startCF,endCF=targets[#targets].cf,mode="Clone",created=created}
    K.undoStack[#K.undoStack+1]=K.lastOp
    if A.useGrad and #created>0 then
        local prf=getToolRF("PaintingTool")
        if prf then
            local payload={}
            for i,m in ipairs(created) do
                payload[#payload+1]={m,gradColor((i-1)/math.max(1,#created-1))}
            end
            pcall(function() prf:InvokeServer(payload) end)
        end
    end
    clearGhosts()
    K.clearSelection()
    for _,m in ipairs(created) do if m and m.Parent then K.addSelection(m) end end
    afterSelect()
    logE("阵列生成 "..#created.." 个副本 ("..A.kind..")","成功")
    st("阵列完成 · 生成 "..#created.." 个副本")
end

-- 路径点采集与可视化
local pathParts={}
local function refreshPathParts()
    for _,p in ipairs(pathParts) do pcall(function() p:Destroy() end) end
    pathParts={}
    for i,pos in ipairs(A.path) do
        local ok,p=pcall(function()
            local p=Instance.new("Part")
            p.Name="BAFT_Combo_PathPt_"..i
            p.Size=Vector3.new(0.7,0.7,0.7); p.CFrame=CFrame.new(pos)
            p.Shape=Enum.PartType.Ball
            p.Anchored=true; p.CanCollide=false; p.CanQuery=false
            p.Transparency=0.35; p.Color=Color3.fromRGB(250,204,21)
            p.Parent=Workspace
            return p
        end)
        if ok then pathParts[#pathParts+1]=p end
    end
end

K.onPick=function(m)
    if not A.pathPick then return false end
    if not m.PrimaryPart then return false end
    A.path[#A.path+1]=m.PrimaryPart.CFrame.Position
    refreshPathParts()
    logE("路径点 +1 · 共 "..#A.path,"提示")
    st("路径点 "..#A.path.." 个（继续点方块添加）")
    if K.pathLbl then K.pathLbl.Text="路径点："..#A.path.." 个（继续点方块添加，够 2 个后预览）" end
    return true
end

K.togglePathPick=function(on)
    A.pathPick=on==nil and not A.pathPick or on
    if A.pathPick then
        if not K.active then K.setActive(true) end
        st("路径取点中 · 点方块添加路径点")
    else
        st("路径取点已停止")
    end
    if K.pathPickBtn then
        K.pathPickBtn.Text=A.pathPick and "⏹ 停止取点" or "◉ 添加路径点"
        K.pathPickBtn.BackgroundColor3=A.pathPick and CFG.ui.okBg or CFG.ui.card2
    end
end

K.clearPath=function()
    A.path={}; refreshPathParts(); clearGhosts()
    if K.pathLbl then K.pathLbl.Text="路径点：0 个（仅「路径 PATH」模式需要，弧线/螺旋不用管）" end
    logE("路径点已清空","提示")
end

-- ---------- ④ UI ----------
local function mkInput(parent,x,y,w,ph,text)
    local t=Instance.new("TextBox")
    t.Size=UDim2.new(0,w,0,24); t.Position=UDim2.new(0,x,0,y)
    t.BackgroundColor3=CFG.ui.input
    t.Text=text or ""; t.PlaceholderText=ph or ""
    t.TextColor3=T.pri; t.TextSize=11; t.Font=Enum.Font.BuilderSans
    t.BorderSizePixel=0; t.ClearTextOnFocus=false; t.ZIndex=8; t.Parent=parent
    corner(t,6)
    return t
end

-- 智能吸附 + 选择
local cs=CFG.ui.mkAccCard(K.left,"⑨ 智能吸附 + 智能选择（v3.1）",true,196)
cs.card.LayoutOrder=5
K.snapModeBtn=bigBtn(cs.content,"贴合：面贴面",UDim2.new(0,4,0,2),UDim2.new(0.5,-6,0,26),CFG.ui.card2,nil,11)
K.snapAxBtn=bigBtn(cs.content,"吸附轴：XYZ",UDim2.new(0.5,2,0,2),UDim2.new(0.5,-6,0,26),CFG.ui.card2,nil,11)
local thrRow=Instance.new("Frame")
thrRow.Size=UDim2.new(1,-8,0,28); thrRow.Position=UDim2.new(0,4,0,34)
thrRow.BackgroundColor3=CFG.ui.input; thrRow.BorderSizePixel=0; thrRow.ZIndex=7; thrRow.Parent=cs.content
corner(thrRow,8)
lbl(thrRow,"吸附阈值",UDim2.new(0,8,0,0),UDim2.new(0,62,1,0),CFG.ui.text2,11)
K.snapThBox=mkInput(thrRow,66,2,60,"0.6",tostring(K.snapThresh))
lbl(thrRow,"stud",UDim2.new(0,130,0,0),UDim2.new(0,40,1,0),CFG.ui.muted,10)
local sa=bigBtn(cs.content,"同类全选",UDim2.new(0,4,0,70),UDim2.new(0.32,-3,0,26),CFG.ui.card2,nil,11)
local sb=bigBtn(cs.content,"连通选择",UDim2.new(0.34,0,0,70),UDim2.new(0.32,-3,0,26),CFG.ui.card2,nil,11)
local sc=bigBtn(cs.content,"反选",UDim2.new(0.68,0,0,70),UDim2.new(0.32,-4,0,26),CFG.ui.card2,nil,11)
K.snapLbl=lbl(cs.content,"吸附状态：—",UDim2.new(0,6,0,104),UDim2.new(1,-12,0,32),CFG.ui.text2,11)
lbl(cs.content,"无需点「开始」：选中方块后拖手柄，靠近其他方块会自动贴上去。\n面贴面=表面相接；边界齐平=外沿对齐。下面三个按钮是批量选方块用的。",UDim2.new(0,6,0,142),UDim2.new(1,-12,0,50),CFG.ui.muted,10)

-- 自动阵列
local ca=CFG.ui.mkAccCard(K.left,"⑩ 自动阵列（弧线 / 螺旋 / 路径）v3.1",true,356)
ca.card.LayoutOrder=6
K.arcKindBtn=bigBtn(ca.content,"阵列：弧线 ARC",UDim2.new(0,4,0,2),UDim2.new(0.5,-6,0,26),T.pri,nil,11)
K.arcCenterBtn=bigBtn(ca.content,"圆心：组中心",UDim2.new(0.5,2,0,2),UDim2.new(0.5,-6,0,26),CFG.ui.card2,nil,11)
K.arcCX=mkInput(ca.content,4,34,96,"圆心X",tostring(A.cx))
K.arcCY=mkInput(ca.content,108,34,96,"圆心Y",tostring(A.cy))
K.arcCZ=mkInput(ca.content,212,34,100,"圆心Z",tostring(A.cz))
K.arcRadBtn=bigBtn(ca.content,"半径：自动",UDim2.new(0,4,0,66),UDim2.new(0.42,-4,0,26),CFG.ui.card2,nil,11)
K.arcRadBox=mkInput(ca.content,190,66,122,"半径",tostring(A.radius))
K.arcCountBox=mkInput(ca.content,4,100,96,"份数",tostring(A.count))
K.arcAngleBox=mkInput(ca.content,108,100,96,"总角度",tostring(A.totalAngle))
K.arcAxisBtn=bigBtn(ca.content,"绕轴：Y",UDim2.new(0.66,0,0,100),UDim2.new(0.34,-4,0,26),CFG.ui.card2,nil,11)
K.arcStepBox=mkInput(ca.content,4,134,96,"步长°",tostring(A.stepDeg))
K.arcGrowthBox=mkInput(ca.content,108,134,96,"螺距",tostring(A.growth))
K.arcRotBtn=bigBtn(ca.content,"跟随旋转：开",UDim2.new(0.66,0,0,134),UDim2.new(0.34,-4,0,26),CFG.ui.okBg,nil,11)
K.pathPickBtn=bigBtn(ca.content,"◉ 添加路径点",UDim2.new(0,4,0,168),UDim2.new(0.5,-6,0,26),CFG.ui.card2,nil,11)
local pclr=bigBtn(ca.content,"清空路径点",UDim2.new(0.5,2,0,168),UDim2.new(0.5,-6,0,26),CFG.ui.card2,nil,11)
K.pathLbl=lbl(ca.content,"路径点：0 个（仅「路径 PATH」模式需要，弧线/螺旋不用管）",UDim2.new(0,6,0,200),UDim2.new(1,-12,0,16),CFG.ui.muted,10)
local apv=bigBtn(ca.content,"👁 预览阵列",UDim2.new(0,4,0,220),UDim2.new(0.5,-6,0,28),T.pri,nil,12)
local apc=bigBtn(ca.content,"清除预览",UDim2.new(0.5,2,0,220),UDim2.new(0.5,-6,0,28),CFG.ui.card2,nil,12)
local aex=bigBtn(ca.content,"★ 生成副本",UDim2.new(0,4,0,254),UDim2.new(0.5,-6,0,28),T.pri,nil,12)
K.arcGradBtn=bigBtn(ca.content,"渐变上色：关",UDim2.new(0.5,2,0,254),UDim2.new(0.5,-6,0,28),CFG.ui.card2,nil,11)
K.arcInfoLbl=lbl(ca.content,"",UDim2.new(0,6,0,290),UDim2.new(1,-12,0,58),CFG.ui.text2,10)

local function updateArcInfo()
    if not K.arcInfoLbl then return end
    local extra=""
    if A.kind=="Arc" then extra=string.format("总角 %s° · %d 份",tostring(A.totalAngle),math.floor(tonumber(A.count) or 8))
    elseif A.kind=="Spiral" then extra=string.format("步长 %s° · 螺距 %s",tostring(A.stepDeg),tostring(A.growth))
    else extra=string.format("路径点 %d 个",#A.path) end
    local rtxt=A.radiusManual and ("手动 "..tostring(A.radius)) or ("自动 ≈"..string.format("%.1f",K.arcRadius()))
    K.arcInfoLbl.Text=string.format("步骤：选方块 → 预览 → 生成（只有路径模式要加点）\n%s · 绕%s轴 · 半径%s · %s\n旋转%s · 渐变%s%s",
        A.kind,A.axis,rtxt,extra,
        A.followRot and "开" or "关",A.useGrad and "开" or "关",
        A.pathPick and "\n● 取点中，点方块加路径点" or "")
end
K.updateArcInfo=updateArcInfo
updateArcInfo()

-- ---------- 绑定 ----------
bind(K.snapModeBtn,function()
    K.snapMode=K.snapMode=="Off" and "Face" or (K.snapMode=="Face" and "Flush" or "Off")
    K.snapModeBtn.Text="贴合："..(K.snapMode=="Off" and "关闭" or (K.snapMode=="Face" and "面贴面" or "边界齐平"))
    K.snapModeBtn.BackgroundColor3=K.snapMode=="Off" and CFG.ui.card2 or CFG.ui.okBg
    logE("智能吸附 → "..K.snapMode)
end)
bind(K.snapAxBtn,function()
    local s=""
    for _,a in ipairs(AXES) do K.snapAxes[a]=not K.snapAxes[a] end
    for _,a in ipairs(AXES) do if K.snapAxes[a] then s=s..a end end
    if s=="" then for _,a in ipairs(AXES) do K.snapAxes[a]=true end; s="XYZ" end
    K.snapAxBtn.Text="吸附轴："..s
end)
K.snapThBox.FocusLost:Connect(function()
    local n=tonumber(K.snapThBox.Text)
    if n and n>0 then K.snapThresh=n else K.snapThBox.Text=tostring(K.snapThresh) end
end)
bind(sa,function() K.selectSameType() end)
bind(sb,function() K.selectConnected() end)
bind(sc,function() K.invertSelection() end)

bind(K.arcKindBtn,function()
    A.kind=A.kind=="Arc" and "Spiral" or (A.kind=="Spiral" and "Path" or "Arc")
    K.arcKindBtn.Text="阵列："..(A.kind=="Arc" and "弧线 ARC" or (A.kind=="Spiral" and "螺旋 SPIRAL" or "路径 PATH"))
    clearGhosts(); updateArcInfo()
    logE("阵列类型 → "..A.kind)
end)
bind(K.arcCenterBtn,function()
    A.centerMode=A.centerMode=="Group" and "World" or (A.centerMode=="World" and "Manual" or "Group")
    K.arcCenterBtn.Text="圆心："..(A.centerMode=="Group" and "组中心" or (A.centerMode=="World" and "世界原点" or "手动"))
    updateArcInfo()
end)
local function bindArcInput(box,key,cast)
    box.FocusLost:Connect(function()
        local n=tonumber(box.Text)
        if n then A[key]=cast and math.floor(n) or n; box.Text=tostring(A[key]) end
        clearGhosts(); updateArcInfo()
    end)
end
bindArcInput(K.arcCX,"cx",false); bindArcInput(K.arcCY,"cy",false); bindArcInput(K.arcCZ,"cz",false)
bindArcInput(K.arcRadBox,"radius",false); bindArcInput(K.arcCountBox,"count",true)
bindArcInput(K.arcAngleBox,"totalAngle",false); bindArcInput(K.arcStepBox,"stepDeg",false)
bindArcInput(K.arcGrowthBox,"growth",false)
bind(K.arcRadBtn,function()
    A.radiusManual=not A.radiusManual
    K.arcRadBtn.Text="半径："..(A.radiusManual and "手动" or "自动")
    K.arcRadBtn.BackgroundColor3=A.radiusManual and CFG.ui.okBg or CFG.ui.card2
    updateArcInfo()
end)
bind(K.arcAxisBtn,function()
    A.axis=A.axis=="X" and "Y" or (A.axis=="Y" and "Z" or "X")
    K.arcAxisBtn.Text="绕轴："..A.axis
    clearGhosts(); updateArcInfo()
end)
bind(K.arcRotBtn,function()
    A.followRot=not A.followRot
    K.arcRotBtn.Text="跟随旋转："..(A.followRot and "开" or "关")
    K.arcRotBtn.BackgroundColor3=A.followRot and CFG.ui.okBg or CFG.ui.card2
    clearGhosts(); updateArcInfo()
end)
bind(K.pathPickBtn,function()
    if A.kind~="Path" then  -- 点这个按钮就自动切到路径模式，避免「路径点 0 个」的困惑
        A.kind="Path"
        K.arcKindBtn.Text="阵列：路径 PATH"
        K.pathPickBtn.Text="◉ 添加路径点"
        clearGhosts(); updateArcInfo()
        logE("已自动切换到路径 PATH 模式")
    end
    K.togglePathPick()
end)
bind(pclr,function() K.clearPath(); updateArcInfo() end)
bind(apv,function() K.previewArc(); updateArcInfo() end)
bind(apc,function() K.clearArcPreview(); updateArcInfo() end)
bind(aex,function() K.executeArc() end)
bind(K.arcGradBtn,function()
    A.useGrad=not A.useGrad
    K.arcGradBtn.Text="渐变上色："..(A.useGrad and "开" or "关")
    K.arcGradBtn.BackgroundColor3=A.useGrad and CFG.ui.okBg or CFG.ui.card2
    updateArcInfo()
end)

-- 悬停/拖拽时同步吸附状态文本
local oldRefresh=K.refreshUI
K.refreshUI=function()
    if oldRefresh then oldRefresh() end
    syncSnapLbl()
end

-- 关闭/离页时清理增强对象
local oldDestroy=K.destroy
K.destroy=function()
    if oldDestroy then oldDestroy() end
    clearGhosts(); refreshPathParts()
    if mirrorPlane then pcall(function() mirrorPlane:Destroy() end); mirrorPlane=nil end
    A.pathPick=false
end
local oldLeave=K.onLeave
K.onLeave=function()
    if oldLeave then oldLeave() end
    if mirrorPlane then pcall(function() mirrorPlane:Destroy() end); mirrorPlane=nil end
end

logE("智能吸附 / 自动阵列 / 智能选择 已加载")
updateArcInfo()
end)()

bind(pickBtn,function() setPicking(not LINE.picking) end)
bind(stopPickBtn,function()
    if LINE.picking then setPicking(false) else setStatus("当前未在识别状态") end
end)
bind(clearPtsBtn,function()
    LINE.points={}; refreshPoints(); clearPreview(); statsPhase="生成前预估"; updateStatsUI()
    setStatus("点已清空（生成的结构未受影响）")
end)
bind(delLastBtn,function() if #LINE.points>0 then LINE.points[#LINE.points]=nil; refreshPoints(); schedulePreview(); setStatus("删除最后一个点") end end)
bind(modeBtn,function()
    LINE.solid=not LINE.solid
    refreshPoints(); schedulePreview()
end)
bind(closeBtn2,function()
    LINE.closed=not LINE.closed
    refreshPoints(); schedulePreview()
end)
bind(hullBtn,function()
    LINE.hull=not LINE.hull
    refreshPoints(); schedulePreview()
end)
bind(previewBtn,function() showPreview() end)
bind(genBtn,function()
    task.spawn(function()
        genBtn.Active=false
        pcall(doBuild)
        genBtn.Active=true
    end)
end)
bind(clearPrevBtn,function() clearPreview(); setStatus("预览已清除") end)
bind(clearGenBtn,function() clearGenerated() end)

-- ===== 标签页2：方块选定点对点 =====
bind(tabHome,function() BP_FN.switchTab("home") end)
bind(tabBuild,function() BP_FN.switchTab("build") end)
bind(tabBlock,function() BP_FN.switchTab("block") end)
bind(CFG.toolkit.tab,function() BP_FN.switchTab("tools") end)
bind(CFG.toolkit.comboTab,function() BP_FN.switchTab("combo") end)
bind(BP_UI.pickBtn,function() BP_FN.setBlockPicking(not BLOCK_PICK.active) end)
bind(BP_UI.stopBtn,function()
    if BLOCK_PICK.active then BP_FN.setBlockPicking(false) else setStatus("当前未在方块点选状态") end
end)
bind(BP_UI.clearBtn,function()
    BLOCK_PICK.points={}; BLOCK_PICK.models={}; BLOCK_PICK.map={}
    CFG.toolkit.sel.clear("block")
    refreshPoints(); clearPreview(); statsPhase="生成前预估"; updateStatsUI()
    setStatus("方块点已清空（生成的结构未受影响）")
end)
bind(BP_UI.undoBtn,function()
    if #BLOCK_PICK.points>0 then
        local m=BLOCK_PICK.models[#BLOCK_PICK.models]
        BLOCK_PICK.points[#BLOCK_PICK.points]=nil
        BLOCK_PICK.models[#BLOCK_PICK.models]=nil
        if m then BLOCK_PICK.map[m]=nil end
        CFG.toolkit.sel.sync("block",BLOCK_PICK.models,CFG.toolkit.sel.color)
        refreshPoints(); schedulePreview()
        setStatus("撤销上一个方块"..(m and (" ("..m.Name..")") or ""))
    end
end)
bind(BP_UI.modeBtn,function()
    BLOCK_PICK.solid=not BLOCK_PICK.solid
    refreshPoints(); schedulePreview()
end)
bind(BP_UI.closeBtn,function()
    BLOCK_PICK.closed=not BLOCK_PICK.closed
    refreshPoints(); schedulePreview()
end)
bind(BP_UI.hullBtn,function()
    BLOCK_PICK.hull=not BLOCK_PICK.hull
    refreshPoints(); schedulePreview()
end)
bind(BP_UI.previewBtn,function() showPreview() end)
bind(BP_UI.genBtn,function()
    task.spawn(function()
        BP_UI.genBtn.Active=false
        pcall(doBuild)
        BP_UI.genBtn.Active=true
    end)
end)
bind(BP_UI.clearPrevBtn,function() clearPreview(); setStatus("预览已清除") end)
bind(BP_UI.clearGenBtn,function() clearGenerated() end)
bind(BP_UI.blockBtn,function()
    blockIdx=blockIdx%#BLOCK_LIST+1
    CFG.blockName=BLOCK_LIST[blockIdx]
    local t="方块: "..BLOCK_LABEL[blockIdx].." ("..CFG.blockName..")"
    blockBtn.Text=t; BP_UI.blockBtn.Text=t
end)

-- ============================================================
-- 设置面板
-- ============================================================
local settings=Instance.new("Frame")
settings.Name="Settings"
settings.Size=UDim2.new(0,320,0,360)
settings.Position=UDim2.new(1,-336,0,52)
settings.BackgroundColor3=Color3.fromRGB(255,255,255)
settings.BackgroundTransparency=0
settings.BorderSizePixel=0
settings.Visible=false
settings.ZIndex=20
settings.Parent=win
corner(settings,14)
stroke(settings,T.pri,1,0.28)
local setTitle=Instance.new("TextLabel")
setTitle.Size=UDim2.new(1,-20,0,24)
setTitle.Position=UDim2.new(0,10,0,8)
setTitle.BackgroundTransparency=1
setTitle.Text="⚙ 界面设置"
setTitle.TextColor3=T.pri
setTitle.TextSize=14
setTitle.Font=Enum.Font.BuilderSansBold
setTitle.TextXAlignment=Enum.TextXAlignment.Left
setTitle.ZIndex=21
setTitle.Parent=settings
local setClose=Instance.new("TextButton")
setClose.Name="BtnSetClose"
setClose.Size=UDim2.new(0,26,0,24)
setClose.Position=UDim2.new(1,-32,0,8)
setClose.BackgroundColor3=CFG.ui.dangerBg
setClose.Text="×"
setClose.TextColor3=CFG.ui.danger
setClose.TextSize=15
setClose.Font=Enum.Font.BuilderSansBold
setClose.BorderSizePixel=0
setClose.Active=true
setClose.AutoButtonColor=false
setClose.ZIndex=21
setClose.Parent=settings
corner(setClose,12)

-- 界面缩放（整窗 UIScale）
do
    local scaleLbl=Instance.new("TextLabel")
    scaleLbl.Size=UDim2.new(1,-20,0,16)
    scaleLbl.Position=UDim2.new(0,10,0,40)
    scaleLbl.BackgroundTransparency=1
    scaleLbl.Text="界面缩放  90%"
    scaleLbl.TextColor3=CFG.ui.muted
    scaleLbl.TextSize=11
    scaleLbl.Font=Enum.Font.BuilderSansMedium
    scaleLbl.TextXAlignment=Enum.TextXAlignment.Left
    scaleLbl.ZIndex=21
    scaleLbl.Parent=settings
    CFG.ui.scaleLbl=scaleLbl
    local scaleVals={0.8,0.9,1.0,1.1,1.25}
    local function scaleBtn(v,x)
        local sb=bigBtn(settings,string.format("%d%%",math.floor(v*100+0.5)),
            UDim2.new(0,x,0,62),UDim2.new(0,54,0,24),CFG.ui.card2,nil,11)
        CFG.ui.scaleBtns[#CFG.ui.scaleBtns+1]={btn=sb,v=v}
        bind(sb,function() CFG.ui.setScale(v) end)
    end
    for i,v in ipairs(scaleVals) do scaleBtn(v,15+(i-1)*58) end
    CFG.ui.setScale(CFG.ui.scale)
end

local themeBtn=bigBtn(settings,"主题："..T.name.."  ▸",UDim2.new(0,15,0,98),UDim2.new(1,-30,0,30),Color3.fromRGB(247,249,252),nil,12)
themeBtn.Name="BtnTheme"
themeBtn.TextColor3=T.pri
local function setRow(label,y)
    local l=Instance.new("TextLabel")
    l.Size=UDim2.new(1,-20,0,16)
    l.Position=UDim2.new(0,10,0,y)
    l.BackgroundTransparency=1
    l.Text=label
    l.TextColor3=CFG.ui.muted
    l.TextSize=11
    l.Font=Enum.Font.BuilderSansMedium
    l.TextXAlignment=Enum.TextXAlignment.Left
    l.ZIndex=21
    l.Parent=settings
end
setRow("方块截面粗细 / 移动数值 见建造页",140)
local help2=Instance.new("TextLabel")
help2.Size=UDim2.new(1,-24,0,150)
help2.Position=UDim2.new(0,12,0,162)
help2.BackgroundTransparency=1
help2.Text="坐标：世界坐标=鼠标射线拾取；局部 X/Y/Z=相对偏移（默认0）。\n识别：点「识别坐标」，世界左键逐点记录，依次连线；\n「停止识别」只退出拾取，不丢失已记录的点。\n鼠标跟随临时线：仅预览，不参与生成/统计/填充。\n\n边框单段最大长度：按总长自动算段数，默认 20。\n填充设置：最大长度/最小尺寸/自动合并/优先大块/\n边界检测/尖角优化；「通用优化填充」关掉可对比旧算法。\n\n生成统计：边框数、填充数(前→后)、总数、减少比例、\n溢出数、缝隙率、几何误差；生成前后都显示。"
help2.TextColor3=Color3.fromRGB(107,114,128)
help2.TextSize=11
help2.Font=Enum.Font.BuilderSans
help2.TextXAlignment=Enum.TextXAlignment.Left
help2.TextYAlignment=Enum.TextYAlignment.Top
help2.TextWrapped=true
help2.ZIndex=21
help2.Parent=settings

local settingsOpen=false
bind(setBtn,function() settingsOpen=not settingsOpen; settings.Visible=settingsOpen end)
bind(setClose,function() settingsOpen=false; settings.Visible=false end)

local function recolor(oldT,newT)
    local function walk(o)
        for _,c in ipairs(o:GetChildren()) do
            if c:IsA("GuiObject") then
                if c.BackgroundColor3==oldT.pri then c.BackgroundColor3=newT.pri
                elseif c.BackgroundColor3==oldT.sec then c.BackgroundColor3=newT.sec
                elseif c.BackgroundColor3==oldT.acc then c.BackgroundColor3=newT.acc end
                if c.TextColor3==oldT.pri then c.TextColor3=newT.pri end
            end
            walk(c)
        end
    end
    walk(sg)
end
bind(themeBtn,function()
    local old=T
    themeIdx=themeIdx%#THEMES+1
    T=THEMES[themeIdx]
    recolor(old,T)
    accent.BackgroundColor3=T.pri
    logo.BackgroundColor3=T.pri
    if CFG.ui.logoGrad then
        CFG.ui.logoGrad.Color=ColorSequence.new({ColorSequenceKeypoint.new(0,T.pri),ColorSequenceKeypoint.new(1,T.sec)})
    end
    if CFG.ui.accentGrad then
        CFG.ui.accentGrad.Color=ColorSequence.new({ColorSequenceKeypoint.new(0,T.pri),ColorSequenceKeypoint.new(1,T.sec)})
    end
    if CFG.ui.miniGrad then
        CFG.ui.miniGrad.Color=ColorSequence.new({ColorSequenceKeypoint.new(0,T.pri),ColorSequenceKeypoint.new(1,T.sec)})
    end
    CFG.ui.tabStyle(tabBuild,activeTab=="build")
    CFG.ui.tabStyle(tabBlock,activeTab=="block")
    CFG.ui.tabStyle(CFG.toolkit.tab,activeTab=="tools")
    CFG.ui.tabStyle(CFG.toolkit.comboTab,activeTab=="combo")
    CFG.ui.tabStyle(tabHome,activeTab=="home")
    genBtn.BackgroundColor3=T.pri
    BP_UI.genBtn.BackgroundColor3=T.pri
    pcall(function()
        local gsc=CFG.ui.tint(T.pri,0.7)
        local s1=genBtn:FindFirstChildOfClass("UIStroke"); if s1 then s1.Color=gsc end
        local s2=BP_UI.genBtn:FindFirstChildOfClass("UIStroke"); if s2 then s2.Color=gsc end
        local s3=settings:FindFirstChildOfClass("UIStroke"); if s3 then s3.Color=T.pri end
    end)
    themeBtn.Text="主题："..T.name.."  ▸"
    themeBtn.TextColor3=T.pri
    CFG.ui.setScale(CFG.ui.scale)
    refreshPoints()
    for _,fn in ipairs(CFG.ui.syncFns) do pcall(fn) end
end)

-- ============================================================
-- 最小化成小图标 / 关闭
-- ============================================================
local miniIcon=Instance.new("TextButton")
miniIcon.Name="MiniIcon"
CFG.ui.miniPos={x=-18,y=70}   -- v2.8 胶囊位置（像素偏移，拖动时累加，不读 UDim2 避免算术陷阱）
miniIcon.Size=UDim2.new(0,128,0,40)
miniIcon.AnchorPoint=Vector2.new(1,0)   -- 贴右边缘锚点：缩放时右边距不变
miniIcon.Position=UDim2.new(1,CFG.ui.miniPos.x,0,CFG.ui.miniPos.y)
miniIcon.BackgroundColor3=T.pri
miniIcon.Text="❀  玫瑰花脚本"
miniIcon.TextColor3=Color3.new(1,1,1)
miniIcon.TextSize=13
miniIcon.Font=Enum.Font.BuilderSansBold
miniIcon.BorderSizePixel=0
miniIcon.Active=true
miniIcon.Draggable=false          -- v2.8 改自定义拖动（原生 Draggable 容易被窗口/输入吃掉）
miniIcon.AutoButtonColor=false
miniIcon.Visible=false
miniIcon.ZIndex=30
miniIcon.Parent=sg
corner(miniIcon,20)
CFG.ui.miniGrad=grad(miniIcon,ColorSequence.new({ColorSequenceKeypoint.new(0,T.pri),ColorSequenceKeypoint.new(1,T.sec)}),35)
stroke(miniIcon,Color3.new(1,1,1),1.4,0.35)
CFG.ui.miniScale=Instance.new("UIScale")
CFG.ui.miniScale.Scale=CFG.ui.scale
CFG.ui.miniScale.Parent=miniIcon

local function restore()
    minimized=false
    win.Visible=true
    miniIcon.Visible=false
    schedulePreview()
end
bind(minBtn,function()
    minimized=not minimized
    win.Visible=not minimized
    miniIcon.Visible=minimized
    if minimized then clearPreview() else schedulePreview() end
end)

-- v2.8 胶囊自定义拖动：拖动只移动，不触发还原；纯点击才还原
-- （PC 用鼠标位置、触屏用触点位置，鼠标移出胶囊也能继续拖）
CFG.ui.miniDrag=nil
CFG.ui.miniMoved=false
CFG.ui.miniConn=nil
CFG.ui.xy=function(o)
    if o==nil then return nil end
    local ok,x,y=pcall(function() return o.X,o.Y end)
    if ok and type(x)=="number" and type(y)=="number" then return x,y end
    return nil
end
CFG.ui.miniStop=function()
    if CFG.ui.miniConn then
        pcall(function() CFG.ui.miniConn:Disconnect() end)
        CFG.ui.miniConn=nil
    end
    if CFG.ui.miniDrag then
        CFG.ui.miniMoved=CFG.ui.miniDrag.moved
        CFG.ui.miniDrag=nil
    end
end
miniIcon.InputBegan:Connect(function(inp,gpe)
    if gpe then return end
    local ut=inp.UserInputType
    if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
    local px,py=CFG.ui.xy(inp.Position)
    if not px then px,py=CFG.ui.xy(UIS:GetMouseLocation()) end
    if not px then return end
    CFG.ui.miniDrag={bx=CFG.ui.miniPos.x,by=CFG.ui.miniPos.y,x=px,y=py,moved=false}
    CFG.ui.miniMoved=false
    if CFG.ui.miniConn then pcall(function() CFG.ui.miniConn:Disconnect() end) end
    CFG.ui.miniConn=UIS.InputChanged:Connect(function(input)
        local d=CFG.ui.miniDrag
        if not d then return end
        local it=input.UserInputType
        if it~=Enum.UserInputType.MouseMovement and it~=Enum.UserInputType.Touch then return end
        local px,py=CFG.ui.xy(input.Position)
        if not px then px,py=CFG.ui.xy(UIS:GetMouseLocation()) end
        if not px then return end
        local dx,dy=px-d.x,py-d.y
        if math.abs(dx)>3 or math.abs(dy)>3 then d.moved=true end
        CFG.ui.miniPos.x=d.bx+dx
        CFG.ui.miniPos.y=d.by+dy
        miniIcon.Position=UDim2.new(1,CFG.ui.miniPos.x,0,CFG.ui.miniPos.y)
    end)
end)
miniIcon.InputEnded:Connect(function(inp)
    local ut=inp.UserInputType
    if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
    CFG.ui.miniStop()
end)
miniIcon.MouseButton1Click:Connect(function()
    if (CFG.ui.miniDrag and CFG.ui.miniDrag.moved) or CFG.ui.miniMoved then
        CFG.ui.miniMoved=false
        return
    end
    restore()
end)
bind(closeBtn,function()
    RUNTIME.alive=false
    if pickConn then pcall(function() pickConn:Disconnect() end) end
    if BLOCK_PICK.conn then pcall(function() BLOCK_PICK.conn:Disconnect() end) end
    if BLOCK_PICK.connEnd then pcall(function() BLOCK_PICK.connEnd:Disconnect() end) end
    if BLOCK_PICK.connMove then pcall(function() BLOCK_PICK.connMove:Disconnect() end) end
    if BLOCK_PICK.hover and BLOCK_PICK.hover.Parent then pcall(function() BLOCK_PICK.hover:Destroy() end) end
    -- v2.5 自动对齐模块：停止选方块、断开输入、清预览与悬停
    if CFG.toolkit.align then
        local AL=CFG.toolkit.align
        AL.picking=false
        if AL.conn then pcall(function() AL.conn:Disconnect() end) end
        if AL.connEnd then pcall(function() AL.connEnd:Disconnect() end) end
        if AL.connMove then pcall(function() AL.connMove:Disconnect() end) end
        if AL.hover and AL.hover.Parent then pcall(function() AL.hover:Destroy() end) end
        if AL.clearPreview then AL.clearPreview() end
    end
    tw(win,0.2,{BackgroundTransparency=1})
    task.wait(0.2)
    clearPreview()
    -- v2.7.1 圆形拼圆：断开识别圆心输入
    if CFG.toolkit.circle then
        local CC=CFG.toolkit.circle
        CC.picking=false
        if CC.conn then pcall(function() CC.conn:Disconnect() end) end
        pcall(CC.clearPreview)
    end  -- v2.7
    -- v3.0 工具结合版：停点选、断输入、收手柄/代理
    if CFG.toolkit.combo and CFG.toolkit.combo.destroy then pcall(CFG.toolkit.combo.destroy) end
    if CFG.toolkit.sel then pcall(CFG.toolkit.sel.destroy) end  -- v2.7 清高亮/框UI
    if CFG.ui.vx and CFG.ui.vx.stop then pcall(CFG.ui.vx.stop) end
    sg:Destroy()
    ENV.__BAFT_P2P_API=nil
end)

-- ============================================================
-- v2.9 纯白主题：悬停 / 输入聚焦 / 主按钮脉冲
-- 必须在所有 bind() 之后统一挂接，避免抢占测试读取的首个回调
-- ============================================================
pcall(function()
    local function walk(o,fn)
        for _,c in ipairs(o:GetChildren()) do fn(c); walk(c,fn) end
    end
    local hoverData={}
    -- 1) 统一去掉文字描边阴影；输入框加 1px 浅灰描边 + 聚焦主色光晕
    walk(sg,function(o)
        if o:IsA("TextLabel") or o:IsA("TextButton") or o:IsA("TextBox") then
            pcall(function() o.TextStrokeTransparency=1 end)
        end
        if o:IsA("ScrollingFrame") then
            pcall(function()
                o.ScrollBarThickness=4
                o.ScrollBarImageColor3=CFG.ui.faint
                o.ScrollBarImageTransparency=0.15
            end)
        end
        if o:IsA("TextBox") then
            local st=o:FindFirstChildOfClass("UIStroke")
            if not st then st=Instance.new("UIStroke"); st.Parent=o end
            st.Color=CFG.ui.line; st.Thickness=1; st.Transparency=0.15
            o.Focused:Connect(function()
                st.Color=T.pri; st.Thickness=1.5; st.Transparency=0
            end)
            o.FocusLost:Connect(function()
                st.Color=CFG.ui.line; st.Thickness=1; st.Transparency=0.15
            end)
        elseif o:IsA("Frame") or o:IsA("TextLabel") then
            -- 浅灰底卡片/行：补一条极淡的 1px 边框（无阴影的轻量近似）
            pcall(function()
                if o.BackgroundColor3==CFG.ui.input and not o:FindFirstChildOfClass("UIStroke") then
                    local st=Instance.new("UIStroke")
                    st.Color=CFG.ui.line; st.Thickness=1; st.Transparency=0.45
                    st.Parent=o
                end
            end)
        end
    end)
    -- 2) 按钮悬停：背景轻微压暗 + 描边转主色；用守卫避免覆盖切换/主题色
    walk(sg,function(o)
        if o:IsA("TextButton") and o.Name~="MiniIcon" then
            local st=o:FindFirstChildOfClass("UIStroke")
            local main=(o==genBtn or o==BP_UI.genBtn)
            o.MouseEnter:Connect(function()
                local nb=CFG.ui.shade(o.BackgroundColor3,main and 0.10 or 0.07)
                hoverData[o]={bg=o.BackgroundColor3,sc=st and st.Color,stp=st and st.Transparency,nb=nb}
                o.BackgroundColor3=nb
                if st and not main then st.Color=T.pri; st.Transparency=0.35 end
            end)
            o.MouseLeave:Connect(function()
                local d=hoverData[o]; if not d then return end
                if o.BackgroundColor3==d.nb then o.BackgroundColor3=d.bg end
                if st and not main and st.Color==T.pri and d.sc~=nil then
                    st.Color=d.sc; st.Transparency=d.stp
                end
                hoverData[o]=nil
            end)
        end
    end)
    -- 3) 主按钮轻微脉冲：单条无限往返 Tween（不占用循环，mock 下也安全）
    for _,b in ipairs({genBtn,BP_UI.genBtn}) do
        local st=b:FindFirstChildOfClass("UIStroke")
        if st then
            st.Transparency=0.25
            pcall(function()
                TweenService:Create(st,
                    TweenInfo.new(1.6,Enum.EasingStyle.Sine,Enum.EasingDirection.InOut,-1,true),
                    {Transparency=0.75}):Play()
            end)
        end
    end
end)

-- ============================================================
-- VX 视觉层（v3 · 白蓝组合）：四角缩放 / 主页 / 页面切换动画 / 加载动画 / 动态通知
-- 纯视觉：不改任何功能回调、算法、API 字段；所有状态挂 CFG.ui.vx。
-- 四角拖动的 UIS.InputChanged 按需连接（仅拖动期间），保证初始化零 UIS 连接。
-- ============================================================
;(function()
local VX={}
CFG.ui.vx=VX
VX.conns={}
VX.dragConn=nil
VX.drag=nil
-- 白蓝令牌（不动原主题色）
VX.C={
  blue =Color3.fromRGB(37,99,235),    -- 主色
  blue2=Color3.fromRGB(59,130,246),   -- 副色
  blueBg=Color3.fromRGB(239,246,255),
  white=Color3.fromRGB(255,255,255),
  ink  =Color3.fromRGB(30,41,59),
  muted=Color3.fromRGB(100,116,139),
  ok   =Color3.fromRGB(5,150,105),
  warn =Color3.fromRGB(217,119,6),
  err  =Color3.fromRGB(239,68,68),
  info =Color3.fromRGB(37,99,235),
}
local C=VX.C
local UIS=game:GetService("UserInputService")
VX.mkCorner=CFG.ui.vxCorner
VX.mkStroke=CFG.ui.vxStroke
local function track(c) if c then VX.conns[#VX.conns+1]=c end return c end
local function clamp(x,a,b) if x<a then return a end if x>b then return b end return x end
-- InputObject.Position 在实机是 userdata，不能用 table 类型判断
local function pt(o,ax,ay)
  local x,y=ax or 0,ay or 0
  pcall(function()
    if o then
      local px,py=o.X,o.Y
      if type(px)=="number" then x=px end
      if type(py)=="number" then y=py end
    end
  end)
  return x,y
end

-- ---------- 工具：有限步动画（实机平滑；mock 同步到终态；无逐帧常驻） ----------
VX.anim=function(obj,steps,fn)
  if not obj then return end
  for i=1,steps do
    pcall(fn,i,steps)
    task.wait(0.025)
  end
  pcall(fn,steps,steps)
end

-- ============================================================
-- 1) 窗口四角拖动缩放
-- ============================================================
VX.resize={W=760,H=700,px=0,py=0,minW=520,minH=460,maxW=1400,maxH=1000,corners={}}
local R=VX.resize
R.hover=0  -- 当前鼠标停在角柄上的数量：停在角柄时保持原生拖动关闭，方便连续缩放
-- 角标显隐：默认不显示，鼠标靠近窗口四角 70px 内才浮现
VX.grips={list={}}
local G=VX.grips
VX.grips.show=function(x,y)
  if R.drag then return end
  -- MouseMoved 的 x/y 是相对窗口左上角的局部坐标；AbsoluteSize 在实机是 userdata
  local sw,sh=760,700
  pcall(function()
    local asz=win.AbsoluteSize
    if asz then
      local w,h=asz.X,asz.Y
      if type(w)=="number" then sw=w end
      if type(h)=="number" then sh=h end
    end
  end)
  for _,g in ipairs(G.list) do
    local cx=(g.sx==1) and sw or 0
    local cy=(g.sy==1) and sh or 0
    local on=(math.abs(x-cx)<=70 and math.abs(y-cy)<=70)
    pcall(function() g.b1.Visible=on; g.b2.Visible=on end)
  end
end
VX.grips.hide=function()
  for _,g in ipairs(G.list) do pcall(function() g.b1.Visible=false; g.b2.Visible=false end) end
end
-- 原生拖动后 win.Position 已变、R.px/py 还是旧值；缩放前同步，避免跳回原位
local function syncPos()
  pcall(function()
    local p=win.Position
    if p and p.X and p.Y and type(p.X.Offset)=="number" and type(p.Y.Offset)=="number" then
      R.px,R.py=p.X.Offset,p.Y.Offset
    end
  end)
end
-- 拖动收尾：断开按需 UIS 连接；鼠标不在角柄上时恢复原生拖动（关键修复）
VX.dragEnd=function()
  if not R.drag then return end
  R.drag=nil
  if R.dragConn then pcall(function() R.dragConn:Disconnect() end) end
  R.dragConn=nil
  if R.endConn then pcall(function() R.endConn:Disconnect() end) end
  R.endConn=nil
  if (R.hover or 0)==0 then pcall(function() win.Draggable=true end) end
end
-- 纯函数：corner∈{TL,TR,BL,BR}, dx/dy 为屏幕像素增量；内部换算 /scale 并补偿锚点
VX.resize.apply=function(corner,dx,dy)
  syncPos()
  local sc=CFG.ui.scale or 1
  if sc<=0 then sc=1 end
  local lx,ly=dx/sc,dy/sc
  local w0,h0=R.W,R.H
  local w,h,sx,sy=w0,h0,0,0
  if corner=="TL" then w=w0-lx; h=h0-ly; sx=-1; sy=-1
  elseif corner=="TR" then w=w0+lx; h=h0-ly; sx=1; sy=-1
  elseif corner=="BL" then w=w0-lx; h=h0+ly; sx=-1; sy=1
  elseif corner=="BR" then w=w0+lx; h=h0+ly; sx=1; sy=1
  else return false end
  local nw=clamp(w,R.minW,R.maxW)
  local nh=clamp(h,R.minH,R.maxH)
  -- AnchorPoint=(0.5,0.5)：被拖的那个角要保持不动，中心按实际生效增量反方向补偿
  R.px=R.px+sx*(nw-w0)/2
  R.py=R.py+sy*(nh-h0)/2
  R.W,R.H=nw,nh
  pcall(function()
    win.Size=UDim2.new(0,nw,0,nh)
    win.Position=UDim2.new(0.5,R.px,0.5,R.py)
    if CFG.ui.vx.sizeLbl then CFG.ui.vx.sizeLbl.Text=math.floor(nw).." × "..math.floor(nh) end
  end)
  return true
end
-- 创建 4 个角柄：彩色角标默认隐藏（鼠标靠近才显示），透明 hit 始终可点
local CORNERS={
  {n="TL",sx=0,sy=0,px=0,py=0},
  {n="TR",sx=1,sy=0,px=1,py=0},
  {n="BL",sx=0,sy=1,px=0,py=1},
  {n="BR",sx=1,sy=1,px=1,py=1},
}
for i=1,#CORNERS do
  local c=CORNERS[i]
  local g=Instance.new("Frame")
  g.Name="VXGrip"..c.n
  g.Size=UDim2.new(0,30,0,30)
  g.Position=UDim2.new(c.px,(c.sx==1 and -30 or 0),c.py,(c.sy==1 and -30 or 0))
  g.BackgroundTransparency=1
  g.BorderSizePixel=0
  g.Active=false
  g.ZIndex=30
  g.Parent=win
  local bar=Instance.new("Frame"); bar.BackgroundColor3=C.blue; bar.BorderSizePixel=0; bar.ZIndex=31; bar.Parent=g; bar.Visible=false
  local bar2=Instance.new("Frame"); bar2.BackgroundColor3=C.blue2; bar2.BorderSizePixel=0; bar2.ZIndex=31; bar2.Parent=g; bar2.Visible=false
  if c.sx==0 then bar.Size=UDim2.new(0,3,0,20); bar.Position=UDim2.new(0,5,0,5)
  else bar.Size=UDim2.new(0,3,0,20); bar.Position=UDim2.new(1,-8,0,5) end
  if c.sy==0 then bar2.Size=UDim2.new(0,20,0,3); bar2.Position=UDim2.new(0,5,0,5)
  else bar2.Size=UDim2.new(0,20,0,3); bar2.Position=UDim2.new(0,5,1,-8) end
  local hit=Instance.new("TextButton")
  hit.Name="VXGripHit"..c.n; hit.Size=UDim2.new(1,0,1,0); hit.BackgroundTransparency=1
  hit.Text=""; hit.ZIndex=33; hit.Active=true; hit.AutoButtonColor=false; hit.Parent=g
  -- 按下前就关掉窗口原生拖动，避免原生拖拽抢走角柄输入
  track(hit.MouseEnter:Connect(function()
    R.hover=(R.hover or 0)+1
    pcall(function() win.Draggable=false end)
  end))
  track(hit.MouseLeave:Connect(function()
    R.hover=math.max(0,(R.hover or 1)-1)
    if not R.drag and R.hover==0 then pcall(function() win.Draggable=true end) end
  end))
  track(hit.InputBegan:Connect(function(inp,gpe)
    if gpe then return end
    local ut=inp and inp.UserInputType
    if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
    if R.dragConn then return end
    local mx,my=pt(inp.Position,(MOCK_MOUSE and MOCK_MOUSE.X) or 0,(MOCK_MOUSE and MOCK_MOUSE.Y) or 0)
    R.drag={corner=c.n,mx=mx,my=my}
    pcall(function() win.Draggable=false; bar.Visible=true; bar2.Visible=true end)
    R.dragConn=track(UIS.InputChanged:Connect(function(mv)
      if not R.drag then return end
      local mt=mv and mv.UserInputType
      if mt~=Enum.UserInputType.MouseMovement and mt~=Enum.UserInputType.Touch then return end
      local x,y=pt(mv and mv.Position,R.drag.mx,R.drag.my)
      VX.resize.apply(R.drag.corner,x-R.drag.mx,y-R.drag.my)
      R.drag.mx,R.drag.my=x,y
    end))
    -- 鼠标在窗口外松开时 hit.InputEnded 不一定触发，用 UIS 兜底（同样按需断开）
    R.endConn=track(UIS.InputEnded:Connect(function(inp)
      if not R.drag then return end
      local ut=inp and inp.UserInputType
      if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
      VX.dragEnd()
    end))
  end))
  track(hit.InputEnded:Connect(function(inp)
    if not R.drag then return end
    local ut=inp and inp.UserInputType
    if ut~=Enum.UserInputType.MouseButton1 and ut~=Enum.UserInputType.Touch then return end
    VX.dragEnd()
  end))
  G.list[#G.list+1]={frame=g,hit=hit,b1=bar,b2=bar2,sx=c.sx,sy=c.sy,corner=c.n}
  R.corners[#R.corners+1]=g
end
track(win.MouseMoved:Connect(function(x,y) pcall(G.show,x,y) end))
track(win.MouseLeave:Connect(function() G.hide() end))

-- ============================================================
-- 2) 窗口尺寸标签（随四角缩放更新）
-- ============================================================
local slbl=Instance.new("TextLabel")
slbl.Name="VXSizeLbl"; slbl.Size=UDim2.new(0,120,0,18); slbl.Position=UDim2.new(1,-130,1,-20)
slbl.BackgroundTransparency=1; slbl.TextColor3=C.muted; slbl.TextSize=9; slbl.ZIndex=9
slbl.Text="760 × 700"; slbl.Parent=win
VX.sizeLbl=slbl

-- ============================================================
-- 3) 页面切换动画：淡入淡出 + 滑动 + 内容过渡（注册在 tab 的附加 click，不影响 bind 首个回调）
-- ============================================================
VX.page={last=nil}
VX.page.anim=function(which)
  local map={home=CFG.ui.homeBody,build=body,block=blockBody,tools=CFG.toolkit.body}
  local el=map[which]
  if not el then return false end
  VX.page.last=which
  -- 内容过渡：白幕淡出 + 容器上滑回位
  local veil=el:FindFirstChild("VXVeil")
  if not veil then
    veil=Instance.new("Frame"); veil.Name="VXVeil"; veil.Size=UDim2.new(1,0,1,0)
    veil.BackgroundColor3=C.white; veil.BackgroundTransparency=1; veil.BorderSizePixel=0
    veil.ZIndex=1; veil.Parent=el
  end
  pcall(function() veil.BackgroundTransparency=0.55 end)
  VX.anim(veil,8,function(i,n) veil.BackgroundTransparency=0.55*(1-i/n) end)
  return true
end
local TABS={{tabHome,"home"},{tabBuild,"build"},{tabBlock,"block"},{CFG.toolkit.tab,"tools"}}
for i=1,#TABS do
  local b,which=TABS[i][1],TABS[i][2]
  track(b.MouseButton1Click:Connect(function()
    pcall(VX.page.anim,which)
    if VX.home and VX.home.hide then pcall(VX.home.hide) end
  end))
end

-- ============================================================
-- 4) 加载动画：进度条 + 旋转指示器 + 加载状态（手动 show/set/hide，无常驻循环）
-- ============================================================
VX.load={shown=false,progress=0}
local LD=VX.load
local cover=Instance.new("Frame")
cover.Name="VXLoader"; cover.Size=UDim2.new(0,260,0,96); cover.AnchorPoint=Vector2.new(0.5,0.5)
cover.Position=UDim2.new(0.5,0,0.5,0); cover.BackgroundColor3=C.white; cover.BorderSizePixel=0
cover.ZIndex=40; cover.Visible=false; cover.Parent=win
VX.mkCorner(cover,12); VX.mkStroke(cover,C.blue2,1,0.15)
local spin=Instance.new("TextLabel")
spin.Name="VXSpin"; spin.Size=UDim2.new(0,24,0,24); spin.Position=UDim2.new(0,14,0,16)
spin.BackgroundTransparency=1; spin.Text="◌"; spin.TextColor3=C.blue; spin.TextSize=20; spin.ZIndex=41; spin.Parent=cover
local lmsg=Instance.new("TextLabel")
lmsg.Name="VXLoadMsg"; lmsg.Size=UDim2.new(1,-50,0,22); lmsg.Position=UDim2.new(0,44,0,20)
lmsg.BackgroundTransparency=1; lmsg.TextColor3=C.ink; lmsg.TextSize=12; lmsg.Text="加载中…"; lmsg.ZIndex=41; lmsg.Parent=cover
local pbg=Instance.new("Frame")
pbg.Name="VXProgBg"; pbg.Size=UDim2.new(1,-28,0,10); pbg.Position=UDim2.new(0,14,0,58)
pbg.BackgroundColor3=C.blueBg; pbg.BorderSizePixel=0; pbg.ZIndex=41; pbg.Parent=cover
VX.mkCorner(pbg,5)
local pfill=Instance.new("Frame")
pfill.Name="VXProgFill"; pfill.Size=UDim2.new(0,0,1,0); pfill.BackgroundColor3=C.blue
pfill.BorderSizePixel=0; pfill.ZIndex=42; pfill.Parent=pbg
VX.mkCorner(pfill,5)
LD.show=function(msg)
  LD.shown=true; pcall(function() cover.Visible=true; lmsg.Text=msg or "加载中…" end)
end
LD.set=function(p)
  p=clamp(tonumber(p) or 0,0,1); LD.progress=p
  pcall(function() pfill.Size=UDim2.new(p,0,1,0) end)
  local glyphs={"◌","◒","◐","◓"}
  pcall(function() spin.Text=glyphs[(math.floor(p*4)%4)+1] end)
end
LD.hide=function()
  LD.shown=false; pcall(function() cover.Visible=false end)
end
-- 演示：有限步推进，结束后保留最后一帧（不常驻）
LD.sim=function()
  LD.show("正在加载…")
  VX.anim(pfill,10,function(i,n) LD.set(i/n) end)
  return true
end

-- ============================================================
-- 5) 动态通知：成功/警告/错误/信息 + 光效反馈（toast，最多保留 5 条）
-- ============================================================
VX.notify={items={}}
local NT=VX.notify
local host=Instance.new("Frame")
host.Name="VXToastHost"; host.Size=UDim2.new(0,300,0,1); host.Position=UDim2.new(1,-310,0,54)
host.BackgroundTransparency=1; host.BorderSizePixel=0; host.ZIndex=50; host.Parent=sg
VX.notify.kind=function(msg)
  local s=tostring(msg or "")
  if string.find(s,"失败") or string.find(s,"错误") or string.find(s,"无法") or string.find(s,"不能") then return "err" end
  if string.find(s,"警告") or string.find(s,"注意") then return "warn" end
  if string.find(s,"完成") or string.find(s,"成功") or string.find(s,"已生成") or string.find(s,"就绪") then return "ok" end
  return "info"
end
VX.notify.push=function(msg,kind)
  kind=kind or VX.notify.kind(msg)
  local col=C[kind] or C.info
  local icon=({ok="✓",warn="!",err="×",info="i"})[kind] or "i"
  local card=Instance.new("Frame")
  card.Size=UDim2.new(1,0,0,36); card.BackgroundColor3=C.white; card.BorderSizePixel=0; card.ZIndex=51; card.Parent=host
  VX.mkCorner(card,8); VX.mkStroke(card,col,1,0.2)
  local bar=Instance.new("Frame"); bar.Size=UDim2.new(0,4,1,-8); bar.Position=UDim2.new(0,0,0,4)
  bar.BackgroundColor3=col; bar.BorderSizePixel=0; bar.ZIndex=52; bar.Parent=card
  local ic=Instance.new("TextLabel"); ic.Size=UDim2.new(0,24,0,24); ic.Position=UDim2.new(0,10,0,6)
  ic.BackgroundTransparency=1; ic.Text=icon; ic.TextColor3=col; ic.TextSize=15; ic.ZIndex=52; ic.Parent=card
  local tx=Instance.new("TextLabel"); tx.Size=UDim2.new(1,-42,1,0); tx.Position=UDim2.new(0,38,0,0)
  tx.BackgroundTransparency=1; tx.Text=tostring(msg or ""); tx.TextColor3=C.ink; tx.TextSize=11
  tx.TextXAlignment=Enum.TextXAlignment.Left; tx.ZIndex=52; tx.Parent=card
  NT.items[#NT.items+1]={msg=msg,kind=kind,card=card}
  if #NT.items>5 then local old=table.remove(NT.items,1); pcall(function() if old.card then old.card:Destroy() end end) end
  -- 光效反馈：描边透明度淡入
  local st=card:FindFirstChildOfClass("UIStroke")
  if st then VX.anim(st,6,function(i,n) st.Transparency=0.6*(1-i/n) end) end
  return kind
end
VX.notify.clear=function()
  for _,it in ipairs(NT.items) do pcall(function() if it.card then it.card:Destroy() end end) end
  NT.items={}
end

-- ============================================================
-- 7) 主页内容：欢迎 / 功能说明 / 快捷入口 / 操作提示（白蓝卡片）
--    标签与容器已在主脚本中创建；这里只填内容，不新增持久 UIS 连接。
-- ============================================================
local function api() return getgenv().__BAFT_P2P_API end
VX.home={btns={}}
local H=VX.home
local home=CFG.ui.homeBody
local function hCard(title,y,h)
  local c=Instance.new("Frame")
  c.Size=UDim2.new(1,-32,0,h); c.Position=UDim2.new(0,16,0,y)
  c.BackgroundColor3=CFG.ui.card; c.BorderSizePixel=0; c.ZIndex=6; c.Parent=home
  VX.mkCorner(c,12); VX.mkStroke(c,CFG.ui.line,1,0.18)
  local t=Instance.new("TextLabel")
  t.Size=UDim2.new(1,-24,0,22); t.Position=UDim2.new(0,12,0,10)
  t.BackgroundTransparency=1; t.Text=title; t.TextColor3=C.blue
  t.TextSize=13; t.Font=Enum.Font.SourceSans; t.TextXAlignment=Enum.TextXAlignment.Left
  t.ZIndex=7; t.Parent=c
  return c
end
local function hText(parent,text,y,h,ts,col)
  local t=Instance.new("TextLabel")
  t.Size=UDim2.new(1,-24,0,h); t.Position=UDim2.new(0,12,0,y)
  t.BackgroundTransparency=1; t.Text=text; t.TextColor3=col or CFG.ui.text
  t.TextSize=ts or 11; t.Font=Enum.Font.SourceSans
  t.TextXAlignment=Enum.TextXAlignment.Left; t.TextYAlignment=Enum.TextYAlignment.Top
  t.TextWrapped=true; t.ZIndex=7; t.Parent=parent
  return t
end
local welcome=hCard("❀  玫瑰花脚本 · 点对点建造",16,84)
hText(welcome,"v3.12.2  ·  白蓝组合版     作者：BY-NICE",32,20,12,CFG.ui.text)
hText(welcome,"在 Roblox 内把两点或方块连成杆件，并自动填充生成结构。请从上方标签或下方入口选择功能。",54,26,11,CFG.ui.muted)
local info=hCard("功能说明",112,160)
hText(info,"① 点对点：点「识别坐标」逐点记录，两点一线生成杆，支持偏移与实心填充。",32,20,11)
hText(info,"② 方块选定点对点：点选已有方块取中心，适合沿现有结构补杆 / 补面。",58,20,11)
hText(info,"③ 工具栏：圆形拼圆、智能吸附等进阶模块。",84,20,11)
hText(info,"④ 设置页：切换主题、调整段长与填充参数。",110,20,11)
hText(info,"提示：先在设置页确认方块尺寸与段长，再开始记点。",136,20,11,CFG.ui.muted)
local entry=hCard("快捷入口",284,176)
local function hBtn(text,sub,x,y,fn)
  local b=Instance.new("TextButton")
  b.Size=UDim2.new(0.45,-6,0,52); b.Position=UDim2.new(x,0,0,y)
  b.BackgroundColor3=C.white; b.TextColor3=C.ink; b.Text=text
  b.TextSize=14; b.Font=Enum.Font.SourceSans; b.TextTransparency=1
  b.BorderSizePixel=0; b.Active=true; b.AutoButtonColor=false
  b.ZIndex=8; b.ClipsDescendants=true; b.Parent=entry
  VX.mkCorner(b,14)
  local st=VX.mkStroke(b,C.blue2,1,0.18)
  grad(b,ColorSequence.new({
    ColorSequenceKeypoint.new(0,C.white),
    ColorSequenceKeypoint.new(1,C.blueBg),
  }),0)
  H.btns[#H.btns+1]=b
  -- 点击回调保持第一个连接，避免测试/调用顺序被反馈动画改变
  track(b.MouseButton1Click:Connect(fn))

  -- 主标题文字不渲染（探针/API 仍从 b.Text 读取入口名称），只保留副标题说明
  local subLbl=Instance.new("TextLabel")
  subLbl.Size=UDim2.new(1,-48,0,20); subLbl.Position=UDim2.new(0,14,0,16)
  subLbl.BackgroundTransparency=1; subLbl.Text=sub or ""; subLbl.TextColor3=C.ink
  subLbl.TextSize=12; subLbl.Font=Enum.Font.SourceSans
  subLbl.TextXAlignment=Enum.TextXAlignment.Left; subLbl.ZIndex=10; subLbl.Parent=b

  local arrow=Instance.new("TextLabel")
  arrow.Size=UDim2.new(0,22,0,36); arrow.Position=UDim2.new(1,-28,0,8)
  arrow.BackgroundTransparency=1; arrow.Text="›"; arrow.TextColor3=C.blue2
  arrow.TextSize=22; arrow.Font=Enum.Font.SourceSans
  arrow.TextXAlignment=Enum.TextXAlignment.Center; arrow.TextYAlignment=Enum.TextYAlignment.Center
  arrow.ZIndex=10; arrow.Parent=b

  local sc=Instance.new("UIScale"); sc.Scale=1; sc.Parent=b
  track(b.MouseEnter:Connect(function()
    pcall(function() st.Transparency=0.08; b.BackgroundColor3=C.white end)
  end))
  track(b.MouseLeave:Connect(function()
    pcall(function() st.Transparency=0.18; b.BackgroundColor3=C.white; sc.Scale=1 end)
  end))
  track(b.MouseButton1Down:Connect(function()
    pcall(function() sc.Scale=0.985; st.Transparency=0.04 end)
  end))
  track(b.MouseButton1Up:Connect(function()
    pcall(function() sc.Scale=1; st.Transparency=0.08 end)
  end))
  return b
end
local function go(which)
  return function()
    local a=api()
    if a and a.switchTab then pcall(a.switchTab,which) end
  end
end
local function tool(id)
  return function()
    local a=api()
    if not a then return end
    pcall(a.switchTab,"tools")
    pcall(CFG.toolkit.fn.show,id)
  end
end
H.btnBuild=hBtn("建造","逐点记录 · 连线生成杆件",0.03,50,go("build"))
H.btnTools=hBtn("工具栏","圆形拼圆 · 智能吸附等模块",0.52,50,go("tools"))
H.btnCircle=hBtn("圆形拼圆","算半径与分块数量",0.03,114,tool("circle_calc"))
H.btnBlock=hBtn("方块选定点对点","点选已有方块取中心",0.52,114,go("block"))
local tips=hCard("操作提示",476,126)
hText(tips,"· 拖动窗口四角可缩放界面；顶栏 −/+ 也可调缩放。",32,20,11)
hText(tips,"· 顶栏 ⚙ 打开设置，可切换主题、调整段长与填充参数。",58,20,11)
hText(tips,"· 迷你胶囊可拖到任意位置，点击它可还原窗口。",84,20,11)
CFG.ui.homeBtns=H.btns
CFG.ui.homeBtnBuild=H.btnBuild
CFG.ui.homeBtnTools=H.btnTools
CFG.ui.homeBtnCircle=H.btnCircle
CFG.ui.homeBtnBlock=H.btnBlock

-- ============================================================
-- 8) 数值输入字体：统一换成主流舒服的 SourceSans，去掉字体高亮
-- ============================================================
VX.fonts={count=0}
VX.fonts.apply=function()
  local n=0
  local function numeric(o)
    local t=tostring(o.Text or "")
    if tonumber(t) then return true end
    local nm=string.lower(tostring(o.Name or ""))
    if string.find(nm,"input",1,true) or string.find(nm,"box",1,true) then return true end
    return false
  end
  local function walk(o)
    for _,ch in ipairs(o:GetChildren()) do
      pcall(function()
        if ch:IsA("TextBox") and numeric(ch) then
          ch.Font=Enum.Font.SourceSans
          ch.TextColor3=CFG.ui.text
          ch.TextStrokeTransparency=1
          n=n+1
        end
      end)
      walk(ch)
    end
  end
  walk(sg)
  VX.fonts.count=n
  return n
end
VX.fonts.apply()

-- ============================================================
-- 6) 清理：断开本层所有连接（关闭按钮与全局 cleanup 都调用 VX.stop）
-- ============================================================
VX.stop=function()
  if R.dragConn then pcall(function() R.dragConn:Disconnect() end) R.dragConn=nil end
  if R.endConn then pcall(function() R.endConn:Disconnect() end) R.endConn=nil end
  R.drag=nil
  R.hover=0
  for _,c in ipairs(VX.conns) do pcall(function() c:Disconnect() end) end
  VX.conns={}
  pcall(G.hide)
  pcall(function() win.Draggable=true end)
end
end)()

-- ============================================================
-- 启动
-- ============================================================
refreshPoints()
setStatus("就绪 · 点「识别坐标」开始记点")
updateStatsUI()
schedulePreview()

local API={
    CFG=CFG, LINE=LINE, BLOCK_PICK=BLOCK_PICK, toBlocks=toBlocks, showPreview=showPreview,
    clearPreview=clearPreview, doBuild=doBuild, clearGenerated=clearGenerated,
    setPicking=setPicking, setBlockPicking=BP_FN.setBlockPicking, switchTab=BP_FN.switchTab,
    getActiveTab=function() return activeTab end,
    currentPoints=currentPoints, blockCenterPoint=blockCenterPoint, resolveBlock=resolveBlock,
    TOOL_UI=CFG.toolkit.ui, TOOL_FN=CFG.toolkit.fn, TOOL_MODULES=CFG.toolkit.modules,
    registerToolModule=CFG.toolkit.fn.register, showToolModule=CFG.toolkit.fn.show,
    listToolModules=CFG.toolkit.fn.list,
    ALIGN=CFG.toolkit.align,   -- v2.5 自动对齐模块状态/函数
    SEL=CFG.toolkit.sel,       -- v2.7 选中高亮/框选模块
    CIRCLE=CFG.toolkit.circle, -- v2.7 圆形拼圆计算器+生成器
    TRI=CFG.toolkit.tri,       -- v3.2 三角计算（四参数联动 + 圆锥计算器）
    GEO=CFG.toolkit.geometry,  -- v3.7 几何计算器（即时计算 + 分步解答）
    SF=CFG.toolkit.shapeFactory, -- v3.10 形状工厂（12 种参数化形状）
    COMBO=CFG.toolkit.combo,   -- v3.0 工具结合版（四周移动手柄 + 7 工具集成）
    bpToggleBlock=BP_FN.bpToggleBlock, RUNTIME=RUNTIME,
    getStats=function() local s=CFG.lastStats or {} return s end,
    getTrowelRF=getTrowelRF,
    updateTempLine=updateTempLine, clearTempLine=clearTempLine,
    mouseWorldPoint=mouseWorldPoint,
    UI={sg=sg,win=win,body=body,tabBuild=tabBuild,tabBlock=tabBlock,
        tabTools=CFG.toolkit.tab,tabHome=tabHome,tabCombo=CFG.toolkit.comboTab,
        comboBody=CFG.toolkit.comboBody,homeBody=CFG.ui.homeBody,
        homeBtns=CFG.ui.homeBtns,
        toolBody=CFG.toolkit.body,toolList=CFG.toolkit.ui.list,
        toolMount=CFG.toolkit.ui.mount,toolEmpty=CFG.toolkit.ui.empty,
        blockBody=blockBody,pickBtn=pickBtn,
        stopPickBtn=stopPickBtn,curPtLabel=curPtLabel,statsBox=statsBox,
        modeBtn=modeBtn,closeBtn2=closeBtn2,hullBtn=hullBtn,previewBtn=previewBtn,genBtn=genBtn,
        clearPrevBtn=clearPrevBtn,clearGenBtn=clearGenBtn,settings=settings,
        miniIcon=miniIcon,closeBtn=closeBtn,minBtn=minBtn,setBtn=setBtn,
        themeBtn=themeBtn,axisBoxes=axisBoxes,stepInput=stepInput,
        segInput=segInput,optFillBtn=optFillBtn,
        uiScale=CFG.ui.winScale,getScale=function() return CFG.ui.scale end,
        setScale=function(v) CFG.ui.setScale(v) end,
        bpPickBtn=BP_UI.pickBtn,bpStopBtn=BP_UI.stopBtn,bpClearBtn=BP_UI.clearBtn,bpUndoBtn=BP_UI.undoBtn,
        bpModeBtn=BP_UI.modeBtn,bpCloseBtn=BP_UI.closeBtn,bpHullBtn=BP_UI.hullBtn,bpPreviewBtn=BP_UI.previewBtn,
        bpGenBtn=BP_UI.genBtn,bpClearPrevBtn=BP_UI.clearPrevBtn,bpClearGenBtn=BP_UI.clearGenBtn,
        bpBlockBtn=BP_UI.blockBtn,bpPtsLabel=BP_UI.ptsLabel,bpCurLabel=BP_UI.curLabel,
        bpPtsBox=BP_UI.ptsBox,bpStatsBox=BP_UI.statsBox,bpStatus=BP_UI.status,
        setStatus=setStatus,refreshPoints=refreshPoints,restore=restore,
        updateStatsUI=function() updateStatsUI() end},
}
ENV.__BAFT_P2P_API=API
-- VX 视觉层：导出命名空间 + 包装导出 setStatus（内部 upvalue 调用不受影响）
if CFG.ui.vx then
  API.VX=CFG.ui.vx
  local _origSetStatus=API.UI.setStatus
  API.UI.setStatus=function(s)
    pcall(_origSetStatus,s)
    pcall(CFG.ui.vx.notify.push,s)
  end
end
ENV.__BAFT_P2P_CLEANUP=function()
    RUNTIME.alive=false
    if BLOCK_PICK.conn then pcall(function() BLOCK_PICK.conn:Disconnect() end) end
    if BLOCK_PICK.connEnd then pcall(function() BLOCK_PICK.connEnd:Disconnect() end) end
    if BLOCK_PICK.connMove then pcall(function() BLOCK_PICK.connMove:Disconnect() end) end
    if BLOCK_PICK.hover and BLOCK_PICK.hover.Parent then pcall(function() BLOCK_PICK.hover:Destroy() end) end
    -- v2.5 自动对齐模块
    if CFG.toolkit.align then
        local AL=CFG.toolkit.align
        AL.picking=false
        if AL.conn then pcall(function() AL.conn:Disconnect() end) end
        if AL.connEnd then pcall(function() AL.connEnd:Disconnect() end) end
        if AL.connMove then pcall(function() AL.connMove:Disconnect() end) end
        if AL.hover and AL.hover.Parent then pcall(function() AL.hover:Destroy() end) end
        if AL.clearPreview then pcall(AL.clearPreview) end
    end
    -- v2.7.1 圆形拼圆：断开识别圆心输入
    if CFG.toolkit.circle then
        local CC=CFG.toolkit.circle
        CC.picking=false
        if CC.conn then pcall(function() CC.conn:Disconnect() end) end
        pcall(CC.clearPreview)
    end  -- v2.7
    -- v3.3 三角计算：中止生成 + 断开拾取输入 + 清预览/高亮
    if CFG.toolkit.tri then
        local TR=CFG.toolkit.tri
        TR.picking=false
        TR.stopFlag=true
        TR.busy=false
        if TR.stopPick then pcall(TR.stopPick) end
        if TR.stopPreviewFollow then pcall(TR.stopPreviewFollow) end
        if TR.clearPreview then pcall(TR.clearPreview) end
        TR._queue={}
    end
    -- v3.0 工具结合版
    if CFG.toolkit.combo and CFG.toolkit.combo.destroy then pcall(CFG.toolkit.combo.destroy) end
    if CFG.toolkit.sel then pcall(CFG.toolkit.sel.destroy) end  -- v2.7 清高亮/框UI
    if CFG.ui.vx and CFG.ui.vx.stop then pcall(CFG.ui.vx.stop) end
    pcall(clearPreview)
end
