local Players=game:GetService("Players")
local RunService=game:GetService("RunService")
local TweenService=game:GetService("TweenService")
local UIS=game:GetService("UserInputService")

local LP=Players.LocalPlayer
local PG=LP:WaitForChild("PlayerGui")
local HUI=(gethui and gethui())or PG
local MOUSE=LP:GetMouse()

for _,parent in ipairs({PG,HUI})do
for _,oldName in ipairs({"合并工具UI","统一工具台","MergeSplash"})do
local old=parent:FindFirstChild(oldName)
if old then old:Destroy()end
end
end







local LIC=...
local LIC_CARD,LIC_HWID,LIC_SIG,LIC_SID

local Guard={alive=true,node=nil,target=nil,fp=nil}

do
local function mul32(a,b)
local a1,a0=math.floor(a/65536)%65536,a%65536
local b1,b0=math.floor(b/65536)%65536,b%65536
return(a0*b0+((a0*b1+a1*b0)%65536)*65536)%4294967296
end

local function fnv(s,seed)
local h=seed%4294967296
for i=1,#s do
h=mul32(bit32.bxor(h,string.byte(s,i)),16777619)
end
return h
end

local function notify(text,dur)
pcall(function()
game:GetService("StarterGui"):SetCore("SendNotification",{
Title="合并工具",Text=text,Duration=dur or 6,
})
end)
end

if type(LIC)~="table"
or type(LIC.card)~="string"or#LIC.card<4
or type(LIC.sig)~="string"or#LIC.sig<8 then
notify("授权校验失败：请通过卡密载入器启动",8)
warn("[合并工具UI] 未收到有效授权上下文，已停止加载")
return
end

LIC_CARD=LIC.card
LIC_HWID=LIC.hwid
LIC_SIG=LIC.sig
LIC_SID=LIC.sid or tostring(math.random(1,999999999))

local FP=string.format("%08x%08x%08x",
fnv(LIC_SIG..LIC_SID,0x811c9dc5),
fnv(LIC_CARD..tostring(LIC_HWID),0x9e3779b9),
fnv("bnl28|"..LIC_SID,0x85ebca6b))


LIC.card,LIC.hwid,LIC.sig,LIC.sid=nil,nil,nil,nil


for _,ch in ipairs(HUI:GetChildren())do
if ch:IsA("Folder")and string.sub(ch.Name,1,3)=="MG_"then
pcall(function()ch:Destroy()end)
end
end

local node=Instance.new("Folder")
node.Name=string.format("MG_%x",fnv(FP..tostring(os.clock()),0x27d4eb2f))
node:SetAttribute("V","2.8")
node:SetAttribute("K",FP)
node:SetAttribute("D",string.format("%08x",fnv(FP..LIC_SIG,0x165667b1)))
node.Parent=HUI

Guard.node=node
Guard.fp=FP

function Guard.check()
local n=Guard.node
if not n or n.Parent~=HUI then return false,"node_gone"end
if n:GetAttribute("K")~=Guard.fp then return false,"sig_changed"end
local t=Guard.target
if t and(not t.Parent or t.Name~="合并工具UI")then return false,"ui_changed"end
return true
end

function Guard.fail(reason)
if not Guard.alive then return end
Guard.alive=false
for _,parent in ipairs({PG,HUI})do
for _,nm in ipairs({"合并工具UI","统一工具台","MergeSplash"})do
local g=parent:FindFirstChild(nm)
if g then pcall(function()g:Destroy()end)end
end
end
if Guard.node then pcall(function()Guard.node:Destroy()end)end
if Guard.restore then pcall(Guard.restore)end
notify("运行环境被外部修改（"..tostring(reason).."），工具已关闭",7)
warn("[合并工具UI] 实例守卫触发："..tostring(reason))
if Guard.onFail then pcall(Guard.onFail,reason)end
end

function Guard.start()
local acc=0
RunService.Heartbeat:Connect(function(dt)
if not Guard.alive then return end
acc+=dt
if acc<2.5 then return end
acc=0
local ok,why=Guard.check()
if not ok then Guard.fail(why)end
end)
end
end




local C={
bg=Color3.fromRGB(6,9,16),
panel=Color3.fromRGB(10,14,24),
card=Color3.fromRGB(15,21,35),
cardHi=Color3.fromRGB(22,30,48),
line=Color3.fromRGB(52,74,112),
text=Color3.fromRGB(226,236,252),
sub=Color3.fromRGB(132,152,182),
dim=Color3.fromRGB(88,104,132),
white=Color3.fromRGB(255,255,255),
cyan=Color3.fromRGB(34,211,238),
violet=Color3.fromRGB(139,92,246),
pink=Color3.fromRGB(244,114,182),
green=Color3.fromRGB(52,211,153),
amber=Color3.fromRGB(251,191,36),
red=Color3.fromRGB(248,113,113),
blue=Color3.fromRGB(96,165,250),
}

local MODES={
{key="delete",name="删除",tool="DeleteTool",accent=C.red,sub="点选删除搬运物"},
{key="build",name="建造",tool="BuildingTool",accent=C.cyan,sub="方块库 / 步长 / 吸附"},
{key="paint",name="涂色",tool="PaintingTool",accent=C.pink,sub="调色 / 吸取 / 连续涂抹"},
{key="bind",name="扳手",tool="BindTool",accent=C.blue,sub="电路连线与开关"},
{key="scale",name="缩放",tool="ScalingTool",accent=C.green,sub="拖拽手柄精确缩放"},
{key="props",name="属性",tool="PropertiesTool",accent=C.amber,sub="材质 / 颜色 / 物理参数"},
{key="trowel",name="抹子",tool="TrowelTool",accent=C.violet,sub="移动 / 旋转 / 克隆 / 镜像"},
}

local MODE_BY_KEY={}
local MODE_BY_TOOL={}
for i,m in ipairs(MODES)do
m.index=i
MODE_BY_KEY[m.key]=m
MODE_BY_TOOL[m.tool]=m
end




local function corner(o,r)
local c=Instance.new("UICorner")
c.CornerRadius=UDim.new(0,r)
c.Parent=o
return c
end

local function stroke(o,color,thickness,transparency)
local s=Instance.new("UIStroke")
s.Color=color or C.line
s.Thickness=thickness or 1
s.Transparency=transparency or 0
s.ApplyStrokeMode=Enum.ApplyStrokeMode.Border
s.Parent=o
return s
end

local function gradient(o,seq,rotation)
local g=Instance.new("UIGradient")
g.Color=seq
g.Rotation=rotation or 0
g.Parent=o
return g
end

local function tw(o,time,props)
TweenService:Create(o,TweenInfo.new(time,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),props):Play()
end

local function label(parent,text,o)
o=o or{}
local l=Instance.new("TextLabel")
l.Name=o.name or "Label"
l.BackgroundTransparency=1
l.BorderSizePixel=0
l.Text=text or ""
l.TextColor3=o.color or C.text
l.TextSize=o.textSize or 12
l.Font=o.font or Enum.Font.GothamMedium
l.TextXAlignment=o.align or Enum.TextXAlignment.Left
l.TextYAlignment=o.valign or Enum.TextYAlignment.Center
l.TextWrapped=o.wrap or false
l.RichText=o.rich or false
l.TextTruncate=o.truncate or Enum.TextTruncate.None
l.Size=o.frameSize or UDim2.new(1,0,0,18)
l.Position=o.pos or UDim2.new(0,0,0,0)
l.AnchorPoint=o.anchor or Vector2.new(0,0)
l.ZIndex=o.z or 8
l.Parent=parent
return l
end

local function frame(parent,o)
o=o or{}
local f=Instance.new("Frame")
f.Name=o.name or "Frame"
f.BackgroundColor3=o.bg or C.card
f.BackgroundTransparency=o.transparency or 0
f.BorderSizePixel=0
f.Size=o.size or UDim2.new(1,0,0,40)
f.Position=o.pos or UDim2.new(0,0,0,0)
f.AnchorPoint=o.anchor or Vector2.new(0,0)
f.ZIndex=o.z or 8
f.ClipsDescendants=o.clip or false
f.Parent=parent
if o.radius then corner(f,o.radius)end
return f
end

local function fireClick(btn)
if not btn then return false end
local fired=false
local function pump(sig)
if not sig then return end
local ok,conns=pcall(getconnections,sig)
if not ok or not conns then return end
for _,c in ipairs(conns)do
if pcall(function()c:Fire()end)then fired=true end
end
end
pump(btn.MouseButton1Click)
pcall(function()pump(btn.mouseButton1Click)end)
return fired
end

local function gui(name)
local pg=LP:FindFirstChild("PlayerGui")
return pg and pg:FindFirstChild(name)or nil
end

local function child(inst,...)
if not inst then return nil end
local cur=inst
for _,n in ipairs({...})do
if not cur then return nil end
cur=cur:FindFirstChild(n)
end
return cur
end





local SPLASH_LOCK=3.0
do
for _,p in ipairs({PG,HUI})do
local old2=p:FindFirstChild("MergeSplash")
if old2 then old2:Destroy()end
end

local hud=Instance.new("ScreenGui")
hud.Name="MergeSplash"
hud.ResetOnSpawn=false
hud.IgnoreGuiInset=true
hud.ZIndexBehavior=Enum.ZIndexBehavior.Global
hud.DisplayOrder=250
hud.Parent=HUI

local function anim(o,t,props,delay,style,dir)
local ti=TweenInfo.new(t or 0.5,style or Enum.EasingStyle.Quint,dir or Enum.EasingDirection.Out,0,false,delay or 0)
local tween=TweenService:Create(o,ti,props)
tween:Play()
return tween
end

local function loopTween(o,t,props,delay,style)
local ti=TweenInfo.new(t,style or Enum.EasingStyle.Sine,Enum.EasingDirection.InOut,-1,true,delay or 0)
local tween=TweenService:Create(o,ti,props)
tween:Play()
return tween
end


local bg=frame(hud,{name="BG",size=UDim2.fromScale(1,1),bg=Color3.fromRGB(4,6,12),transparency=1,z=1})
gradient(bg,ColorSequence.new{
ColorSequenceKeypoint.new(0.00,Color3.fromRGB(3,4,9)),
ColorSequenceKeypoint.new(0.46,Color3.fromRGB(8,12,26)),
ColorSequenceKeypoint.new(1.00,Color3.fromRGB(1,2,6)),
},90)
anim(bg,0.5,{BackgroundTransparency=0},0,Enum.EasingStyle.Sine)


local flash=frame(hud,{name="Flash",size=UDim2.fromScale(1,1),bg=Color3.fromRGB(120,220,255),transparency=0.9,z=2})
anim(flash,0.85,{BackgroundTransparency=1},0.05,Enum.EasingStyle.Sine)


for i=1,23 do
frame(hud,{name="Grid",size=UDim2.new(0,1,1,0),pos=UDim2.fromScale(i/24,0),bg=C.cyan,transparency=0.93,z=2})
end


for i=1,13 do
local d=1060-(i-1)*72
local bloom=frame(hud,{name="Bloom",size=UDim2.fromOffset(d,d),pos=UDim2.fromScale(0.5,0.46),anchor=Vector2.new(0.5,0.5),bg=(i%2==0)and C.cyan or C.violet,transparency=0.988,z=3})
local bc=Instance.new("UICorner")
bc.CornerRadius=UDim.new(0.5,0)
bc.Parent=bloom
end


local ribbons={}
local ribbonCfg={
{y=0.070,rot=-6,len=1.70,col=C.pink,op=0.91},
{y=0.145,rot=5,len=1.50,col=C.cyan,op=0.88},
{y=0.905,rot=-4,len=1.30,col=C.violet,op=0.90},
}
for i,r in ipairs(ribbonCfg)do
local halo=frame(hud,{name="RibbonHalo",size=UDim2.new(r.len,0,0,26),pos=UDim2.fromScale(0.5,r.y),anchor=Vector2.new(0.5,0.5),bg=r.col,transparency=0,z=4})
halo.Rotation=r.rot
gradient(halo,ColorSequence.new{
ColorSequenceKeypoint.new(0,r.col),ColorSequenceKeypoint.new(1,C.white),
},0).Transparency=NumberSequence.new{
NumberSequenceKeypoint.new(0.00,1),
NumberSequenceKeypoint.new(0.50,r.op),
NumberSequenceKeypoint.new(1.00,1),
}
local core=frame(hud,{name="RibbonCore",size=UDim2.new(r.len,0,0,1.6),pos=UDim2.fromScale(0.5,r.y),anchor=Vector2.new(0.5,0.5),bg=r.col,transparency=0.28,z=5})
core.Rotation=r.rot
ribbons[#ribbons+1]={halo=halo,core=core,y=r.y,rot=r.rot,dir=(i%2==0)and 1 or-1}
end
for i,rb in ipairs(ribbons)do
local dy=0.022*rb.dir
local dr=3*rb.dir
loopTween(rb.halo,6+i,{Position=UDim2.fromScale(0.5,rb.y+dy),Rotation=rb.rot+dr},i*0.7)
loopTween(rb.core,6+i,{Position=UDim2.fromScale(0.5,rb.y+dy),Rotation=rb.rot+dr},i*0.7)
end


local content=frame(hud,{name="Content",size=UDim2.new(0,1000,0,0),pos=UDim2.new(0.5,0,0.5,26),anchor=Vector2.new(0.5,0.5),bg=C.bg,transparency=1,z=10})
local cScale=Instance.new("UIScale")
cScale.Scale=1
cScale.Parent=content


local eyebrow=label(content,"B A B F T      ·      B U I L D    T O O L K I T",{
name="Eyebrow",textSize=12,color=C.sub,
frameSize=UDim2.new(1,0,0,16),pos=UDim2.new(0.5,0,0,-206),anchor=Vector2.new(0.5,0),
align=Enum.TextXAlignment.Center,z=11,
})
eyebrow.TextTransparency=1
anim(eyebrow,0.6,{TextTransparency=0.15},0.22,Enum.EasingStyle.Sine)


local titleBox=frame(content,{name="TitleBox",size=UDim2.new(1,0,0,172),pos=UDim2.new(0.5,0,0,-202),anchor=Vector2.new(0.5,0),bg=C.bg,transparency=1,z=12})
local tScale=Instance.new("UIScale")
tScale.Scale=0.9
tScale.Parent=titleBox

local function titleLayer(col,dz,dx,dy)
local t=label(titleBox,"By-NICE",{
name="Title",textSize=144,font=Enum.Font.GothamBlack,color=col,
frameSize=UDim2.new(1,0,1,0),pos=UDim2.new(0,dx,0,dy),
anchor=Vector2.new(0,0),align=Enum.TextXAlignment.Center,z=dz,
})
t.TextTransparency=1
return t
end
local tGlow1=titleLayer(C.cyan,11,0,0)
local tGlow2=titleLayer(C.pink,11,6,5)
local tMain=titleLayer(C.white,13,0,0)
tMain.TextStrokeColor3=C.cyan
tMain.TextStrokeTransparency=1
gradient(tMain,ColorSequence.new{
ColorSequenceKeypoint.new(0.00,Color3.fromRGB(238,252,255)),
ColorSequenceKeypoint.new(0.38,Color3.fromRGB(120,240,255)),
ColorSequenceKeypoint.new(0.70,C.violet),
ColorSequenceKeypoint.new(1.00,C.pink),
},0)

anim(tScale,1.05,{Scale=1},0.42,Enum.EasingStyle.Back)
anim(tGlow1,0.8,{TextTransparency=0.80},0.52)
anim(tGlow2,0.8,{TextTransparency=0.88},0.56)
anim(tMain,0.7,{TextTransparency=0},0.44)
anim(tMain,0.9,{TextStrokeTransparency=0.62},0.44)


local divider=frame(content,{name="Divider",size=UDim2.new(0,0,0,2),pos=UDim2.new(0.5,0,0,-24),anchor=Vector2.new(0.5,0),bg=C.cyan,z=12})
gradient(divider,ColorSequence.new{
ColorSequenceKeypoint.new(0.00,C.cyan),
ColorSequenceKeypoint.new(0.50,C.violet),
ColorSequenceKeypoint.new(1.00,C.pink),
},0)
anim(divider,1.0,{Size=UDim2.new(0,440,0,2)},0.72,Enum.EasingStyle.Quint)


local trialCN=label(content,"现时体验 <font color=\"#FBBF24\">5 天</font>",{
name="TrialCN",textSize=18,color=C.text,rich=true,
frameSize=UDim2.new(1,0,0,24),pos=UDim2.new(0.5,0,0,-8),anchor=Vector2.new(0.5,0),
align=Enum.TextXAlignment.Center,z=12,
})
trialCN.TextTransparency=1
anim(trialCN,0.7,{TextTransparency=0},1.05)

local trialEN=label(content,"F R E E   T R Y   5   D A Y S",{
name="TrialEN",textSize=10,color=C.dim,
frameSize=UDim2.new(1,0,0,12),pos=UDim2.new(0.5,0,0,18),anchor=Vector2.new(0.5,0),
align=Enum.TextXAlignment.Center,z=11,
})
trialEN.TextTransparency=1
anim(trialEN,0.7,{TextTransparency=0.15},1.2)


local stat=label(content,"正在载入工具模块",{
name="Status",textSize=11,color=C.dim,
frameSize=UDim2.new(0,300,0,14),pos=UDim2.new(0.5,-222,0,46),z=12,
})
stat.TextTransparency=1
anim(stat,0.5,{TextTransparency=0},0.95)

local barBg=frame(content,{name="BarBG",size=UDim2.new(0,444,0,3),pos=UDim2.new(0.5,0,0,70),anchor=Vector2.new(0.5,0),bg=C.line,transparency=0.78,radius=2,z=12})
local barFill=frame(barBg,{name="Fill",size=UDim2.fromScale(0,1),bg=C.cyan,z=13,radius=2})
gradient(barFill,ColorSequence.new{
ColorSequenceKeypoint.new(0.00,C.cyan),
ColorSequenceKeypoint.new(0.55,C.violet),
ColorSequenceKeypoint.new(1.00,C.pink),
},0)

local pct=label(content,"0%",{
name="Percent",textSize=12,color=C.cyan,
frameSize=UDim2.new(0,60,0,14),pos=UDim2.new(0.5,232,0,66),z=13,
})
pct.TextTransparency=1
anim(pct,0.5,{TextTransparency=0},0.95)

local prog=Instance.new("NumberValue")
prog.Name="Progress"
prog.Value=0
prog.Parent=hud
prog.Changed:Connect(function(v)
pct.Text=string.format("%d%%",math.floor(v+0.5))
end)
anim(prog,2.05,{Value=100},0.9,Enum.EasingStyle.Linear)
anim(barFill,2.05,{Size=UDim2.fromScale(1,1)},0.9,Enum.EasingStyle.Quad)


local qq=label(content,"QQ 造船交流群  <font color=\"#22D3EE\">1080812678</font>",{
name="QQGroup",textSize=19,color=C.text,rich=true,
frameSize=UDim2.new(1,0,0,26),pos=UDim2.new(0.5,0,0,118),anchor=Vector2.new(0.5,0),
align=Enum.TextXAlignment.Center,z=12,
})
qq.TextTransparency=1
anim(qq,0.7,{TextTransparency=0},1.35)

local note=label(content,"如有需要的功能请进群私信群主",{
name="Note",textSize=13,color=C.sub,
frameSize=UDim2.new(1,0,0,18),pos=UDim2.new(0.5,0,0,152),anchor=Vector2.new(0.5,0),
align=Enum.TextXAlignment.Center,z=11,
})
note.TextTransparency=1
anim(note,0.7,{TextTransparency=0.1},1.55)


task.delay(1.5,function()
if stat and stat.Parent then stat.Text="正在接管原生界面"end
end)
task.delay(2.5,function()
if stat and stat.Parent then stat.Text="即将就绪"end
end)


local function bracket(xs,ys,ax,ay)
local h=frame(hud,{name="Bracket",size=UDim2.new(0,54,0,1.6),pos=UDim2.new(xs,0,ys,0),anchor=Vector2.new(ax,ay),bg=C.cyan,transparency=1,z=14})
local v=frame(hud,{name="Bracket",size=UDim2.new(0,1.6,0,54),pos=UDim2.new(xs,0,ys,0),anchor=Vector2.new(ax,ay),bg=C.cyan,transparency=1,z=14})
anim(h,0.7,{BackgroundTransparency=0.55},0.35,Enum.EasingStyle.Sine)
anim(v,0.7,{BackgroundTransparency=0.55},0.35,Enum.EasingStyle.Sine)
end
bracket(0.016,0.028,0,0)
bracket(0.984,0.028,1,0)
bracket(0.016,0.972,0,1)
bracket(0.984,0.972,1,1)


local scanWrap=frame(hud,{name="ScanWrap",size=UDim2.new(1,0,0,90),pos=UDim2.new(0,0,-0.25,0),bg=C.cyan,transparency=1,z=19})
local scanHalo=frame(scanWrap,{name="Halo",size=UDim2.fromScale(1,1),bg=C.cyan,transparency=0,z=19})
gradient(scanHalo,ColorSequence.new(C.cyan),90).Transparency=NumberSequence.new{
NumberSequenceKeypoint.new(0.00,1),
NumberSequenceKeypoint.new(0.74,0.965),
NumberSequenceKeypoint.new(1.00,0.88),
}
frame(scanWrap,{name="Line",size=UDim2.new(1,0,0,1),pos=UDim2.new(0,0,1,-1),bg=Color3.fromRGB(180,250,255),transparency=0.15,z=20})
TweenService:Create(scanWrap,TweenInfo.new(1.6,Enum.EasingStyle.Linear,Enum.EasingDirection.Out,1,false,0.35),{Position=UDim2.new(0,0,1.15,0)}):Play()


local hint=label(hud,"载入中 · 请稍候",{
name="SkipHint",textSize=12,color=C.dim,
frameSize=UDim2.new(1,0,0,18),pos=UDim2.new(0.5,0,1,-58),anchor=Vector2.new(0.5,0),
align=Enum.TextXAlignment.Center,z=22,
})
hint.TextTransparency=1
anim(hint,0.6,{TextTransparency=0.35},1.6)

local hit=Instance.new("TextButton")
hit.Name="SkipHit"
hit.Text=""
hit.AutoButtonColor=false
hit.BackgroundTransparency=1
hit.BorderSizePixel=0
hit.Size=UDim2.fromScale(1,1)
hit.ZIndex=30
hit.Parent=hud

local unlocked,closed=false,false

local function closeSplash()
if closed then return end
closed=true
anim(cScale,0.38,{Scale=1.06},0,Enum.EasingStyle.Quad)
for _,d in ipairs(hud:GetDescendants())do
if d:IsA("TextLabel")then
pcall(function()anim(d,0.3,{TextTransparency=1,TextStrokeTransparency=1},0,Enum.EasingStyle.Linear)end)
elseif d:IsA("GuiObject")then
pcall(function()anim(d,0.3,{BackgroundTransparency=1},0,Enum.EasingStyle.Linear)end)
end
end
task.delay(0.42,function()
if hud then hud:Destroy()end
end)
end

hit.MouseButton1Click:Connect(function()
if unlocked then closeSplash()end
end)

task.delay(SPLASH_LOCK,function()
if closed then return end
unlocked=true
prog.Value=100
barFill.Size=UDim2.fromScale(1,1)
hint.Text="点击任意位置跳过  ›"
hint.TextColor3=C.white
hint.TextTransparency=0
loopTween(hint,0.95,{TextTransparency=0.5})
end)


task.delay(14,closeSplash)
end



local FALLBACK_CN_TEXT="PlasticBlock=塑料块\
MetalBlock=金属块\
TitaniumBlock=钛块\
GoldBlock=金块\
MarbleBlock=大理石\
ConcreteBlock=混凝土\
WoodBlock=木块\
WoodPlank=木板\
Balloon=气球\
Sail=帆\
Wheel=轮子\
Motor=马达\
Servo=舵机\
Piston=活塞\
Hinge=铰链\
Spring=弹簧\
Thruster=推进器\
Propeller=螺旋桨\
Mast=桅杆\
Helm=船舵\
Cannon=大炮\
TNT=TNT 炸药\
Button=按钮\
Switch=开关\
Lever=拉杆\
Seat=座椅\
Note=音符\
LightBulb=灯泡\
Sign=告示牌\
Flag=旗帜\
"
































local BLOCK_CN={}
local ASSET=(type(LIC)=="table"and type(LIC.assets)=="table")and LIC.assets or nil
if ASSET and type(ASSET.cn)=="table"then
for k,v in pairs(ASSET.cn)do BLOCK_CN[k]=tostring(v)end
end
if next(BLOCK_CN)==nil then
for k,v in string.gmatch(FALLBACK_CN_TEXT,"([^\r\
=]+)=([^\r\
]+)")do
BLOCK_CN[k]=v
end
end


local function splitCamel(name)
local out=string.gsub(name,"(%l)(%u)","%1 %2")
out=string.gsub(out,"(%u)(%u%l)","%1 %2")
return out
end

local function blockCN(name)
if not name or name==""or name=="—"then return "—"end
return BLOCK_CN[name]or splitCamel(name)
end

local function blockEN(name)
if not name or name==""or name=="—"then return ""end
return splitCamel(name)
end


local function fmtCount(n)
n=tonumber(n)or 0
if n>=1000000 then
local v=n/1000000
return(v>=10 and string.format("%.0fM",v)or string.format("%.1fM",v))
end
if n>=10000 then return string.format("%.0fK",n/1000)end
return tostring(math.floor(n))
end


local BLOCK_CAT={}
do
local catWords={
power={"Wheel","Motor","Servo","Piston","Hinge","Spring","Thruster",
"Turbine","JetPack","Balloon","Parachute","Mast","Helm","Propeller"},
deco={"Star","Heart","Plushie","Cake","Bread","Pumpkin","Candle","Lamp",
"LightBulb","Sign","Flag","Trophy","Potion","Chest","Treasure","Egg",
"Tree","Note","Soccer","Glove","Toy","Gameboard","Display","Mystery",
"Candy","Cane","JackOLantern","Life","Throne","Chair","Seat"},
func={"Button","Switch","Lever","Sensor","Delay","TNT","Firework","Cannon",
"Harpoon","Sword","Bow","Gun","Turret","MiniGun","Laser","Magnet",
"Glue","Rope","Portal","Shield","Camera","Remote","Spike","Locked"},
}
local function has(name,list)
for _,w in ipairs(list)do
if string.find(name,w,1,true)then return true end
end
return false
end
BLOCK_CAT.classify=function(name)
if has(name,catWords.power)then return "动力"end
if has(name,catWords.func)then return "功能"end
if has(name,catWords.deco)then return "装饰"end
return "方块"
end
end




local HIDE_GUIS={
"ScaleToolDisplayGui",
"PropertiesToolDisplayGui",
"TrowelToolDisplayGui",
"BindToolDisplayGui",
}
local showOriginal=false

local function applyHide(on)
for _,name in ipairs(HIDE_GUIS)do
local g=gui(name)
if g and g:IsA("ScreenGui")then g.Enabled=not on end
end
if on then
local tablet=gui("TabletToolGui")
if tablet and tablet.Frame then tablet.Frame.Visible=false end
local paint=gui("PaintGui")
if paint and paint.Frame then paint.Frame.Visible=false end
end
end

local function restoreOriginal()
for _,name in ipairs(HIDE_GUIS)do
local g=gui(name)
if g and g:IsA("ScreenGui")then g.Enabled=true end
end
end


Guard.restore=restoreOriginal




local function equippedTool()
local char=LP.Character
if not char then return nil end
for _,v in ipairs(char:GetChildren())do
if v:IsA("Tool")then return v end
end
return nil
end

local function equipTool(toolName)
local char=LP.Character
local hum=char and char:FindFirstChildOfClass("Humanoid")
if not hum then return end
local bp=LP:FindFirstChildOfClass("Backpack")
local t=bp and bp:FindFirstChild(toolName)
if t then

if char:FindFirstChildOfClass("Tool")==t then return end
pcall(function()hum:EquipTool(t)end)
end
end

local function unequipHand()
local char=LP.Character
local hum=char and char:FindFirstChildOfClass("Humanoid")
if not hum then return end
local t=char:FindFirstChildOfClass("Tool")

pcall(function()hum:UnequipTools()end)
if not t then return end

task.delay(0.1,function()
if t and t.Parent==char then
local bp=LP:FindFirstChildOfClass("Backpack")
if bp then pcall(function()t.Parent=bp end)end
end
end)
end


local BACKPACK_ORDER={
"DeleteTool","BuildingTool","PaintingTool","BindTool",
"ScalingTool","PropertiesTool","TrowelTool",
}


local function ensureBackpackTools()
local bp=LP:FindFirstChildOfClass("Backpack")
if not bp then return end
local char=LP.Character
local starterGear=LP:FindFirstChild("StarterGear")
local rs=game:GetService("ReplicatedStorage")
local parts=rs:FindFirstChild("BuildingParts")
local starterPack=game:GetService("StarterPack")

for _,name in ipairs(BACKPACK_ORDER)do
local inBag=bp:FindFirstChild(name)
local inHand=char and char:FindFirstChild(name)

if inHand and not inBag then
pcall(function()inHand.Parent=bp end)
inBag=bp:FindFirstChild(name)
inHand=nil
end
local pending=starterGear and starterGear:FindFirstChild(name)
if not inBag and not inHand and not pending then
local src=parts and parts:FindFirstChild(name)
if not src then src=starterPack:FindFirstChild(name)end
if src and src:IsA("Tool")then
local copy=src:Clone()
copy.Parent=bp
end
end
end
end


local function buildInventory()
local b=gui("BuildGui")
local inv=child(b,"InventoryFrame")
return inv and child(inv,"ScrollingFrame","BlocksFrame")or nil
end

local function buildItem()
local blocks=buildInventory()
if not blocks then return "—","","0"end
local sel=child(blocks,"Selected")
local name=sel and sel.Value or "—"
local row=blocks:FindFirstChild(name)
return name,
row and row.Image or "",
row and child(row,"AmountText")and row.AmountText.Text or "0"
end


local function buildRows()
local blocks=buildInventory()
local rows={}
if not blocks then return rows end
for _,row in ipairs(blocks:GetChildren())do
if row:IsA("ImageButton")then
local amount=child(row,"AmountText")
rows[#rows+1]={
name=row.Name,
image=row.Image,
count=amount and tonumber(amount.Text)or 0,
visible=row.Visible,
row=row,
}
end
end
return rows
end


local function selectBuildBlock(name)
local blocks=buildInventory()
local row=blocks and blocks:FindFirstChild(name)
if not row then return false end
local fired=fireClick(row)
if not fired then
local sel=child(blocks,"Selected")
if sel then sel.Value=name end
end
return true
end

local function buildGet(key)
local b=gui("BuildGui")
local more=b and child(b,"InventoryFrame","MoreFrame")
local t=more and child(more,key)and more[key].TextLabel
return tonumber(t and t.Text)or 0
end

local function buildSet(key,v)
local b=gui("BuildGui")
local more=b and child(b,"InventoryFrame","MoreFrame")
local t=more and child(more,key)and more[key].TextLabel
if t then t.Text=tostring(v)end
end

local function speedBuildOn()
local od=LP:FindFirstChild("OtherData")
local s=od and od:FindFirstChild("SpeedBuild")
return s and s.Value or false
end


local function trowelGui()return gui("TrowelToolDisplayGui")end
local function scaleGui()return gui("ScaleToolDisplayGui")end
local function scaleHandles()
return LP.PlayerGui:FindFirstChild("Handles")
end
local function scaleTargetPart()
local h=scaleHandles()
local p=h and h.Adornee
return p and p:IsA("BasePart")and p or nil
end
local function scaleSnapBox()
return child(scaleGui(),"BlockImage","More","Scale","TextBox")
end


local hookedHandles=setmetatable({},{__mode="k"})
local function dragSizeText(s)
return string.format("%.3f,%.3f,%.3f",s.X,s.Y,s.Z)
end
local function hookScaleHandles()
local h=scaleHandles()
if not h or hookedHandles[h]then return end
hookedHandles[h]=true
local drag={part=nil,cf=nil,base=nil,lastSize=nil,lastCF=nil}
h.MouseButton1Down:Connect(function()
local p=h.Adornee
if p and p:IsA("BasePart")then
drag.part=p
drag.cf=p.CFrame
drag.base=p.Size
drag.lastSize=nil
drag.lastCF=nil
else
drag.part=nil
end
end)
h.MouseDrag:Connect(function(normalId,x)
local p,cf,base=drag.part,drag.cf,drag.base
if not(p and cf and base)or p~=h.Adornee then return end
local box=scaleSnapBox()
local num=tonumber(box and box.Text)or 0
if num~=0 then x-=x%num end
local nx,ny,nz=base.X,base.Y,base.Z
local ox,oy,oz=0,0,0
if normalId==Enum.NormalId.Right or normalId==Enum.NormalId.Left then
nx=math.clamp(base.X+x,0.005,2048)
local d=nx-base.X
ox=normalId==Enum.NormalId.Right and d/2 or-d/2
elseif normalId==Enum.NormalId.Top or normalId==Enum.NormalId.Bottom then
ny=math.clamp(base.Y+x,0.005,2048)
local d=ny-base.Y
oy=normalId==Enum.NormalId.Top and d/2 or-d/2
elseif normalId==Enum.NormalId.Back or normalId==Enum.NormalId.Front then
nz=math.clamp(base.Z+x,0.005,2048)
local d=nz-base.Z
oz=normalId==Enum.NormalId.Back and d/2 or-d/2
else
return
end
local s=Vector3.new(nx,ny,nz)
local c=cf*CFrame.new(ox,oy,oz)
drag.lastSize,drag.lastCF=s,c
task.defer(function()
if drag.part~=p or h.Adornee~=p or not p.Parent then return end
p.Size=s
p.CFrame=c
local sd=child(scaleGui(),"BlockImage","SizeDisplay")
if sd then sd.Text=dragSizeText(s)end
end)
end)
h.MouseButton1Up:Connect(function()
local p,s,c=drag.part,drag.lastSize,drag.lastCF
drag.part,drag.base,drag.cf=nil,nil,nil
if p and s and c and p.Parent and math.min(s.X,s.Y,s.Z)<0.05 then

task.defer(function()
if p.Parent then
p.Size=s
p.CFrame=c
end
end)
end
end)
end


local function paintGui()return gui("PaintGui")end
local function propsGui()return gui("PropertiesToolDisplayGui")end
local function bindGui()return gui("BindToolDisplayGui")end

local function propRows()
local p=propsGui()
local sc=p and p:FindFirstChild("ScrollingFrame")
if not sc then return{}end
local out={}
for _,r in ipairs(sc:GetChildren())do
local t=child(r,"Text")
if r:IsA("ImageButton")and t and t.Text~=""then
local name=t.Text
local tn=r:FindFirstChild("TextNum")
local bg=r:FindFirstChild("bg")
local cb=r:FindFirstChild("CheckBox")
local kind,value="number","—"
if tn then
local mixed=tn:FindFirstChild("Mixed")
if mixed and mixed.Visible then
value="混合"
else
value=tn.Text
end
if tn:IsA("TextBox")then
kind="number"
elseif name=="Total mass"then
kind="readonly"
else
kind="cycle"
end
elseif cb then
kind="boolean"
local on=cb:FindFirstChild("On")
local mixed=cb:FindFirstChild("Mixed")
if mixed and mixed.Visible then
value="混合"
else
value=(on and on.Visible)and "开"or "关"
end
elseif bg then
kind="level"
local mixed=bg:FindFirstChild("Mixed")
if mixed and mixed.Visible then
value="混合"
else
value="—"
for i=1,5 do
local l=bg:FindFirstChild("l"..i)
if l and l.Visible then
value=tostring(i)
break
end
end
end
end
out[#out+1]={name=name,value=value,kind=kind,row=r}
end
end
return out
end

local function beamsOn()
local on=child(bindGui(),"ShowBeamsBool","CheckBox","On")
return on and on.Visible or false
end




local function card(parent,h)
local f=frame(parent,{size=UDim2.new(1,-24,0,h),bg=C.card,radius=14})
f.BackgroundTransparency=0.04
stroke(f,C.line,1,0.6)
return f
end

local function smallBtn(parent,text,pos,accent)
local b=frame(parent,{
size=UDim2.new(0,28,0,26),
pos=pos,
bg=C.cardHi,
radius=8,
z=12,
})
local btn=Instance.new("TextButton")
btn.Size=UDim2.new(1,0,1,0)
btn.BackgroundTransparency=1
btn.Text=""
btn.AutoButtonColor=false
btn.ZIndex=13
btn.Parent=b
label(btn,text,{
frameSize=UDim2.new(1,0,1,0),
align=Enum.TextXAlignment.Center,
textSize=14,
font=Enum.Font.GothamBold,
color=accent or C.text,
z=14,
})
return btn
end

local function stepper(host,y,o)
local row=frame(host,{size=UDim2.new(1,-20,0,42),pos=UDim2.new(0,10,0,y),transparency=1})
label(row,o.label,{
frameSize=UDim2.new(0,186,0,30),
pos=UDim2.new(0,0,0,4),
textSize=11,
color=C.sub,
truncate=Enum.TextTruncate.AtEnd,
})
local minus=smallBtn(row,"-",UDim2.new(1,-152,0,4),C.sub)
local plus=smallBtn(row,"+",UDim2.new(1,-50,0,4),o.accent or C.cyan)

local box=Instance.new("TextBox")
box.Size=UDim2.new(0,64,0,26)
box.Position=UDim2.new(1,-120,0,4)
box.BackgroundColor3=C.cardHi
box.BackgroundTransparency=0.15
box.BorderSizePixel=0
box.Text=""
box.TextEditable=true
box.ClearTextOnFocus=false
box.Font=Enum.Font.GothamBold
box.TextSize=13
box.TextColor3=o.accent or C.text
box.TextXAlignment=Enum.TextXAlignment.Center
box.ZIndex=12
box.Parent=row
corner(box,8)
stroke(box,C.line,1,0.5)

local minV=o.min or 0
local maxV=o.max or 2048
local unit=o.unit or ""
local range=label(row,string.format("%s ~ %s%s",tostring(minV),tostring(maxV),unit),{
frameSize=UDim2.new(0,128,0,12),
pos=UDim2.new(1,-152,0,30),
align=Enum.TextXAlignment.Right,
textSize=8,
color=C.dim,
})

local function fmt(v)
if o.decimals then return string.format("%."..o.decimals.."f",v)end
return tostring(math.floor(v*100+0.5)/100)
end
local function current()
return tonumber(o.get and o.get()or 0)or 0
end
local function apply(v)
v=math.clamp(v,minV,maxV)
box.Text=fmt(v)
if o.set then pcall(o.set,v)end
end
local function commit()
local v=tonumber(box.Text)
if v then
apply(v)
else
box.Text=fmt(current())
end
end
box.Focused:Connect(function()
box.Text=fmt(current())
range.TextColor3=o.accent or C.cyan
end)
box.FocusLost:Connect(function(enter)
range.TextColor3=C.dim
commit()
end)
box:GetPropertyChangedSignal("Text"):Connect(function()
if box:IsFocused()then return end
if box.Text==""then return end
commit()
end)
minus.MouseButton1Click:Connect(function()apply(current()-(o.step or 1))end)
plus.MouseButton1Click:Connect(function()apply(current()+(o.step or 1))end)
return function()
if box:IsFocused()then return end
box.Text=fmt(current())
end,box,function(dir)
apply(current()+(dir or 1)*(o.step or 1))
end
end

local function chip(host,o)
local b=Instance.new("TextButton")
b.Size=o.size
b.Position=o.pos
b.BackgroundColor3=C.card
b.BackgroundTransparency=0.12
b.BorderSizePixel=0
b.AutoButtonColor=false
b.Text=""
b.ZIndex=10
b.Parent=host
corner(b,10)
local s=stroke(b,C.line,1,0.45)
local mainLbl=label(b,o.text,{
frameSize=UDim2.new(1,0,1,0),
align=Enum.TextXAlignment.Center,
textSize=12,
font=Enum.Font.GothamBold,
color=C.text,
z=11,
})
if o.sub then
mainLbl.Position=UDim2.new(0,0,0,-5)
label(b,o.sub,{
frameSize=UDim2.new(1,0,0,10),
pos=UDim2.new(0,0,1,-16),
align=Enum.TextXAlignment.Center,
textSize=8,
color=C.dim,
z=11,
})
end
local function setActive(on)
b.BackgroundColor3=on and o.accent or C.card
b.BackgroundTransparency=on and 0.8 or 0.12
s.Color=on and o.accent or C.line
s.Transparency=on and 0.15 or 0.45
mainLbl.TextColor3=on and C.white or C.text
end
b.MouseButton1Click:Connect(function()pcall(o.onClick)end)
return{btn=b,setActive=setActive}
end

local function toggleRow(host,y,o)
local row=frame(host,{size=UDim2.new(1,-20,0,44),pos=UDim2.new(0,10,0,y),transparency=1})
label(row,o.label,{frameSize=UDim2.new(1,-80,0,44),textSize=12})
if o.sub then
label(row,o.sub,{
frameSize=UDim2.new(1,-80,0,14),
pos=UDim2.new(0,0,1,-18),
textSize=9,
color=C.dim,
})
end
local pill=Instance.new("TextButton")
pill.Size=UDim2.new(0,46,0,26)
pill.Position=UDim2.new(1,-46,0,9)
pill.BackgroundColor3=C.cardHi
pill.BorderSizePixel=0
pill.Text=""
pill.AutoButtonColor=false
pill.ZIndex=11
pill.Parent=row
corner(pill,13)
local ps=stroke(pill,C.line,1,0.4)
local knob=frame(pill,{
size=UDim2.new(0,18,0,18),
pos=UDim2.new(0,4,0,4),
bg=C.sub,
radius=9,
z=12,
})
local function apply()
local v=o.get and o.get()or false
pill.BackgroundColor3=v and(o.accent or C.green)or C.cardHi
pill.BackgroundTransparency=v and 0.75 or 0
ps.Color=v and(o.accent or C.green)or C.line
knob.Position=UDim2.new(v and 1 or 0,v and-22 or 4,0,4)
knob.BackgroundColor3=v and(o.accent or C.green)or C.sub
end
pill.MouseButton1Click:Connect(function()
pcall(o.onClick)
task.wait(0.06)
apply()
end)
apply()
return apply
end

local function actionBtn(host,o)
local b=Instance.new("TextButton")
b.Size=o.size
b.Position=o.pos
b.BackgroundColor3=C.card
b.BackgroundTransparency=0.1
b.BorderSizePixel=0
b.AutoButtonColor=false
b.ClipsDescendants=true
b.Text=""
b.ZIndex=10
b.Parent=host
corner(b,12)
local s=stroke(b,o.accent or C.line,1,0.25)
local l=label(b,o.text,{
frameSize=UDim2.new(1,0,1,0),
align=Enum.TextXAlignment.Center,
textSize=o.textSize or 12,
font=Enum.Font.GothamBold,
color=o.color or C.text,
z=11,
})
if o.sub then
l.Position=UDim2.new(0,0,0,-5)
label(b,o.sub,{
frameSize=UDim2.new(1,0,0,10),
pos=UDim2.new(0,0,1,-17),
align=Enum.TextXAlignment.Center,
textSize=8,
color=C.dim,
z=11,
})
end
b.MouseEnter:Connect(function()
tw(b,0.12,{BackgroundTransparency=0})
tw(s,0.12,{Transparency=0.02})
end)
b.MouseLeave:Connect(function()
tw(b,0.16,{BackgroundTransparency=0.1})
tw(s,0.16,{Transparency=0.25})
end)
b.MouseButton1Click:Connect(function()
local ripple=frame(b,{
size=UDim2.new(0,10,0,10),
pos=UDim2.new(0.5,0,0.5,0),
anchor=Vector2.new(0.5,0.5),
bg=o.accent or C.cyan,
transparency=0.45,
radius=999,
z=9,
})
local targetSize=math.max(b.AbsoluteSize.X,b.AbsoluteSize.Y)*1.6
TweenService:Create(ripple,TweenInfo.new(0.45,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),{
Size=UDim2.new(0,targetSize,0,targetSize),
BackgroundTransparency=1,
}):Play()
task.delay(0.5,function()
if ripple then ripple:Destroy()end
end)
pcall(o.onClick)
end)
return b
end




local PANEL_W=388

local shell=Instance.new("ScreenGui")
shell.Name="合并工具UI"
shell.ResetOnSpawn=false
shell.IgnoreGuiInset=true
shell.ZIndexBehavior=Enum.ZIndexBehavior.Global
shell.DisplayOrder=90
shell.Parent=HUI


Guard.target=shell
Guard.start()


local GOLD_BOTTOM_MARGIN=8
local GOLD_H=26
local DOCK_GAP=15
local function dockYOffset()
return-(GOLD_BOTTOM_MARGIN+GOLD_H+DOCK_GAP)
end

local function dockBasePos()
return UDim2.new(1,-8,1,dockYOffset())
end

local function dockOffPos()
return UDim2.new(1,430,1,dockYOffset())
end


local activeKey=nil
local collapsed=false
local paintDisarm=nil
local syncLock=0
local modeToken=0
local toggleMode,setMode,closeAll,setUIHidden


local dock=frame(shell,{
name="Dock",
size=UDim2.new(0,PANEL_W,0,452),
pos=dockOffPos(),
anchor=Vector2.new(1,1),
bg=C.bg,
transparency=0.04,
radius=18,
z=6,
clip=true,
})
local dockStroke=stroke(dock,C.cyan,1.4,0)
gradient(dockStroke,ColorSequence.new({
ColorSequenceKeypoint.new(0,C.cyan),
ColorSequenceKeypoint.new(0.5,C.violet),
ColorSequenceKeypoint.new(1,C.pink),
}),40)


local a1=frame(dock,{
size=UDim2.new(0,360,0,220),
pos=UDim2.new(0,-70,0,-70),
bg=C.white,
transparency=1,
radius=999,
z=7,
})
local a1g=Instance.new("UIGradient")
a1g.Color=ColorSequence.new(C.cyan,C.violet)
a1g.Transparency=NumberSequence.new({
NumberSequenceKeypoint.new(0,0.94),
NumberSequenceKeypoint.new(1,1),
})
a1g.Rotation=30
a1g.Parent=a1

local a2=frame(dock,{
size=UDim2.new(0,320,0,240),
pos=UDim2.new(0,120,0,360),
bg=C.white,
transparency=1,
radius=999,
z=7,
})
local a2g=Instance.new("UIGradient")
a2g.Color=ColorSequence.new(C.pink,C.violet)
a2g.Transparency=NumberSequence.new({
NumberSequenceKeypoint.new(0,0.95),
NumberSequenceKeypoint.new(1,1),
})
a2g.Rotation=120
a2g.Parent=a2

local topBand=frame(dock,{size=UDim2.new(1,0,0,2),bg=C.cyan,transparency=0,z=12})
gradient(topBand,ColorSequence.new({
ColorSequenceKeypoint.new(0,C.cyan),
ColorSequenceKeypoint.new(0.45,C.violet),
ColorSequenceKeypoint.new(1,C.pink),
}),0)


local head=frame(dock,{size=UDim2.new(1,0,0,52),bg=C.panel,transparency=0.35,z=9})
local accentBar=frame(head,{size=UDim2.new(0,3,0,30),pos=UDim2.new(0,14,0,11),bg=C.cyan,radius=2,z=10})
local headChar=label(head,"建",{
frameSize=UDim2.new(0,30,0,30),
pos=UDim2.new(0,26,0,12),
align=Enum.TextXAlignment.Center,
textSize=20,
font=Enum.Font.GothamBold,
color=C.cyan,
z=10,
})
local headName=label(head,"建造",{
frameSize=UDim2.new(0,160,0,22),
pos=UDim2.new(0,62,0,8),
textSize=15,
font=Enum.Font.GothamBold,
color=C.white,
z=10,
})
local headSub=label(head,"方块库 / 步长 / 吸附",{
frameSize=UDim2.new(0,230,0,14),
pos=UDim2.new(0,62,0,30),
textSize=8,
color=C.dim,
z=10,
})
local headState=label(head,"状态 01 / 07",{
frameSize=UDim2.new(0,124,0,20),
pos=UDim2.new(1,-244,0,6),
align=Enum.TextXAlignment.Right,
textSize=8,
color=C.dim,
z=10,
})


local function headBtn(text,xOff,w,color)
local b=Instance.new("TextButton")
b.Size=UDim2.new(0,w,0,22)
b.Position=UDim2.new(1,xOff,0,15)
b.BackgroundTransparency=1
b.Text=text
b.TextColor3=color or C.sub
b.TextSize=10
b.Font=Enum.Font.GothamBold
b.AutoButtonColor=false
b.ZIndex=11
b.Parent=head
return b
end

local origBtn=headBtn("原版UI",-114,46,C.sub)
local collapseBtn=headBtn(">",-64,24,C.sub)
collapseBtn.Visible=false
local closeBtn=headBtn("X",-36,22,C.sub)

closeBtn.MouseEnter:Connect(function()tw(closeBtn,0.1,{TextColor3=C.red})end)
closeBtn.MouseLeave:Connect(function()tw(closeBtn,0.1,{TextColor3=C.sub})end)
collapseBtn.MouseEnter:Connect(function()tw(collapseBtn,0.1,{TextColor3=C.text})end)
collapseBtn.MouseLeave:Connect(function()tw(collapseBtn,0.1,{TextColor3=C.sub})end)

origBtn.MouseButton1Click:Connect(function()
setUIHidden(not showOriginal)
end)


local content=frame(dock,{
name="Content",
size=UDim2.new(1,0,1,-52),
pos=UDim2.new(0,0,0,52),
transparency=1,
z=9,
})


local tab=frame(shell,{
name="DockTab",
size=UDim2.new(0,42,0,190),
pos=UDim2.new(1,-6,0.5,0),
anchor=Vector2.new(1,0.5),
bg=C.panel,
transparency=0.1,
radius=12,
z=6,
})
tab.Visible=false
stroke(tab,C.line,1,0.35)
local tabTitle=label(tab,"工\
具\
台",{
frameSize=UDim2.new(1,0,0,62),
pos=UDim2.new(0,0,0,12),
align=Enum.TextXAlignment.Center,
valign=Enum.TextYAlignment.Top,
textSize=12,
font=Enum.Font.GothamBold,
color=C.text,
z=10,
})
local tabMode=label(tab,"建造",{
frameSize=UDim2.new(1,0,0,16),
pos=UDim2.new(0,0,1,-44),
align=Enum.TextXAlignment.Center,
textSize=10,
font=Enum.Font.GothamBold,
color=C.cyan,
z=10,
})
local tabArrow=label(tab,"<",{
frameSize=UDim2.new(1,0,0,16),
pos=UDim2.new(0,0,1,-22),
align=Enum.TextXAlignment.Center,
textSize=14,
color=C.sub,
z=10,
})
local tabBtn=Instance.new("TextButton")
tabBtn.Size=UDim2.new(1,0,1,0)
tabBtn.BackgroundTransparency=1
tabBtn.Text=""
tabBtn.ZIndex=11
tabBtn.Parent=tab


local BAR_W,BAR_H=666,70
local bar=frame(shell,{
name="ModeBar",
size=UDim2.new(0,BAR_W,0,BAR_H),
pos=UDim2.new(0.5,0,1,0),
anchor=Vector2.new(0.5,1),
bg=C.bg,
transparency=0.08,
radius=16,
z=6,
})
local barStroke=stroke(bar,C.line,1,0.55)
gradient(barStroke,ColorSequence.new({
ColorSequenceKeypoint.new(0,C.cyan),
ColorSequenceKeypoint.new(0.5,C.violet),
ColorSequenceKeypoint.new(1,C.pink),
}),10)

local barBtns={}
local barBtnActive={}

local function setBarActive(key)
for k,r in pairs(barBtns)do
r.setActive(k==key and activeKey~=nil)
end
end

for i,mode in ipairs(MODES)do
local b=Instance.new("TextButton")
b.Size=UDim2.new(0,88,0,54)
b.Position=UDim2.new(0,10+(i-1)*93,0,8)
b.BackgroundColor3=C.card
b.BackgroundTransparency=0.12
b.BorderSizePixel=0
b.AutoButtonColor=false
b.Text=""
b.ZIndex=8
b.Parent=bar
corner(b,12)
local s=stroke(b,C.line,1,0.5)

local num=label(b,tostring(i),{
frameSize=UDim2.new(0,20,0,16),
pos=UDim2.new(0,8,0,5),
textSize=12,
font=Enum.Font.GothamBold,
color=C.dim,
z=10,
})
local nameLbl=label(b,mode.name,{
frameSize=UDim2.new(1,0,0,30),
pos=UDim2.new(0,0,0,12),
align=Enum.TextXAlignment.Center,
textSize=15,
font=Enum.Font.GothamBold,
color=C.text,
z=10,
})
local barLight=frame(b,{
size=UDim2.new(0,0,0,2),
pos=UDim2.new(0,12,1,-3),
bg=mode.accent,
radius=1,
z=10,
})

local function setActive(on)
barBtnActive[mode.key]=on
if on then
b.BackgroundColor3=mode.accent
b.BackgroundTransparency=0.78
s.Color=mode.accent
s.Transparency=0.1
num.TextColor3=mode.accent
nameLbl.TextColor3=C.white
barLight.Size=UDim2.new(0,56,0,2)
else
b.BackgroundColor3=C.card
b.BackgroundTransparency=0.12
s.Color=C.line
s.Transparency=0.5
num.TextColor3=C.dim
nameLbl.TextColor3=C.text
barLight.Size=UDim2.new(0,0,0,2)
end
end

b.MouseEnter:Connect(function()
if not barBtnActive[mode.key]then
tw(b,0.12,{BackgroundTransparency=0.02})
tw(s,0.12,{Transparency=0.15})
end
end)
b.MouseLeave:Connect(function()
if not barBtnActive[mode.key]then
tw(b,0.16,{BackgroundTransparency=0.12})
tw(s,0.16,{Transparency=0.5})
end
end)
b.MouseButton1Click:Connect(function()
toggleMode(mode.key)
end)

barBtns[mode.key]={btn=b,setActive=setActive}
end




local panels={}
local updaters={}
local trowelValueBox,trowelStepBy
local trowelNative,trowelArrange

local function newPanel(mode)
local p=Instance.new("CanvasGroup")
p.Name="Panel_"..mode.key
p.Size=UDim2.new(1,0,1,0)
p.BackgroundTransparency=1
p.GroupTransparency=1
p.Visible=false
p.ZIndex=9
p.Parent=content

local y=8
local function nextCard(h)
local f=card(p,h)
f.Position=UDim2.new(0,12,0,y)
y=y+h+10
return f
end
return p,nextCard
end

local function sectionTitle(host,text,note)
label(host,text,{
frameSize=UDim2.new(1,-20,0,18),
pos=UDim2.new(0,10,0,8),
textSize=11,
font=Enum.Font.GothamBold,
color=C.text,
})
if note then
label(host,note,{
frameSize=UDim2.new(1,-20,0,18),
pos=UDim2.new(0,10,0,8),
align=Enum.TextXAlignment.Right,
textSize=8,
color=C.dim,
})
end
end


do
local mode=MODE_BY_KEY.build
local p,ncard=newPanel(mode)
panels.build=p

local c1=ncard(100)
local thumbBox=frame(c1,{
size=UDim2.new(0,64,0,64),
pos=UDim2.new(0,10,0,16),
bg=Color3.fromRGB(8,12,22),
radius=10,
z=9,
})
stroke(thumbBox,C.line,1,0.5)
local thumb=Instance.new("ImageLabel")
thumb.BackgroundTransparency=1
thumb.Size=UDim2.new(1,-10,1,-10)
thumb.Position=UDim2.new(0,5,0,5)
thumb.ScaleType=Enum.ScaleType.Fit
thumb.ZIndex=10
thumb.Parent=thumbBox
corner(thumb,8)

label(c1,"当前部件",{
frameSize=UDim2.new(0,160,0,12),
pos=UDim2.new(0,86,0,10),
textSize=9,
color=C.sub,
})
local itemName=label(c1,"—",{
frameSize=UDim2.new(1,-180,0,22),
pos=UDim2.new(0,86,0,24),
textSize=17,
font=Enum.Font.GothamBold,
color=C.white,
truncate=Enum.TextTruncate.AtEnd,
})
local itemEn=label(c1,"",{
frameSize=UDim2.new(1,-180,0,12),
pos=UDim2.new(0,86,0,46),
textSize=9,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})
local itemCount=label(c1,"库存 —",{
frameSize=UDim2.new(0,130,0,14),
pos=UDim2.new(0,86,0,62),
textSize=10,
color=C.sub,
})

local c2=ncard(122)
sectionTitle(c2,"变形精度","写入游戏原生步长")
local upd1=stepper(c2,32,{
label="旋转步长",
unit="°",
get=function()return buildGet("Rotate")end,
set=function(v)buildSet("Rotate",math.floor(v))end,
step=15,min=0,max=360,
accent=mode.accent,
})
local upd2=stepper(c2,68,{
label="吸附步长",
unit=" 格",
get=function()return buildGet("Move")end,
set=function(v)buildSet("Move",v)end,
step=1,min=0,max=32,
accent=mode.accent,
})


local c2b=ncard(66)
label(c2b,"放置锁定",{
frameSize=UDim2.new(1,-100,0,18),
pos=UDim2.new(0,10,0,8),
textSize=12,
font=Enum.Font.GothamBold,
color=C.text,
truncate=Enum.TextTruncate.AtEnd,
z=10,
})
local lockDesc=label(c2b,"开 = 放下的方块直接固定 · 关 = 正常受重力",{
frameSize=UDim2.new(1,-100,0,14),
pos=UDim2.new(0,10,0,29),
textSize=8,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
z=10,
})
label(c2b,"写入游戏原生「锚定」开关",{
frameSize=UDim2.new(1,-100,0,12),
pos=UDim2.new(0,10,0,44),
textSize=8,
color=C.sub,
truncate=Enum.TextTruncate.AtEnd,
z=10,
})
local anchorPill=Instance.new("TextButton")
anchorPill.Size=UDim2.new(0,46,0,24)
anchorPill.Position=UDim2.new(1,-58,0,21)
anchorPill.BackgroundColor3=C.card
anchorPill.BorderSizePixel=0
anchorPill.AutoButtonColor=false
anchorPill.Text=""
anchorPill.ZIndex=10
anchorPill.Parent=c2b
corner(anchorPill,12)
local anchorStroke=stroke(anchorPill,C.line,1,0.4)
local anchorKnob=frame(anchorPill,{
size=UDim2.new(0,18,0,18),
pos=UDim2.new(0,4,0,3),
bg=C.sub,
radius=9,
z=11,
})
local function anchorObjs()
local btn=child(gui("BuildGui"),"InventoryFrame","MoreFrame","AnchorBlock")
local v=btn and btn:FindFirstChild("Anchor")
return btn,v
end
local function paintAnchor()
local btn,v=anchorObjs()
local on=v and v.Value or false
anchorPill.BackgroundColor3=on and mode.accent or C.card
anchorPill.BackgroundTransparency=on and 0.75 or 0
anchorStroke.Color=on and mode.accent or C.line
anchorKnob.Position=UDim2.new(on and 1 or 0,on and-22 or 4,0,3)
anchorKnob.BackgroundColor3=on and mode.accent or C.sub
lockDesc.Text=on and "已锁定：放下的方块直接固定"or "未锁定：放下的方块正常受重力"
lockDesc.TextColor3=on and mode.accent or C.dim
end
anchorPill.MouseButton1Click:Connect(function()
local btn,v=anchorObjs()
if not(btn and v)then return end
local want=not v.Value
fireClick(btn)

task.wait(0.05)
if v.Value~=want then
fireClick(btn)
task.wait(0.05)
end
if v.Value~=want then pcall(function()v.Value=want end)end
paintAnchor()
end)
paintAnchor()

local c3=ncard(84)
sectionTitle(c3,"方块库","左侧面板 · 搜索 / 分类 / 3D 预览")
label(c3,"选中方块在左边的「方块库」里点一下就会换上；\
可以用中文、英文或直接搜「轮」「塑」找。",{
frameSize=UDim2.new(1,-20,1,-34),
pos=UDim2.new(0,10,0,30),
textSize=9,
color=C.sub,
wrap=true,
})

updaters.build=function()
local name,img,count=buildItem()
itemName.Text=blockCN(name)
itemEn.Text=blockEN(name)
itemCount.Text="库存 x "..tostring(count)
if img and img~=""then
thumb.Image=img
thumb.Visible=true
else
thumb.Visible=false
end
upd1();upd2()
paintAnchor()
end
end


local pickerPanel,pickerRefresh
do
local ACC=MODE_BY_KEY.build.accent
local PW,PH=356,592
local root=frame(shell,{
name="BlockPicker",
size=UDim2.new(0,PW,0,PH),
pos=UDim2.new(0,8,0.5,-2),
anchor=Vector2.new(0,0.5),
bg=C.bg,
transparency=0.03,
radius=16,
z=6,
clip=true,
})
root.Visible=false
pickerPanel=root
local rs=stroke(root,C.cyan,1.2,0.08)
gradient(rs,ColorSequence.new({
ColorSequenceKeypoint.new(0,C.cyan),
ColorSequenceKeypoint.new(0.5,C.violet),
ColorSequenceKeypoint.new(1,C.pink),
}),40)
local band=frame(root,{size=UDim2.new(1,0,0,2),bg=ACC,z=12})
gradient(band,ColorSequence.new({
ColorSequenceKeypoint.new(0,C.cyan),
ColorSequenceKeypoint.new(0.45,C.violet),
ColorSequenceKeypoint.new(1,C.pink),
}),0)

frame(root,{size=UDim2.new(0,3,0,26),pos=UDim2.new(0,12,0,9),bg=ACC,radius=2,z=10})
label(root,"方块库",{
frameSize=UDim2.new(0,120,0,20),
pos=UDim2.new(0,22,0,6),
textSize=14,
font=Enum.Font.GothamBold,
color=C.white,
z=10,
})
local subLbl=label(root,"加载中…",{
frameSize=UDim2.new(1,-36,0,14),
pos=UDim2.new(0,22,0,24),
textSize=8,
color=C.dim,
z=10,
truncate=Enum.TextTruncate.AtEnd,
})


local searchWrap=frame(root,{
size=UDim2.new(1,-24,0,30),
pos=UDim2.new(0,12,0,44),
bg=C.cardHi,
radius=10,
z=9,
})
local swStroke=stroke(searchWrap,C.line,1,0.5)
local searchBox=Instance.new("TextBox")
searchBox.Name="Search"
searchBox.Size=UDim2.new(1,-46,1,0)
searchBox.Position=UDim2.new(0,12,0,0)
searchBox.BackgroundTransparency=1
searchBox.BorderSizePixel=0
searchBox.Text=""
searchBox.PlaceholderText="搜索：塑料 / plastic / 轮"
searchBox.PlaceholderColor3=C.dim
searchBox.TextColor3=C.text
searchBox.TextSize=11
searchBox.Font=Enum.Font.GothamMedium
searchBox.TextXAlignment=Enum.TextXAlignment.Left
searchBox.ClearTextOnFocus=false
searchBox.ZIndex=10
searchBox.Parent=searchWrap
label(searchWrap,"⌕",{
frameSize=UDim2.new(0,26,1,0),
pos=UDim2.new(1,-32,0,0),
align=Enum.TextXAlignment.Center,
textSize=15,
color=C.sub,
z=10,
})
local clearBtn=Instance.new("TextButton")
clearBtn.Size=UDim2.new(0,22,1,0)
clearBtn.Position=UDim2.new(1,-52,0,0)
clearBtn.BackgroundTransparency=1
clearBtn.Text="×"
clearBtn.TextColor3=C.dim
clearBtn.TextSize=13
clearBtn.Font=Enum.Font.GothamBold
clearBtn.AutoButtonColor=false
clearBtn.ZIndex=11
clearBtn.Parent=searchWrap


local catRefs={}
local CATS={
{key="全部",color=ACC},
{key="方块",color=C.cyan},
{key="动力",color=C.violet},
{key="装饰",color=C.pink},
{key="功能",color=C.green},
{key="★",color=C.amber},
}
for i,cat in ipairs(CATS)do
catRefs[cat.key]=chip(root,{
text=cat.key,
size=UDim2.new(0.16,-3,0,26),
pos=UDim2.new(0.01+(i-1)*0.165,0,0,82),
accent=cat.color,
onClick=function()end,
})
end


local grid=Instance.new("ScrollingFrame")
grid.Name="Grid"
grid.Size=UDim2.new(1,-16,0,362)
grid.Position=UDim2.new(0,8,0,118)
grid.BackgroundTransparency=1
grid.BorderSizePixel=0
grid.ScrollBarThickness=3
grid.ScrollBarImageColor3=ACC
grid.ScrollBarImageTransparency=0.3
grid.ScrollingDirection=Enum.ScrollingDirection.Y
grid.CanvasSize=UDim2.new(0,0,0,0)
grid.AutomaticCanvasSize=Enum.AutomaticSize.Y
grid.ZIndex=8
grid.Parent=root
local lay=Instance.new("UIGridLayout")
lay.CellSize=UDim2.new(0,108,0,84)
lay.CellPadding=UDim2.new(0,6,0,6)
lay.SortOrder=Enum.SortOrder.LayoutOrder
lay.Parent=grid


local pvWrap=frame(root,{
size=UDim2.new(1,-24,0,96),
pos=UDim2.new(0,12,0,PH-104),
bg=C.card,
radius=12,
z=9,
clip=true,
})
stroke(pvWrap,C.line,1,0.45)
local vp=Instance.new("ViewportFrame")
vp.Size=UDim2.new(0,78,0,78)
vp.Position=UDim2.new(0,8,0,8)
vp.BackgroundColor3=C.bg
vp.BackgroundTransparency=0.35
vp.BorderSizePixel=0
vp.Ambient=Color3.fromRGB(135,145,160)
vp.LightColor=Color3.fromRGB(255,245,225)
vp.LightDirection=Vector3.new(-1,-1,-1)
vp.ZIndex=10
vp.Parent=pvWrap
corner(vp,10)
local pvName=label(pvWrap,"塑料块",{
frameSize=UDim2.new(1,-110,0,20),
pos=UDim2.new(0,96,0,14),
textSize=14,
font=Enum.Font.GothamBold,
color=C.white,
z=10,
truncate=Enum.TextTruncate.AtEnd,
})
local pvEn=label(pvWrap,"Plastic Block",{
frameSize=UDim2.new(1,-110,0,14),
pos=UDim2.new(0,96,0,34),
textSize=9,
color=C.dim,
z=10,
truncate=Enum.TextTruncate.AtEnd,
})
local pvTag=label(pvWrap,"方块",{
frameSize=UDim2.new(0,52,0,16),
pos=UDim2.new(0,96,0,52),
align=Enum.TextXAlignment.Center,
textSize=8,
font=Enum.Font.GothamBold,
color=ACC,
z=10,
})
local pvTagBg=frame(pvWrap,{
size=UDim2.new(0,52,0,16),
pos=UDim2.new(0,96,0,52),
bg=ACC,
transparency=0.85,
radius=8,
z=9,
})
pvTagBg.Visible=false
local pvCount=label(pvWrap,"库存 —",{
frameSize=UDim2.new(1,-110,0,14),
pos=UDim2.new(0,96,0,70),
textSize=9,
color=C.sub,
z=10,
})


local FAV_PATH="deck/picker_fav.txt"
local fav={}
pcall(function()
if isfile and isfile(FAV_PATH)then
for line in string.gmatch(readfile(FAV_PATH),"[^\r\
]+")do fav[line]=true end
end
end)
local function saveFav()
pcall(function()
if not writefile then return end
local list={}
for k,v in pairs(fav)do
if v then list[#list+1]=k end
end
writefile(FAV_PATH,table.concat(list,"\
"))
end)
end

local cards={}
local filterCat="全部"
local query=""
local currentName=nil


local partsSet={}
do
local src=game:GetService("ReplicatedStorage"):FindFirstChild("BuildingParts")
if src then
for _,v in ipairs(src:GetChildren())do
partsSet[v.Name]=true
end
end
end


local FAMILY_DEFS={
{label="门窗",order=17,members={
"WoodDoor","WoodTrapDoor","LockedDoor","Gate","Window",
}},
{label="座椅",order=5,members={
"Seat","PilotSeat","CarSeat","Chair","Throne",
}},
{label="开关按钮",order=4,members={
"Switch","Button","SwitchBig","Lever",
}},
{label="火炮",order=10,members={
"Cannon","CannonTurret","CannonEgg","SnowballTurret","MiniGun","LaserTurret",
}},
{label="爆炸物",order=11,members={
"SticksOfTNT","TNT","SpikeTrap",
}},
{label="材质方块",order=1,members={
"PlasticBlock","WoodBlock","SmoothWoodBlock","MetalBlock","TitaniumBlock",
"GoldBlock","MarbleBlock","ConcreteBlock","StoneBlock","BrickBlock",
"GlassBlock","IceBlock","ObsidianBlock","RustedBlock","SandBlock",
"CoalBlock","GrassBlock","FabricBlock","NeonBlock","ToyBlock","BouncyBlock",
}},
{label="结构件",order=16,members={
"Step","Wedge","CornerWedge","Truss","Steel I-Beam",
"WoodRod","StoneRod","MarbleRod","MetalRod","ConcreteRod",
"TitaniumRod","RustedRod",
}},
{label="车轮马达",order=8,members={
"FrontWheel","BackWheel","HugeFrontWheel","HugeBackWheel",
"FrontWheelMint","BackWheelMint","FrontWheelCookie","BackWheelCookie",
"Motor","BoatMotor","BoatMotorUltra",
}},
{label="传动关节",order=3,members={
"Servo","Piston","Spring","Hinge","Bar","Rope",
}},
{label="推进飞行",order=9,members={
"Thruster","MegaThruster","UltraThruster","JetTurbine","SonicJetTurbine",
"JetPack","JetPackUltra","BalloonBlock","ParachuteBlock",
}},
{label="灯具",order=7,members={
"Lamp","Torch","Candle","JackOLantern","LightBulb",
}},
{label="电路装置",order=2,members={
"SensorBlock","Delay","RemoteController","Magnet",
"Camera","CameraDome","ShieldGenerator","Glue","Note","Portal",
}},
{label="武器挂架",order=12,members={
"SwordMount","GunMount","CannonMount","BowMount",
"LightningStaffMount","CandyCaneSwordMount","KnightSwordMount",
"Harpoon","HarpoonGold","HarpoonDragon","DualCaneHarpoon",
}},
{label="烟花",order=15,members={
"Firework","FireworkA","FireworkB","FireworkC","FireworkD",
}},
{label="宝箱",order=13,members={
"ChestCommon","ChestUncommon","ChestRare","ChestEpic","ChestLegendary",
"TreasureSmall","TreasureMedium","TreasureLarge","MysteryBox",
}},
{label="奖杯玩偶",order=14,members={
"Trophy1st","Trophy2nd","Plushie1","Plushie2","Plushie3","Plushie4",
}},
{label="食物糖果",order=6,members={
"Bread","Cake","CakeRoblox","CandyOrange","CandyPink",
"CandyPurple","CandyRed","CandyBlue","Potions",
}},
{label="标牌摆设",order=18,members={
"Sign","Flag","DisplayBlock","Mast","Helm",
"PineTree","Star","SoccerBall",
}},
}

local nameFam,famLabelOf,famMembers,famOrder={},{},{},{}
local function addFam(label,orderIdx,members)
local k="F:"..label
famLabelOf[k]=label
famOrder[k]=orderIdx
local list0={}
for _,n in ipairs(members)do
if partsSet[n]then
nameFam[n]=k
list0[#list0+1]=n
end
end
famMembers[k]=list0
end
for _,def in ipairs(FAMILY_DEFS)do addFam(def.label,def.order,def.members)end

local CAT_RANK={["方块"]=1,["动力"]=2,["装饰"]=3,["功能"]=4}

local spin={target=nil,radius=1,angle=0.7}
local function drawPreview(name)
for _,c in ipairs(vp:GetChildren())do c:Destroy()end
spin.target=nil
pvName.Text=blockCN(name)
pvEn.Text=blockEN(name)
pvTag.Text=BLOCK_CAT.classify(name)
pvTagBg.Visible=true
local src=game:GetService("ReplicatedStorage"):FindFirstChild("BuildingParts")
local model=src and src:FindFirstChild(name)
if not model then return end
local rootPart=model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart",true)
if not rootPart then return end
local baseCF=rootPart.CFrame
local holder=Instance.new("Model")
holder.Name="Preview"
local cloneRoot,count=nil,0
for _,part in ipairs(model:GetDescendants())do
if part:IsA("BasePart")and part.Transparency<1 then
count=count+1
if count>80 then break end
local c=part:Clone()
c.Anchored=true
c.CanCollide=false
c.CanTouch=false
c.CanQuery=false
c.Massless=true
c.CFrame=baseCF:Inverse()*part.CFrame
c.Parent=holder
if part==rootPart then cloneRoot=c end
end
end
if not cloneRoot then
for _,c in ipairs(holder:GetChildren())do
if c:IsA("BasePart")then cloneRoot=c break end
end
end
if not cloneRoot then holder:Destroy()return end
holder.PrimaryPart=cloneRoot
holder.Parent=vp
local cf,size=holder:GetBoundingBox()
spin.target=cf.Position
spin.radius=math.max(size.Magnitude/2,1)*2.05
local camera=Instance.new("Camera")
camera.FieldOfView=30
camera.CFrame=CFrame.lookAt(cf.Position+Vector3.new(1,0.78,1).Unit*spin.radius,cf.Position)
camera.Parent=vp
vp.CurrentCamera=camera
end


local POP_W=200
local pop=frame(shell,{
name="SpecPop",
size=UDim2.new(0,POP_W,0,160),
pos=UDim2.new(0,0,0,0),
bg=C.bg,
transparency=0.01,
radius=16,
z=60,
clip=true,
})
pop.Visible=false
local popS=stroke(pop,ACC,1.2,0.05)
popS.ZIndex=62
gradient(popS,ColorSequence.new({
ColorSequenceKeypoint.new(0,C.cyan),
ColorSequenceKeypoint.new(0.5,C.violet),
ColorSequenceKeypoint.new(1,C.pink),
}),40)
local popOwner,popKeep=nil,false

local function closePop()
popOwner=nil
popKeep=false
if pop.Visible then pop.Visible=false end
for _,c in ipairs(pop:GetChildren())do
if c:IsA("Frame")or c:IsA("ScrollingFrame")or c:IsA("TextLabel")
or c:IsA("TextButton")or c:IsA("ImageLabel")then
c:Destroy()
end
end
end


local ownedSig=nil
local function ownedSignature()
local names={}
for _,info in ipairs(buildRows())do
if info.count>0 then names[#names+1]=info.name end
end
table.sort(names)
return table.concat(names,",")
end

local function cardPaint(card,name)
local info=card.byName[name]
if not info then return end
card.display=name
card.icon.Image=info.image or ""
card.name.Text=card.label or blockCN(name)
card.count.Text="×"..fmtCount(card.total)
card.fav.Visible=fav[name]==true
end

local function paintSelected()
local blocks=buildInventory()
local sel=blocks and child(blocks,"Selected")
local selName=sel and sel.Value or nil
for _,c in pairs(cards)do
local hit=nil
if selName then
for _,m in ipairs(c.members)do
if m==selName then hit=m break end
end
end
local on=hit~=nil
if on and c.display~=hit then cardPaint(c,hit)end
c.btn.BackgroundColor3=on and C.cardHi or C.card
c.btn.BackgroundTransparency=on and 0.02 or 0.15
c.stroke.Color=on and ACC or C.line
c.stroke.Transparency=on and 0.05 or 0.6
c.name.TextColor3=on and C.white or C.text
end
end

local function passes(card)
local q=string.lower(query)
for _,n in ipairs(card.members)do
local okCat
if filterCat=="★"then
okCat=fav[n]==true
elseif filterCat=="全部"then
okCat=true
else
okCat=BLOCK_CAT.classify(n)==filterCat
end
if okCat then
if q==""then return true end
local cn=string.lower(blockCN(n))
local en=string.lower(n)
local fam=string.lower(card.label or "")
if string.find(cn,q,1,true)or string.find(en,q,1,true)
or string.find(fam,q,1,true)then
return true
end
end
end
return false
end

local emptyLbl=label(root,"背包里还没有可用的方块\
用库存 > 0 的方块建造后会出现在这里",{
frameSize=UDim2.new(1,-30,0,46),
pos=UDim2.new(0,15,0,250),
align=Enum.TextXAlignment.Center,
textSize=10,
color=C.dim,
z=9,
wrap=true,
})
emptyLbl.Visible=false

local function applyFilter()
local shownG,totalG,totalBlocks=0,0,0
for _,c in pairs(cards)do
totalG=totalG+1
totalBlocks=totalBlocks+#c.members
local ok=passes(c)
c.btn.Visible=ok
if ok then shownG=shownG+1 end
end
subLbl.Text=string.format("%d 组 / %d 种 · 点卡片展开规格",shownG,totalBlocks)
for key,ref in pairs(catRefs)do ref.setActive(key==filterCat)end
emptyLbl.Visible=(shownG==0)
paintSelected()
end

local function syncCounts()
local rows=buildRows()
local now={}
for _,info in ipairs(rows)do now[info.name]=info end
for _,c in pairs(cards)do
local total=0
for _,n in ipairs(c.members)do
local info=now[n]
if info then
local slot=c.byName[n]
if slot then
slot.count=info.count
slot.image=info.image
end
total=total+info.count
end
end
c.total=total
cardPaint(c,c.display)
end
end

local function openPop(card)
if not card or#card.members<2 then return end
if popOwner==card and pop.Visible then return end
closePop()
popOwner=card
local n=#card.members
local cols=2
local cellW,cellH,gap=91,62,6
local rows=math.ceil(n/cols)
local rowsH=math.min(rows,7)*(cellH+gap)
local h=rowsH+50
pop.Size=UDim2.new(0,POP_W,0,h)


frame(pop,{size=UDim2.new(1,0,0,38),bg=C.cardHi,transparency=0.6,z=63})
frame(pop,{size=UDim2.new(0,3,0,18),pos=UDim2.new(0,10,0,10),bg=ACC,radius=2,z=64})
label(pop,card.label or blockCN(card.display),{
frameSize=UDim2.new(1,-84,0,18),
pos=UDim2.new(0,20,0,10),
textSize=14,
font=Enum.Font.GothamBold,
color=C.white,
z=64,
truncate=Enum.TextTruncate.AtEnd,
})
label(pop,tostring(n).." 种",{
frameSize=UDim2.new(0,56,0,18),
pos=UDim2.new(1,-60,0,10),
align=Enum.TextXAlignment.Right,
textSize=10,
color=C.sub,
z=64,
})

local list=Instance.new("ScrollingFrame")
list.Size=UDim2.new(1,-14,0,rowsH)
list.Position=UDim2.new(0,7,0,44)
list.BackgroundTransparency=1
list.BorderSizePixel=0
list.ScrollBarThickness=3
list.ScrollBarImageColor3=ACC
list.ScrollBarImageTransparency=0.3
list.CanvasSize=UDim2.new(0,0,0,rows*(cellH+gap))
list.ScrollingDirection=Enum.ScrollingDirection.Y
list.ZIndex=63
list.Parent=pop

for i,m in ipairs(card.members)do
local info=card.byName[m]
local on=(m==card.display)
local col=(i-1)%cols
local row=math.floor((i-1)/cols)
local rb=Instance.new("TextButton")
rb.Size=UDim2.new(0,cellW,0,cellH)
rb.Position=UDim2.new(0,col*(cellW+gap),0,row*(cellH+gap))
rb.BackgroundColor3=on and C.cardHi or C.card
rb.BackgroundTransparency=on and 0.03 or 0.45
rb.BorderSizePixel=0
rb.AutoButtonColor=false
rb.ClipsDescendants=true
rb.Text=""
rb.ZIndex=64
rb.Parent=list
corner(rb,9)
local rs2=stroke(rb,on and ACC or C.line,1,on and 0.1 or 0.55)
rs2.ZIndex=65
local ico=Instance.new("ImageLabel")
ico.BackgroundTransparency=1
ico.Size=UDim2.new(0,30,0,30)
ico.Position=UDim2.new(0.5,-15,0,2)
ico.Image=info and info.image or ""
ico.ScaleType=Enum.ScaleType.Fit
ico.ZIndex=65
ico.Parent=rb
label(rb,blockCN(m),{
frameSize=UDim2.new(1,-6,0,15),
pos=UDim2.new(0,3,0,33),
align=Enum.TextXAlignment.Center,
textSize=12,
font=Enum.Font.GothamBold,
color=on and C.white or C.text,
z=65,
truncate=Enum.TextTruncate.AtEnd,
})
label(rb,"×"..fmtCount(info and info.count or 0),{
frameSize=UDim2.new(1,-6,0,13),
pos=UDim2.new(0,3,0,48),
align=Enum.TextXAlignment.Center,
textSize=10,
color=C.sub,
z=65,
truncate=Enum.TextTruncate.AtEnd,
})
rb.MouseButton1Click:Connect(function()
currentName=m
cardPaint(card,m)
selectBuildBlock(m)
if updaters.build then pcall(updaters.build)end
drawPreview(m)
pvCount.Text="库存 x "..tostring(info and info.count or 0)
paintSelected()
closePop()
end)
end


local rp=root.AbsolutePosition
local rw=root.AbsoluteSize.X
local sh=shell.AbsoluteSize
local x=rp.X+rw+10
local y=math.clamp(card.btn.AbsolutePosition.Y-6,8,math.max(8,sh.Y-h-8))
pop.Position=UDim2.new(0,x,0,y)
pop.Visible=true
end
pop.MouseEnter:Connect(function()popKeep=true end)
pop.MouseLeave:Connect(function()
popKeep=false
closePop()
end)

local function buildCards()
for _,c in ipairs(grid:GetChildren())do
if c:IsA("TextButton")then c:Destroy()end
end
cards={}
closePop()

local rows={}
for _,info in ipairs(buildRows())do
if info.count>0 then rows[#rows+1]=info end
end
if#rows==0 then
ownedSig=ownedSignature()
applyFilter()
return
end
ownedSig=ownedSignature()
local rowByName={}
for _,info in ipairs(rows)do rowByName[info.name]=info end
local seen={}
local order=0
for _,info in ipairs(rows)do
local key=nameFam[info.name]
local members,groupLabel=nil,nil
if key and famMembers[key]then
if not seen[key]then
seen[key]=true
members={}
for _,m in ipairs(famMembers[key])do
if rowByName[m]then members[#members+1]=m end
end
groupLabel=famLabelOf[key]
end
else
members={info.name}
end
if members then
if#members<2 then
members,groupLabel={info.name},nil
end
order=order+1
local byName={}
local total=0
for _,m in ipairs(members)do
local ri=rowByName[m]
byName[m]={count=ri and ri.count or 0,image=ri and ri.image or ""}
total=total+(ri and ri.count or 0)
end
local first=rowByName[members[1]]
local b=Instance.new("TextButton")
b.Name=members[1]
b.Size=UDim2.new(0,108,0,84)
b.BackgroundColor3=C.card
b.BackgroundTransparency=0.15
b.BorderSizePixel=0
b.AutoButtonColor=false
b.Text=""
b.LayoutOrder=order
b.ClipsDescendants=true
b.ZIndex=9
b.Parent=grid
corner(b,10)
local s=stroke(b,C.line,1,0.6)
local icon=Instance.new("ImageLabel")
icon.BackgroundTransparency=1
icon.Size=UDim2.new(1,-12,0,44)
icon.Position=UDim2.new(0,6,0,1)
icon.Image=first and first.image or ""
icon.ScaleType=Enum.ScaleType.Fit
icon.ZIndex=10
icon.Parent=b
local nameL=label(b,groupLabel or blockCN(members[1]),{
frameSize=UDim2.new(1,-8,0,17),
pos=UDim2.new(0,4,0,45),
align=Enum.TextXAlignment.Center,
textSize=13,
font=Enum.Font.GothamBold,
color=C.text,
z=10,
truncate=Enum.TextTruncate.AtEnd,
})
local cntL=label(b,"×"..fmtCount(total),{
frameSize=UDim2.new(1,-8,0,14),
pos=UDim2.new(0,4,0,62),
align=Enum.TextXAlignment.Center,
textSize=11,
color=C.sub,
z=10,
truncate=Enum.TextTruncate.AtEnd,
})
local favTag=label(b,"★",{
frameSize=UDim2.new(0,16,0,14),
pos=UDim2.new(1,-19,0,2),
align=Enum.TextXAlignment.Center,
textSize=12,
color=C.amber,
z=11,
})
favTag.Visible=fav[members[1]]==true
if#members>1 then
local pill=frame(b,{
size=UDim2.new(0,32,0,14),
pos=UDim2.new(0,4,0,4),
bg=ACC,
transparency=0.62,
radius=7,
z=12,
})
label(pill,tostring(#members).."种",{
frameSize=UDim2.new(1,0,1,0),
align=Enum.TextXAlignment.Center,
textSize=9,
font=Enum.Font.GothamBold,
color=C.white,
z=13,
})
end
local card={
btn=b,stroke=s,name=nameL,count=cntL,fav=favTag,
icon=icon,members=members,byName=byName,total=total,
label=groupLabel,display=members[1],key=key,
}

local hoverId=0
b.MouseButton1Click:Connect(function()
currentName=card.display
selectBuildBlock(card.display)
if updaters.build then pcall(updaters.build)end
paintSelected()
local info2=card.byName[card.display]
drawPreview(card.display)
pvCount.Text="库存 x "..tostring(info2 and info2.count or 0)
if#card.members>1 then openPop(card)end
end)
b.MouseButton2Click:Connect(function()
local m=card.display
fav[m]=not fav[m]or nil
favTag.Visible=fav[m]==true
saveFav()
applyFilter()
if popOwner==card then openPop(card)end
end)
b.MouseEnter:Connect(function()
if card.display~=currentName then
tw(b,0.12,{BackgroundTransparency=0.05})
tw(s,0.12,{Transparency=0.25})
end
end)
b.MouseLeave:Connect(function()
tw(b,0.16,{BackgroundTransparency=0.15})
paintSelected()
end)
cards[members[1]]=card
end
end

local list={}
for _,c in pairs(cards)do list[#list+1]=c end
local function rankOf(c)
if c.key and famOrder[c.key]then return famOrder[c.key],""end
local first=c.members[1]
return 900000+(CAT_RANK[BLOCK_CAT.classify(first)]or 9)*1000,blockCN(first)
end
table.sort(list,function(x,y)
local rx,sx=rankOf(x)
local ry,sy=rankOf(y)
if rx~=ry then return rx<ry end
return sx<sy
end)
for i,c in ipairs(list)do c.btn.LayoutOrder=i end
applyFilter()
end


local function rebuildCards()
local sig=ownedSignature()
if sig==""or sig==ownedSig then return false end
local pos=grid.CanvasPosition
buildCards()
grid.CanvasPosition=pos
return true
end

searchBox:GetPropertyChangedSignal("Text"):Connect(function()
query=searchBox.Text
closePop()
applyFilter()
end)
grid:GetPropertyChangedSignal("CanvasPosition"):Connect(function()closePop()end)
searchBox.Focused:Connect(function()
tw(swStroke,0.12,{Color=ACC,Transparency=0.05})
end)
searchBox.FocusLost:Connect(function()
tw(swStroke,0.16,{Color=C.line,Transparency=0.5})
end)
clearBtn.MouseButton1Click:Connect(function()
searchBox.Text=""
query=""
applyFilter()
end)
for key,ref in pairs(catRefs)do
ref.btn.MouseButton1Click:Connect(function()
filterCat=key
closePop()
applyFilter()
end)
end

pickerRefresh=function()
if not pickerPanel.Visible then return end
if#grid:GetChildren()<=1 then buildCards()end
rebuildCards()
syncCounts()
applyFilter()
end



local function setNativeHidden(hide)
local inv=child(gui("BuildGui"),"InventoryFrame")
if not inv then return end
if hide then
if inv.Visible then inv.Visible=false end
else
if showOriginal then return end
local char=LP.Character
local building=char and char:FindFirstChild("BuildingTool")
local want=building~=nil
if inv.Visible~=want then inv.Visible=want end
end
end

local acc2=0

local invWatchConn,invWatchInst=nil,nil
local function pickerActive()
if not shell.Enabled or showOriginal then return false end
if activeKey~="build"then return false end
return panels.build~=nil and panels.build.Visible
end
local function hookInv()
local inv=child(gui("BuildGui"),"InventoryFrame")
if inv==invWatchInst then return end
if invWatchConn then pcall(function()invWatchConn:Disconnect()end)end
if _G.MergeToolInvHook then pcall(function()_G.MergeToolInvHook:Disconnect()end)end
_G.MergeToolInvHook=nil
invWatchInst,invWatchConn=inv,nil
if not inv then return end
invWatchConn=inv:GetPropertyChangedSignal("Visible"):Connect(function()
if inv.Visible and pickerActive()then
inv.Visible=false
end
end)
_G.MergeToolInvHook=invWatchConn
end
hookInv()

pcall(function()
RunService:UnbindFromRenderStep("MergeTool_HideNative")
RunService:BindToRenderStep("MergeTool_HideNative",Enum.RenderPriority.Last.Value+50,function()
if not pickerActive()then return end
if not(panels.build and panels.build.Visible)then return end
local inv=child(gui("BuildGui"),"InventoryFrame")
if inv and inv.Visible then inv.Visible=false end
end)
end)
RunService.Heartbeat:Connect(function(dt)
local on=activeKey=="build"and shell.Enabled and not showOriginal
and panels.build and panels.build.Visible
if on~=root.Visible then
root.Visible=on
if on then
if#grid:GetChildren()<=1 then buildCards()end
local name=buildItem()
if name and name~="—"then
currentName=name
drawPreview(name)
local blocks=buildInventory()
local row=blocks and blocks:FindFirstChild(name)
local amount=row and child(row,"AmountText")
pvCount.Text="库存 x "..tostring(amount and amount.Text or "0")
end
pickerRefresh()
else
closePop()
end
end
if not on then
setNativeHidden(false)
return
end
setNativeHidden(true)
acc2=acc2+dt
if acc2>=0.6 then
acc2=0
hookInv()
rebuildCards()
syncCounts()
paintSelected()
end
if spin.target and vp.CurrentCamera then
spin.angle=spin.angle+dt*0.55
local dir=Vector3.new(math.cos(spin.angle),0.42,math.sin(spin.angle))
vp.CurrentCamera.CFrame=CFrame.lookAt(spin.target+dir.Unit*spin.radius,spin.target)
end
end)
end


do
local mode=MODE_BY_KEY.trowel
local p,ncard=newPanel(mode)
panels.trowel=p

local c1=ncard(190)
sectionTitle(c1,"操作模式","Q / E 切换 · 默认移动")
local entries={
{key="Move",text="移动",sub="拖动手柄平移"},
{key="Clone",text="克隆",sub="复制所选方块"},
{key="Rotate",text="旋转",sub="绕轴旋转"},
{key="Mirror",text="镜像",sub="对称翻转"},
}
local chipRefs={}
for i,e in ipairs(entries)do
local col=(i-1)%2
local row=math.floor((i-1)/2)
chipRefs[e.key]=chip(c1,{
text=e.text,
sub=e.sub,
size=UDim2.new(0.47,-4,0,60),
pos=UDim2.new(0.02+col*0.5,0,0,34+row*68),
accent=mode.accent,
onClick=function()
local t=trowelGui()
if t and t.Mode then t.Mode.Value=e.key end
end,
})
end

local c2=ncard(76)
sectionTitle(c2,"吸附步长","X 聚焦 · X+Q/E 加减")
local upd1,valueBox,stepBy=stepper(c2,30,{
label="格值",
unit=" 格",
get=function()
local b=child(trowelGui(),"ModeImage","More","Scale","TextBox")
return tonumber(b and b.Text)or 0
end,
set=function(v)
local b=child(trowelGui(),"ModeImage","More","Scale","TextBox")
if b then b.Text=tostring(v)end
end,
step=0.5,min=0,max=16,
accent=mode.accent,
})
trowelValueBox=valueBox
trowelStepBy=stepBy
if trowelValueBox then trowelValueBox.PlaceholderText="输入格值"end


local c4=ncard(112)
sectionTitle(c4,"自动排列","间距 = 上方格值")
local arrangeHint=label(c4,"选好方块后点方向，一键对齐",{
frameSize=UDim2.new(1,-20,0,14),
pos=UDim2.new(0,10,0,68),
textSize=8,
color=C.dim,
})
local ARRANGES={
{key="rowX",text="横排"},
{key="rowZ",text="纵排"},
{key="stackY",text="堆叠"},
{key="grid",text="网格"},
}
local arrangeRefs={}
local arrangeBusy=false
local lastArrange="rowX"

local function snapGap()
local b=child(trowelGui(),"ModeImage","More","Scale","TextBox")
return math.max(tonumber(b and b.Text)or 0,0)
end

trowelArrange=function(kind)
kind=kind or lastArrange
if arrangeBusy or activeKey~="trowel"then return end
local api=trowelNative and trowelNative()
if not api then
arrangeHint.Text="抹子还没准备好，重开一次抹子面板"
return
end
local okList,list=pcall(api.get)
if not okList or type(list)~="table"then return end
if#list<2 then
arrangeHint.Text="至少选中 2 个方块再排列"
return
end
arrangeBusy=true
lastArrange=kind
task.delay(60,function()
if arrangeBusy then arrangeBusy=false end
end)
for k,ref in pairs(arrangeRefs)do ref.setActive(k==kind)end
equipTool("TrowelTool")
local tg=trowelGui()
if tg and tg.Mode then tg.Mode.Value="Move"end
task.wait(0.12)

local infos={}
for _,m in ipairs(list)do
if m.Parent then
local ok,cf,size=pcall(function()
local c,s=m:GetBoundingBox()
return c,s
end)
if ok and cf then
infos[#infos+1]={model=m,pos=cf.Position,size=size}
end
end
end
if#infos<2 then
arrangeBusy=false
arrangeHint.Text="选中的方块已经不在场景里"
return
end

table.sort(infos,function(a,b)
if kind=="stackY"then return a.pos.Y<b.pos.Y end
if kind=="rowZ"then return a.pos.Z<b.pos.Z end
if kind=="grid"then
if math.abs(a.pos.Z-b.pos.Z)>0.5 then return a.pos.Z<b.pos.Z end
return a.pos.X<b.pos.X
end
return a.pos.X<b.pos.X
end)

local gap=snapGap()
local anchor=infos[1].pos
local targets={}
if kind=="grid"then
local cols=math.ceil(math.sqrt(#infos))
local cellW,cellD=0,0
for _,it in ipairs(infos)do
cellW=math.max(cellW,it.size.X)
cellD=math.max(cellD,it.size.Z)
end
local startX=anchor.X-cellW/2
local startZ=anchor.Z-cellD/2
for i,it in ipairs(infos)do
local col=(i-1)%cols
local row=math.floor((i-1)/cols)
targets[i]=Vector3.new(
startX+col*(cellW+gap)+cellW/2,
anchor.Y,
startZ+row*(cellD+gap)+cellD/2
)
end
elseif kind=="stackY"then
local cursor=anchor.Y-infos[1].size.Y/2
for i,it in ipairs(infos)do
targets[i]=Vector3.new(anchor.X,cursor+it.size.Y/2,anchor.Z)
cursor=cursor+it.size.Y+gap
end
elseif kind=="rowZ"then
local cursor=anchor.Z-infos[1].size.Z/2
for i,it in ipairs(infos)do
targets[i]=Vector3.new(anchor.X,anchor.Y,cursor+it.size.Z/2)
cursor=cursor+it.size.Z+gap
end
else
local cursor=anchor.X-infos[1].size.X/2
for i,it in ipairs(infos)do
targets[i]=Vector3.new(cursor+it.size.X/2,anchor.Y,anchor.Z)
cursor=cursor+it.size.X+gap
end
end

local moved=0
for i,it in ipairs(infos)do
local target=targets[i]
if target and it.model.Parent then
pcall(function()api.clear()end)
pcall(function()api.add(it.model)end)
if type(api.refresh)=="function"then pcall(api.refresh)end
task.wait(0.02)
local bb=workspace:FindFirstChild("TrowelBoundingBox")
local fromCF=bb and bb.CFrame
if fromCF then
local toCF=(fromCF-fromCF.p)+target
if pcall(function()api.env.performServerOperatoin(fromCF,toCF)end)then
moved=moved+1
end
end
arrangeHint.Text=string.format("排列中 %d / %d",i,#infos)
end
end

pcall(function()api.clear()end)
for _,it in ipairs(infos)do
if it.model.Parent then pcall(function()api.add(it.model)end)end
end
if type(api.refresh)=="function"then pcall(api.refresh)end
arrangeBusy=false
arrangeHint.Text=string.format("已排列 %d / %d 个方块",moved,#infos)
task.delay(2.6,function()
if arrangeHint.Parent and not arrangeBusy then
arrangeHint.Text="选好方块后点方向，一键对齐"
end
end)
end

for i,e in ipairs(ARRANGES)do
arrangeRefs[e.key]=chip(c4,{
text=e.text,
size=UDim2.new(0.235,-3,0,32),
pos=UDim2.new(0.01+(i-1)*0.245,0,0,30),
accent=mode.accent,
onClick=function()trowelArrange(e.key)end,
})
end
arrangeRefs[lastArrange].setActive(true)

local c3=ncard(84)
label(c3,"Q 上一个 / E 下一个 · 默认移动\
点按 X 聚焦并清空，按住 X+Q/E 调数值\
T 重复上次排列方向；Shift / Ctrl 可框选多个。",{
frameSize=UDim2.new(1,-20,1,-20),
pos=UDim2.new(0,10,0,10),
textSize=9,
color=C.sub,
wrap=true,
})

updaters.trowel=function()
local t=trowelGui()
local cur=t and t.Mode and t.Mode.Value or "Move"
for k,ref in pairs(chipRefs)do ref.setActive(k==cur)end
upd1()
end
end


do
local mode=MODE_BY_KEY.scale
local p,ncard=newPanel(mode)
panels.scale=p

local c1=ncard(118)
sectionTitle(c1,"实时读数","选中方块后更新")
label(c1,"剩余可用",{
frameSize=UDim2.new(0,80,0,14),
pos=UDim2.new(0,12,0,32),
textSize=9,
color=C.sub,
})
local amount=label(c1,"0",{
frameSize=UDim2.new(0,110,0,40),
pos=UDim2.new(0,10,0,46),
textSize=30,
font=Enum.Font.GothamBold,
color=mode.accent,
})
label(c1,"尺寸 X / Y / Z",{
frameSize=UDim2.new(0,120,0,14),
pos=UDim2.new(1,-134,0,32),
textSize=9,
color=C.sub,
align=Enum.TextXAlignment.Right,
})
local sizeText=label(c1,"—",{
frameSize=UDim2.new(0,150,0,26),
pos=UDim2.new(1,-162,0,48),
textSize=16,
font=Enum.Font.GothamBold,
color=C.text,
align=Enum.TextXAlignment.Right,
})

local c2=ncard(132)
sectionTitle(c2,"吸附步长","拖拽手柄时的最小刻度")
local snaps={"0.05","0.1","0.25","0.5","1"}
local refs={}
for i,s in ipairs(snaps)do
local ref=chip(c2,{
text=s,
size=UDim2.new(0.18,-4,0,40),
pos=UDim2.new(0.02+(i-1)*0.195,0,0,34),
accent=mode.accent,
onClick=function()
local b=scaleSnapBox()
if b then b.Text=s end
end,
})
refs[#refs+1]={value=s,ref=ref}
end
local updSnap=stepper(c2,82,{
label="自定义数值",
unit=" 格",
get=function()
local b=scaleSnapBox()
return tonumber(b and b.Text)or 0
end,
set=function(v)
local b=scaleSnapBox()
if b then b.Text=tostring(v)end
end,
step=0.005,min=0.005,max=8,decimals=3,
accent=mode.accent,
})

local c4=ncard(264)
sectionTitle(c4,"自定义三轴尺寸","直接改选中方块 · 最低 0.005")
local sizeBoxes={}
local draft={}
local function actualSize()
local p=scaleTargetPart()
return p and p.Size or Vector3.new(0.005,0.005,0.005)
end
local function applySizeNow()
local p=scaleTargetPart()
if not p then return end
local cur=p.Size
local s=Vector3.new(
math.clamp(draft[1]or cur.X,0.005,2048),
math.clamp(draft[2]or cur.Y,0.005,2048),
math.clamp(draft[3]or cur.Z,0.005,2048)
)
draft={}
local cf=p.CFrame
p.Size=s
p.CFrame=cf
local g=scaleGui()
local sd=g and child(g,"BlockImage","SizeDisplay")
if sd then sd.Text=string.format("%.3f,%.3f,%.3f",s.X,s.Y,s.Z):gsub("%.?0+$","")end
end
local function sizeSet(i,v)
if not scaleTargetPart()then return end
draft[i]=v
applySizeNow()
end
local updSizeX,bx=stepper(c4,38,{
label="X 尺寸",
unit=" 格",
get=function()return actualSize().X end,
set=function(v)sizeSet(1,v)end,
step=0.005,min=0.005,max=2048,decimals=3,
accent=mode.accent,
})
sizeBoxes[1]=bx
local updSizeY,by=stepper(c4,84,{
label="Y 尺寸",
unit=" 格",
get=function()return actualSize().Y end,
set=function(v)sizeSet(2,v)end,
step=0.005,min=0.005,max=2048,decimals=3,
accent=mode.accent,
})
sizeBoxes[2]=by
local updSizeZ,bz=stepper(c4,130,{
label="Z 尺寸",
unit=" 格",
get=function()return actualSize().Z end,
set=function(v)sizeSet(3,v)end,
step=0.005,min=0.005,max=2048,decimals=3,
accent=mode.accent,
})
sizeBoxes[3]=bz
label(c4,"输入后立即应用；这是直接写方块尺寸，不受原生 0.05 限制。",{
frameSize=UDim2.new(1,-20,0,24),
pos=UDim2.new(0,10,0,184),
textSize=9,
color=mode.accent,
})
label(c4,"原生橙色手柄已接管，拖拽最低 0.005；三轴输入同样是 0.005。\
先选中方块再输入或拖拽。",{
frameSize=UDim2.new(1,-20,0,30),
pos=UDim2.new(0,10,0,226),
textSize=8,
color=C.dim,
wrap=true,
})

local c3=ncard(70)
label(c3,"拖拽六向手柄即可改尺寸；吸附为 0 时自由缩放。\
橙色手柄为原生 UI，界面隐藏后依然可用。",{
frameSize=UDim2.new(1,-20,1,-20),
pos=UDim2.new(0,10,0,10),
textSize=9,
color=C.sub,
wrap=true,
})

updaters.scale=function()
pcall(hookScaleHandles)
local g=scaleGui()
amount.Text=child(g,"BlockImage","AmountText")and g.BlockImage.AmountText.Text or "0"
sizeText.Text=child(g,"BlockImage","SizeDisplay")and g.BlockImage.SizeDisplay.Text or "—"
local box=scaleSnapBox()
local cur=box and box.Text or ""
for _,r in ipairs(refs)do r.ref.setActive(cur==r.value)end
updSnap()
updSizeX()
updSizeY()
updSizeZ()
end
end


do
local mode=MODE_BY_KEY.paint
local p,ncard=newPanel(mode)
panels.paint=p

local c1=ncard(150)
sectionTitle(c1,"当前颜色","点色块即取色")
local swatch=frame(c1,{
size=UDim2.new(0,48,0,48),
pos=UDim2.new(0,12,0,32),
bg=C.white,
radius=12,
z=9,
})
stroke(swatch,C.line,1,0.4)
local hex=label(c1,"#FFFFFF",{
frameSize=UDim2.new(0,130,0,22),
pos=UDim2.new(0,70,0,34),
textSize=15,
font=Enum.Font.GothamBold,
color=C.white,
})
local hexSub=label(c1,"RGB 255 / 255 / 255",{
frameSize=UDim2.new(0,180,0,14),
pos=UDim2.new(0,70,0,56),
textSize=9,
color=C.sub,
})

local dropperArmed=false
local function setDropper(on)
dropperArmed=on
local d=child(paintGui(),"Frame","FrameMore","Dropper")
if d then
d.Selected=on
d.BackgroundColor3=on and Color3.fromRGB(136,136,136)or Color3.fromRGB(202,202,202)
end
end
paintDisarm=function()setDropper(false)end

local updDropper=toggleRow(c1,94,{
label="取色器",
accent=mode.accent,
get=function()return dropperArmed end,
onClick=function()setDropper(not dropperArmed)end,
})

local function insideGui(g,pos)
if not g or not g.Visible then return false end
local ap=g.AbsolutePosition
local sz=g.AbsoluteSize
return pos.X>=ap.X and pos.X<=ap.X+sz.X
and pos.Y>=ap.Y and pos.Y<=ap.Y+sz.Y
end

UIS.InputBegan:Connect(function(input,gameProcessed)
if not dropperArmed then return end
if input.UserInputType~=Enum.UserInputType.MouseButton1 then return end
if gameProcessed then return end
if insideGui(dock,input.Position)or insideGui(bar,input.Position)or insideGui(tab,input.Position)then
return
end
local sb=workspace:FindFirstChildOfClass("SelectionBox")
if sb and sb.Adornee and sb.Adornee:IsA("Model")and sb.Adornee.PrimaryPart then
local cd=child(paintGui(),"Frame","ColorDisplay")
if cd then cd.BackgroundColor3=sb.Adornee.PrimaryPart.Color end
setDropper(false)
end
end)

local function setColor(col)
local cd=child(paintGui(),"Frame","ColorDisplay")
if cd then cd.BackgroundColor3=col end
end

local function parseHex(s)
s=string.lower(string.gsub(s or "","#",""))
if string.len(s)==3 then
s=string.sub(s,1,1)..string.sub(s,1,1)
..string.sub(s,2,2)..string.sub(s,2,2)
..string.sub(s,3,3)..string.sub(s,3,3)
end
if string.len(s)~=6 or string.find(s,"[^%x]")then return nil end
return Color3.fromRGB(
tonumber(string.sub(s,1,2),16),
tonumber(string.sub(s,3,4),16),
tonumber(string.sub(s,5,6),16)
)
end

local c2=ncard(106)
sectionTitle(c2,"颜色代码","支持 #RRGGBB / RRGGBB")
local hexBox=Instance.new("TextBox")
hexBox.Size=UDim2.new(1,-108,0,32)
hexBox.Position=UDim2.new(0,12,0,44)
hexBox.BackgroundColor3=C.cardHi
hexBox.BackgroundTransparency=0.15
hexBox.BorderSizePixel=0
hexBox.Text="#FFFFFF"
hexBox.TextEditable=true
hexBox.ClearTextOnFocus=false
hexBox.Font=Enum.Font.GothamBold
hexBox.TextSize=15
hexBox.TextColor3=mode.accent
hexBox.TextXAlignment=Enum.TextXAlignment.Left
hexBox.ZIndex=10
hexBox.Parent=c2
corner(hexBox,10)
stroke(hexBox,C.line,1,0.4)
local function commitHex()
local col=parseHex(hexBox.Text)
if col then
setColor(col)
hexBox.Text=string.format("#%02X%02X%02X",
math.floor(col.R*255),math.floor(col.G*255),math.floor(col.B*255))
else
hexBox.Text=hex.Text
end
end
hexBox.FocusLost:Connect(commitHex)
local applyBtn=actionBtn(c2,{
text="应用",
size=UDim2.new(0,76,0,32),
pos=UDim2.new(1,-88,0,44),
accent=mode.accent,
textSize=12,
onClick=commitHex,
})
label(c2,"可填 FF0000、#FF0000，三位简写 F00 也支持。",{
frameSize=UDim2.new(1,-24,0,14),
pos=UDim2.new(0,12,0,82),
textSize=8,
color=C.dim,
})

local c3=ncard(384)
sectionTitle(c3,"染料盘","")
local srcColors=child(paintGui(),"Frame","FrameLess","ColorsFrame")
local clone=srcColors and srcColors:Clone()
if clone then
clone.Parent=c3
clone.Position=UDim2.new(0,10,0,38)
clone.Size=UDim2.new(1,-20,0,340)
clone.Visible=false
clone.ClipsDescendants=false
clone.ZIndex=10
for _,d in ipairs(clone:GetDescendants())do
if d.Name=="Selecting"or d.Name=="SelectedGui"then
d.Visible=false
end
local num=string.match(d.Name,"^Color(%d+)$")
if num and d:IsA("ImageButton")then
d.MouseButton1Click:Connect(function()
setColor(d.ImageColor3)
end)
end
end
clone:Destroy()
clone=nil
else
label(c3,"未找到原版染料盘，请重新装备涂色工具。",{
frameSize=UDim2.new(1,-20,0,60),
pos=UDim2.new(0,10,0,60),
textSize=9,
color=C.dim,
wrap=true,
})
end

local adv=frame(c3,{
size=UDim2.new(1,-20,0,340),
pos=UDim2.new(0,10,0,38),
transparency=1,
})
adv.Visible=true

local wheelSrc=child(paintGui(),"Frame","FrameMore","ColorWheel")
local vSrc=child(paintGui(),"Frame","FrameMore","ColorScaleV")
local wheel=Instance.new("ImageButton")
wheel.Name="ColorWheel"
wheel.Size=UDim2.new(0,208,0,208)
wheel.Position=UDim2.new(0,0,0,8)
wheel.BackgroundTransparency=1
wheel.Image=wheelSrc and wheelSrc.Image or ""
wheel.ZIndex=11
wheel.Parent=adv

local marker=frame(wheel,{
size=UDim2.new(0,12,0,12),
pos=UDim2.new(0.5,-6,0.5,-6),
bg=C.white,
radius=6,
z=12,
})
stroke(marker,C.black or C.line,1,0)

local vBar=Instance.new("ImageButton")
vBar.Size=UDim2.new(0,26,0,208)
vBar.Position=UDim2.new(1,-110,0,8)
vBar.BackgroundTransparency=1
vBar.Image=vSrc and vSrc.Image or ""
vBar.ZIndex=11
vBar.Parent=adv
local vArrow=frame(vBar,{
size=UDim2.new(0,10,0,8),
pos=UDim2.new(0,-14,1,-8),
bg=C.white,
radius=3,
z=12,
})

local hLabel=label(adv,"色调 0",{
frameSize=UDim2.new(0,76,0,16),
pos=UDim2.new(1,-78,0,8),
textSize=10,
color=C.sub,
})
local sLabel=label(adv,"饱和 0",{
frameSize=UDim2.new(0,76,0,16),
pos=UDim2.new(1,-78,0,30),
textSize=10,
color=C.sub,
})
local vLabel=label(adv,"明度 100",{
frameSize=UDim2.new(0,76,0,16),
pos=UDim2.new(1,-78,0,52),
textSize=10,
color=C.sub,
})
local rgbLabel=label(adv,"RGB 255 / 255 / 255",{
frameSize=UDim2.new(1,-20,0,14),
pos=UDim2.new(0,0,1,-22),
textSize=9,
color=C.dim,
})

local hh,ss,vv=0,0,1
local function syncFromNative()
local cd=child(paintGui(),"Frame","ColorDisplay")
local col=cd and cd.BackgroundColor3 or C.white
hh,ss,vv=col:ToHSV()
end
local function applyHSV()
local col=Color3.fromHSV(hh,ss,vv)
setColor(col)
local r=math.floor(col.R*255)
local g2=math.floor(col.G*255)
local b2=math.floor(col.B*255)
hLabel.Text=string.format("色调 %d",math.floor(hh*360+0.5))
sLabel.Text=string.format("饱和 %d",math.floor(ss*100+0.5))
vLabel.Text=string.format("明度 %d",math.floor(vv*100+0.5))
rgbLabel.Text=string.format("RGB %d / %d / %d",r,g2,b2)
marker.Position=UDim2.new(0.5,-6+math.cos(hh*math.pi*2)*ss*104,
0.5,-6+math.sin(hh*math.pi*2)*ss*104)
vArrow.Position=UDim2.new(0,-14,0,math.floor((1-vv)*200))
end
local function wheelAt(pos)
local ap=wheel.AbsolutePosition
local sz=wheel.AbsoluteSize
local dx=pos.X-(ap.X+sz.X/2)
local dy=pos.Y-(ap.Y+sz.Y/2)
local dist=math.sqrt(dx*dx+dy*dy)
ss=math.clamp(dist/(sz.X/2),0,1)
hh=(math.atan2(dy,dx)/(math.pi*2))%1
applyHSV()
end
local function valueAt(pos)
local ap=vBar.AbsolutePosition
local sz=vBar.AbsoluteSize
vv=1-math.clamp((pos.Y-ap.Y)/sz.Y,0,1)
applyHSV()
end
local draggingWheel,draggingValue=false,false
wheel.InputBegan:Connect(function(input)
if input.UserInputType==Enum.UserInputType.MouseButton1
or input.UserInputType==Enum.UserInputType.Touch then
draggingWheel=true
wheelAt(input.Position)
end
end)
vBar.InputBegan:Connect(function(input)
if input.UserInputType==Enum.UserInputType.MouseButton1
or input.UserInputType==Enum.UserInputType.Touch then
draggingValue=true
valueAt(input.Position)
end
end)
UIS.InputChanged:Connect(function(input)
if draggingWheel and(input.UserInputType==Enum.UserInputType.MouseMovement
or input.UserInputType==Enum.UserInputType.Touch)then
wheelAt(input.Position)
elseif draggingValue and(input.UserInputType==Enum.UserInputType.MouseMovement
or input.UserInputType==Enum.UserInputType.Touch)then
valueAt(input.Position)
end
end)
UIS.InputEnded:Connect(function(input)
if input.UserInputType==Enum.UserInputType.MouseButton1
or input.UserInputType==Enum.UserInputType.Touch then
draggingWheel,draggingValue=false,false
end
end)

local moreRef
moreRef=chip(c3,{
text="更多",
size=UDim2.new(0,64,0,22),
pos=UDim2.new(1,-74,0,8),
accent=mode.accent,
onClick=function()
local showAdv=not adv.Visible
adv.Visible=showAdv
if clone then clone.Visible=not showAdv end
if showAdv then
syncFromNative()
applyHSV()
moreRef.btn:FindFirstChildWhichIsA("TextLabel").Text="色板"
else
moreRef.btn:FindFirstChildWhichIsA("TextLabel").Text="更多"
end
end,
})
moreRef.btn.Visible=false
syncFromNative()
applyHSV()

updaters.paint=function()
local cd=child(paintGui(),"Frame","ColorDisplay")
local col=cd and cd.BackgroundColor3 or C.white
swatch.BackgroundColor3=col
local r=math.floor(col.R*255)
local g2=math.floor(col.G*255)
local b2=math.floor(col.B*255)
hex.Text=string.format("#%02X%02X%02X",r,g2,b2)
hexSub.Text=string.format("RGB %d / %d / %d",r,g2,b2)
if not hexBox:IsFocused()then hexBox.Text=hex.Text end
updDropper()
if not draggingWheel and not draggingValue then
local nh,ns,nv=col:ToHSV()
if math.abs(nh-hh)>0.0005 or math.abs(ns-ss)>0.0005 or math.abs(nv-vv)>0.0005 then
hh,ss,vv=nh,ns,nv
applyHSV()
end
end
end
end


local FUEL={
maxOf={},
labelObj=nil,
units=0,
provider=nil,
}
do
local rs=game:GetService("ReplicatedStorage")
local run=game:GetService("RunService")
local bpFolder=rs:FindFirstChild("BuildingParts")

local function templateMax(name)
local tpl=bpFolder and bpFolder:FindFirstChild(name)
local f=tpl and tpl:FindFirstChild("Fuel",true)
if f and f:IsA("ValueBase")then return f.Value end
return nil
end


FUEL.list=function()
local out={}
local src=FUEL.provider and FUEL.provider()or{}
for _,model in ipairs(src)do
local f=model:FindFirstChild("Fuel")
if f and f:IsA("ValueBase")then
out[#out+1]={model=model,fuel=f}
end
end
return out
end

local function maxFor(u)
local name=u.model.Name
local max=FUEL.maxOf[name]
if max==nil then
max=templateMax(name)
if max==nil then max=u.fuel:IsA("IntValue")and 1800 or 10 end
if u.fuel:IsA("IntValue")then max=math.floor(max+0.5)end
FUEL.maxOf[name]=max
end
return max
end
FUEL.maxFor=maxFor


FUEL.pinned={}
FUEL.pinnedCount=function()
local c=0
for model in pairs(FUEL.pinned)do
if model.Parent then c=c+1 end
end
return c
end

FUEL.selectedState=function()
local n,p=0,0
for _,u in ipairs(FUEL.list())do
n=n+1
if FUEL.pinned[u.model]then p=p+1 end
end
return n,p
end
FUEL.pinSelected=function()
for _,u in ipairs(FUEL.list())do
FUEL.pinned[u.model]=true
pcall(function()u.fuel.Value=FUEL.maxFor(u)end)
end
end
FUEL.unpinSelected=function()
for _,u in ipairs(FUEL.list())do
FUEL.pinned[u.model]=nil
end
end

local function paintLabel()
local l=FUEL.labelObj
if not(l and l.Parent)then return end
local n,p=FUEL.selectedState()
local m=FUEL.pinnedCount()
if n==0 then
l.Text=m>0 and string.format("船上已锁定 %d 个 · 选中推进器可单独关",m)or "选中的方块没有燃料字段"
l.TextColor3=m>0 and C.amber or C.dim
elseif p>=n then
l.Text=string.format("已开启 · 选中 %d 台全锁 · 船上共 %d 台",n,m)
l.TextColor3=C.amber
elseif p>0 then
l.Text=string.format("部分锁定 · 选中 %d 台里锁了 %d 台",n,p)
l.TextColor3=C.cyan
else
l.Text=string.format("已关闭 · 选中 %d 台都没锁",n)
l.TextColor3=C.sub
end
end
FUEL.paint=paintLabel

local acc=0
if _G.MergeFuelConn then pcall(function()_G.MergeFuelConn:Disconnect()end)end
_G.MergeFuelConn=run.Heartbeat:Connect(function(dt)
local list=FUEL.list()
FUEL.units=#list
acc=acc+dt
local refresh=acc>=0.1
if refresh then
acc=0
paintLabel()
end

for model in pairs(FUEL.pinned)do
if not model.Parent then
FUEL.pinned[model]=nil
else
local f=model:FindFirstChild("Fuel")
if f and f:IsA("ValueBase")then
local max=maxFor({model=model,fuel=f})
if f.Value~=max then
pcall(function()f.Value=max end)
end
end
end
end
end)
_G.MergeFuel=FUEL
end


do
local mode=MODE_BY_KEY.props
local p,ncard=newPanel(mode)
panels.props=p

local c1=ncard(560)
sectionTitle(c1,"方块属性","中文参数 · 可直接输入")

local scroll=Instance.new("ScrollingFrame")
scroll.Size=UDim2.new(1,-20,1,-52)
scroll.Position=UDim2.new(0,10,0,42)
scroll.BackgroundTransparency=1
scroll.BorderSizePixel=0
scroll.ScrollBarThickness=3
scroll.ScrollBarImageColor3=C.line
scroll.CanvasSize=UDim2.new(0,0,0,0)
scroll.ZIndex=9
scroll.ScrollBarImageTransparency=0
scroll.Parent=c1

local content=frame(scroll,{
size=UDim2.new(1,-14,0,0),
pos=UDim2.new(0,6,0,4),
transparency=1,
z=9,
})

local dragLayer=frame(shell,{
name="DragLayer",
size=UDim2.new(1,0,1,0),
pos=UDim2.new(0,0,0,0),
transparency=1,
z=999,
})
dragLayer.Active=false
pcall(function()dragLayer.Interactable=false end)

local dragBox=frame(dragLayer,{
size=UDim2.new(0,0,0,0),
pos=UDim2.new(0,0,0,0),
bg=Color3.fromRGB(126,172,65),
transparency=0.55,
radius=0,
z=1000,
})
dragBox.Visible=false
dragBox.Active=false
dragBox.Name="DragOverlay"
pcall(function()dragBox.Interactable=false end)
stroke(dragBox,C.green,2,0)
task.spawn(function()
while p.Parent do
local sb=propsGui()and propsGui():FindFirstChild("SelectionBox")
if not(sb and sb.Visible)then
sb=trowelGui()and trowelGui():FindFirstChild("SelectionBox")
end
if sb and sb.Visible then
local base=dragLayer.AbsolutePosition
local abs=sb.AbsolutePosition
local absSize=sb.AbsoluteSize
local x0,y0=abs.X,abs.Y
local x1,y1=x0+absSize.X,y0+absSize.Y
local left,top=math.min(x0,x1),math.min(y0,y1)
dragBox.Position=UDim2.fromOffset(left-base.X,top-base.Y)
dragBox.Size=UDim2.fromOffset(math.abs(x1-x0),math.abs(y1-y0))
dragBox.Visible=true
else
dragBox.Visible=false
end
task.wait()
end
dragBox:Destroy()
end)

local empty=label(content,"装备「属性」工具，框选方块后\
这里会列出可改参数（中文名 + 数值范围）。",{
frameSize=UDim2.new(1,0,0,70),
pos=UDim2.new(0,4,0,8),
textSize=10,
color=C.dim,
wrap=true,
z=10,
})

local CN={
["Anchored"]="固定位置",
["Collision"]="碰撞体积",
["Cast shadow"]="投射阴影",
["Transparency"]="透明度",
["Total mass"]="总质量",
["Density"]="密度",
["Piston length"]="活塞长度",
["Piston speed"]="活塞速度",
["Wheel torque"]="车轮扭矩",
["Wheel speed"]="车轮速度",
["Reverse spin"]="反转旋转",
["Servo torque"]="伺服扭矩",
["Servo speed"]="伺服速度",
["Servo angle"]="伺服角度",
["Reverse rotation"]="反转角度",
["Jet force"]="喷气力度",
["Jet speed"]="喷气速度",
["Fuse time"]="引信时间",
["Flight distance"]="飞行距离",
["Delay time"]="延迟时间",
["Legacy"]="旧版物理",
["Grow head scale"]="头部放大倍率",
["Grow height scale"]="高度放大倍率",
["Grow width scale"]="宽度放大倍率",
["Grow depth scale"]="深度放大倍率",
["Shrink head scale"]="头部缩小倍率",
["Shrink height scale"]="高度缩小倍率",
["Shrink width scale"]="宽度缩小倍率",
["Shrink depth scale"]="深度缩小倍率",
["Key"]="触发按键",
["Crosshairs"]="显示准星",
["Aim"]="自动瞄准",
["Length"]="长度",
["Angle limit"]="角度限制",
["Target length"]="目标长度",
["Max length"]="最大长度",
["Min length"]="最小长度",
["Stiffness"]="弹簧刚度",
["Damping"]="弹簧阻尼",
["Invertible"]="可反转",
["And"]="与门输出",
["Or"]="或门输出",
["Xor"]="异或门输出",
["Not"]="非门输出",
["Show constraint"]="显示约束",
["Additive"]="叠加模式",
}
local CN_DESC={
["Anchored"]="关闭后会受重力掉落",
["Collision"]="关闭后其他方块可穿过",
["Cast shadow"]="关闭后不投下阴影",
["Transparency"]="0 完全不透明 · 100 完全透明",
["Total mass"]="只读 · 由体积和密度决定",
["Density"]="越大越重 · 影响浮力和惯性",
["Piston length"]="活塞完全伸出时的长度 · 0.3~10.3",
["Piston speed"]="活塞伸缩速度 · 1~600",
["Wheel torque"]="1~5 档 · 越大越有力",
["Wheel speed"]="车轮最高转速 · 50 以上为本机突破值",
["Reverse spin"]="开启后轮子反向转",
["Servo torque"]="1~5 档 · 越大越有力",
["Servo speed"]="伺服转动速度 · 上限已放开",
["Servo angle"]="伺服转到指定角度 · 上限已放开",
["Reverse rotation"]="开启后反向旋转",
["Jet force"]="1~5 档 · 喷气推力",
["Jet speed"]="喷气气流速度",
["Fuse time"]="点燃后到爆炸的倒计时",
["Flight distance"]="火箭飞行最大距离",
["Delay time"]="触发后延迟执行",
["Legacy"]="旧版物理兼容开关",
["Key"]="绑定的触发按键",
["Crosshairs"]="显示瞄准准星",
["Aim"]="自动对准目标",
["Length"]="伸缩臂总长度",
["Angle limit"]="转动角度上限",
["Target length"]="目标伸缩长度",
["Max length"]="允许的最大长度",
["Min length"]="允许的最小长度",
["Stiffness"]="弹簧刚度 · 越大越硬",
["Damping"]="弹簧阻尼 · 越大越稳",
["Invertible"]="允许反向输出",
["And"]="逻辑与 · 两个输入都真才输出",
["Or"]="逻辑或 · 任一输入为真就输出",
["Xor"]="逻辑异或 · 两输入不同才输出",
["Not"]="逻辑非 · 反转输入信号",
["Show constraint"]="显示连接约束",
["Additive"]="叠加到已有输出",
}
local BASIC={
["Anchored"]=true,["Collision"]=true,["Cast shadow"]=true,
["Transparency"]=true,["Total mass"]=true,["Density"]=true,
}
local MOTION_KEYS={"Piston","Wheel","Servo","Jet","Fuse","Flight","Delay","Reverse"}
local META={}
pcall(function()
local BP=require(game.ReplicatedStorage.Scripts.BlockProperties)
for _,props in pairs(BP)do
if type(props)=="table"then
for _,def in pairs(props)do
if type(def)=="table"and def.Name then META[def.Name]=def end
end
end
end
end)


local localOverride={}
local function selectedModels()
local out={}
local root=workspace:FindFirstChild("Blocks")
if not root then return out end
for _,owner in ipairs(root:GetChildren())do
for _,model in ipairs(owner:GetChildren())do
if model.PrimaryPart and model:FindFirstChild("PropertiesSB")then
out[#out+1]=model
end
end
end
return out
end

FUEL.provider=selectedModels





local NOTE_NAMES={
"F#","G","G#","A","A#","B","C","C#","D","D#","E","F",
"F#","G","G#","A","A#","B","C","C#","D","D#","E","F",
"F#",
}
local NOTE_SHARP={
["F#"]=true,["G#"]=true,["A#"]=true,["C#"]=true,["D#"]=true,
}
local noteSheet,noteButtons,noteStatus,noteCurrent,noteOpenSheet
local noteBatchSheet,noteBatchOpen,refreshNoteBatchSheet
local noteBatchPicker,refreshBatchPicker,openBatchPicker
local batchModels,batchSig,batchBusy={},"",false
local noteNumberBase=1
local function noteNumberText(offset)
return tostring((offset or 0)+noteNumberBase)
end
local function noteNumberOffset(displayNo)
return(displayNo or 0)-noteNumberBase
end
local function noteNumberName(displayNo)
return NOTE_NAMES[(displayNo or 0)-noteNumberBase+1]or ""
end
local batchSortMode="v"
local batchColumnSizes={}
local batchChipItems={}
local paintedBatchTarget=nil
local scrollBatchTarget
local notePickerBase={}
local noteUndo={}
local noteSelected=nil

local function noteModelOffset(model)
local value=model and model:FindFirstChild("SemitoneOffset")
if value and value:IsA("IntValue")then
return math.clamp(value.Value,0,24)
end
return nil
end

local function currentNoteIndex()
local found
for _,model in ipairs(selectedModels())do
local idx=noteModelOffset(model)
if idx then
if found==nil then
found=idx
elseif found~=idx then
return nil,true
end
end
end
return found,false
end



local function selectedNoteLayout()
local list={}
local camera=workspace.CurrentCamera
for _,model in ipairs(selectedModels())do
if noteModelOffset(model)then
local pivot=model:GetPivot().Position
local sx,sy=pivot.X,pivot.Z
if camera then
local vp=camera:WorldToViewportPoint(pivot)
sx,sy=vp.X,vp.Y
end
list[#list+1]={model=model,x=sx,y=sy}
end
end

if batchSortMode=="v"then
local tol=30
local columns={}
for _,item in ipairs(list)do
local best,bestd
for _,col in ipairs(columns)do
local d=math.abs(col.x-item.x)
if d<=tol and(bestd==nil or d<bestd)then
best=col
bestd=d
end
end
if not best then
best={x=item.x,items={}}
columns[#columns+1]=best
end
best.items[#best.items+1]=item
best.x=(best.x*(#best.items-1)+item.x)/#best.items
end

table.sort(columns,function(a,b)return a.x<b.x end)
local out,sizes={},{}
for _,col in ipairs(columns)do
table.sort(col.items,function(a,b)
if math.abs(a.y-b.y)<=4 then return a.x<b.x end
return a.y>b.y
end)
sizes[#sizes+1]=#col.items
for _,item in ipairs(col.items)do
out[#out+1]=item.model
end
end
return out,sizes
end

table.sort(list,function(a,b)
if math.abs(a.y-b.y)>26 then return a.y<b.y end
return a.x<b.x
end)

local rows={}
for _,item in ipairs(list)do
local row
for _,r in ipairs(rows)do
if math.abs(r.y-item.y)<=26 then
row=r
break
end
end
if not row then
row={y=item.y,items={}}
rows[#rows+1]=row
end
row.items[#row.items+1]=item
row.y=(row.y*(#row.items-1)+item.y)/#row.items
end
table.sort(rows,function(a,b)return a.y<b.y end)

local out={}
for _,row in ipairs(rows)do
table.sort(row.items,function(a,b)return a.x<b.x end)
for _,item in ipairs(row.items)do
out[#out+1]=item.model
end
end
return out
end

local function selectedNoteModels()
local models=selectedNoteLayout()
return models
end

local function noteOrderSignature(list)
local parts={}
for _,model in ipairs(list)do
parts[#parts+1]=model:GetFullName()
end
return table.concat(parts,"|")
end

local function refreshNoteSheet()
local idx,mixed=currentNoteIndex()
noteSelected=idx
for _,item in ipairs(noteButtons or{})do
local btn=item.btn
local chosen=(idx~=nil and item.idx==idx)
local sharp=NOTE_SHARP[item.note]==true
if chosen then
btn.BackgroundColor3=C.amber
btn.BackgroundTransparency=0.16
btn.TextColor3=C.bg
btn.TextTransparency=0
btn.Font=Enum.Font.GothamBlack
else
btn.BackgroundColor3=sharp and C.card or C.cardHi
btn.BackgroundTransparency=sharp and 0.22 or 0.06
btn.TextColor3=sharp and C.sub or C.text
btn.TextTransparency=0
btn.Font=Enum.Font.GothamBold
end
local st=btn:FindFirstChildOfClass("UIStroke")
if st then
st.Color=chosen and C.amber or C.line
st.Transparency=chosen and 0 or 0.62
st.Thickness=chosen and 1.4 or 1
end
if item.idxLabel then
item.idxLabel.TextColor3=chosen and C.bg or C.dim
end
end
if noteStatus then
if idx then
noteStatus.Text=string.format("当前 %s · %d / 25",NOTE_NAMES[idx+1],idx+1)
noteStatus.TextColor3=C.amber
elseif mixed then
noteStatus.Text="当前混合 · 点选后统一"
noteStatus.TextColor3=C.sub
else
noteStatus.Text="未选中音符方块"
noteStatus.TextColor3=C.dim
end
end
if noteCurrent then
noteCurrent.Text=idx and NOTE_NAMES[idx+1]or(mixed and "混合"or "—")
noteCurrent.TextColor3=idx and C.amber or C.dim
end
end

local function dispatchNoteQueue(queue,onDone)
local character=LP.Character
local tool=character and character:FindFirstChild("PropertiesTool")
local rf=tool and tool:FindFirstChild("SetPropertieRF")
if not rf or#queue==0 then
if onDone then task.defer(onDone)end
return
end
task.spawn(function()
local i=1
while i<=#queue do
local last=math.min(i+5,#queue)
for j=i,last do
local model=queue[j]
task.spawn(function()
pcall(function()rf:InvokeServer("Key",{model})end)
end)
end
i=last+1
task.wait(0.03)
end
task.wait(0.38)
if onDone then pcall(onDone)end
end)
end

local function applyNoteAssignments(assignments,withSound,onDone)
local queue={}
for _,item in ipairs(assignments)do
local so=item.model:FindFirstChild("SemitoneOffset")
if so and so:IsA("IntValue")then
local from=item.from
if from==nil then
from=math.clamp(so.Value,0,24)
else
from=math.clamp(from,0,24)
end
local need=(item.idx-from)%25
so.Value=item.idx
if withSound then
local snd=item.model.PrimaryPart and item.model.PrimaryPart:FindFirstChild("Sound")
if snd and snd:IsA("Sound")then snd:Play()end
end
for _=1,need do
queue[#queue+1]=item.model
end
end
end

refreshNoteSheet()
dispatchNoteQueue(queue,function()
if onDone then pcall(onDone)end
task.delay(0.14,function()
refreshNoteSheet()
if refreshNoteBatchSheet then refreshNoteBatchSheet()end
if updaters.props then updaters.props()end
end)
end)
task.delay(0.28,function()
refreshNoteSheet()
if refreshNoteBatchSheet then refreshNoteBatchSheet()end
if updaters.props then updaters.props()end
end)
end

local function applyNote(idx)
idx=math.clamp(idx,0,24)
local assignments={}
for _,model in ipairs(selectedNoteModels())do
assignments[#assignments+1]={model=model,idx=idx}
end
if#assignments==0 then
refreshNoteSheet()
return
end
applyNoteAssignments(assignments,true,nil)
end

do
local sheet=frame(p,{
name="NoteSheet",
size=UDim2.new(1,0,1,0),
pos=UDim2.new(0,0,0,0),
bg=Color3.fromRGB(0,0,0),
transparency=0.55,
z=60,
clip=true,
})
sheet.Visible=false
noteSheet=sheet
p:GetPropertyChangedSignal("Visible"):Connect(function()
if not p.Visible then
sheet.Visible=false
end
end)
local scrim=Instance.new("TextButton")
scrim.Size=UDim2.new(1,0,1,0)
scrim.BackgroundTransparency=1
scrim.Text=""
scrim.AutoButtonColor=false
scrim.ZIndex=61
scrim.Parent=sheet
scrim.MouseButton1Click:Connect(function()
sheet.Visible=false
if noteBatchPicker then noteBatchPicker.Visible=false end
end)

frame(sheet,{
size=UDim2.new(1,0,0,2),
bg=C.amber,
transparency=0,
z=62,
})
label(sheet,"音符选择",{
frameSize=UDim2.new(1,-110,0,24),
pos=UDim2.new(0,16,0,12),
textSize=16,
font=Enum.Font.GothamBlack,
color=C.white,
z=63,
})
label(sheet,"点按立即切换 · 25 级半音 · 可反复试听",{
frameSize=UDim2.new(1,-120,0,16),
pos=UDim2.new(0,16,0,34),
textSize=9,
color=C.dim,
z=63,
})
local close=Instance.new("TextButton")
close.Size=UDim2.new(0,28,0,28)
close.Position=UDim2.new(1,-40,0,12)
close.BackgroundColor3=C.cardHi
close.BackgroundTransparency=0.12
close.BorderSizePixel=0
close.Text="×"
close.TextColor3=C.sub
close.TextSize=18
close.Font=Enum.Font.GothamBold
close.AutoButtonColor=false
close.ZIndex=64
close.Parent=sheet
corner(close,9)
stroke(close,C.line,1,0.45)
close.MouseButton1Click:Connect(function()
sheet.Visible=false
if noteBatchPicker then noteBatchPicker.Visible=false end
end)
close.MouseEnter:Connect(function()tw(close,0.1,{TextColor3=C.white})end)
close.MouseLeave:Connect(function()tw(close,0.1,{TextColor3=C.sub})end)

noteButtons={}
local pads=14
local gap=4
local bw=(388-pads*2-gap*11)/12
local sections={
{title="低音区  ·  0 – 11",start=1,count=12,y=84},
{title="中音区  ·  12 – 23",start=13,count=12,y=190},
{title="高音区  ·  24",start=25,count=1,y=296},
}
for _,sec in ipairs(sections)do
label(sheet,sec.title,{
frameSize=UDim2.new(1,-28,0,14),
pos=UDim2.new(0,pads,0,sec.y),
textSize=9,
font=Enum.Font.GothamBold,
color=C.sub,
z=62,
})
frame(sheet,{
size=UDim2.new(0,36,0,1),
pos=UDim2.new(0,118,0,sec.y+6),
bg=C.line,
transparency=0.4,
z=62,
})
for k=0,sec.count-1 do
local idx=sec.start-1+k
local note=NOTE_NAMES[idx+1]
local b=Instance.new("TextButton")
b.Size=UDim2.new(0,sec.count==1 and 72 or bw,0,64)
b.Position=UDim2.new(0,pads+k*(bw+gap),0,sec.y+18)
b.BackgroundColor3=NOTE_SHARP[note]and C.card or C.cardHi
b.BackgroundTransparency=NOTE_SHARP[note]and 0.22 or 0.06
b.BorderSizePixel=0
b.Text=note
b.TextColor3=NOTE_SHARP[note]and C.sub or C.text
b.TextSize=11
b.Font=Enum.Font.GothamBold
b.AutoButtonColor=false
b.ZIndex=63
b.Parent=sheet
corner(b,7)
stroke(b,C.line,1,0.62)
local idxLabel=label(b,tostring(idx),{
frameSize=UDim2.new(1,0,0,12),
pos=UDim2.new(0,0,0,48),
align=Enum.TextXAlignment.Center,
textSize=7,
color=C.dim,
z=64,
})
b.MouseButton1Click:Connect(function()
applyNote(idx)
end)
b.MouseEnter:Connect(function()
if noteSelected~=idx then
tw(b,0.1,{BackgroundTransparency=0.02})
end
end)
b.MouseLeave:Connect(function()
if noteSelected~=idx then
tw(b,0.1,{BackgroundTransparency=NOTE_SHARP[note]and 0.22 or 0.06})
end
end)
noteButtons[#noteButtons+1]={btn=b,idx=idx,note=note,idxLabel=idxLabel}
end
end

local info=frame(sheet,{
size=UDim2.new(1,-28,0,46),
pos=UDim2.new(0,pads,0,386),
bg=C.panel,
transparency=0.18,
radius=10,
z=62,
})
stroke(info,C.line,1,0.5)
label(info,"当前音高",{
frameSize=UDim2.new(0,72,0,18),
pos=UDim2.new(0,12,0,6),
textSize=9,
color=C.dim,
z=63,
})
noteCurrent=label(info,"—",{
frameSize=UDim2.new(0,62,0,22),
pos=UDim2.new(0,12,0,18),
textSize=16,
font=Enum.Font.GothamBlack,
color=C.amber,
z=63,
})
noteStatus=label(info,"当前 —",{
frameSize=UDim2.new(1,-100,0,18),
pos=UDim2.new(0,82,0,12),
textSize=9,
color=C.sub,
z=63,
})
local done=Instance.new("TextButton")
done.Size=UDim2.new(0,86,0,28)
done.Position=UDim2.new(1,-98,0,7)
done.BackgroundColor3=C.amber
done.BackgroundTransparency=0.18
done.BorderSizePixel=0
done.Text="完成"
done.TextColor3=C.bg
done.TextSize=11
done.Font=Enum.Font.GothamBlack
done.AutoButtonColor=false
done.ZIndex=64
done.Parent=info
corner(done,8)
done.MouseButton1Click:Connect(function()
sheet.Visible=false
end)

label(sheet,"黑键为升号音，白键为自然音 · 点选后会同步到已选中的所有音符方块",{
frameSize=UDim2.new(1,-28,0,16),
pos=UDim2.new(0,pads,0,452),
textSize=8,
color=C.dim,
align=Enum.TextXAlignment.Center,
z=62,
})


local card=frame(sheet,{
size=UDim2.new(1,0,0,540),
pos=UDim2.new(0,0,0,20),
bg=C.bg,
transparency=0.02,
radius=16,
z=62,
clip=true,
})
stroke(card,C.amber,1,0.45)
local blocker=Instance.new("TextButton")
blocker.Size=UDim2.new(1,0,1,0)
blocker.BackgroundTransparency=1
blocker.Text=""
blocker.AutoButtonColor=false
blocker.ZIndex=62
blocker.Parent=card
for _,ch in ipairs(sheet:GetChildren())do
if ch~=card and ch~=scrim then
ch.Parent=card
end
end
frame(card,{
size=UDim2.new(1,-28,0,1),
pos=UDim2.new(0,14,0,484),
bg=C.line,
transparency=0.55,
z=63,
})
label(card,"点按即试听 · 选错再点一次即可覆盖 · 右上角关闭",{
frameSize=UDim2.new(1,-28,0,16),
pos=UDim2.new(0,14,0,494),
textSize=8,
color=C.dim,
align=Enum.TextXAlignment.Center,
z=63,
})

noteOpenSheet=function()
if noteBatchSheet then noteBatchSheet.Visible=false end
refreshNoteSheet()
sheet.Visible=true
end
end




do
local sheet=frame(p,{
name="NoteBatchSheet",
size=UDim2.new(1,0,1,0),
pos=UDim2.new(0,0,0,0),
bg=Color3.fromRGB(0,0,0),
transparency=0.55,
z=60,
clip=true,
})
sheet.Visible=false
noteBatchSheet=sheet
p:GetPropertyChangedSignal("Visible"):Connect(function()
if not p.Visible then
sheet.Visible=false
if noteBatchPicker then noteBatchPicker.Visible=false end
end
end)
local scrim=Instance.new("TextButton")
scrim.Size=UDim2.new(1,0,1,0)
scrim.BackgroundTransparency=1
scrim.Text=""
scrim.AutoButtonColor=false
scrim.ZIndex=61
scrim.Parent=sheet
scrim.MouseButton1Click:Connect(function()
sheet.Visible=false
if noteBatchPicker then noteBatchPicker.Visible=false end
end)

local card=frame(sheet,{
size=UDim2.new(1,0,0,558),
pos=UDim2.new(0,0,0,12),
bg=C.bg,
transparency=0.02,
radius=16,
z=62,
clip=true,
})
stroke(card,C.amber,1,0.45)
local blocker=Instance.new("TextButton")
blocker.Size=UDim2.new(1,0,1,0)
blocker.BackgroundTransparency=1
blocker.Text=""
blocker.AutoButtonColor=false
blocker.ZIndex=62
blocker.Parent=card

frame(card,{
size=UDim2.new(1,0,0,2),
bg=C.amber,
transparency=0,
z=63,
})
label(card,"音符批量编排",{
frameSize=UDim2.new(1,-150,0,26),
pos=UDim2.new(0,16,0,12),
textSize=17,
font=Enum.Font.GothamBlack,
color=C.white,
z=63,
})
label(card,"按画面顺序识别音符 · 每排最多 10 个",{
frameSize=UDim2.new(1,-160,0,16),
pos=UDim2.new(0,16,0,36),
textSize=9,
color=C.dim,
z=63,
})
local countPill=frame(card,{
size=UDim2.new(0,58,0,28),
pos=UDim2.new(1,-108,0,10),
bg=C.amber,
transparency=0.76,
radius=8,
z=63,
})
stroke(countPill,C.amber,1,0.3)
local batchCountLabel=label(countPill,"0 个",{
frameSize=UDim2.new(1,0,0,14),
pos=UDim2.new(0,0,0,7),
align=Enum.TextXAlignment.Center,
textSize=10,
font=Enum.Font.GothamBlack,
color=C.amber,
z=64,
})
local close=Instance.new("TextButton")
close.Size=UDim2.new(0,28,0,28)
close.Position=UDim2.new(1,-40,0,10)
close.BackgroundColor3=C.cardHi
close.BackgroundTransparency=0.12
close.BorderSizePixel=0
close.Text="×"
close.TextColor3=C.sub
close.TextSize=18
close.Font=Enum.Font.GothamBold
close.AutoButtonColor=false
close.ZIndex=64
close.Parent=card
corner(close,9)
stroke(close,C.line,1,0.45)
close.MouseButton1Click:Connect(function()
sheet.Visible=false
if noteBatchPicker then noteBatchPicker.Visible=false end
end)
close.MouseEnter:Connect(function()tw(close,0.1,{TextColor3=C.white})end)
close.MouseLeave:Connect(function()tw(close,0.1,{TextColor3=C.sub})end)

label(card,"识别顺序",{
frameSize=UDim2.new(0,120,0,16),
pos=UDim2.new(0,14,0,62),
textSize=10,
font=Enum.Font.GothamBold,
color=C.text,
z=63,
})
local orderHint=Instance.new("TextButton")
orderHint.Size=UDim2.new(0,180,0,18)
orderHint.Position=UDim2.new(1,-194,0,61)
orderHint.BackgroundColor3=C.cardHi
orderHint.BackgroundTransparency=0.9
orderHint.BorderSizePixel=0
orderHint.Text="竖排 ↓ · 点按切换"
orderHint.TextColor3=C.cyan
orderHint.TextSize=8
orderHint.Font=Enum.Font.GothamBold
orderHint.TextXAlignment=Enum.TextXAlignment.Center
orderHint.AutoButtonColor=false
orderHint.ZIndex=63
orderHint.Parent=card
corner(orderHint,7)
stroke(orderHint,C.line,1,0.5)
local preview=Instance.new("ScrollingFrame")
preview.Size=UDim2.new(1,-24,0,196)
preview.Position=UDim2.new(0,12,0,82)
preview.BackgroundColor3=C.panel
preview.BackgroundTransparency=0.18
preview.BorderSizePixel=0
preview.ScrollBarThickness=6
preview.ScrollBarImageColor3=C.amber
preview.ScrollBarImageTransparency=0.15
preview.ScrollingDirection=Enum.ScrollingDirection.XY
preview.CanvasSize=UDim2.new(0,0,0,0)
preview.ZIndex=63
preview.Parent=card
corner(preview,10)
stroke(preview,C.line,1,0.55)

local batchTargetLabel=label(card,"目标编号（1 ~ 25）",{
frameSize=UDim2.new(1,-24,0,16),
pos=UDim2.new(0,14,0,290),
textSize=10,
font=Enum.Font.GothamBold,
color=C.text,
z=63,
})
local cursorPill=frame(card,{
size=UDim2.new(0,210,0,20),
pos=UDim2.new(1,-224,0,288),
bg=C.cardHi,
transparency=0.04,
radius=9,
z=63,
})
stroke(cursorPill,C.amber,1,0.52)
local cursorLabel=label(cursorPill,"下一个 · 第 1 个",{
frameSize=UDim2.new(1,-8,0,14),
pos=UDim2.new(0,4,0,3),
textSize=9,
font=Enum.Font.GothamBold,
color=C.amber,
align=Enum.TextXAlignment.Center,
z=64,
})
local inputHint=label(card,"空格 / 逗号分隔 · 数量需与音符一致",{
frameSize=UDim2.new(1,-24,0,16),
pos=UDim2.new(0,14,0,308),
textSize=8,
color=C.dim,
align=Enum.TextXAlignment.Right,
z=63,
})
local input=Instance.new("TextBox")
input.Size=UDim2.new(1,-24,0,42)
input.Position=UDim2.new(0,12,0,328)
input.BackgroundColor3=C.card
input.BackgroundTransparency=0.08
input.BorderSizePixel=0
input.Text=""
input.PlaceholderText="例如：1 1 1 1 1 25 25 25 25 25"
input.PlaceholderColor3=C.dim
input.TextColor3=C.white
input.TextSize=12
input.Font=Enum.Font.GothamMedium
input.ClearTextOnFocus=false
input.MultiLine=false
input.TextXAlignment=Enum.TextXAlignment.Left
input.ZIndex=64
input.Parent=card
corner(input,9)
stroke(input,C.line,1,0.45)
local pad=Instance.new("UIPadding")
pad.PaddingLeft=UDim.new(0,10)
pad.PaddingRight=UDim.new(0,10)
pad.Parent=input

local function quickButton(text,x,fn)
local b=Instance.new("TextButton")
b.Size=UDim2.new(0,64,0,24)
b.Position=UDim2.new(0,x,0,380)
b.BackgroundColor3=C.cardHi
b.BackgroundTransparency=0.1
b.BorderSizePixel=0
b.Text=text
b.TextColor3=C.sub
b.TextSize=9
b.Font=Enum.Font.GothamBold
b.AutoButtonColor=false
b.ZIndex=64
b.Parent=card
corner(b,7)
stroke(b,C.line,1,0.55)
b.MouseButton1Click:Connect(fn)
b.MouseEnter:Connect(function()tw(b,0.1,{TextColor3=C.white,BackgroundTransparency=0.02})end)
b.MouseLeave:Connect(function()tw(b,0.1,{TextColor3=C.sub,BackgroundTransparency=0.1})end)
return b
end
local function fillAll(value)
local parts={}
for i=1,#batchModels do parts[i]=tostring(value)end
input.Text=table.concat(parts," ")
end
local quickMin=quickButton("全 1",12,function()fillAll(noteNumberBase)end)
local quickMax=quickButton("全 25",80,function()fillAll(noteNumberBase+24)end)
quickButton("递增",148,function()
local parts={}
for i=1,#batchModels do
parts[i]=tostring(noteNumberBase+((i-1)%25))
end
input.Text=table.concat(parts," ")
end)
quickButton("当前值",216,function()
local parts={}
for i,model in ipairs(batchModels)do
parts[i]=noteNumberText(noteModelOffset(model))
end
input.Text=table.concat(parts," ")
end)

local status=label(card,"输入编号后点「应用编排」",{
frameSize=UDim2.new(1,-120,0,18),
pos=UDim2.new(0,14,0,424),
textSize=9,
color=C.dim,
z=63,
})
orderHint.MouseButton1Click:Connect(function()
batchSortMode=(batchSortMode=="v")and "h"or "v"
if noteBatchPicker then noteBatchPicker.Visible=false end
input.Text=""
preview.CanvasPosition=Vector2.new(0,0)
if refreshNoteBatchSheet then refreshNoteBatchSheet()end
status.Text=batchSortMode=="v"and "已切换竖排 · 每列从下往上"or "已切换横排 · 从左往右"
status.TextColor3=C.cyan
end)
orderHint.MouseEnter:Connect(function()
tw(orderHint,0.1,{TextColor3=C.white,BackgroundTransparency=0.78})
end)
orderHint.MouseLeave:Connect(function()
tw(orderHint,0.1,{
TextColor3=batchSortMode=="v"and C.cyan or C.amber,
BackgroundTransparency=0.9,
})
end)
local applyBtn=Instance.new("TextButton")
applyBtn.Size=UDim2.new(0,104,0,34)
applyBtn.Position=UDim2.new(1,-118,0,414)
applyBtn.BackgroundColor3=C.amber
applyBtn.BackgroundTransparency=0.16
applyBtn.BorderSizePixel=0
applyBtn.Text="应用编排"
applyBtn.TextColor3=C.bg
applyBtn.TextSize=11
applyBtn.Font=Enum.Font.GothamBlack
applyBtn.AutoButtonColor=false
applyBtn.ZIndex=64
applyBtn.Parent=card
corner(applyBtn,8)
stroke(applyBtn,C.amber,1,0.1)

frame(card,{
size=UDim2.new(1,-28,0,1),
pos=UDim2.new(0,14,0,476),
bg=C.line,
transparency=0.55,
z=63,
})
local batchHint=label(card,"点击识别区任意音符 → 选 1~25 号 · 最后统一应用",{
frameSize=UDim2.new(1,-28,0,16),
pos=UDim2.new(0,14,0,486),
textSize=8,
color=C.dim,
align=Enum.TextXAlignment.Center,
z=63,
})

local chipCols=10
local chipW,chipGap,chipH=33,3,34

local function makeChip(i,model,x,y)
local idx=noteModelOffset(model)or 0
local chip=frame(preview,{
size=UDim2.new(0,chipW,0,chipH),
pos=UDim2.new(0,x,0,y),
bg=C.cardHi,
transparency=0.08,
radius=7,
z=64,
})
local st=stroke(chip,C.line,1,0.55)
local orderLabel=label(chip,tostring(i),{
frameSize=UDim2.new(1,0,0,10),
pos=UDim2.new(0,0,0,1),
align=Enum.TextXAlignment.Center,
textSize=7,
color=C.dim,
z=65,
})
local noteLabel=label(chip,NOTE_NAMES[idx+1]or "?",{
frameSize=UDim2.new(1,0,0,13),
pos=UDim2.new(0,0,0,11),
align=Enum.TextXAlignment.Center,
textSize=10,
font=Enum.Font.GothamBold,
color=C.text,
z=65,
})
local indexLabel=label(chip,noteNumberText(idx),{
frameSize=UDim2.new(1,0,0,9),
pos=UDim2.new(0,0,0,24),
align=Enum.TextXAlignment.Center,
textSize=7,
color=C.amber,
z=65,
})
local hit=Instance.new("TextButton")
hit.Size=UDim2.new(1,0,1,0)
hit.BackgroundTransparency=1
hit.Text=""
hit.AutoButtonColor=false
hit.ZIndex=66
hit.Parent=chip
hit.MouseButton1Click:Connect(function()
if openBatchPicker then openBatchPicker(i)end
end)
return{
chip=chip,
stroke=st,
order=orderLabel,
note=noteLabel,
index=indexLabel,
model=model,
}
end

local function updateBatchCursor()
if not sheet.Visible then return end
if noteBatchPicker and noteBatchPicker.Visible then return end
local text=input.Text
local cursor=input.CursorPosition or 0
local tokens={}
local init=1
while true do
local s,e=string.find(text,"%d+",init)
if not s then break end
tokens[#tokens+1]={s=s,e=e,v=tonumber(string.sub(text,s,e))}
init=e+1
end

local active,mode,value=1,"next",nil
if#tokens>0 then
for i,t in ipairs(tokens)do
if cursor>=t.s and cursor<=t.e then
active,mode,value=i,"edit",t.v
break
end
end
if not value then
local last=tokens[#tokens]
if cursor==last.e+1 then
active,mode,value=#tokens,"edit",last.v
else
local passed=0
for i,t in ipairs(tokens)do
if cursor>t.e then passed=i else break end
end
active=passed+1
mode="next"
end
end
end

if#batchModels==0 then
cursorLabel.Text="没有选中音符"
cursorLabel.TextColor3=C.dim
active=nil
elseif mode=="edit"and value and active<=#batchModels then
cursorLabel.Text=string.format("正在改 第 %d/%d 个 · %d %s",active,#batchModels,value,noteNumberName(value))
cursorLabel.TextColor3=C.amber
elseif active<=#batchModels then
cursorLabel.Text=string.format("下一个 第 %d/%d 个",active,#batchModels)
cursorLabel.TextColor3=C.cyan
else
cursorLabel.Text=string.format("已输入 %d 个 · 可应用",#batchModels)
cursorLabel.TextColor3=C.green
active=nil
end

for i,item in ipairs(batchChipItems)do
local on=(active~=nil and i==active)
if on and mode=="edit"then
item.chip.BackgroundColor3=C.amber
item.chip.BackgroundTransparency=0.12
item.order.TextColor3=C.bg
item.note.TextColor3=C.bg
item.index.TextColor3=C.bg
item.stroke.Color=C.amber
item.stroke.Transparency=0
item.stroke.Thickness=1.5
elseif on then
item.chip.BackgroundColor3=C.cardHi
item.chip.BackgroundTransparency=0
item.order.TextColor3=C.cyan
item.note.TextColor3=C.white
item.index.TextColor3=C.cyan
item.stroke.Color=C.cyan
item.stroke.Transparency=0
item.stroke.Thickness=1.5
else
item.chip.BackgroundColor3=C.cardHi
item.chip.BackgroundTransparency=0.08
item.order.TextColor3=C.dim
item.note.TextColor3=C.text
item.index.TextColor3=C.amber
item.stroke.Color=C.line
item.stroke.Transparency=0.55
item.stroke.Thickness=1
end
end

if active and scrollBatchTarget then
scrollBatchTarget(active)
end
end

input:GetPropertyChangedSignal("Text"):Connect(updateBatchCursor)
input:GetPropertyChangedSignal("CursorPosition"):Connect(updateBatchCursor)
input.FocusLost:Connect(updateBatchCursor)

local function syncBatchInputFromModels()
local parts={}
for i,model in ipairs(batchModels)do
parts[i]=noteNumberText(noteModelOffset(model))
end
input.Text=table.concat(parts," ")
end

scrollBatchTarget=function(target)
if not target then return end
local item=batchChipItems[target]
if not item then return end
local px=item.chip.Position.X.Offset
local py=item.chip.Position.Y.Offset
local vx=preview.CanvasPosition.X
local vy=preview.CanvasPosition.Y
local viewW=preview.AbsoluteSize.X
local viewH=preview.AbsoluteSize.Y
if px<vx then
vx=math.max(0,px-4)
elseif px+chipW>vx+viewW then
vx=math.max(0,px+chipW-viewW+6)
end
if py<vy then
vy=math.max(0,py-4)
elseif py+chipH>vy+viewH then
vy=math.max(0,py+chipH-viewH+6)
end
if vx~=preview.CanvasPosition.X or vy~=preview.CanvasPosition.Y then
preview.CanvasPosition=Vector2.new(vx,vy)
end
end

local function paintBatchTarget(target)
local function style(item,on)
if on then
item.chip.BackgroundColor3=C.amber
item.chip.BackgroundTransparency=0.12
item.order.TextColor3=C.bg
item.note.TextColor3=C.bg
item.index.TextColor3=C.bg
item.stroke.Color=C.amber
item.stroke.Transparency=0
item.stroke.Thickness=1.6
else
item.chip.BackgroundColor3=C.cardHi
item.chip.BackgroundTransparency=0.08
item.order.TextColor3=C.dim
item.note.TextColor3=C.text
item.index.TextColor3=C.amber
item.stroke.Color=C.line
item.stroke.Transparency=0.55
item.stroke.Thickness=1
end
end
if paintedBatchTarget~=nil and paintedBatchTarget~=target then
local old=batchChipItems[paintedBatchTarget]
if old then style(old,false)end
end
if target~=nil then
local item=batchChipItems[target]
if item then style(item,true)end
end
paintedBatchTarget=target
scrollBatchTarget(target)
end

refreshNoteBatchSheet=function()
if not sheet.Visible then return end
local current,cols=selectedNoteLayout()
local sig=batchSortMode.."|"..noteOrderSignature(current)
if sig~=batchSig then
batchModels=current
batchSig=sig
batchColumnSizes=cols or{}
end
batchCountLabel.Text=tostring(#batchModels).." 个"
orderHint.Text=batchSortMode=="v"and "竖排 ↓ · 点按切换"or "横排 → · 点按切换"
orderHint.TextColor3=batchSortMode=="v"and C.cyan or C.amber
preview:ClearAllChildren()
batchChipItems={}
paintedBatchTarget=nil
if batchSortMode=="v"and#batchColumnSizes>0 then
local maxRows=1
for _,n in ipairs(batchColumnSizes)do
maxRows=math.max(maxRows,n)
end
local baseTop=3+(maxRows-1)*(chipH+chipGap)
local order=0
for ci,n in ipairs(batchColumnSizes)do
for k=1,n do
order=order+1
local model=batchModels[order]
if model then
local y=baseTop-(k-1)*(chipH+chipGap)
batchChipItems[#batchChipItems+1]=makeChip(order,model,
3+(ci-1)*(chipW+chipGap),y)
end
end
end
local canvasH=maxRows*(chipH+chipGap)+3
local canvasW=#batchColumnSizes*(chipW+chipGap)+3
preview.CanvasSize=UDim2.new(0,math.max(360,canvasW),0,canvasH)
else
for i,model in ipairs(batchModels)do
local col=(i-1)%chipCols
local row=math.floor((i-1)/chipCols)
batchChipItems[#batchChipItems+1]=makeChip(i,model,3+col*(chipW+chipGap),3+row*(chipH+chipGap))
end
local rows=math.max(1,math.ceil(#batchModels/chipCols))
local canvasW=chipCols*(chipW+chipGap)+3
preview.CanvasSize=UDim2.new(0,math.max(360,canvasW),0,rows*(chipH+chipGap)+6)
end
if#batchModels==0 then
status.Text="没有选中音符"
status.TextColor3=C.dim
elseif status.Text=="没有选中音符"then
status.Text="输入编号后点「应用编排」"
status.TextColor3=C.dim
end
if noteBatchPicker and noteBatchPicker.Visible then
if#batchModels==0 then
noteBatchPicker.Visible=false
elseif refreshBatchPicker then
refreshBatchPicker()
end
end
updateBatchCursor()
end

local function parseSequence()
local raw=input.Text:gsub("，",","):gsub("、",","):gsub("；",";")
local nums={}
local minNo,maxNo=noteNumberBase,noteNumberBase+24
for token in string.gmatch(raw,"%d+")do
local n=tonumber(token)
if n<minNo or n>maxNo then
return nil,string.format("编号只能填 %d ~ %d",minNo,maxNo)
end
nums[#nums+1]=n
end
if#nums==0 then return nil,"请先输入目标编号"end
if#nums~=#batchModels then
return nil,string.format("已选 %d 个音符，输入了 %d 个编号",#batchModels,#nums)
end
return nums
end

local function applyBatchNow(afterApply)
if batchBusy then return end
local nums,err=parseSequence()
if not nums then
status.Text=err
status.TextColor3=C.red
return
end
batchBusy=true
applyBtn.Text="同步中…"
applyBtn.Active=false
status.Text=string.format("正在应用 %d 个音符…",#nums)
status.TextColor3=C.amber
local assignments={}
for i,model in ipairs(batchModels)do
assignments[i]={
model=model,
idx=nums[i]-noteNumberBase,
from=notePickerBase[model],
}
end
applyNoteAssignments(assignments,false,function()
batchBusy=false
applyBtn.Text="应用编排"
applyBtn.Active=true
status.Text=string.format("已应用 %d 个音符",#nums)
status.TextColor3=C.green or C.amber
notePickerBase={}
noteUndo={}
if refreshNoteBatchSheet then refreshNoteBatchSheet()end
if afterApply then pcall(afterApply)end
end)
end

applyBtn.MouseButton1Click:Connect(function()
applyBatchNow(nil)
end)


local pickerTarget=1
local pickerContinuous=true
local pickerLastPick=nil
local pickerKeys={}
local pickerTargetLabel,pickerModeBtn

local picker=frame(card,{
name="NoteBatchPicker",
size=UDim2.new(1,-24,0,250),
pos=UDim2.new(0,12,0,292),
bg=C.bg,
transparency=0.02,
radius=14,
z=70,
clip=true,
})
noteBatchPicker=picker
picker.Visible=false
stroke(picker,C.amber,1,0.4)

local function finishPicker()
picker.Visible=false
syncBatchInputFromModels()
updateBatchCursor()
end

frame(picker,{
size=UDim2.new(1,0,0,2),
bg=C.amber,
transparency=0,
z=71,
})
label(picker,"点选音符",{
frameSize=UDim2.new(1,-132,0,22),
pos=UDim2.new(0,12,0,8),
textSize=14,
font=Enum.Font.GothamBlack,
color=C.white,
z=72,
})
local pickerNumberBtn=Instance.new("TextButton")
pickerNumberBtn.Size=UDim2.new(0,74,0,24)
pickerNumberBtn.Position=UDim2.new(1,-112,0,8)
pickerNumberBtn.BackgroundColor3=C.cardHi
pickerNumberBtn.BackgroundTransparency=0.08
pickerNumberBtn.BorderSizePixel=0
pickerNumberBtn.Text="编号 1起"
pickerNumberBtn.TextColor3=C.cyan
pickerNumberBtn.TextSize=9
pickerNumberBtn.Font=Enum.Font.GothamMedium
pickerNumberBtn.AutoButtonColor=false
pickerNumberBtn.ZIndex=72
pickerNumberBtn.Parent=picker
corner(pickerNumberBtn,8)
stroke(pickerNumberBtn,C.cyan,1,0.35)
local function applyNumberModeUI()
batchTargetLabel.Text=string.format("目标编号（%d ~ %d）",noteNumberBase,noteNumberBase+24)
batchHint.Text=string.format("点击识别区任意音符 → 选 %d~%d 号 · 最后统一应用",noteNumberBase,noteNumberBase+24)
quickMin.Text=noteNumberBase==1 and "全 1"or "全 0"
quickMax.Text=noteNumberBase==1 and "全 25"or "全 24"
input.PlaceholderText=noteNumberBase==1 and "例如：1 1 1 1 25 25 25 25"or "例如：0 0 0 0 24 24 24 24"
pickerNumberBtn.Text=noteNumberBase==1 and "编号 1起"or "编号 0起"
pickerNumberBtn.TextColor3=noteNumberBase==1 and C.cyan or C.amber
local ps=pickerNumberBtn:FindFirstChildOfClass("UIStroke")
if ps then ps.Color=noteNumberBase==1 and C.cyan or C.amber end
for _,item in ipairs(pickerKeys)do
item.num.Text=tostring(item.idx+noteNumberBase)
end
for _,item in ipairs(batchChipItems)do
item.index.Text=noteNumberText(noteModelOffset(item.model))
end
if picker.Visible then refreshBatchPicker()end
end
pickerNumberBtn.MouseButton1Click:Connect(function()
noteNumberBase=noteNumberBase==1 and 0 or 1
syncBatchInputFromModels()
applyNumberModeUI()
updateBatchCursor()
end)
local pickerClose=Instance.new("TextButton")
pickerClose.Size=UDim2.new(0,24,0,24)
pickerClose.Position=UDim2.new(1,-34,0,8)
pickerClose.BackgroundColor3=C.cardHi
pickerClose.BackgroundTransparency=0.12
pickerClose.BorderSizePixel=0
pickerClose.Text="×"
pickerClose.TextColor3=C.sub
pickerClose.TextSize=16
pickerClose.Font=Enum.Font.GothamBold
pickerClose.AutoButtonColor=false
pickerClose.ZIndex=72
pickerClose.Parent=picker
corner(pickerClose,8)
stroke(pickerClose,C.line,1,0.45)
pickerClose.MouseButton1Click:Connect(function()
finishPicker()
end)

pickerTargetLabel=label(picker,"第 1/1 个 · 当前 1 F#",{
frameSize=UDim2.new(1,-30,0,16),
pos=UDim2.new(0,12,0,28),
textSize=10,
font=Enum.Font.GothamMedium,
color=C.amber,
z=72,
})

local function pickerChoose(keyIdx)
local model=batchModels[pickerTarget]
if not model then return end
local so=model:FindFirstChild("SemitoneOffset")
if not so or not so:IsA("IntValue")then return end
local from=math.clamp(so.Value,0,24)
if notePickerBase[model]==nil then
notePickerBase[model]=from
end
so.Value=keyIdx
pickerLastPick=keyIdx
local chipItem=batchChipItems[pickerTarget]
if chipItem then
chipItem.note.Text=NOTE_NAMES[keyIdx+1]or "?"
chipItem.index.Text=noteNumberText(keyIdx)
end
noteUndo[#noteUndo+1]={model=model,from=from,at=pickerTarget}
pcall(function()
local snd=model.PrimaryPart and model.PrimaryPart:FindFirstChild("Sound")
if snd and snd:IsA("Sound")then snd:Play()end
end)
if pickerContinuous and pickerTarget<#batchModels then
pickerTarget=pickerTarget+1
end
if pickerContinuous then
refreshBatchPicker()
else
finishPicker()
end
end

local pPad,pGap=10,4
local pKeyW=(364-pPad*2-pGap*4)/5
for row=0,4 do
for col=0,4 do
local idx=row*5+col
local note=NOTE_NAMES[idx+1]
local sharp=NOTE_SHARP[note]==true
local b=Instance.new("TextButton")
b.Size=UDim2.new(0,pKeyW,0,30)
b.Position=UDim2.new(0,pPad+col*(pKeyW+pGap),0,48+row*(30+pGap))
b.BackgroundColor3=NOTE_SHARP[note]and C.card or C.cardHi
b.BackgroundTransparency=NOTE_SHARP[note]and 0.24 or 0.06
b.BorderSizePixel=0
b.Text=""
b.AutoButtonColor=false
b.ZIndex=71
b.Parent=picker
corner(b,7)
stroke(b,C.line,1,0.55)
local num=label(b,noteNumberText(idx),{
frameSize=UDim2.new(0,30,0,14),
pos=UDim2.new(0,4,0,1),
textSize=12,
font=Enum.Font.GothamMedium,
color=C.amber,
z=72,
})
local noteLabel=label(b,note,{
frameSize=UDim2.new(1,-8,0,17),
pos=UDim2.new(0,4,0,9),
align=Enum.TextXAlignment.Center,
textSize=12,
font=Enum.Font.Gotham,
color=sharp and C.white or C.text,
z=72,
})
local item={btn=b,idx=idx,note=note,num=num,label=noteLabel}
pickerKeys[#pickerKeys+1]=item
local hit=Instance.new("TextButton")
hit.Size=UDim2.new(1,0,1,0)
hit.BackgroundTransparency=1
hit.Text=""
hit.AutoButtonColor=false
hit.ZIndex=73
hit.Parent=b
hit.MouseButton1Click:Connect(function()
pickerChoose(idx)
end)
hit.MouseEnter:Connect(function()
if idx~=(noteModelOffset(batchModels[pickerTarget])or-1)then
tw(b,0.1,{BackgroundTransparency=0.02})
end
end)
hit.MouseLeave:Connect(function()
if idx~=(noteModelOffset(batchModels[pickerTarget])or-1)then
tw(b,0.1,{BackgroundTransparency=NOTE_SHARP[note]and 0.24 or 0.06})
end
end)
end
end

local function paintPickerKeys()
local model=batchModels[pickerTarget]
local cur=model and noteModelOffset(model)or nil
for _,item in ipairs(pickerKeys)do
local chosen=(cur~=nil and item.idx==cur)
local last=(not chosen and pickerLastPick~=nil and item.idx==pickerLastPick)
local sharp=NOTE_SHARP[item.note]==true
if chosen then
item.btn.BackgroundColor3=C.amber
item.btn.BackgroundTransparency=0.14
item.num.TextColor3=C.bg
item.num.Font=Enum.Font.GothamBold
item.label.TextColor3=C.bg
item.label.Font=Enum.Font.GothamBold
elseif last then
item.btn.BackgroundColor3=C.cardHi
item.btn.BackgroundTransparency=0.04
item.num.TextColor3=C.amber
item.num.Font=Enum.Font.GothamMedium
item.label.TextColor3=C.cyan
item.label.Font=Enum.Font.GothamMedium
else
item.btn.BackgroundColor3=sharp and C.card or C.cardHi
item.btn.BackgroundTransparency=sharp and 0.24 or 0.06
item.num.TextColor3=C.amber
item.num.Font=Enum.Font.GothamMedium
item.label.TextColor3=sharp and C.white or C.text
item.label.Font=Enum.Font.Gotham
end
local st=item.btn:FindFirstChildOfClass("UIStroke")
if st then
st.Color=chosen and C.amber or(last and C.cyan or C.line)
st.Transparency=chosen and 0 or(last and 0 or 0.55)
st.Thickness=chosen and 1.4 or(last and 1.5 or 1)
end
end
end

refreshBatchPicker=function()
if not picker.Visible then return end
if#batchModels==0 then
picker.Visible=false
return
end
pickerTarget=math.clamp(pickerTarget,1,#batchModels)
local model=batchModels[pickerTarget]
local cur=noteModelOffset(model)or 0
pickerTargetLabel.Text=string.format("第 %d/%d 个 · 当前 %d %s",pickerTarget,#batchModels,
cur+noteNumberBase,NOTE_NAMES[cur+1]or "")
paintPickerKeys()
paintBatchTarget(pickerTarget)
end

openBatchPicker=function(i)
if#batchModels==0 then return end
local wasVisible=picker.Visible
pickerTarget=math.clamp(i or pickerTarget,1,#batchModels)
pickerLastPick=nil
picker.Visible=true
if not wasVisible then
syncBatchInputFromModels()
end
refreshBatchPicker()
end

local undoBtn=Instance.new("TextButton")
undoBtn.Size=UDim2.new(0,58,0,24)
undoBtn.Position=UDim2.new(0,10,0,218)
undoBtn.BackgroundColor3=C.cardHi
undoBtn.BackgroundTransparency=0.1
undoBtn.BorderSizePixel=0
undoBtn.Text="上一步"
undoBtn.TextColor3=C.sub
undoBtn.TextSize=10
undoBtn.Font=Enum.Font.GothamMedium
undoBtn.AutoButtonColor=false
undoBtn.ZIndex=72
undoBtn.Parent=picker
corner(undoBtn,7)
stroke(undoBtn,C.line,1,0.55)
undoBtn.MouseButton1Click:Connect(function()
local rec=table.remove(noteUndo)
if not rec then return end
local so=rec.model:FindFirstChild("SemitoneOffset")
if so and so:IsA("IntValue")then so.Value=rec.from end
local chipItem=batchChipItems[rec.at]
if chipItem then
chipItem.note.Text=NOTE_NAMES[rec.from+1]or "?"
chipItem.index.Text=noteNumberText(rec.from)
end
if notePickerBase[rec.model]~=nil and notePickerBase[rec.model]==rec.from then
notePickerBase[rec.model]=nil
end
pickerTarget=rec.at
pickerLastPick=nil
refreshBatchPicker()
end)

pickerModeBtn=Instance.new("TextButton")
pickerModeBtn.Size=UDim2.new(0,92,0,24)
pickerModeBtn.Position=UDim2.new(0,74,0,218)
pickerModeBtn.BackgroundColor3=C.amber
pickerModeBtn.BackgroundTransparency=0.8
pickerModeBtn.BorderSizePixel=0
pickerModeBtn.Text="连续编辑 · 开"
pickerModeBtn.TextColor3=C.amber
pickerModeBtn.TextSize=10
pickerModeBtn.Font=Enum.Font.GothamMedium
pickerModeBtn.AutoButtonColor=false
pickerModeBtn.ZIndex=72
pickerModeBtn.Parent=picker
corner(pickerModeBtn,7)
stroke(pickerModeBtn,C.amber,1,0.55)
pickerModeBtn.MouseButton1Click:Connect(function()
pickerContinuous=not pickerContinuous
pickerModeBtn.Text=pickerContinuous and "连续编辑 · 开"or "连续编辑 · 关"
pickerModeBtn.TextColor3=pickerContinuous and C.amber or C.dim
pickerModeBtn.BackgroundTransparency=pickerContinuous and 0.8 or 0.9
end)

local pickerApply=Instance.new("TextButton")
pickerApply.Size=UDim2.new(0,86,0,24)
pickerApply.Position=UDim2.new(0,172,0,218)
pickerApply.BackgroundColor3=C.amber
pickerApply.BackgroundTransparency=0.14
pickerApply.BorderSizePixel=0
pickerApply.Text="应用编排"
pickerApply.TextColor3=C.bg
pickerApply.TextSize=10
pickerApply.Font=Enum.Font.GothamMedium
pickerApply.AutoButtonColor=false
pickerApply.ZIndex=72
pickerApply.Parent=picker
corner(pickerApply,7)
stroke(pickerApply,C.amber,1,0.1)
pickerApply.MouseButton1Click:Connect(function()
syncBatchInputFromModels()
applyBatchNow(function()
picker.Visible=false
updateBatchCursor()
end)
end)

local pickerDone=Instance.new("TextButton")
pickerDone.Size=UDim2.new(0,82,0,24)
pickerDone.Position=UDim2.new(1,-92,0,218)
pickerDone.BackgroundColor3=C.cardHi
pickerDone.BackgroundTransparency=0.1
pickerDone.BorderSizePixel=0
pickerDone.Text="收起"
pickerDone.TextColor3=C.sub
pickerDone.TextSize=10
pickerDone.Font=Enum.Font.GothamMedium
pickerDone.AutoButtonColor=false
pickerDone.ZIndex=72
pickerDone.Parent=picker
corner(pickerDone,7)
stroke(pickerDone,C.line,1,0.55)
pickerDone.MouseButton1Click:Connect(function()
finishPicker()
end)

noteBatchOpen=function()
if noteSheet then noteSheet.Visible=false end
if picker then picker.Visible=false end
local current,cols=selectedNoteLayout()
batchModels=current
batchColumnSizes=cols or{}
batchSig=batchSortMode.."|"..noteOrderSignature(batchModels)
sheet.Visible=true
input.Text=""
status.Text="点击音符改音，或输入序列后应用"
status.TextColor3=C.dim
refreshNoteBatchSheet()
end
end

local function stillSelected(models)
for _,model in ipairs(models)do
if not model.Parent or not model:FindFirstChild("PropertiesSB")then return false end
end
return true
end
local function nativeCap(name)
if name=="Transparency"then return 100 end
if name=="Wheel speed"then return 50 end
if name=="Jet speed"then return 100 end
if name=="Piston length"then return 10.3 end
if name=="Piston speed"then return 600 end
if name=="Servo speed"then return 50 end
if name=="Servo angle"then return 180 end
if name=="Delay time"then return 10 end
local def=META[name]
return def and tonumber(def.Max)or 1e9
end
local function applyLocalProperty(name,v)
for _,model in ipairs(selectedModels())do
local primary=model.PrimaryPart
local hinge=primary and primary:FindFirstChildOfClass("HingeConstraint")
if name=="Wheel speed"then
local ms=model:FindFirstChild("MaxSpeed")
if ms then ms.Value=v end
if hinge then
local spin=model:GetAttribute("SpinFactor")or 1
local fwd=model:GetAttribute("Forward")or false
local bwd=model:GetAttribute("Backward")or false
local av=0
if fwd then av=v*spin end
if bwd then av=av-v*spin end
if fwd or bwd then hinge.AngularVelocity=av end
end
elseif name=="Jet speed"then
local ms=model:FindFirstChild("MaxSpeed")
if ms then ms.Value=v end
elseif name=="Piston length"then
local ext=model:FindFirstChild("ExtendLength")
if ext then ext.Value=v end
elseif name=="Piston speed"then
local sp=model:FindFirstChild("Speed")
if sp then sp.Value=v end
elseif name=="Servo angle"then
local ta=model:FindFirstChild("TargetAngle")
if ta then ta.Value=v end
if hinge then
local rev=model:FindFirstChild("ReverseRotation")
hinge.TargetAngle=rev and rev.Value and-v or v
end
elseif name=="Servo speed"then
if hinge then hinge.AngularSpeed=v end
elseif name=="Delay time"then
local wd=model:FindFirstChild("WaitDuration")or model:FindFirstChild("WaitDuration",true)
if wd and wd:IsA("NumberValue")then wd.Value=v end
end
end
end
local function overrideOf(name)
local ov=localOverride[name]
if ov and stillSelected(ov.models)then return ov.value end
if ov then localOverride[name]=nil end
return nil
end

local NUM_CFG={
["Transparency"]={step=1,dec=0,percent=true},
["Wheel speed"]={step=5,dec=0},
["Density"]={step=0.001,dec=3},
["Piston length"]={step=0.1,dec=1},
["Piston speed"]={step=10,dec=0},
["Servo speed"]={step=5,dec=0},
["Servo angle"]={step=5,dec=0},
["Delay time"]={step=0.001,dec=3,fixed=true},
["Grow head scale"]={step=0.01,dec=2},
["Grow height scale"]={step=0.01,dec=2},
["Grow width scale"]={step=0.01,dec=2},
["Grow depth scale"]={step=0.01,dec=2},
["Shrink head scale"]={step=0.01,dec=2},
["Shrink height scale"]={step=0.01,dec=2},
["Shrink width scale"]={step=0.01,dec=2},
["Shrink depth scale"]={step=0.01,dec=2},
}

local function metaRange(name)
if name=="Transparency"then return 0,100 end
if name=="Wheel speed"then return 0,1000 end
if name=="Jet speed"then return 0,1000 end
if name=="Piston length"then return 0.3,10.3 end
if name=="Piston speed"then return 1,600 end
if name=="Servo speed"then return 0,1000 end
if name=="Servo angle"then return 0,3600 end
if name=="Stiffness"or name=="Damping"then return 0,999999 end
if name=="Delay time"then return 0.05,60 end
local def=META[name]
local mn=def and tonumber(def.Min)
local mx=def and tonumber(def.Max)
if not mn then mn=0 end
if not mx or mx~=mx or mx>=1e6 then mx=999999 end
return mn,mx
end
local function numOf(r)
local n=tonumber(r.value)
if n then return n end
local m=string.match(tostring(r.value),"%-?%d+%.?%d*")
return tonumber(m)or 0
end
local function trimNum(v,dec)
if dec and dec>0 then
return(string.format("%."..dec.."f",v):gsub("0+$",""):gsub("%.$",""))
end
if math.abs(v-math.floor(v+0.5))<1e-6 then return tostring(math.floor(v+0.5))end
return(string.format("%.3f",v):gsub("0+$",""):gsub("%.$",""))
end
local function pushNumber(r,v)
local tn=r.row:FindFirstChild("TextNum")
if not(tn and tn:IsA("TextBox"))then return false end
local cfg=NUM_CFG[r.name]
tn.Text=(cfg and cfg.fixed)and string.format("%.3f",v)or trimNum(v,3)
local ok,conns=pcall(getconnections,tn.FocusLost)
if ok and conns then
for _,c in ipairs(conns)do pcall(function()c:Fire()end)end
end
return true
end
local function groupOf(name)
if BASIC[name]then return 1 end
for _,k in ipairs(MOTION_KEYS)do
if string.find(name,k,1,true)then return 2 end
end
return 3
end

local showAdv=false
local refreshers={}
local lastSig=nil
local builtRows={}

local function rebuild(rows)
builtRows=rows
for _,c in ipairs(content:GetChildren())do
if c~=empty then c:Destroy()end
end
refreshers={}
local noRows=#rows==0
if noRows then
empty.Parent=content
else
empty.Parent=nil
end

local y=2
local groups={{},{},{}}
for _,r in ipairs(rows)do
table.insert(groups[groupOf(r.name)],r)
end
local titles={"基础属性","动力 / 机构","高级属性"}


local fuelUnits=FUEL.list()
if#fuelUnits==0 then FUEL.labelObj=nil end
if#fuelUnits>0 then
local card=frame(content,{
size=UDim2.new(1,0,0,66),
pos=UDim2.new(0,0,0,y),
bg=C.card,
transparency=0.1,
radius=12,
z=10,
})
stroke(card,C.amber,1,0.48)
frame(card,{
size=UDim2.new(0,3,0,46),
pos=UDim2.new(0,0,0,10),
bg=C.amber,
transparency=0.15,
radius=2,
z=11,
})
label(card,"⛽  无限燃料",{
frameSize=UDim2.new(1,-96,0,18),
pos=UDim2.new(0,14,0,6),
textSize=12,
font=Enum.Font.GothamBold,
color=C.text,
truncate=Enum.TextTruncate.AtEnd,
z=11,
})
label(card,"只作用于当前选中的推进器 / 飞行器",{
frameSize=UDim2.new(1,-96,0,13),
pos=UDim2.new(0,14,0,25),
textSize=9,
color=C.sub,
truncate=Enum.TextTruncate.AtEnd,
z=11,
})
local st=label(card,"",{
frameSize=UDim2.new(1,-96,0,14),
pos=UDim2.new(0,14,0,41),
textSize=9,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
z=11,
})
FUEL.labelObj=st

local pill=Instance.new("TextButton")
pill.Size=UDim2.new(0,46,0,24)
pill.Position=UDim2.new(1,-58,0,21)
pill.BackgroundColor3=C.card
pill.BorderSizePixel=0
pill.AutoButtonColor=false
pill.Text=""
pill.ZIndex=11
pill.Parent=card
corner(pill,12)
local ps=stroke(pill,C.line,1,0.4)
local knob=frame(pill,{
size=UDim2.new(0,18,0,18),
pos=UDim2.new(0,4,0,3),
bg=C.sub,
radius=9,
z=12,
})
local function paintPill()

local n,p=FUEL.selectedState()
local full=n>0 and p>=n
local part=p>0 and p<n
pill.BackgroundColor3=full and C.amber or(part and C.cyan or C.card)
pill.BackgroundTransparency=full and 0.75 or(part and 0.82 or 0)
ps.Color=full and C.amber or(part and C.cyan or C.line)
knob.Position=UDim2.new((full or part)and 1 or 0,(full or part)and-22 or 4,0,3)
knob.BackgroundColor3=full and C.amber or(part and C.cyan or C.sub)
FUEL.paint()
end
paintPill()

pill.MouseButton1Click:Connect(function()
local n,p=FUEL.selectedState()
if n>0 and p>=n then
FUEL.unpinSelected()
else
FUEL.pinSelected()
end
paintPill()
end)

y=y+74
end


local noteSel=selectedNoteModels()
if#noteSel>0 and noteBatchOpen then
local card=frame(content,{
size=UDim2.new(1,0,0,74),
pos=UDim2.new(0,0,0,y),
bg=C.card,
transparency=0.12,
radius=10,
z=10,
})
stroke(card,C.amber,1,0.52)
frame(card,{
size=UDim2.new(0,3,0,52),
pos=UDim2.new(0,0,0,11),
bg=C.amber,
transparency=0.2,
z=11,
})
label(card,"♪  音符批量编排",{
frameSize=UDim2.new(1,-180,0,18),
pos=UDim2.new(0,14,0,7),
textSize=12,
font=Enum.Font.GothamBold,
color=C.text,
z=11,
})
label(card,string.format("已识别 %d 个 · 按画面顺序 · 输入编号批量改",#noteSel),{
frameSize=UDim2.new(1,-170,0,14),
pos=UDim2.new(0,14,0,25),
textSize=8,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
z=11,
})
label(card,"第 1 个 → 第 2 个 … 按左到右、上到下对应",{
frameSize=UDim2.new(1,-170,0,14),
pos=UDim2.new(0,14,0,43),
textSize=8,
color=C.sub,
truncate=Enum.TextTruncate.AtEnd,
z=11,
})
local openBtn=Instance.new("TextButton")
openBtn.Size=UDim2.new(0,76,0,30)
openBtn.Position=UDim2.new(1,-90,0,22)
openBtn.BackgroundColor3=C.amber
openBtn.BackgroundTransparency=0.18
openBtn.BorderSizePixel=0
openBtn.Text="打开编排"
openBtn.TextColor3=C.bg
openBtn.TextSize=10
openBtn.Font=Enum.Font.GothamBlack
openBtn.AutoButtonColor=false
openBtn.ZIndex=11
openBtn.Parent=card
corner(openBtn,8)
stroke(openBtn,C.amber,1,0.14)
openBtn.MouseButton1Click:Connect(function()
if noteBatchOpen then noteBatchOpen()end
end)
openBtn.MouseEnter:Connect(function()tw(openBtn,0.1,{BackgroundTransparency=0.02})end)
openBtn.MouseLeave:Connect(function()tw(openBtn,0.1,{BackgroundTransparency=0.18})end)
y=y+82
end

if noRows then
empty.Position=UDim2.new(0,4,0,y+8)
content.Size=UDim2.new(1,-14,0,y+48)
scroll.CanvasSize=UDim2.new(0,0,0,y+56)
return
end

local function hdr(text,action)
local h=frame(content,{
size=UDim2.new(1,0,0,26),
pos=UDim2.new(0,0,0,y),
transparency=1,
z=10,
})
frame(h,{
size=UDim2.new(0,3,0,12),
pos=UDim2.new(0,2,0,7),
bg=mode.accent,
radius=2,
z=11,
})
local t=label(h,text,{
frameSize=UDim2.new(1,-100,0,26),
pos=UDim2.new(0,12,0,0),
textSize=10,
font=Enum.Font.GothamBold,
color=C.sub,
z=11,
})
if action then
local b=Instance.new("TextButton")
b.Size=UDim2.new(0,76,0,22)
b.Position=UDim2.new(1,-76,0,3)
b.BackgroundTransparency=1
b.Text=""
b.AutoButtonColor=false
b.ZIndex=11
b.Parent=h
label(b,action.text,{
frameSize=UDim2.new(1,0,1,0),
align=Enum.TextXAlignment.Right,
textSize=9,
color=mode.accent,
z=12,
})
b.MouseButton1Click:Connect(action.onClick)
end
y=y+30
return t
end

local function boolRow(r)
local box=frame(content,{
size=UDim2.new(1,0,0,44),
pos=UDim2.new(0,0,0,y),
bg=C.cardHi,
radius=10,
z=10,
})
box.BackgroundTransparency=0.86
stroke(box,C.line,1,0.55)
label(box,CN[r.name]or r.name,{
frameSize=UDim2.new(1,-80,0,17),
pos=UDim2.new(0,12,0,3),
textSize=11,
color=C.text,
truncate=Enum.TextTruncate.AtEnd,
})
label(box,CN_DESC[r.name]or "点击开关",{
frameSize=UDim2.new(1,-80,0,13),
pos=UDim2.new(0,12,0,23),
textSize=8,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})
local pill=Instance.new("TextButton")
pill.Size=UDim2.new(0,46,0,24)
pill.Position=UDim2.new(1,-58,0,10)
pill.BackgroundColor3=C.card
pill.BorderSizePixel=0
pill.AutoButtonColor=false
pill.Text=""
pill.ZIndex=11
pill.Parent=box
corner(pill,12)
local ps=stroke(pill,C.line,1,0.4)
local knob=frame(pill,{
size=UDim2.new(0,18,0,18),
pos=UDim2.new(0,4,0,3),
bg=C.sub,
radius=9,
z=12,
})
local function stateOn()
local cb=r.row:FindFirstChild("CheckBox")
local on=cb and cb:FindFirstChild("On")
return on and on.Visible or false
end
local function paint()
local v=stateOn()
pill.BackgroundColor3=v and mode.accent or C.card
pill.BackgroundTransparency=v and 0.75 or 0
ps.Color=v and mode.accent or C.line
knob.Position=UDim2.new(v and 1 or 0,v and-22 or 4,0,3)
knob.BackgroundColor3=v and mode.accent or C.sub
end
pill.MouseButton1Click:Connect(function()
fireClick(r.row)
task.wait(0.08)
paint()
task.delay(0.18,function()updaters.props()end)
end)
paint()
refreshers[#refreshers+1]=paint
y=y+48
end

local function boolCard(r,host,size,pos,accent)
accent=accent or mode.accent
local h=size.Y.Offset
local box=frame(host,{
size=size,
pos=pos,
bg=C.cardHi,
radius=10,
z=10,
})
box.BackgroundTransparency=0.86
stroke(box,C.line,1,0.55)
frame(box,{
size=UDim2.new(0,2,1,-12),
pos=UDim2.new(0,0,0,6),
bg=accent,
transparency=0.15,
radius=2,
z=11,
})
local tall=h>=50
label(box,CN[r.name]or r.name,{
frameSize=UDim2.new(1,-62,0,16),
pos=UDim2.new(0,12,0,tall and 7 or 4),
textSize=11,
color=C.text,
truncate=Enum.TextTruncate.AtEnd,
})
label(box,CN_DESC[r.name]or "点击开关",{
frameSize=UDim2.new(1,-62,0,12),
pos=UDim2.new(0,12,0,tall and 24 or 21),
textSize=7,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})
local pill=Instance.new("TextButton")
pill.Size=UDim2.new(0,42,0,22)
pill.Position=UDim2.new(1,-51,0,tall and 17 or 10)
pill.BackgroundColor3=C.card
pill.BorderSizePixel=0
pill.AutoButtonColor=false
pill.Text=""
pill.ZIndex=11
pill.Parent=box
corner(pill,11)
local ps=stroke(pill,C.line,1,0.4)
local knob=frame(pill,{
size=UDim2.new(0,16,0,16),
pos=UDim2.new(0,3,0,3),
bg=C.sub,
radius=8,
z=12,
})
local function stateOn()
local cb=r.row:FindFirstChild("CheckBox")
local on=cb and cb:FindFirstChild("On")
return on and on.Visible or false
end
local function paint()
local v=stateOn()
pill.BackgroundColor3=v and accent or C.card
pill.BackgroundTransparency=v and 0.75 or 0
ps.Color=v and accent or C.line
knob.Position=UDim2.new(v and 1 or 0,v and-19 or 3,0,3)
knob.BackgroundColor3=v and accent or C.sub
end
pill.MouseButton1Click:Connect(function()
fireClick(r.row)
task.wait(0.08)
paint()
task.delay(0.18,function()updaters.props()end)
end)
paint()
refreshers[#refreshers+1]=paint
end

local function levelRow(r)
local box=frame(content,{
size=UDim2.new(1,0,0,56),
pos=UDim2.new(0,0,0,y),
bg=C.cardHi,
radius=10,
z=10,
})
box.BackgroundTransparency=0.86
stroke(box,C.line,1,0.55)
label(box,CN[r.name]or r.name,{
frameSize=UDim2.new(1,-190,0,18),
pos=UDim2.new(0,12,0,5),
textSize=11,
color=C.text,
truncate=Enum.TextTruncate.AtEnd,
})
label(box,(CN_DESC[r.name]or "1~5 档").." · 拖动换挡",{
frameSize=UDim2.new(1,-190,0,12),
pos=UDim2.new(0,12,0,25),
textSize=8,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})

local track=Instance.new("TextButton")
track.Size=UDim2.new(0,150,0,40)
track.Position=UDim2.new(1,-164,0,9)
track.BackgroundTransparency=1
track.BorderSizePixel=0
track.Text=""
track.AutoButtonColor=false
track.ZIndex=11
track.Parent=box

local groove=frame(track,{
size=UDim2.new(0,150,0,3),
pos=UDim2.new(0,0,0,25),
bg=C.line,
transparency=0.25,
radius=2,
z=11,
})
local fill=frame(track,{
size=UDim2.new(0,0,0,3),
pos=UDim2.new(0,0,0,25),
bg=mode.accent,
transparency=0.35,
radius=2,
z=12,
})
local nodeLabels={}
local spacing=33
for i=1,5 do
nodeLabels[i]=label(track,tostring(i),{
frameSize=UDim2.new(0,18,0,12),
pos=UDim2.new(0,(i-1)*spacing,0,2),
align=Enum.TextXAlignment.Center,
textSize=9,
font=Enum.Font.GothamBold,
color=C.dim,
z=12,
})
end
local knob=frame(track,{
size=UDim2.new(0,18,0,18),
pos=UDim2.new(0,0,0,16),
bg=mode.accent,
radius=9,
z=13,
})
local knobText=label(knob,"",{
frameSize=UDim2.new(1,0,1,0),
align=Enum.TextXAlignment.Center,
textSize=9,
font=Enum.Font.GothamBold,
color=C.white,
z=14,
})

local function currentLevel()
local bg=r.row:FindFirstChild("bg")
if not bg then return 0 end
if bg:FindFirstChild("Mixed")and bg.Mixed.Visible then return 0 end
for i=1,5 do
local l=bg:FindFirstChild("l"..i)
if l and l.Visible then return i end
end
return 0
end
local visualLevel,applying,pending=nil,false,nil
local function paint()
local cur=visualLevel or currentLevel()
local x=0
if cur and cur>0 then x=(cur-1)*spacing end
knob.Position=UDim2.new(0,x,0,16)
fill.Size=UDim2.new(0,x+9,0,3)
knobText.Text=cur and cur>0 and tostring(cur)or "?"
for i,l in ipairs(nodeLabels)do
l.TextColor3=(i==cur)and mode.accent or C.dim
end
end
local function flush()
if applying then return end
applying=true
task.spawn(function()
while pending~=nil do
if not box.Parent then return end
local target=pending
pending=nil
visualLevel=target
paint()
local cur=currentLevel()
local steps=(cur==0)and target or((target-cur)%5)
for _=1,steps do
if not r.row or not r.row.Parent then return end
fireClick(r.row)
task.wait(0.12)
end
end
if not box.Parent then return end
visualLevel=nil
paint()
applying=false
task.delay(0.1,function()updaters.props()end)
end)
end
local function requestLevel(target)
target=math.clamp(target,1,5)
pending=target
visualLevel=target
paint()
flush()
end

local dragging=false
local lastTarget=0
local function targetAt(x)
local rel=(x-track.AbsolutePosition.X)/math.max(1,track.AbsoluteSize.X)
local target=math.clamp(math.floor(rel*5)+1,1,5)
if target~=lastTarget then
lastTarget=target
requestLevel(target)
end
end
track.InputBegan:Connect(function(input)
if input.UserInputType==Enum.UserInputType.MouseButton1
or input.UserInputType==Enum.UserInputType.Touch then
dragging=true
targetAt(input.Position.X)
end
end)
local connChanged=UIS.InputChanged:Connect(function(input)
if dragging and(input.UserInputType==Enum.UserInputType.MouseMovement
or input.UserInputType==Enum.UserInputType.Touch)then
targetAt(input.Position.X)
end
end)
local connEnded=UIS.InputEnded:Connect(function(input)
if input.UserInputType==Enum.UserInputType.MouseButton1
or input.UserInputType==Enum.UserInputType.Touch then
dragging=false
end
end)
box.Destroying:Connect(function()
dragging=false
if connChanged then connChanged:Disconnect()end
if connEnded then connEnded:Disconnect()end
end)

paint()
refreshers[#refreshers+1]=paint
y=y+60
end

local function numRow(r)
local mn,mx=metaRange(r.name)
local cfg=NUM_CFG[r.name]or{step=(mx-mn>50 and 1 or 0.01),dec=(mn%1~=0 and 2 or 0)}
local pct=cfg.percent
local h=56
local box=frame(content,{
size=UDim2.new(1,0,0,h),
pos=UDim2.new(0,0,0,y),
bg=C.cardHi,
radius=10,
z=10,
})
box.BackgroundTransparency=0.86
stroke(box,C.line,1,0.55)
label(box,CN[r.name]or r.name,{
frameSize=UDim2.new(1,-150,0,17),
pos=UDim2.new(0,12,0,3),
textSize=11,
color=C.text,
truncate=Enum.TextTruncate.AtEnd,
})
label(box,CN_DESC[r.name]or "",{
frameSize=UDim2.new(1,-150,0,13),
pos=UDim2.new(0,12,0,19),
textSize=8,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})
local rangeTxt=string.format("%s%s ~ %s%s",trimNum(mn,4),pct and "%"or "",
trimNum(mx,4),pct and "%"or "")
if r.name=="Delay time"then
rangeTxt=rangeTxt.." · 服务端 10s / 2位"
end
label(box,rangeTxt,{
frameSize=UDim2.new(1,-150,0,12),
pos=UDim2.new(0,12,0,36),
textSize=8,
color=C.dim,
})
local minus=smallBtn(box,"-",UDim2.new(1,-150,0,15),C.sub)
local plus=smallBtn(box,"+",UDim2.new(1,-50,0,15),mode.accent)
local edit=Instance.new("TextBox")
edit.Size=UDim2.new(0,62,0,26)
edit.Position=UDim2.new(1,-118,0,15)
edit.BackgroundColor3=C.card
edit.BackgroundTransparency=0
edit.BorderSizePixel=0
edit.Text=""
edit.TextEditable=true
edit.ClearTextOnFocus=false
edit.Font=Enum.Font.GothamBold
edit.TextSize=12
edit.TextColor3=mode.accent
edit.TextXAlignment=Enum.TextXAlignment.Center
edit.ZIndex=12
edit.Parent=box
corner(edit,7)
stroke(edit,C.line,1,0.5)

local function currentRaw()
local ov=overrideOf(r.name)
if ov then return ov end
if r.value=="混合"then return nil end
return numOf(r)
end
local function fmt(v)
local s=(cfg.fixed and cfg.dec>0)and string.format("%."..cfg.dec.."f",v)or trimNum(v,cfg.dec)
if pct then return s.."%"end
return s
end
local function clamp(v)return math.clamp(v,mn,mx)end
local function apply(v)
v=clamp(v)
local cap=nativeCap(r.name)
local models=selectedModels()
if v>cap and#models>0 then

localOverride[r.name]={value=v,models=models}
applyLocalProperty(r.name,v)
edit.Text=fmt(v)
pushNumber(r,cap)
task.delay(0.3,function()
applyLocalProperty(r.name,v)
edit.Text=fmt(v)
end)
task.delay(0.15,function()updaters.props()end)
return
end
localOverride[r.name]=nil
applyLocalProperty(r.name,v)
edit.Text=fmt(v)
pushNumber(r,v)
task.delay(0.15,function()updaters.props()end)
end
local function commit()
if edit.Text=="混合"then return end
local v=tonumber((edit.Text:gsub("%%","")))
if v then apply(v)else edit.Text=currentRaw()and fmt(currentRaw())or "混合"end
end
edit.Focused:Connect(function()
if currentRaw()then edit.Text=fmt(currentRaw())else edit.Text=""end
end)
edit.FocusLost:Connect(commit)
minus.MouseButton1Click:Connect(function()apply((currentRaw()or mn)-cfg.step)end)
plus.MouseButton1Click:Connect(function()apply((currentRaw()or mn)+cfg.step)end)
edit.Text=currentRaw()and fmt(currentRaw())or "混合"
refreshers[#refreshers+1]=function()
if not edit:IsFocused()then
edit.Text=currentRaw()and fmt(currentRaw())or "混合"
end
end
y=y+h+4
end

local function simpleRow(r)
local h=42
local clickable=r.kind=="cycle"
local isNote=(r.name=="Key")
local b=Instance.new("TextButton")
b.Size=UDim2.new(1,0,0,h)
b.Position=UDim2.new(0,0,0,y)
b.BackgroundColor3=C.cardHi
b.BackgroundTransparency=0.86
b.BorderSizePixel=0
b.AutoButtonColor=false
b.Text=""
b.ZIndex=10
b.Parent=content
corner(b,10)
stroke(b,C.line,1,0.55)
label(b,CN[r.name]or r.name,{
frameSize=UDim2.new(1,-110,0,20),
pos=UDim2.new(0,12,0,4),
textSize=11,
color=C.text,
})
local v=label(b,r.value,{
frameSize=UDim2.new(0,90,0,20),
pos=UDim2.new(1,-102,0,4),
align=Enum.TextXAlignment.Right,
textSize=11,
font=Enum.Font.GothamBold,
color=(r.kind=="readonly")and C.dim or mode.accent,
})
if clickable then
label(b,isNote and "25 级音阶 · 点击打开选择器"or((CN_DESC[r.name]or "").." · 点击循环取值"),{
frameSize=UDim2.new(0,220,0,12),
pos=UDim2.new(0,12,0,25),
textSize=8,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})
if isNote then
label(b,"♪",{
frameSize=UDim2.new(0,14,0,18),
pos=UDim2.new(1,-134,0,3),
align=Enum.TextXAlignment.Center,
textSize=11,
font=Enum.Font.GothamBold,
color=mode.accent,
})
end
b.MouseButton1Click:Connect(function()
if isNote and noteOpenSheet then
noteOpenSheet()
return
end
fireClick(r.row)
task.delay(0.18,function()updaters.props()end)
end)
elseif r.kind=="readonly"then
label(b,CN_DESC[r.name]or "只读",{
frameSize=UDim2.new(1,-20,0,12),
pos=UDim2.new(0,12,0,25),
textSize=8,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})
end
refreshers[#refreshers+1]=function()v.Text=r.value end
y=y+h+4
end

local function renderBasic(items)
local byName={}
for _,r in ipairs(items)do byName[r.name]=r end
local toggles={}
for _,name in ipairs({"Anchored","Collision","Cast shadow"})do
local r=byName[name]
if r and r.kind=="boolean"then
toggles[#toggles+1]=r
end
end

if#toggles>=2 then
local host=frame(content,{
size=UDim2.new(1,0,0,56),
pos=UDim2.new(0,0,0,y),
transparency=1,
z=10,
})
boolCard(toggles[1],host,UDim2.new(0.5,-4,0,56),UDim2.new(0,0,0,0),C.amber)
boolCard(toggles[2],host,UDim2.new(0.5,-4,0,56),UDim2.new(0.5,4,0,0),C.amber)
y=y+62
if toggles[3]then
boolCard(toggles[3],content,UDim2.new(1,0,0,42),UDim2.new(0,0,0,y),C.green)
y=y+46
end
elseif#toggles==1 then
boolCard(toggles[1],content,UDim2.new(1,0,0,42),UDim2.new(0,0,0,y),
toggles[1].name=="Cast shadow"and C.green or C.amber)
y=y+46
end

local handled={
["Anchored"]=true,["Collision"]=true,["Cast shadow"]=true,
}
local function draw(r)
if r.kind=="number"then
numRow(r)
elseif r.kind=="level"then
levelRow(r)
elseif r.kind=="boolean"then
boolCard(r,content,UDim2.new(1,0,0,42),UDim2.new(0,0,0,y),C.amber)
y=y+46
else
simpleRow(r)
end
end
for _,name in ipairs({"Transparency","Density","Total mass"})do
local r=byName[name]
if r then
draw(r)
handled[name]=true
end
end
for _,r in ipairs(items)do
if not handled[r.name]then
draw(r)
handled[r.name]=true
end
end
end

local function renderGroup(g)
local items=groups[g]
if#items==0 then return end
if g==3 then
hdr("高级属性 · "..tostring(#items).." 项",{
text=showAdv and "收起"or "展开",
onClick=function()
showAdv=not showAdv
rebuild(propRows())
end,
})
if not showAdv then return end
else
hdr(titles[g])
end
if g==1 then
renderBasic(items)
return
end
for _,r in ipairs(items)do
if r.kind=="boolean"then
boolRow(r)
elseif r.kind=="level"then
levelRow(r)
elseif r.kind=="number"then
numRow(r)
else
simpleRow(r)
end
end
end
for g=1,3 do renderGroup(g)end

content.Size=UDim2.new(1,-14,0,y+6)
scroll.CanvasSize=UDim2.new(0,0,0,y+10)
end

updaters.props=function()
local rows=propRows()
local sig=""
for _,r in ipairs(rows)do sig=sig..r.name..":"..r.kind..";"end
for _,model in ipairs(selectedModels())do
sig=sig.."M:"..model:GetFullName()..";"
end
if sig~=lastSig then
lastSig=sig
rebuild(rows)
else
for _,old in ipairs(builtRows)do
for _,nr in ipairs(rows)do
if nr.name==old.name then
old.value=nr.value
old.row=nr.row
end
end
end
for _,fn in ipairs(refreshers)do pcall(fn)end
end
if noteSheet and noteSheet.Visible then refreshNoteSheet()end
if noteBatchSheet and noteBatchSheet.Visible then
local current=selectedNoteModels()
if noteOrderSignature(current)~=batchSig then
refreshNoteBatchSheet()
end
end
end


local SEL_COLS=3
local SEL_GAP=4
local SEL_CARD_H=40
local selH=84
local selTop=frame(shell,{
size=UDim2.new(0,PANEL_W,0,selH),
pos=UDim2.new(0,0,0,0),
bg=C.card,
radius=14,
z=7,
})
selTop.BackgroundTransparency=0.08
selTop.Visible=false
stroke(selTop,C.cyan,1.2,0.35)
label(selTop,"已选方块",{
frameSize=UDim2.new(0,110,0,16),
pos=UDim2.new(0,14,0,3),
textSize=11,
font=Enum.Font.GothamBold,
color=C.text,
})
local selHint=label(selTop,"点击类型 → 只保留该类",{
frameSize=UDim2.new(1,-150,0,10),
pos=UDim2.new(0,14,0,17),
textSize=7,
color=C.dim,
truncate=Enum.TextTruncate.AtEnd,
})
local selTotalLbl=label(selTop,"0",{
frameSize=UDim2.new(0,42,0,16),
pos=UDim2.new(1,-54,0,3),
align=Enum.TextXAlignment.Right,
textSize=11,
font=Enum.Font.GothamBold,
color=C.amber,
})
local selRestore=Instance.new("TextButton")
selRestore.Size=UDim2.new(0,62,0,16)
selRestore.Position=UDim2.new(1,-124,0,2)
selRestore.BackgroundTransparency=1
selRestore.Text="↩ 全部"
selRestore.TextColor3=C.amber
selRestore.TextSize=8
selRestore.Font=Enum.Font.GothamBold
selRestore.AutoButtonColor=false
selRestore.ZIndex=12
selRestore.Visible=false
selRestore.Parent=selTop
frame(selTop,{
size=UDim2.new(1,-24,0,1),
pos=UDim2.new(0,12,0,31),
bg=C.line,
transparency=0.35,
z=8,
})
local selGrid=Instance.new("ScrollingFrame")
selGrid.Size=UDim2.new(1,-14,0,selH-36)
selGrid.Position=UDim2.new(0,7,0,32)
selGrid.BackgroundTransparency=1
selGrid.BorderSizePixel=0
selGrid.ScrollBarThickness=4
selGrid.ScrollBarImageColor3=C.amber
selGrid.ScrollBarImageTransparency=0.25
selGrid.CanvasSize=UDim2.new(0,0,0,0)
selGrid.ScrollingDirection=Enum.ScrollingDirection.Y
selGrid.ZIndex=8
selGrid.Parent=selTop

local function blockTypeInfo(model)
local raw=model.Name
local n=string.lower(raw)
local function pick(key,cn)return key,cn end
if n:find("boatmotor",1,true)then return pick("boatmotor","船用马达")end
if n:find("motor",1,true)or n:find("wheel",1,true)then return pick("wheel","轮子")end
if n:find("jetpack",1,true)then return pick("jetpack","喷气背包")end
if n:find("jet",1,true)or n:find("turbine",1,true)then return pick("jet","喷气涡轮")end
if n:find("servo",1,true)then return pick("servo","伺服")end
if n:find("piston",1,true)then return pick("piston","活塞")end
if n:find("thruster",1,true)then return pick("thruster","推进器")end
if n:find("balloon",1,true)then return pick("balloon","气球")end
if n:find("parachute",1,true)then return pick("parachute","降落伞")end
if n:find("plastic",1,true)then return pick("plastic","塑料方块")end
if n:find("smoothwood",1,true)then return pick("smoothwood","平滑木板")end
if n:find("wood",1,true)then return pick("wood","木板")end
if n:find("titanium",1,true)then return pick("titanium","钛块")end
if n:find("metal",1,true)then return pick("metal","金属块")end
if n:find("gold",1,true)then return pick("gold","金块")end
if n:find("marble",1,true)then return pick("marble","大理石")end
if n:find("concrete",1,true)then return pick("concrete","混凝土")end
if n:find("stone",1,true)then return pick("stone","石块")end
if n:find("glass",1,true)then return pick("glass","玻璃")end
if n:find("ice",1,true)then return pick("ice","冰块")end
if n:find("obsidian",1,true)then return pick("obsidian","黑曜石")end
if n:find("neon",1,true)then return pick("neon","霓虹块")end
if n:find("fabric",1,true)then return pick("fabric","布料")end
if n:find("brick",1,true)then return pick("brick","砖块")end
if n:find("grass",1,true)then return pick("grass","草块")end
if n:find("rusted",1,true)then return pick("rusted","锈块")end
if n:find("sand",1,true)then return pick("sand","沙块")end
if n:find("coal",1,true)then return pick("coal","煤块")end
if n:find("candy",1,true)or n:find("cane",1,true)then return pick("candy","糖果块")end
if n:find("bouncy",1,true)then return pick("bouncy","弹力块")end
if n:find("note",1,true)then return pick("note","音符")end
if n:find("button",1,true)then return pick("button","按钮")end
if n:find("switch",1,true)then return pick("switch","开关")end
if n:find("lever",1,true)then return pick("lever","拉杆")end
if n:find("delay",1,true)then return pick("delay","延迟器")end
if n:find("sensor",1,true)then return pick("sensor","传感器")end
if n:find("hinge",1,true)then return pick("hinge","铰链")end
if n:find("tnt",1,true)then return pick("tnt","TNT")end
if n:find("firework",1,true)then return pick("firework","烟花")end
if n:find("cannon",1,true)then return pick("cannon","火炮")end
if n:find("harpoon",1,true)then return pick("harpoon","鱼叉")end
if n:find("sword",1,true)then return pick("sword","剑")end
if n:find("bow",1,true)then return pick("bow","弓")end
if n:find("minigun",1,true)then return pick("minigun","加特林")end
if n:find("gun",1,true)then return pick("gun","枪")end
if n:find("laser",1,true)then return pick("laser","激光炮")end
if n:find("turret",1,true)then return pick("turret","炮塔")end
if n:find("magnet",1,true)then return pick("magnet","磁铁")end
if n:find("glue",1,true)then return pick("glue","胶水")end
if n:find("rope",1,true)then return pick("rope","绳子")end
if n:find("spring",1,true)then return pick("spring","弹簧")end
if n:find("sign",1,true)then return pick("sign","告示牌")end
if n:find("flag",1,true)then return pick("flag","旗帜")end
if n:find("portal",1,true)then return pick("portal","传送门")end
if n:find("chest",1,true)then return pick("chest","宝箱")end
if n:find("trophy",1,true)then return pick("trophy","奖杯")end
if n:find("plushie",1,true)then return pick("plushie","玩偶")end
if n:find("cake",1,true)then return pick("cake","蛋糕")end
if n:find("bread",1,true)then return pick("bread","面包")end
if n:find("pumpkin",1,true)or n:find("jacko",1,true)then return pick("pumpkin","南瓜")end
if n:find("torch",1,true)then return pick("torch","火把")end
if n:find("lamp",1,true)or n:find("light",1,true)then return pick("lamp","灯")end
if n:find("star",1,true)then return pick("star","星星")end
if n:find("heart",1,true)then return pick("heart","爱心")end
if n:find("soccer",1,true)then return pick("soccer","足球")end
if n:find("seat",1,true)or n:find("chair",1,true)or n:find("throne",1,true)then
return pick("seat","座椅")
end
if n:find("door",1,true)or n:find("gate",1,true)then return pick("door","门")end
if n:find("window",1,true)then return pick("window","窗户")end
if n:find("gameboard",1,true)then return pick("gameboard","棋盘")end
if n:find("life",1,true)then return pick("life","救生圈")end
return pick(n,raw)
end

local function makeBlockIcon(parent,source)
local vp=Instance.new("ViewportFrame")
vp.Size=UDim2.new(1,-4,1,-4)
vp.Position=UDim2.new(0,2,0,2)
vp.BackgroundTransparency=1
vp.BorderSizePixel=0
vp.Ambient=Color3.fromRGB(135,145,160)
vp.LightColor=Color3.fromRGB(255,245,225)
vp.LightDirection=Vector3.new(-1,-1,-1)
vp.ZIndex=12
vp.Parent=parent
local root=source.PrimaryPart or source:FindFirstChildWhichIsA("BasePart",true)
if not root then return end
local rootCF=root.CFrame
local iconModel=Instance.new("Model")
iconModel.Name="BlockIcon"
local cloneRoot
local count=0
for _,part in ipairs(source:GetDescendants())do
if part:IsA("BasePart")and part.Transparency<1 then
count=count+1
if count>80 then break end
local c=part:Clone()
c.Anchored=true
c.CanCollide=false
c.CanTouch=false
c.CanQuery=false
c.Massless=true
c.CFrame=rootCF:Inverse()*part.CFrame
c.Parent=iconModel
if part==root then cloneRoot=c end
end
end
if not cloneRoot then
for _,c in ipairs(iconModel:GetChildren())do
if c:IsA("BasePart")then cloneRoot=c break end
end
end
if not cloneRoot then iconModel:Destroy()return end
iconModel.PrimaryPart=cloneRoot
iconModel.Parent=vp
local cf,size=iconModel:GetBoundingBox()
local radius=math.max(size.Magnitude/2,1)
local camera=Instance.new("Camera")
camera.FieldOfView=28
camera.CFrame=CFrame.lookAt(
cf.Position+Vector3.new(1,0.75,1).Unit*radius*2.1,
cf.Position
)
camera.Parent=vp
vp.CurrentCamera=camera
end

local lastSelSig=nil
local lastSelKind=nil
local selKind="props"
local selScanning=false
local selNextScan=0
local fullSelection=nil
local nativeSelCache=nil
local refreshSelDock
local restoreFullSelection

local function markerCount(markerName)
markerName=markerName or "PropertiesSB"
local n=0
local root=workspace:FindFirstChild("Blocks")
if not root then return 0 end
for _,owner in ipairs(root:GetChildren())do
for _,model in ipairs(owner:GetChildren())do
if model:FindFirstChild(markerName)then n=n+1 end
end
end
return n
end

local function purgeMarkers(markerName)
markerName=markerName or "PropertiesSB"
local root=workspace:FindFirstChild("Blocks")
if not root then return end
for _,owner in ipairs(root:GetChildren())do
for _,model in ipairs(owner:GetChildren())do
local sb=model:FindFirstChild(markerName)
if sb then sb:Destroy()end
end
end
end

local function selectionApiValid(api)
if not api or type(api.get)~="function"then return false end
local ok,list=pcall(api.get)
if not ok or type(list)~="table"then return false end
if#list~=markerCount()then return false end
for _,m in ipairs(list)do
if not m:IsA("Model")or not m:FindFirstChild("PropertiesSB")then return false end
end
return true
end




local function findNativeSelection()
if nativeSelCache and nativeSelCache.tool and nativeSelCache.tool.Parent then
return nativeSelCache
end
nativeSelCache=nil
if type(getsenv)~="function"then return nil end

local char=LP.Character
local hum=char and char:FindFirstChildOfClass("Humanoid")
local tool=char and char:FindFirstChild("PropertiesTool")
if not tool then
local bp=LP:FindFirstChildOfClass("Backpack")
tool=bp and bp:FindFirstChild("PropertiesTool")
if tool and hum then
pcall(function()hum:EquipTool(tool)end)
task.wait(0.15)
tool=char:FindFirstChild("PropertiesTool")or tool
end
end
local ls=tool and tool:FindFirstChild("PropertiesLS")
if not ls then return nil end

local ok,env=pcall(getsenv,ls)
if not ok or type(env)~="table"then return nil end
if type(env.getSelectedModels)~="function"
or type(env.clearSelected)~="function"
or type(env.addSelection)~="function"
or type(env.showProperties)~="function"then
return nil
end
nativeSelCache={
tool=tool,
get=env.getSelectedModels,
clear=env.clearSelected,
add=env.addSelection,
show=env.showProperties,
hide=env.hideProperties,
env=env,
}
return nativeSelCache
end

local function ensureNativeApi()
if nativeSelCache or selScanning then return end
if os.clock()<selNextScan then return end
selScanning=true
task.spawn(function()
task.wait(0.08)
pcall(findNativeSelection)
selScanning=false
selNextScan=os.clock()+2
end)
end

local function nativeSelectModels(models)
local api=nativeSelCache
if api and not selectionApiValid(api)then
nativeSelCache=nil
api=nil
end
api=api or findNativeSelection()
if not api then return false,"原生属性工具未就绪"end

local function apply(a)
local ok,err=pcall(function()
if type(a.hide)=="function"then pcall(a.hide)end
a.clear()
purgeMarkers()
for _,m in ipairs(models)do
if m.Parent then a.add(m)end
end
a.show()
end)
return ok,err
end

local ok,err=apply(api)
if ok and markerCount()==#models then return true end


nativeSelCache=nil
api=findNativeSelection()
if api then
ok,err=apply(api)
end
if not ok then
nativeSelCache=nil
return false,tostring(err)
end
local got=markerCount()
if got~=#models then
return false,("只选中了 %d/%d 个方块"):format(got,#models)
end
return true
end



local trowelSelCache=nil
local function findTrowelSelection()
if trowelSelCache and trowelSelCache.tool and trowelSelCache.tool.Parent then
return trowelSelCache
end
trowelSelCache=nil
if type(getsenv)~="function"then return nil end
local char=LP.Character
local tool=char and char:FindFirstChild("TrowelTool")
if not tool then
local bp=LP:FindFirstChildOfClass("Backpack")
tool=bp and bp:FindFirstChild("TrowelTool")
end
local ls=tool and tool:FindFirstChild("TrowelLocalScript")
if not ls then return nil end
local ok,env=pcall(getsenv,ls)
if not ok or type(env)~="table"then return nil end
if type(env.getSelectedModels)~="function"
or type(env.clearSelected)~="function"
or type(env.addSelection)~="function"then
return nil
end
trowelSelCache={
tool=tool,
get=env.getSelectedModels,
clear=env.clearSelected,
add=env.addSelection,
refresh=env.updateBoundingBox,
env=env,
}
return trowelSelCache
end
trowelNative=findTrowelSelection

local function trowelSelectModels(models)
if activeKey=="trowel"then equipTool("TrowelTool")end
local api=findTrowelSelection()
if not api then return false,"抹子工具未就绪"end
local ok,err=pcall(function()
api.clear()
purgeMarkers("TrowelSB")
for _,m in ipairs(models)do
if m.Parent then api.add(m)end
end
if type(api.refresh)=="function"then pcall(api.refresh)end
end)
if not ok then
trowelSelCache=nil
return false,tostring(err)
end
local got=markerCount("TrowelSB")
if got~=#models then
return false,("只选中了 %d/%d 个方块"):format(got,#models)
end
return true
end

local function collectSelected(markerName)
markerName=markerName or "PropertiesSB"
local groups,total={},0
local root=workspace:FindFirstChild("Blocks")
if not root then return groups,0 end
for _,owner in ipairs(root:GetChildren())do
for _,model in ipairs(owner:GetChildren())do
if model:FindFirstChild(markerName)then
total=total+1
local key,cn=blockTypeInfo(model)
local g=groups[key]
if not g then
g={key=key,label=cn,count=0,model=model,models={}}
groups[key]=g
end
g.count=g.count+1
g.models[#g.models+1]=model
if not g.model.PrimaryPart then g.model=model end
end
end
end
local list={}
for _,g in pairs(groups)do list[#list+1]=g end
table.sort(list,function(a,b)
if a.count==b.count then return a.label<b.label end
return a.count>b.count
end)
return list,total
end

local function flashSelHint(text,color,delay)
selHint.Text=text
selHint.TextColor3=color or C.amber
task.delay(delay or 0.9,function()
if selHint.Parent then
if fullSelection then
selHint.Text="再点一次卡片恢复全部"
else
selHint.Text="点击类型 → 只保留该类"
end
selHint.TextColor3=C.dim
end
end)
end

local function refreshAfterNativeSelection()
for _,delay in ipairs({0.2,0.55,1.0})do
task.delay(delay,function()
if selTop.Parent then
pcall(updaters.props)
if updaters.trowel then pcall(updaters.trowel)end
pcall(refreshSelDock)
end
end)
end
end

restoreFullSelection=function()
if not fullSelection then return end
local models={}
for _,m in ipairs(fullSelection)do
if m.Parent then models[#models+1]=m end
end
if#models==0 then
fullSelection=nil
selRestore.Visible=false
return
end
flashSelHint("正在恢复全部选中…",C.amber,0.4)
local ok,err
if selKind=="trowel"then
ok,err=trowelSelectModels(models)
else
ok,err=nativeSelectModels(models)
end
if not ok then
flashSelHint("恢复失败："..err,Color3.fromRGB(255,120,120),1.2)
return
end
fullSelection=nil
lastSig=nil
lastSelSig=nil
refreshAfterNativeSelection()
end

local function selectOnlyGroup(g)
local marker=selKind=="trowel"and "TrowelSB"or "PropertiesSB"
local groupsNow,totalNow=collectSelected(marker)
if totalNow==0 then return end
if fullSelection and#groupsNow==1 then
restoreFullSelection()
return
end
local models={}
for _,m in ipairs(g.models or{})do
if m.Parent then models[#models+1]=m end
end
if#models==0 then return end

if totalNow>#models then
fullSelection={}
for _,cg in ipairs(groupsNow)do
for _,m in ipairs(cg.models)do
if m.Parent then fullSelection[#fullSelection+1]=m end
end
end
end

flashSelHint("正在只选中 "..g.label.."…",selKind=="trowel"and C.violet or C.amber,0.4)
local ok,err
if selKind=="trowel"then
ok,err=trowelSelectModels(models)
else
ok,err=nativeSelectModels(models)
end
if not ok then
fullSelection=nil
selRestore.Visible=false
flashSelHint("重选失败："..err,Color3.fromRGB(255,120,120),1.2)
return
end
lastSig=nil
lastSelSig=nil
refreshAfterNativeSelection()
end

refreshSelDock=function()
local propsOn=panels.props and panels.props.Visible and dock.Visible
local trowelOn=panels.trowel and panels.trowel.Visible and dock.Visible
if not(propsOn or trowelOn)then
selTop.Visible=false
return
end
selKind=trowelOn and "trowel"or "props"
if lastSelKind~=selKind then
lastSelKind=selKind
lastSelSig=nil
fullSelection=nil
end
local marker=selKind=="trowel"and "TrowelSB"or "PropertiesSB"
local groups,total=collectSelected(marker)
local sig=selKind..":"..tostring(total)
for _,g in ipairs(groups)do
local colorSig=""
if g.model.PrimaryPart then colorSig=tostring(g.model.PrimaryPart.Color)end
sig=sig.."|"..g.key..":"..tostring(g.count)..":"..g.model.Name..":"..colorSig
end
if sig==lastSelSig then
selTop.Visible=total>0
selRestore.Visible=fullSelection~=nil and total>0
if total>0 and selKind=="props"then ensureNativeApi()end
return
end
lastSelSig=sig
if total==0 then
selTop.Visible=false
selRestore.Visible=false
fullSelection=nil
return
end

if#groups>1 and fullSelection then fullSelection=nil end
selTop.Visible=true
selTotalLbl.Text=tostring(total)
selRestore.Visible=fullSelection~=nil
if fullSelection then
selHint.Text="再点一次卡片恢复全部"
elseif selKind=="trowel"then
selHint.Text="点击类型 → 只用这类移动 / 旋转"
else
selHint.Text="点击类型 → 只保留该类"
end
selHint.TextColor3=C.dim

local rows=math.ceil(#groups/SEL_COLS)
local shown=math.min(rows,2)
selH=32+shown*SEL_CARD_H+(shown-1)*SEL_GAP+4
selH=math.min(selH,120)
selTop.Size=UDim2.new(0,PANEL_W,0,selH)
selGrid.Size=UDim2.new(1,-14,0,selH-36)

for _,child in ipairs(selGrid:GetChildren())do
if child:IsA("Frame")or child:IsA("TextButton")then child:Destroy()end
end
local cardW=118
local one=(#groups==1)
for idx,g in ipairs(groups)do
local col=(idx-1)%SEL_COLS
local row=math.floor((idx-1)/SEL_COLS)
local selected=one and total==g.count
local card=frame(selGrid,{
size=UDim2.new(0,cardW,0,SEL_CARD_H),
pos=UDim2.new(0,2+col*(cardW+SEL_GAP),0,row*(SEL_CARD_H+SEL_GAP)),
bg=C.cardHi,
radius=10,
z=9,
})
card.BackgroundTransparency=selected and 0.76 or 0.84
local cardStroke=stroke(card,selected and C.amber or C.line,selected and 1.5 or 1,selected and 0.12 or 0.6)

local iconBox=frame(card,{
size=UDim2.new(0,28,0,28),
pos=UDim2.new(0,5,0,6),
bg=C.card,
radius=7,
z=10,
})
iconBox.BackgroundTransparency=0.15
local iconGrad=Instance.new("UIGradient")
iconGrad.Color=ColorSequence.new(
Color3.fromRGB(35,44,58),Color3.fromRGB(14,17,24)
)
iconGrad.Rotation=90
iconGrad.Parent=iconBox
stroke(iconBox,C.line,1,0.35)
makeBlockIcon(iconBox,g.model)

label(card,g.label,{
frameSize=UDim2.new(0,cardW-46,0,12),
pos=UDim2.new(0,40,0,3),
textSize=8,
color=C.text,
truncate=Enum.TextTruncate.AtEnd,
})
label(card,"×"..tostring(g.count),{
frameSize=UDim2.new(0,cardW-46,0,10),
pos=UDim2.new(0,40,0,19),
textSize=8,
font=Enum.Font.GothamBold,
color=C.amber,
})

local button=Instance.new("TextButton")
button.Size=UDim2.new(1,0,1,0)
button.BackgroundTransparency=1
button.Text=""
button.AutoButtonColor=false
button.ZIndex=13
button.Parent=card
button.Activated:Connect(function()
if card.Parent then selectOnlyGroup(g)end
end)
button.MouseEnter:Connect(function()
if not card.Parent then return end
card.BackgroundTransparency=0.74
cardStroke.Color=C.cyan
cardStroke.Transparency=0.08
end)
button.MouseLeave:Connect(function()
if not card.Parent then return end
card.BackgroundTransparency=selected and 0.76 or 0.84
cardStroke.Color=selected and C.amber or C.line
cardStroke.Transparency=selected and 0.12 or 0.6
end)
end
selGrid.CanvasSize=UDim2.new(0,0,0,rows*SEL_CARD_H+(rows-1)*SEL_GAP+4)
if selKind=="props"then ensureNativeApi()end
end

selRestore.Activated:Connect(function()
if fullSelection then restoreFullSelection()end
end)

task.spawn(function()
while selTop.Parent do
task.wait(0.35)
pcall(refreshSelDock)
end
end)local selRenderConn=RunService.RenderStepped:Connect(function()
if not selTop.Visible then return end
local propsOn=panels.props and panels.props.Visible and dock.Visible
local trowelOn=panels.trowel and panels.trowel.Visible and dock.Visible
if not(propsOn or trowelOn)then
selTop.Visible=false
return
end
local dp=dock.AbsolutePosition
local sp=shell.AbsolutePosition
selTop.Size=UDim2.new(0,PANEL_W,0,selH)
selTop.Position=UDim2.new(
0,math.max(8,dp.X-sp.X),
0,math.max(8,dp.Y-sp.Y-selH-10)
)
end)
selTop.Destroying:Connect(function()
if selRenderConn then selRenderConn:Disconnect()end
end)
end


do
local mode=MODE_BY_KEY.bind
local p,ncard=newPanel(mode)
panels.bind=p

local c1=ncard(84)
sectionTitle(c1,"连线显示","队员可看到光束")
local upd1=toggleRow(c1,26,{
label="显示光束",
accent=mode.accent,
get=function()return beamsOn()end,
onClick=function()
task.delay(0.05,function()
local sb=child(bindGui(),"ShowBeamsBool")
if not sb then return end
local ok,conns=pcall(getconnections,sb.MouseButton1Click)
if not ok or not conns then return end
for _,c in ipairs(conns)do pcall(function()c:Fire()end)end
end)
end,
})


local function bindSelectedParts()
local parts={}
local root=workspace:FindFirstChild("Blocks")
if not root then return parts end
for _,owner in ipairs(root:GetChildren())do
for _,model in ipairs(owner:GetChildren())do
local sb=model:FindFirstChild("BindingSB",true)
if sb then
local part=sb.Parent
if part and part:IsA("BasePart")then parts[#parts+1]=part end
end
end
end
return parts
end


local function unbindSelected()
local g=bindGui()
local btn=child(g,"UnbindAll")
if not btn then return false,"扳手界面还没打开"end
return fireClick(btn),nil
end

local c2=ncard(96)
local unbindArmed=false
local unbindSeq=0
local unbindBtn
local function resetUnbindLabel(lbl,seq,delay)
task.delay(delay,function()
if seq==unbindSeq then
unbindArmed=false
lbl.Text="解除选中绑定"
unbindBtn.BackgroundColor3=C.card
unbindBtn.BackgroundTransparency=0.1
end
end)
end
unbindBtn=actionBtn(c2,{
text="解除选中绑定",
size=UDim2.new(1,-20,0,40),
pos=UDim2.new(0,10,0,12),
accent=C.red,
onClick=function()
local lbl=unbindBtn:FindFirstChildWhichIsA("TextLabel")
unbindSeq=unbindSeq+1
local seq=unbindSeq
local selected=bindSelectedParts()
if#selected==0 then
lbl.Text="先选中要解绑的方块"
resetUnbindLabel(lbl,seq,1.6)
return
end
if not unbindArmed then
unbindArmed=true
lbl.Text=string.format("再点一次解除 %d 个方块",#selected)
unbindBtn.BackgroundColor3=C.red
unbindBtn.BackgroundTransparency=0.55
resetUnbindLabel(lbl,seq,3)
return
end
unbindArmed=false
local count=#selected
task.spawn(function()
equipTool("BindTool")
task.wait(0.15)
local ok=unbindSelected()
lbl.Text=ok and string.format("已解除 %d 个方块的绑定",count)or "扳手工具未装备"
end)
resetUnbindLabel(lbl,seq,2.2)
end,
})
label(c2,"只解开当前选中的方块，和游戏原版按钮一致。",{
frameSize=UDim2.new(1,-20,0,16),
pos=UDim2.new(0,10,0,58),
textSize=8,
color=C.dim,
})

local c3=ncard(112)
label(c3,"紫 / 棕 / 绿 三种提示框分别对应 B1 / B2 / B3 端口；\
先用框选或点选选中两端方块，再解除绑定。\
不会影响别人或其他方块上的连线。",{
frameSize=UDim2.new(1,-20,1,-20),
pos=UDim2.new(0,10,0,10),
textSize=9,
color=C.sub,
wrap=true,
})

updaters.bind=function()upd1()end
end


do
local mode=MODE_BY_KEY.delete
local p,ncard=newPanel(mode)
panels.delete=p

local c1=ncard(126)
label(c1,"X",{
frameSize=UDim2.new(0,60,0,60),
pos=UDim2.new(0,16,0,30),
align=Enum.TextXAlignment.Center,
textSize=34,
font=Enum.Font.GothamBold,
color=mode.accent,
})
label(c1,"点选即删",{
frameSize=UDim2.new(0,200,0,24),
pos=UDim2.new(0,82,0,32),
textSize=16,
font=Enum.Font.GothamBold,
color=C.white,
})
label(c1,"左键点击方块，直接销毁并返还库存。\
仅能删除自己 / 队伍建造区内的方块。",{
frameSize=UDim2.new(1,-96,0,40),
pos=UDim2.new(0,82,0,58),
textSize=9,
color=C.sub,
wrap=true,
})

local c2=ncard(96)
sectionTitle(c2,"准星目标","实时")
local target=label(c2,"—",{
frameSize=UDim2.new(1,-20,0,30),
pos=UDim2.new(0,10,0,42),
textSize=15,
font=Enum.Font.GothamBold,
color=mode.accent,
truncate=Enum.TextTruncate.AtEnd,
})
local targetSub=label(c2,"把鼠标移到方块上试试",{
frameSize=UDim2.new(1,-20,0,14),
pos=UDim2.new(0,10,0,68),
textSize=9,
color=C.dim,
})

local c3=ncard(150)
sectionTitle(c3,"清除全部","不可撤销")
label(c3,"与建造工具里的「Clear all」等价：\
删除你在这个世界建造的全部方块。",{
frameSize=UDim2.new(1,-20,0,34),
pos=UDim2.new(0,10,0,40),
textSize=9,
color=C.sub,
wrap=true,
})
local clearArmed=false
local clearSeq=0
local clearBtn
clearBtn=actionBtn(c3,{
size=UDim2.new(1,-20,0,40),
pos=UDim2.new(0,10,0,92),
text="清除全部方块",
textSize=13,
color=C.white,
accent=C.red,
onClick=function()
local lbl=clearBtn:FindFirstChildWhichIsA("TextLabel")
clearSeq=clearSeq+1
local seq=clearSeq
if not clearArmed then
clearArmed=true
lbl.Text="再点一次确认清除"
clearBtn.BackgroundColor3=C.red
clearBtn.BackgroundTransparency=0.55
task.delay(3,function()
if seq==clearSeq and clearArmed then
clearArmed=false
lbl.Text="清除全部方块"
clearBtn.BackgroundColor3=C.card
clearBtn.BackgroundTransparency=0.1
end
end)
else
clearArmed=false
local lp=game:GetService("Players").LocalPlayer
local settings=lp:FindFirstChild("Settings")
local share=settings and settings:FindFirstChild("ShareBlocks")
local team=lp.Team
local leader=team and team.TeamLeader and game:GetService("Players"):FindFirstChild(team.TeamLeader.Value)
local remote=workspace:FindFirstChild("ClearAllPlayersBoatParts")
if share and share.Value and leader then
lbl.Text="队伍共享模式，无法清除"
elseif remote and remote:IsA("RemoteEvent")then
pcall(function()remote:FireServer()end)
lbl.Text="已发送清除请求"
else
lbl.Text="未找到清除接口"
end
task.delay(1.6,function()
if seq==clearSeq then
lbl.Text="清除全部方块"
clearBtn.BackgroundColor3=C.card
clearBtn.BackgroundTransparency=0.1
end
end)
end
end,
})

updaters.delete=function()
local t=MOUSE.Target
if t and t.Parent then
local model=t.Parent
target.Text=model.Name~=""and model.Name or t.Name
targetSub.Text=model.ClassName.." / "..t.Name
else
target.Text="—"
targetSub.Text="移动鼠标到方块上"
end
end
end




local openToken=0
local fadeTweens={}


local function showDock(instant)
openToken=openToken+1
tab.Visible=false
local base=dockBasePos()
if instant then
dock.Visible=true
dock.Position=base
return
end
if not dock.Visible then
dock.Position=dockOffPos()
dock.Visible=true
tw(dock,0.26,{Position=base})
else
tw(dock,0.18,{Position=base})
end
end

local function hideDock(showTab)
openToken=openToken+1
local token=openToken
tw(dock,0.24,{Position=dockOffPos()})
tab.Visible=false
task.delay(0.26,function()
if openToken==token then dock.Visible=false end
end)
end

local function paintHeader(mode)
headChar.Text=string.sub(mode.name,1,1)
headChar.TextColor3=mode.accent
headName.Text=mode.name
headSub.Text=mode.sub
headState.Text=string.format("状态 %02d / 07",mode.index)
accentBar.BackgroundColor3=mode.accent
accentBar.BackgroundTransparency=0
topBand.BackgroundColor3=mode.accent
tabMode.Text=mode.name
tabMode.TextColor3=mode.accent
end

local function paintPanel(key,instant)
for k,p in pairs(panels)do
p.Visible=(k==key)
if k==key then
if instant then
if fadeTweens[k]then fadeTweens[k]:Cancel()end
p.GroupTransparency=0
else
p.GroupTransparency=1
if fadeTweens[k]then fadeTweens[k]:Cancel()end
fadeTweens[k]=TweenService:Create(p,TweenInfo.new(0.2,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),{GroupTransparency=0})
fadeTweens[k]:Play()
end
end
end
end

local function dockHeightFor(key)
local p=panels[key]
if not p then return 452 end
local bottom=0
for _,c in ipairs(p:GetChildren())do
if c:IsA("GuiObject")and c.Size.Y.Offset>0 then
bottom=math.max(bottom,c.Position.Y.Offset+c.Size.Y.Offset)
end
end
return math.clamp(52+bottom+14,300,760)
end

setMode=function(key,instant)
local mode=MODE_BY_KEY[key]
if not mode then return end
if activeKey and activeKey~=key and paintDisarm then paintDisarm()end
activeKey=key
collapsed=false
paintHeader(mode)
paintPanel(key,instant)
setBarActive(key)
local targetSize=UDim2.new(0,PANEL_W,0,dockHeightFor(key))
if instant then
dock.Size=targetSize
elseif dock.Visible then
tw(dock,0.24,{Size=targetSize})
else
dock.Size=targetSize
end
showDock(instant)
modeToken=modeToken+1
local token=modeToken
syncLock=os.clock()+0.9
equipTool(mode.tool)
if not instant then
for _,d in ipairs({0.12,0.35})do
task.delay(d,function()
if token==modeToken and activeKey==key then
equipTool(mode.tool)
end
end)
end
end
if updaters[key]then
local ok,err=pcall(updaters[key])
if not ok then
_G.MergeUpdErr=tostring(key).." :: "..tostring(err)
warn("[合并工具UI] 面板刷新出错 -> ".._G.MergeUpdErr)
end
end
end

closeAll=function()
if paintDisarm then pcall(paintDisarm)end
activeKey=nil
collapsed=false
modeToken=modeToken+1
setBarActive(nil)
hideDock(false)
unequipHand()

for _,d in ipairs({0.06,0.16,0.3,0.5})do
task.delay(d,function()
if activeKey==nil then unequipHand()end
end)
end
end


setUIHidden=function(hidden)
if hidden then
closeAll()
showOriginal=true
restoreOriginal()

local inv=child(gui("BuildGui"),"InventoryFrame")
if inv then inv.Visible=true end
shell.Enabled=false
pcall(function()
origBtn.Text="已还原"
origBtn.TextColor3=C.green
end)
else
showOriginal=false
shell.Enabled=true
applyHide(true)
pcall(function()
origBtn.Text="原版UI"
origBtn.TextColor3=C.sub
end)
end
end

toggleMode=function(key)
if activeKey==key and not collapsed then
closeAll()
else
setMode(key)
end
end

closeBtn.MouseButton1Click:Connect(closeAll)

tabBtn.MouseButton1Click:Connect(function()
if not activeKey then return end
collapsed=false
showDock()
setBarActive(activeKey)
end)


local KEYMAP={}
local keyNames={"One","Two","Three","Four","Five","Six","Seven"}
for i,name in ipairs(keyNames)do
local code=Enum.KeyCode[name]
if code then KEYMAP[code]=MODES[i].key end
end

local CAS=game:GetService("ContextActionService")
pcall(function()CAS:UnbindAction("MergeToolUI_NumberKeys")end)

local function onNumberKey(_,state,input)
if UIS:GetFocusedTextBox()then return Enum.ContextActionResult.Pass end
if state==Enum.UserInputState.Begin then
local key=KEYMAP[input.KeyCode]
if key then toggleMode(key)end
end
return Enum.ContextActionResult.Sink
end

pcall(function()
CAS:BindActionAtPriority("MergeToolUI_NumberKeys",onNumberKey,false,4000,
Enum.KeyCode.One,Enum.KeyCode.Two,Enum.KeyCode.Three,
Enum.KeyCode.Four,Enum.KeyCode.Five,Enum.KeyCode.Six,Enum.KeyCode.Seven)
end)




do
local held=false
local idx=0
local DEF_MIN,DEF_MAX=0.5,400

local function isAltDown()
return UIS:IsKeyDown(Enum.KeyCode.LeftAlt)or UIS:IsKeyDown(Enum.KeyCode.RightAlt)
end


local function rememberZoom()
local o=_G.MergeZoomOrig
local mn,mx=LP.CameraMinZoomDistance,LP.CameraMaxZoomDistance
if mx-mn<0.01 then

_G.MergeZoomOrig={min=DEF_MIN,max=DEF_MAX}
return _G.MergeZoomOrig
end
if not o then
o={min=mn,max=mx}
_G.MergeZoomOrig=o
elseif mn<o.min then
o.min=mn
elseif mx>o.max then
o.max=mx
end
return o
end

local function restoreZoom()
local o=_G.MergeZoomOrig
local mn,mx=LP.CameraMinZoomDistance,LP.CameraMaxZoomDistance
if o then
pcall(function()
LP.CameraMinZoomDistance=o.min
LP.CameraMaxZoomDistance=o.max
end)
elseif mx-mn<0.01 then
pcall(function()
LP.CameraMinZoomDistance=DEF_MIN
LP.CameraMaxZoomDistance=DEF_MAX
end)
end
end

local function lockZoom()
local o=rememberZoom()
local cam=workspace.CurrentCamera
if not cam then return end
local dist=(cam.CFrame.Position-cam.Focus.Position).Magnitude
if dist~=dist or dist<0.5 then dist=12 end
dist=math.clamp(dist,o.min,o.max)
pcall(function()
LP.CameraMinZoomDistance=dist
LP.CameraMaxZoomDistance=dist
end)
end

local function cycle(dir)

local step=(dir>0)and-1 or 1
if idx<=0 then
idx=1
else
idx=idx+step
if idx>#MODES then idx=1 end
if idx<1 then idx=#MODES end
end
local m=MODES[idx]
if m then pcall(function()setMode(m.key,true)end)end
end

local function setHeld(v)
if held==v then return end
held=v
if v then
idx=0
lockZoom()
else
restoreZoom()
end
end

local function isAlt(kc)
return kc==Enum.KeyCode.LeftAlt or kc==Enum.KeyCode.RightAlt
end


if _G.MergeZoomOrig then restoreZoom()end

UIS.InputBegan:Connect(function(input)
if isAlt(input.KeyCode)and not UIS:GetFocusedTextBox()then
setHeld(true)
end
end)
UIS.InputEnded:Connect(function(input)
if isAlt(input.KeyCode)then setHeld(false)end
end)
UIS.InputChanged:Connect(function(input)
if input.UserInputType~=Enum.UserInputType.MouseWheel then return end
if not held then return end
if UIS:GetFocusedTextBox()then return end
local z=input.Position.Z
if z==0 then return end
cycle(z)
end)

task.spawn(function()
while shell.Parent do
task.wait(0.15)
if held and not isAltDown()then setHeld(false)end
if not held then
local mn,mx=LP.CameraMinZoomDistance,LP.CameraMaxZoomDistance
if mx-mn<0.01 then restoreZoom()end
end
end
end)
end


local TROWEL_MODES={"Move","Clone","Rotate","Mirror"}
local function trowelPanelActive()
return activeKey=="trowel"and panels.trowel and panels.trowel.Visible and dock.Visible
end

local function cycleTrowelMode(delta)
local t=trowelGui()
local modeValue=t and t:FindFirstChild("Mode")
if not modeValue then return end
local idx
for i,name in ipairs(TROWEL_MODES)do
if modeValue.Value==name then idx=i break end
end
idx=idx or 1
idx=((idx-1+(delta or 1))%#TROWEL_MODES)+1
modeValue.Value=TROWEL_MODES[idx]
if updaters.trowel then pcall(updaters.trowel)end
end

local trowelXHeld,trowelXStepped=false,false

local function focusTrowelValue()
local box=trowelValueBox
if not box then return end
box:CaptureFocus()
box.Text=""
pcall(function()box.CursorPosition=0 end)
task.defer(function()
if box:IsFocused()and(box.Text==""or box.Text:lower()=="x")then
box.Text=""
pcall(function()box.CursorPosition=0 end)
end
end)
end

local function onTrowelKey(_,state,input)
local key=input.KeyCode
if key==Enum.KeyCode.T then
if not trowelPanelActive()then return Enum.ContextActionResult.Pass end
if UIS:GetFocusedTextBox()then return Enum.ContextActionResult.Pass end
if state==Enum.UserInputState.Begin and trowelArrange then trowelArrange(nil)end
return Enum.ContextActionResult.Sink
end
if key~=Enum.KeyCode.Q and key~=Enum.KeyCode.E and key~=Enum.KeyCode.X then
return Enum.ContextActionResult.Pass
end
if not trowelPanelActive()then
trowelXHeld,trowelXStepped=false,false
return Enum.ContextActionResult.Pass
end
local focused=UIS:GetFocusedTextBox()
if focused and focused~=trowelValueBox then return Enum.ContextActionResult.Pass end

if key==Enum.KeyCode.X then
if state==Enum.UserInputState.Begin then
trowelXHeld=true
trowelXStepped=false
elseif state==Enum.UserInputState.End then
local shouldFocus=trowelXHeld and not trowelXStepped
trowelXHeld=false
if shouldFocus then focusTrowelValue()end
end
return Enum.ContextActionResult.Sink
end

if state~=Enum.UserInputState.Begin then return Enum.ContextActionResult.Sink end


if trowelXHeld or UIS:IsKeyDown(Enum.KeyCode.X)then
trowelXStepped=true
if trowelStepBy then trowelStepBy(key==Enum.KeyCode.Q and-1 or 1)end
return Enum.ContextActionResult.Sink
end

if focused==trowelValueBox then
pcall(function()focused:ReleaseFocus()end)
end
cycleTrowelMode(key==Enum.KeyCode.Q and-1 or 1)
return Enum.ContextActionResult.Sink
end

pcall(function()CAS:UnbindAction("MergeToolUI_TrowelKeys")end)
pcall(function()
CAS:BindActionAtPriority("MergeToolUI_TrowelKeys",onTrowelKey,false,4000,
Enum.KeyCode.Q,Enum.KeyCode.E,Enum.KeyCode.X,Enum.KeyCode.T)
end)

UIS.InputBegan:Connect(function(input,gameProcessed)

if input.KeyCode==Enum.KeyCode.U and not UIS:GetFocusedTextBox()then
local ctrl=UIS:IsKeyDown(Enum.KeyCode.LeftControl)or UIS:IsKeyDown(Enum.KeyCode.RightControl)
local shift=UIS:IsKeyDown(Enum.KeyCode.LeftShift)or UIS:IsKeyDown(Enum.KeyCode.RightShift)
if ctrl and shift then
setUIHidden(not showOriginal)
return
end
end
if gameProcessed then return end
if input.KeyCode==Enum.KeyCode.Escape and activeKey then
closeAll()
end
end)




local charConns={}

local function watchCharacter(char)
for _,c in ipairs(charConns)do
if c then c:Disconnect()end
end
charConns={}
if not char then return end
table.insert(charConns,char.ChildAdded:Connect(function(inst)
if inst:IsA("Tool")then
if os.clock()<syncLock then return end
local mode=MODE_BY_TOOL[inst.Name]
if mode and activeKey and not collapsed and activeKey~=mode.key then
setMode(mode.key)
end
end
end))
end

watchCharacter(LP.Character)
LP.CharacterAdded:Connect(function(char)
watchCharacter(char)

task.delay(1.8,ensureBackpackTools)
end)

local acc=0
local hideAcc=0

RunService.Heartbeat:Connect(function(dt)
if not shell.Parent or showOriginal then return end
acc=acc+dt
hideAcc=hideAcc+dt

if hideAcc>=0.35 then
hideAcc=0
applyHide(not showOriginal)
end

if acc>=0.15 then
acc=0
if activeKey and panels[activeKey]and panels[activeKey].Visible and updaters[activeKey]then
pcall(updaters[activeKey])
end
end
end)


spawn(function()
while shell.Parent do
tw(a1g,14,{Rotation=a1g.Rotation+40})
tw(a2g,18,{Rotation=a2g.Rotation-40})
task.wait(14)
end
end)




do
local THIN=0.004
local ADORN_THIN=0.004
local reg={}


local function clampSB(sb)
if not sb.Parent then return end
if sb.LineThickness~=THIN then
pcall(function()sb.LineThickness=THIN end)
end
end
local function clampAdorn(a)
if not a.Parent then return end
local ok,th=pcall(function()return a.Thickness end)
if ok and th and th>ADORN_THIN then
pcall(function()a.Thickness=ADORN_THIN end)
end
end
local function regSB(sb)
reg[sb]=true
clampSB(sb)
end
local function regAdorn(a)
reg[a]=true
clampAdorn(a)
end
local function watch(d)
if d:IsA("SelectionBox")then
regSB(d)
elseif d:IsA("BoxHandleAdornment")or d:IsA("WireframeHandleAdornment")then
regAdorn(d)
end
end
for _,d in ipairs(workspace:GetDescendants())do
if d:IsA("SelectionBox")or d:IsA("BoxHandleAdornment")or d:IsA("WireframeHandleAdornment")then
watch(d)
end
end
workspace.DescendantAdded:Connect(watch)
pcall(function()
RunService:UnbindFromRenderStep("MergeTool_ThinSelect")
RunService:BindToRenderStep("MergeTool_ThinSelect",Enum.RenderPriority.Last.Value+40,function()
for inst in pairs(reg)do
if inst.Parent then
if inst:IsA("SelectionBox")then
if inst.LineThickness~=THIN then clampSB(inst)end
else
clampAdorn(inst)
end
else
reg[inst]=nil
end
end
end)
end)
end




do
local function launchFrame()return child(gui("LaunchBoatGui"),"LaunchFrame")end
local function goldFrame()return child(gui("GoldGui"),"Frame")end
local function menuBtn()return child(gui("ShopGui"),"SideFrame","MenuButton")end


local LAUNCH_SIZE=UDim2.fromOffset(56,56)
local MENU_SIZE=UDim2.fromOffset(58,40)
local GOLD_SIZE=UDim2.fromOffset(200,26)
local GOLD_POS=UDim2.new(1,-14,1,-8)

local function hideTexts(root)
if not root then return end
for _,d in ipairs(root:GetDescendants())do
if d:IsA("TextLabel")and d.Visible then d.Visible=false end
end
end



local function servo(obj,wantX,wantY)
local ap=obj.AbsolutePosition
local dx=wantX-ap.X
local dy=wantY-ap.Y
if math.abs(dx)>=1 or math.abs(dy)>=1 then
obj.Position=obj.Position+UDim2.fromOffset(dx,dy)
end
end

local function applyLaunch()
local f=launchFrame()
if not(f and bar)then return end
if f.AnchorPoint~=Vector2.new(0,0)then f.AnchorPoint=Vector2.new(0,0)end
if f.Size~=LAUNCH_SIZE then f.Size=LAUNCH_SIZE end
hideTexts(f)
local bx=bar.AbsolutePosition.X
local by=bar.AbsolutePosition.Y
local bh=bar.AbsoluteSize.Y
servo(f,bx-10-56,by+bh-56)
end

local function applyGold()
local f=goldFrame()
if not f then return end
if f.AnchorPoint~=Vector2.new(1,1)then f.AnchorPoint=Vector2.new(1,1)end
if f.Size~=GOLD_SIZE then f.Size=GOLD_SIZE end
if f.Position~=GOLD_POS then f.Position=GOLD_POS end

for _,c in ipairs(f:GetChildren())do
if c:IsA("TextLabel")and c.Name=="Background"and c.Visible then
c.Visible=false
end
end
local amount=f:FindFirstChild("Amount")
if amount then
if amount.Position~=UDim2.new(0,0,0,0)then amount.Position=UDim2.new(0,0,0,0)end
if amount.Size~=UDim2.new(1,0,1,0)then amount.Size=UDim2.new(1,0,1,0)end
if amount.TextSize~=16 then amount.TextSize=16 end
if amount.TextXAlignment~=Enum.TextXAlignment.Right then
amount.TextXAlignment=Enum.TextXAlignment.Right
end
end

local icon=f:FindFirstChild("GoldImage")
if icon and icon.Visible then icon.Visible=false end
end

local function applyMenu()
local b=menuBtn()
if not(b and bar)then return end
if b.AnchorPoint~=Vector2.new(0,0)then b.AnchorPoint=Vector2.new(0,0)end
if b.Size~=MENU_SIZE then b.Size=MENU_SIZE end
hideTexts(b)
local bx=bar.AbsolutePosition.X
local by=bar.AbsolutePosition.Y
local bh=bar.AbsoluteSize.Y
servo(b,bx+bar.AbsoluteSize.X+10,by+bh-40)
end

local acc=0
if _G.MergeHudConn then pcall(function()_G.MergeHudConn:Disconnect()end)end
_G.MergeHudConn=RunService.Heartbeat:Connect(function(dt)
acc=acc+dt
if acc<0.2 then return end
acc=0
pcall(applyLaunch)
pcall(applyGold)
pcall(applyMenu)
end)
pcall(applyLaunch)
pcall(applyGold)
pcall(applyMenu)
end




do
local SHOP_SIZE=UDim2.new(0.4490,0,0.6575,0)
local SHOP_POS=UDim2.new(0.5,0,0.5,29)
local SCROLL_PAD=96

local function fixScroll(main)
for _,d in ipairs(main:GetDescendants())do
if d:IsA("ScrollingFrame")and d.Visible then
local lay=d:FindFirstChildOfClass("UIGridLayout")or d:FindFirstChildOfClass("UIListLayout")
local h=lay and lay.AbsoluteContentSize.Y or 0
if h>0 then
local want=h+SCROLL_PAD
if d.CanvasSize.Y.Offset<want-1 then
d.CanvasSize=UDim2.new(d.CanvasSize.X.Scale,d.CanvasSize.X.Offset,0,want)
end
end
end
end
end

local function alignEdge(main)

local top=main:FindFirstChild("TopBar")
if top then
if top.Size~=UDim2.new(1,0,0.176,0)then top.Size=UDim2.new(1,0,0.176,0)end
if top.Position~=UDim2.new(0,0,-0.076,0)then top.Position=UDim2.new(0,0,-0.076,0)end
for _,c in ipairs(top:GetChildren())do
if c:IsA("ImageLabel")and(c.Size.X.Scale>1.001 or c.Size.Y.Scale>1.001
or c.Position.X.Scale<-0.001 or c.Position.Y.Scale<-0.001)then
c.Size=UDim2.new(1,0,1,0)
c.Position=UDim2.new(0,0,0,0)
end
end
end

local tf=main:FindFirstChild("TabFrame")
if tf then
for _,f in ipairs(tf:GetDescendants())do
if f:IsA("Frame")and f.Name=="SelectedFrame"and f.Size.Y.Scale>1.001 then
f.Size=UDim2.new(f.Size.X.Scale,f.Size.X.Offset,1,0)
end
end
end


for _,g in ipairs(main:GetDescendants())do
if g:IsA("UIGridLayout")then
local cs=g.CellSize
if cs.X.Offset>90 or cs.Y.Offset>90 then
g.CellSize=UDim2.fromOffset(78,78)
end
end
end
end

local function fit()
local sg=gui("ShopGui")
local main=sg and sg:FindFirstChild("MainFrame")
if not(main and main.Visible)then return end
if main.AnchorPoint~=Vector2.new(0.5,0.5)then main.AnchorPoint=Vector2.new(0.5,0.5)end
if main.Size~=SHOP_SIZE then main.Size=SHOP_SIZE end
if main.Position~=SHOP_POS then main.Position=SHOP_POS end
local us=main:FindFirstChild("MergeShopScale")
if us then us:Destroy()end
pcall(alignEdge,main)
end

local acc,acc2=0,0
if _G.MergeShopFitConn then pcall(function()_G.MergeShopFitConn:Disconnect()end)end
_G.MergeShopFitConn=RunService.Heartbeat:Connect(function(dt)
acc=acc+dt
acc2=acc2+dt
if acc>=0.15 then
acc=0
pcall(fit)
end
if acc2>=0.5 then
acc2=0
local sg=gui("ShopGui")
local main=sg and sg:FindFirstChild("MainFrame")
if main and main.Visible then pcall(fixScroll,main)end
end
end)
pcall(fit)
end




setBarActive(nil)
activeKey=nil
collapsed=false
dock.Visible=false
dock.Position=dockOffPos()
tab.Visible=false

applyHide(true)

task.delay(1.4,ensureBackpackTools)
print("[合并工具UI] v2.8 已加载：底部七按钮 + 右侧贴边面板")





do
local VERIFY_URL="https://eomuphclbujhwyaccohd.supabase.co/functions/v1/license/verify"
local HS=game:GetService("HttpService")

local function findReq()
local probes={
function()return request end,
function()return http_request end,
function()return syn and syn.request end,
function()return http and type(http)=="table"and http.request end,
function()return fluxus and fluxus.request end,
function()return krnl and krnl.request end,
function()return getgenv and getgenv().request end,
}
for _,p in ipairs(probes)do
local ok,f=pcall(p)
if ok and type(f)=="function"then return f end
end
return nil
end

local function myHwid()
local ok,id=pcall(function()return game:GetService("RbxAnalyticsService"):GetClientId()end)
if ok and type(id)=="string"and#id>=8 then return id end
local ok2,id2=pcall(function()return game:GetService("RbxAnalyticsService"):GetSessionId()end)
if ok2 and type(id2)=="string"then return id2 end
return tostring(LP.UserId).."-"..tostring(#tostring(LP.Name))
end

local DENY={
disabled=true,expired=true,not_found=true,device_busy=true,
device_mismatch=true,revoked=true,bad_token=true,token_expired=true,
}

local function killTool(reason)

pcall(function()
local tablet=gui("TabletToolGui")
if tablet and tablet.Frame then tablet.Frame.Visible=true end
local paint=gui("PaintGui")
if paint and paint.Frame then paint.Frame.Visible=true end
end)
local msg="授权已失效（"..tostring(reason).."），请重新验证卡密"
Guard.fail("auth_"..tostring(reason))
pcall(function()
game:GetService("StarterGui"):SetCore("SendNotification",{
Title="合并工具",
Text=msg,
Duration=6,
})
end)
pcall(function()print("[合并工具UI] "..msg)end)
end

local REQ=findReq()
if REQ then
task.spawn(function()
task.wait(10+math.random()*8)
local hwid=LIC_HWID or myHwid()
while Guard.alive do
if not LIC_CARD then break end
local ok,res=pcall(REQ,{
Url=VERIFY_URL,
Method="POST",
Headers={["Content-Type"]="application/json"},
Body=HS:JSONEncode({card=LIC_CARD,hwid=hwid}),
})
if ok and type(res)=="table"and res.Body then
local dok,d=pcall(function()return HS:JSONDecode(res.Body)end)
if dok and type(d)=="table"and not d.ok and DENY[d.code]then
killTool(d.code)
break
end
end
task.wait(80+math.random()*40)
end
end)
end
end

return true